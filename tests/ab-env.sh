#!/usr/bin/env bash
# A/B von Engine-Env-Schaltern auf dem laufenden Dienst - Settings-Vergleich,
# kein Image-Wechsel. Kandidaten sind die Schalter, die unsere Engine 0.1.69 schon
# kennt (upstream hat die RDNA3-Kernel-Linie des Forks nicejunjie/Strata-rdna3
# uebernommen, siehe AGENTS.md), aber bei uns nicht gesetzt sind.
#
#   ./tests/ab-env.sh                     # alle Arme
#   STAGES="1024 49152" ARMS="A|Basis|" ./tests/ab-env.sh
#   KEEP_TEST_ENV=1 ./tests/ab-env.sh     # .env nach dem Lauf NICHT zuruecksetzen
#
# Wichtig: Der OpenCode-Dienst laeuft auf diesem Modell. Jeder Arm recreatet den
# Container, wirft also die eigene Session. Das Skript zaehlt waehrend des Laufs
# keine eigene Generierung - es starten und dann nichts weiter tun.
#
# Messgroessen (wie in AGENTS.md ueblich, NUR aus dem Log, /metrics-zahlen sind zu
# kurz): Prefill aus "reading the prompt: A of B tokens, C s", Decode aus
# "done: N tokens in T s (R tok/s)". Die Prefill-Spalte von bench-context.py ist
# mit Prefix-Reuse optimistischer, deshalb wird sie zusaetzlich protokolliert.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

NAME="${NAME:-strata-iq3s}"
STAGES="${STAGES:-1024 49152 92160}"
ROUNDS="${ROUNDS:-2}"
OUT_DIR="${OUT_DIR:-/tmp/opencode/strata-ab}"
SETTLE="${SETTLE:-25}"          # Sekunden nach /health: Expert-Cache fuellen
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-900}"

mkdir -p "$OUT_DIR"
LOG="$OUT_DIR/ab.log"
RAW="$OUT_DIR/ab-engine.log"
BAK="$OUT_DIR/env.backup"

# Arme: Name|Label|Env-Zeilen (durch Leerzeichen getrennt)
ARMS_DEFAULT="A|Basis (unveraendert)||B|SELECT_WMMA|STRATA_SELECT_WMMA=1||C|ADAPT_OVERLAP|STRATA_ADAPT_OVERLAP=1||D|QSA_ROWS + KV_HOST_DMA|STRATA_QSA_ROWS=1 STRATA_KV_HOST_DMA=1||E|alle vier|STRATA_SELECT_WMMA=1 STRATA_ADAPT_OVERLAP=1 STRATA_QSA_ROWS=1 STRATA_KV_HOST_DMA=1||A2|Basis, Drift-Kontrolle|"
ARMS="${ARMS:-$ARMS_DEFAULT}"

export API_KEY=$(grep '^API_KEY=' .env | cut -d= -f2)

log(){ printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"; }

wait_healthy(){
  local t0 cur
  t0=$(date +%s)
  until curl -fs http://127.0.0.1:8090/health >/dev/null 2>&1; do
    sleep 5
    cur=$(date +%s)
    if [ $((cur - t0)) -gt "$HEALTH_TIMEOUT" ]; then
      log "ABBRUCH: /health nicht erreichbar nach ${HEALTH_TIMEOUT}s"
      return 1
    fi
  done
  log "  gesund nach $(( $(date +%s) - t0 ))s, warte ${SETTLE}s (Expert-Cache)"
  sleep "$SETTLE"
}

# Nachweis, dass die Schalter die Engine-argv wirklich erreicht haben: nicht die
# Config ansehen, sondern die Umgebung des Engine-Prozesses (AGENTS.md, Falle 21).
show_engine_env(){
  podman exec "$NAME" bash -lc '
    pid=$(pgrep -f "engine/strata --serve" | head -1)
    [ -z "$pid" ] && { echo "  Engine-Lauf nicht gefunden"; exit 0; }
    tr "\0" "\n" < /proc/"$pid"/environ | grep "^STRATA_" | grep -vE "^STRATA_(DATA|API)" | sort | sed "s/^/  /"' \
    2>&1 | tee -a "$LOG"
}

apply_env(){
  local vars="$1"
  cp "$BAK" .env                      # vorheriger Arm raus, sonst stapeln sich die Schalter
  if [ -n "$vars" ]; then
    printf '\n# --- ab-env: Test-Schalter (werden nach dem Lauf entfernt) ---\n' >> .env
    printf '%s\n' $vars >> .env
  fi
}

sweep(){
  local tag="$1" t0 dur
  t0=$(date +%s)
  log "  Sweep $tag (Stufen: $STAGES, ROUNDS=$ROUNDS)"
  {
    echo "### $tag  $(date '+%F %T')"
    ROUNDS=$ROUNDS python3 tests/bench-context.py http://127.0.0.1:8090 strata 400 $STAGES 2>&1
  } >> "$LOG"
  # relative Dauer ist zuverlaessiger als ein absoluter Zeitstempel (podman logs --since)
  dur=$(( $(date +%s) - t0 + 2 ))
  podman logs --since "${dur}s" "$NAME" 2>&1 \
    | grep -aE "reading the prompt|done: [0-9]+ tokens" >> "$RAW"
  log "  Sweep $tag fertig (${dur}s)"
}

restore_env(){
  [ -f "$BAK" ] || return 0
  cp "$BAK" .env
  log ".env wiederhergestellt"
}

DONE=0
cleanup(){
  restore_env
  if [ "$DONE" != 1 ] && [ "${KEEP_TEST_ENV:-0}" != 1 ]; then
    log "Nachlauf: Basis-Konfiguration neu starten"
    podman compose up -d --force-recreate >>"$LOG" 2>&1
    wait_healthy
  fi
}
trap cleanup EXIT INT TERM

log "== A/B-Start: Stufen '$STAGES', ROUNDS=$ROUNDS, Arme:"
arms_list(){ printf '%s\n' "$ARMS" | sed 's/||/\n/g'; }   # Newline am Zeilenende: sonst faellt der letzte Arm weg
arms_list | sed 's/^/   /' | tee -a "$LOG"

cp .env "$BAK"

while IFS='|' read -r arm label vars; do
  [ -z "$arm" ] && continue
  log "-- Arm $arm: $label  ${vars:-keine Zusatz-Schalter}"
  apply_env "$vars"
  podman compose up -d --force-recreate >>"$LOG" 2>&1
  wait_healthy || continue
  show_engine_env
  sweep "$arm-1"
  log "  Engine-Neustart (Prompt-Cache leeren, Container bleibt)"
  podman restart "$NAME" >>"$LOG" 2>&1
  wait_healthy || continue
  sweep "$arm-2"
done < <(arms_list)

DONE=1
log "== Messlauf durch. .env zuruecksetzen und Basis neu starten:"
restore_env
podman compose up -d --force-recreate >>"$LOG" 2>&1
wait_healthy
log "Engine-argv nach dem Lauf:"
podman exec "$NAME" bash -lc 'tr "\0" " " < /proc/$(pgrep -f "engine/strata --serve" | head -1)/cmdline; echo' | tee -a "$LOG"
log "Ergebnisse: $LOG und $RAW"
