#!/usr/bin/env bash
# Messfenster fuer Qwen4-35B-A3B auf der Karte: Produktion runter, Qwen4 hoch, MTP-Arme
# und Kontextleiter durchmessen, Produktion wieder hoch.
#
#   ./tests/q4-bench.sh                       # Arme A/B/C bei 262144 + Leiter 524288, 1048576
#   LEAD=30 ./tests/q4-bench.sh               # Vorlauf fuer die letzte eigene Anfrage
#   ARMS="A|3|" LADDER="" ./tests/q4-bench.sh # nur ein Arm, ohne Leiter
#
# WICHTIG: Der OpenCode-Dienst haengt am Produktionsmodell. Dieses Skript faehrt ihn
# runter - die eigene Session endet. Detachiert starten und danach nichts mehr tun:
#   setsid nohup ./tests/q4-bench.sh > /tmp/opencode/q4-bench.out 2>&1 &
# Der Trap am Ende faehrt in JEDEM Fall die Produktion wieder hoch (aucht bei Abbruch).
#
# Arme = "Label|qwen4_mtp_spec|Engine-Env"  (Spec-Kette kommt aus dem Config-Key
# qwen4_mtp_spec, den der Start in --mtp <rt> --spec K --spec-min-p 0,5 uebersetzt;
# ENGINE_ARGS mit --spec waere doppelt und wird vom Launcher ueberschrieben).
#
# Messgroessen nur aus dem Engine-Log (AGENTS.md):
#   Prefill: "reading the prompt: A of B tokens, C s"
#   Decode : "done: N tokens in T s (R tok/s)"
# Nachweis pro Arm, welche Engine laeuft: BUILD.json der Component und die Engine-argv.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

Q4NAME="${Q4NAME:-strata-q4}"
PRODNAME="${PRODNAME:-strata-iq3s}"
ENVF="${ENVF:-.env.q4}"
CFG="${CFG:-/var/lib/strata-data/q4/config/strata-qwen4-35b-a3b-ud-q4_k_xl.json}"
COMPDIR="${COMPDIR:-/var/lib/strata-data/q4/components}"
# Ab 0.2.34 gibt es keine q4-lite-Component mehr: Qwen4 laeuft auf der main-Engine, deren
# Component-Ordner heisst nicht mehr q4_lite. Deshalb nach ALLEN shapes suchen (sort -V
# haelt die neueste Version oben).
ENGINE_DIR="$(ls -1d "$COMPDIR"/shapes/*/engine/*/ 2>/dev/null | sort -V | tail -1)"
STAGE="${STAGE:-262144}"
LADDER="${LADDER-524288 1048576}"
OUT_DIR="${OUT_DIR:-/tmp/opencode/q4-bench}"
LOG="$OUT_DIR/bench.log"
RAW="$OUT_DIR/engine.log"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-900}"
SETTLE="${SETTLE:-30}"
LEAD="${LEAD:-25}"
ROUNDS="${ROUNDS:-1}"
STAGES="${STAGES:-1024 49152 $STAGE}"

ARMS_DEFAULT="A:3:;B:2:STRATA_GR_RDNA=0;C:4:"
ARMS="${ARMS:-$ARMS_DEFAULT}"

mkdir -p "$OUT_DIR"
export API_KEY="${API_KEY:-$(grep '^API_KEY=' "$ENVF" | cut -d= -f2)}"

