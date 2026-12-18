#!/usr/bin/env bash
# DFlash2 gegen MTP am Qwen4-Dienst (Port 8091), A/B/A/B im selben Fenster.
#
# Grundlage: 0.2.33 bringt DFlash2 fuer Qwen4, und die q4-Engine 0.1.84 liest das
# selq4-Format (gemessen 2026-12-18: VRAM 0,41 GB, weniger als der MTP-Layer). Der Pack
# liegt schon im Volume: tests/q4-dflash2-fetch.sh (222 MB, RadixArk/Qwen4-35B-A3B-Dflash2).
#
# Der eigene Entrypoint kennt DFlash2 fuer Qwen4 NICHT (er schreibt dort nur
# qwen4_mtp_mode auto|on|off). Also: DRAFTING=off nimmt den MTP-Layer raus, der
# Config-Schluessel "drafting" wird hier von Hand auf dflash2 gesetzt, und die
# DFlash2-Flags kommen ueber ENGINE_ARGS (der Launcher der Control-0.2.34 setzt daraus
# --draft dflash2 --draft-model <pack> --draft-fallback none --mtp-draft-vocab <datei>
# --spec <Fenster> --draft-conf <C>, wenn drafting=dflash2 und --draft-model vorhanden ist
# - strata_control/drafting.py, supported()/apply()).
#
# Referenz vom selben Tag (Engine 0.1.84, MTP, --spec 3): Prefill 48k 4373/s, 251k 4338/s,
# Decode-Median 105,3 t/s; 1M Prefill 2406/s, Decode ~110 t/s.
set -uo pipefail
cd /home/benjamin/podman/strata
ENVF=".env.q4"; Q4NAME="strata-q4"; PRODNAME="strata-iq3s"
CFG="/var/lib/strata-data/q4/config/strata-qwen4-35b-a3b-ud-q4_k_xl.json"
PACK="/data/dflash2/qwen4-35b-a3b-dflash2.q4_0-selq4.pack"
OUT=/tmp/opencode/q4-dflash2-0234; mkdir -p "$OUT"
LOG="$OUT/bench.log"; RAW="$OUT/engine.log"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-900}"
export API_KEY="${API_KEY:-$(grep '^API_KEY=' "$ENVF" | cut -d= -f2)}"

