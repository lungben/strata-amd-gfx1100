#!/usr/bin/env bash
# Schaltet zwischen den beiden Strata-Diensten um:
#
#   ./use-model.sh iq3s     Qwen3.8-Flash-Next IQ3_S, Port 8090 (Produktion)
#   ./use-model.sh q4       Qwen4-35B-A3B UD-Q4_K_XL,  Port 8091
#
# Auf der Karte laeuft immer nur ein Modell: das Skript faehrt erst den anderen runter
# und laesst dann den gewuenschten hoch. Es endet erst, wenn /health antwortet.
#
# WICHTIG (AGENTS.md): Der OpenCode-Dienst laeuft auf dem Modell, das hier runterfaehrt.
# Die eigene Session endet mit dem Stop - deshalb erst der LEAD-Sleep, und danach nichts
# Weiteres in diesem Terminal anstossen.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

LEAD="${LEAD:-20}"

case "${1:-}" in
  iq3s|flash)
    FILE="compose.yaml";     NAME="strata-iq3s"; PORT=8090; OTHER="strata-q4"
    ENVF=""
    PROJECT="-p strata"
    ;;
  q4|qwen4)
    FILE="compose.q4.yaml";  NAME="strata-q4";   PORT=8091; OTHER="strata-iq3s"
    ENVF="--env-file .env.q4"
    PROJECT="-p strata-q4"
    ;;
  *)
    echo "Benutzung: ./use-model.sh {iq3s|q4}" >&2
    exit 2
    ;;
esac

# Nicht umschalten, waehrend ein Messlauf laeuft: der wechselt dieselben Container.
if pgrep -f 'tests/ab-(image|env)\.sh' >/dev/null 2>&1; then
  echo "Abbruch: ein Messlauf (tests/ab-*.sh) laeuft gerade." >&2
  exit 1
fi

echo "== Ziel: $NAME (Port $PORT, $FILE)"
echo "   ${LEAD}s Vorlauf - der andere Container ($OTHER) geht jetzt runter."
sleep "$LEAD"

if [ "$(podman ps -q --filter name="^${OTHER}$" | wc -l)" = "1" ]; then
  echo "-- stoppe $OTHER"
  podman stop "$OTHER" >/dev/null && echo "   gestoppt"
fi

echo "-- starte $NAME"
podman compose $PROJECT $ENVF -f "$FILE" up -d
echo "-- warte auf http://127.0.0.1:${PORT}/health"
t0=$(date +%s)
until curl -fs "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; do
  sleep 5
  if [ $(( $(date +%s) - t0 )) -gt "${HEALTH_TIMEOUT:-1800}" ]; then
    echo "ABBRUCH: $NAME nach ${HEALTH_TIMEOUT}s nicht erreichbar. Log:"
    echo "   podman logs --tail 60 $NAME"
    exit 1
  fi
done
echo "== $NAME gesund nach $(( $(date +%s) - t0 ))s"
curl -fs "http://127.0.0.1:${PORT}/health" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("   Modell:", d.get("model"), "| Kontext:", d.get("max_context"))' 2>/dev/null
echo "   RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