log(){ printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"; }

compose_q4(){ podman compose -p strata-q4 --env-file "$ENVF" -f compose.q4.yaml "$@"; }

wait_health(){
  local port="$1" t0 cur
  t0=$(date +%s)
  until curl -fs "http://127.0.0.1:${port}/health" >/dev/null 2>&1; do
    sleep 5
    cur=$(date +%s)
    if [ $((cur - t0)) -gt "$HEALTH_TIMEOUT" ]; then
      log "  /health auf $port nicht erreichbar nach ${HEALTH_TIMEOUT}s"
      return 1
    fi
  done
  log "  gesund nach $(( $(date +%s) - t0 ))s, warte ${SETTLE}s (Expert-Cache)"
  sleep "$SETTLE"
}

set_spec(){                        # qwen4_mtp_spec in der Laufzeit-Config
  python3 - "$CFG" "$1" <<'PY'
import json, os, sys
path, k = sys.argv[1], int(sys.argv[2])
cfg = json.load(open(path, encoding="utf-8"))
if cfg.get("qwen4_mtp_spec") == k:
    sys.exit(0)
cfg["qwen4_mtp_spec"] = k
tmp = path + ".tmp"
json.dump(cfg, open(tmp, "w", encoding="utf-8"), indent=1)
os.replace(tmp, path)
print("qwen4_mtp_spec ->", k)
PY
}

set_env(){                          # Engine-Env-Zeilen in .env.q4 setzen/entfernen
  local line="$1"
  [ -z "$line" ] && return 0
  sed -i "/^$(printf '%s' "${line%%=*}")=/d" "$ENVF"
  printf '%s\n' "$line" >> "$ENVF"
  log "  $ENVF: $line"
}

show_engine(){
  {
    echo "  Engine-Component: ${ENGINE_DIR:-keine}"
    [ -f "${ENGINE_DIR}BUILD.json" ] && tr -d '\n' < "${ENGINE_DIR}BUILD.json" | cut -c1-200 && echo
    podman exec "$Q4NAME" bash -lc '
      pid=$(pgrep -f "engine/.*/strata --serve" | head -1)
      [ -z "$pid" ] && pid=$(pgrep -f "strata --serve" | head -1)
      [ -z "$pid" ] && { echo "  Engine-Lauf nicht gefunden"; exit 0; }
      echo "  argv: $(tr "\0" " " < /proc/"$pid"/cmdline)"'
  } 2>&1 | tee -a "$LOG"
  curl -fs http://127.0.0.1:8091/health 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
print("  health: model=%s max_context=%s" % (d.get("model"), d.get("max_context")))' 2>&1 | tee -a "$LOG"
  log "  RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
}

sweep(){
  local tag="$1" stages="$2" t0 dur
  t0=$(date +%s)
  log "  Sweep $tag (Stufen: $stages, ROUNDS=$ROUNDS)"
  { echo "### $tag  $(date '+%F %T')  Stufen: $stages"
    ROUNDS=$ROUNDS python3 tests/bench-context.py http://127.0.0.1:8091 qwen4-35b-a3b 400 $stages 2>&1
  } >> "$LOG"
  dur=$(( $(date +%s) - t0 + 2 ))
  { echo "### $tag  $(date '+%F %T')"
    podman logs --since "${dur}s" "$Q4NAME" 2>&1 | grep -aE "reading the prompt|done: [0-9]+ tokens"
  } >> "$RAW"
  log "  Sweep $tag fertig (${dur}s)"
}

restore_production(){
  log "== Produktion wieder hoch ($PRODNAME)"
  compose_q4 stop >>"$LOG" 2>&1 || true
  podman compose up -d >>"$LOG" 2>&1
  local t0; t0=$(date +%s)
  until curl -fs http://127.0.0.1:8090/health >/dev/null 2>&1; do
    sleep 5
    [ $(( $(date +%s) - t0 )) -gt 900 ] && { log "WARNUNG: Produktion nach 900s nicht gesund"; return 1; }
  done
  log "   Produktion gesund nach $(( $(date +%s) - t0 ))s"
}

DONE=0
trap 'if [ "$DONE" != 1 ]; then log "Nachlauf (Trap): Produktion wiederherstellen"; restore_production; fi' EXIT INT TERM

log "== Qwen4-Messfenster. LEAD ${LEAD}s, bis $PRODNAME runterfaehrt"
sleep "$LEAD"

log "-- Produktion stoppen"
podman compose stop >>"$LOG" 2>&1
log "   RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"

# SETUP_ONLY auf 0, sonst startet der Container ohne Modell und /health bleibt aus.
set_env "SETUP_ONLY=0"

log "-- erster Start von $Q4NAME (Modell-Laden: trunk 24 GB + Pack + MTP)"
set_spec 3
compose_q4 up -d >>"$LOG" 2>&1
if ! wait_health 8091; then
  podman logs --tail 40 "$Q4NAME" 2>&1 | tee -a "$LOG"
  exit 1
fi
show_engine

arms_list(){                      # "Label:Spec:Env;..." -> eine Zeile pro Arm
  local IFS=';'
  local -a groups
  read -ra groups <<< "$ARMS"
  local g IFS2
  for g in "${groups[@]}"; do
    [ -z "$g" ] && continue
    IFS2="$IFS"; IFS=':'
    local -a f
    read -ra f <<< "$g"
    IFS="$IFS2"
    printf '%s|%s|%s\n' "${f[0]:-}" "${f[1]:-}" "${f[2]:-}"
  done
}
log "   Arme:"; arms_list | sed 's/^/     /' | tee -a "$LOG"

while IFS='|' read -r arm spec envline; do
  [ -z "${arm:-}" ] && continue
  log "-- Arm $arm  qwen4_mtp_spec=$spec  env=${envline:-none}"
  set_spec "$spec"
  if [ -n "$envline" ]; then set_env "$envline"; else sed -i '/^STRATA_GR_RDNA=/d' "$ENVF"; fi
  compose_q4 up -d --force-recreate >>"$LOG" 2>&1
  if ! wait_health 8091; then
    podman logs --tail 30 "$Q4NAME" 2>&1 | tee -a "$LOG"
    continue
  fi
  show_engine
  sweep "$arm" "$STAGES"
done < <(arms_list)

for ctx in $LADDER; do
  log "-- Leiter: Kontext $ctx"
  set_env "ENGINE_ARGS=--max-context $ctx"
  compose_q4 up -d --force-recreate >>"$LOG" 2>&1
  if ! wait_health 8091; then
    log "   Kontext $ctx startet nicht"
    podman logs --tail 30 "$Q4NAME" 2>&1 | grep -aiE "context|max|error|refus|clamp|warn" | tee -a "$LOG"
    continue
  fi
  show_engine
  sweep "ctx$ctx" "1024 $ctx"
done
sed -i '/^ENGINE_ARGS=.*max-context/d' "$ENVF"

DONE=1
log "== Messlauf durch, $Q4NAME wird gestoppt"
restore_production
log "Ergebnisse: $LOG und $RAW"
