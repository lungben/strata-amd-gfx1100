#!/usr/bin/env bash
# Qwen4-Dienst (Port 8091) auf die aktuelle Engine bringen und gegen den Stand von heute
# frueh messen. Warum noetig: der GGUF-Bau UD-Q4_K_XL haelt an seiner Volume-Component
# (0.1.74.1), das Bild-Update alone bringt ihm nichts - AGENTS.md, Falle 28.
# Upstream liefert strata-q4-lite-0.1.84-linux-x86_64-hip-rx7900; der Engine-Schritt
# laeuft im Setup-Pfad, also REINSTALL=1 fuer den q4-Dienst.
#
# Vergleichswerte von heute 15:47 (alte Engine 0.1.74.1, Arm A, qwen4_mtp_spec 3):
#   Prefill 48k 4373/s, 251k 4338/s; Decode-Median 78,2 t/s
#   Leiter 1048576: Prefill 2477/s, Decode ~90 t/s (OHNE Kalibrierung, Falle 29)
set -uo pipefail
cd /home/benjamin/podman/strata
ENVF=".env.q4"
Q4NAME="strata-q4"
CFG="/var/lib/strata-data/q4/config/strata-qwen4-35b-a3b-ud-q4_k_xl.json"
COMPDIR="/var/lib/strata-data/q4/components"
OUT=/tmp/opencode/q4-engine-update; mkdir -p "$OUT"
LOG="$OUT/run.log"; RAW="$OUT/engine.log"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-1800}"
export API_KEY="${API_KEY:-$(grep '^API_KEY=' "$ENVF" | cut -d= -f2)}"

compose_q4(){ podman compose -p strata-q4 --env-file "$ENVF" -f compose.q4.yaml "$@"; }
log(){ printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"; }

strip_ctx(){ printf '%s' "$1" | sed -E 's/[[:space:]]*--max-context[[:space:]]+[0-9]+//g'; }
ENGINE_BASE="$(grep '^ENGINE_ARGS=' "$ENVF" | head -1 | cut -d= -f2-)"
ENGINE_BASE_NC="$(strip_ctx "$ENGINE_BASE")"   # ohne --max-context: der Leiter setzt ihn selbst
set_env(){ local line="$1"; [ -z "$line" ] && return 0; sed -i "/^$(printf '%s' "${line%%=*}")=/d" "$ENVF"; printf '%s\n' "$line" >> "$ENVF"; log "  $ENVF: $line"; }
restore(){
  sed -i 's/^REINSTALL=.*/REINSTALL=0/' "$ENVF"
  if [ -n "$ENGINE_BASE" ]; then sed -i "/^ENGINE_ARGS=/d" "$ENVF"; printf 'ENGINE_ARGS=%s\n' "$ENGINE_BASE" >> "$ENVF"; fi
}
healthy(){
  local t0=$(date +%s)
  until curl -fs http://127.0.0.1:8091/health >/dev/null 2>&1; do
    sleep 5
    [ $(( $(date +%s) - t0 )) -gt "$HEALTH_TIMEOUT" ] && { log "  /health 8091 nicht erreichbar nach ${HEALTH_TIMEOUT}s"; return 1; }
  done
  log "  gesund nach $(( $(date +%s) - t0 ))s, warte 30s (Expert-Cache)"; sleep 30
}
show_engine(){
  { ls -1 "$COMPDIR"/shapes/*/engine/ 2>/dev/null | sed 's/^/  component: /'
    python3 -c "import json;c=json.load(open('$CFG'));print('  exe:',c.get('exe'));print('  spec:',c.get('qwen4_mtp_spec'),'mode:',c.get('qwen4_mtp_mode'))"
    podman exec "$Q4NAME" bash -lc 'p=$(pgrep -f "strata --serve"|head -1); [ -n "$p" ] && tr "\0" " " < /proc/"$p"/cmdline && echo'
  } 2>&1 | tee -a "$LOG"
  log "  RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
}
sweep(){
  local tag="$1" stages="$2" t0 dur
  t0=$(date +%s)
  log "  Sweep $tag (Stufen: $stages)"
  { echo "### $tag  $(date '+%F %T')  Stufen: $stages"
    ROUNDS=1 python3 tests/bench-context.py http://127.0.0.1:8091 qwen4-35b-a3b 400 $stages 2>&1
  } >> "$LOG"
  dur=$(( $(date +%s) - t0 + 2 ))
  { echo "### $tag  $(date '+%F %T')"; podman logs --since "${dur}s" "$Q4NAME" 2>&1 | grep -aE "reading the prompt|done: [0-9]+ tokens"; } >> "$RAW"
  log "  Sweep $tag fertig (${dur}s)"
}
restore_production(){
  log "== Produktion wieder hoch"
  restore
  compose_q4 stop >>"$LOG" 2>&1 || true
  podman compose up -d >>"$LOG" 2>&1
  local t0=$(date +%s)
  until curl -fs http://127.0.0.1:8090/health >/dev/null 2>&1; do
    sleep 5; [ $(( $(date +%s) - t0 )) -gt 900 ] && { log "WARNUNG: Produktion nach 900s nicht gesund"; return 1; }
  done
  log "   Produktion gesund nach $(( $(date +%s) - t0 ))s"
}
DONE=0
trap 'if [ "$DONE" != 1 ]; then log "Nachlauf (Trap)"; restore_production; fi' EXIT INT TERM

log "== q4-Engine-Update-Fenster. LEAD 60s, dann faehrt die Produktion runter"
sleep 60
log "-- Produktion stoppen"
podman compose stop >>"$LOG" 2>&1
log "   RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"

log "-- REINSTALL=1: Engine-Schritt holt die aktuelle q4-Engine"
set_env "REINSTALL=1"
compose_q4 up -d --force-recreate >>"$LOG" 2>&1
if ! healthy; then podman logs --tail 60 "$Q4NAME" 2>&1 | tee -a "$LOG"; exit 1; fi
show_engine
log "-- Engine-Log des Install-Laufs (Engine/Route-Zeilen)"
podman logs "$Q4NAME" 2>&1 | grep -aiE "engine|route|main|q4-lite|prepared|pack|trunk|draft|mtp|experts" | head -25 | tee -a "$LOG"

log "-- REINSTALL wieder auf 0, sauberer Mess-Start"
set_env "REINSTALL=0"
compose_q4 up -d --force-recreate >>"$LOG" 2>&1
if ! healthy; then podman logs --tail 40 "$Q4NAME" 2>&1 | tee -a "$LOG"; exit 1; fi
show_engine
sweep "new-262144" "1024 49152 262144"

log "-- Leiter: 1048576 (mit Basis-Kalibrierung)"
set_env "ENGINE_ARGS=${ENGINE_BASE_NC:+$ENGINE_BASE_NC }--max-context 1048576"
compose_q4 up -d --force-recreate >>"$LOG" 2>&1
if healthy; then show_engine; sweep "new-1048576" "1024 1048576"; else
  log "   1048576 startet nicht"; podman logs --tail 40 "$Q4NAME" 2>&1 | grep -aiE "context|max|error|refus|clamp|warn" | tee -a "$LOG"
fi

DONE=1
log "== Messlauf durch"
restore_production
log "Ergebnisse: $LOG und $RAW"