compose_q4(){ podman compose -p strata-q4 --env-file "$ENVF" -f compose.q4.yaml "$@"; }
log(){ printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"; }
ENGINE_BASE="$(grep '^ENGINE_ARGS=' "$ENVF" | head -1 | cut -d= -f2-)"
strip_ctx(){ printf '%s' "$1" | sed -E 's/[[:space:]]*--max-context[[:space:]]+[0-9]+//g'; }
ENGINE_BASE_NC="$(strip_ctx "$ENGINE_BASE")"   # der Kontext der Basis raus: die Arme setzen ihn selbst
ALLOW_BASE="$(grep '^ENGINE_ARGS_ALLOW=' "$ENVF" | head -1 | cut -d= -f2-)"
set_env(){ local line="$1"; [ -z "$line" ] && return 0; sed -i "/^$(printf '%s' "${line%%=*}")=/d" "$ENVF"; printf '%s\n' "$line" >> "$ENVF"; log "  $ENVF: $line"; }
cfg_drafting(){                     # "drafting" in der Config setzen bzw. entfernen
  CFG="$CFG" VAL="${1:-}" python3 - <<'PY'
import json, os
p = os.environ["CFG"]; v = os.environ["VAL"]
c = json.load(open(p, encoding="utf-8"))
if v: c["drafting"] = v
else: c.pop("drafting", None)
json.dump(c, open(p + ".tmp", "w", encoding="utf-8"), indent=1); os.replace(p + ".tmp", p)
PY
  log "  Config: drafting=${1:-（entfernt）}"
}
restore_envq4(){
  set_env "ENGINE_ARGS=${ENGINE_BASE}"
  set_env "ENGINE_ARGS_ALLOW=${ALLOW_BASE}"
  set_env "DRAFTING=mtp"
  cfg_drafting ""
}
wait_health(){
  local port="$1" t0=$(date +%s)
  until curl -fs "http://127.0.0.1:${port}/health" >/dev/null 2>&1; do
    sleep 5
    [ $(( $(date +%s) - t0 )) -gt "$HEALTH_TIMEOUT" ] && { log "  /health ${port}s nicht erreichbar nach ${HEALTH_TIMEOUT}s"; return 1; }
  done
  log "  gesund nach $(( $(date +%s) - t0 ))s, warte 30s (Expert-Cache)"; sleep 30
}
show_engine(){
  { python3 -c "import json;c=json.load(open('$CFG'));print('  drafting:',c.get('drafting'),'| qwen4_mtp_mode:',c.get('qwen4_mtp_mode'),'| spec:',c.get('qwen4_mtp_spec'))"
    podman exec "$Q4NAME" bash -lc 'p=$(pgrep -f "strata --serve|strata-q4-lite --serve"|head -1); [ -n "$p" ] && tr "\0" " " < /proc/"$p"/cmdline && echo'
    podman logs "$Q4NAME" 2>&1 | grep -aiE "drafting|DFlash2|expert cache" | tail -3 | sed 's/^/  /'
  } 2>&1 | tee -a "$LOG"
  log "  RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
}
sweep(){
  local tag="$1" stages="$2" t0 dur
  t0=$(date +%s); log "  Sweep $tag (Stufen: $stages)"
  { echo "### $tag  $(date '+%F %T')  Stufen: $stages"
    ROUNDS=1 python3 tests/bench-context.py http://127.0.0.1:8091 qwen4-35b-a3b 400 $stages 2>&1
  } >> "$LOG"
  dur=$(( $(date +%s) - t0 + 2 ))
  { echo "### $tag  $(date '+%F %T')"; podman logs --since "${dur}s" "$Q4NAME" 2>&1 | grep -aE "reading the prompt|done: [0-9]+ tokens|draft|accept"; } >> "$RAW"
  log "  Sweep $tag fertig (${dur}s)"
}
start_q4(){ compose_q4 up -d --force-recreate >>"$LOG" 2>&1; }
restore_production(){
  log "== Produktion wieder hoch ($PRODNAME)"
  restore_envq4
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

log "== Qwen4 DFlash2-Fenster. LEAD 60s, dann faehrt die Produktion runter"
sleep 60
log "-- Produktion stoppen"
podman compose stop >>"$LOG" 2>&1
log "   RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"

CTX=""                        # Leiter-Arm haengt --max-context an die Basis-ENGINE_ARGS dran
# Wichtig (trocken getestet 2026-12-18 gegen Control 0.2.34): das Pack wird NICHT per
# --draft-model in user_args gesetzt. Ein explizites --draft-model am q4-Target nimmt naemlich
# der "explicit pack"-Zweig (strata_control/drafting.py, q4_lite_draft_mode), und der faellt auf
# NICHT-CUDA zurueck ("NOT_THIS_CARD" -> MTP). Nur der Config-Schluessel "drafting": "dflash2"
# geht den richtigen Weg, der selbst das gepinnte Pack, das Fenster (--spec 5), --draft-conf
# 0,35, --draft-tap block-input und --mtp-draft-vocab setzt.
arm_args(){   # Leiter-Arme duerfen nicht zwei --max-context bekommen
  if [ -z "$CTX" ]; then printf '%s' "$ENGINE_BASE"
  else printf '%s %s' "$(strip_ctx "$ENGINE_BASE")" "$CTX"; fi
}
arm_mtp(){
  log "-- Arm $1: MTP (Config-Stand, --spec 3)${CTX:+, Kontext ${CTX}}"
  set_env "DRAFTING=mtp"; cfg_drafting ""
  set_env "ENGINE_ARGS=$(arm_args)"
  start_q4
  wait_health 8091 || { log "   MTP-Arm startet nicht"; return 1; }
  show_engine
}
arm_df2(){
  log "-- Arm $1: DFlash2 (drafting=dflash2, MTP-Layer aus)${CTX:+, Kontext ${CTX}}"
  cfg_drafting dflash2
  set_env "DRAFTING=off"                     # nimmt qwen4_mtp_mode=off, der Launcher haengt sonst --mtp an
  set_env "ENGINE_ARGS=$(arm_args)"
  start_q4
  wait_health 8091 || { log "   DFlash2-Arm startet nicht"; podman logs --tail 40 "$Q4NAME" 2>&1 | grep -aiE "draft|dflash|error|refus|vram" | tee -a "$LOG"; return 1; }
  show_engine
}

for arm in M1 D1 D2 M2; do
  CTX=""
  case "$arm" in
    M*) arm_mtp "$arm" || continue ;;
    D*) arm_df2 "$arm" || continue ;;
  esac
  sweep "$arm" "1024 49152 262144"
done

for arm in M3 D3; do
  CTX="--max-context 1048576"
  case "$arm" in
    M*) arm_mtp "$arm" || continue ;;
    D*) arm_df2 "$arm" || continue ;;
  esac
  sweep "1M-$arm" "1024 1048576"
done

DONE=1
log "== Messlauf durch, $Q4NAME wird gestoppt"
restore_production
log "Ergebnisse: $LOG und $RAW"
