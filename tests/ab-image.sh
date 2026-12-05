#!/usr/bin/env bash
# A/B zweier IMAGES am selben Volume: gleicher Container, gleiches Modell,
# gleicher Korpus, nur die Image-ID wechselt. (Settings-A/B ist tests/ab-env.sh.)
#
#   ./tests/ab-image.sh                       # Standard: neu gegen alt, je zwei Laeufe
#   STAGES="1024 49152" ARMS="N1|img|cfg" ./tests/ab-image.sh
#   KEEP_TEST_IMAGE=1 ./tests/ab-image.sh     # Image-Zeile in compose.yaml nicht zuruecksetzen
#
# WICHTIG (AGENTS.md): Der OpenCode-Dienst laeuft auf diesem Modell. Jeder Arm
# recreatet den Container, wirft also die eigene Session. Das Skript detached starten
# und dann nichts weiter tun:
#   setsid nohup ./tests/ab-image.sh > /tmp/opencode/ab-image.out 2>&1 &
# Der LEAD-Sleep oben drauf gibt der letzten eigenen Anfrage Zeit.
#
# Messgroessen sind dieselben wie ueblich, NUR aus dem Engine-Log:
#   Prefill: "reading the prompt: A of B tokens, C s"
#   Decode : "done: N tokens in T s (R tok/s)"
# Die Prefill-Spalte von bench-context.py (Prefix-Reuse) wird zusaetzlich notiert.
# Nachweis pro Arm, welche Engine wirklich laeuft: engine/BUILD.json und die argv des
# Engine-Laufs, nicht die Config (Falle 21).

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

NAME="${NAME:-strata-iq3s}"
CFG="${CFG:-/var/lib/strata-data/config/strata-iq3_s.json}"
STAGES="${STAGES:-49152 92160 116736}"
ROUNDS="${ROUNDS:-1}"
OUT_DIR="${OUT_DIR:-/tmp/opencode/strata-ab-image}"
SETTLE="${SETTLE:-30}"              # Sekunden nach /health: Expert-Cache fuellen
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-900}"
LEAD="${LEAD:-25}"                  # Zeit fuer die letzte eigene Anfrage vorher
NEW_IMG="${NEW_IMG:-localhost/strata:amd-gfx1100}"
OLD_IMG="${OLD_IMG:-localhost/strata:0.2.22-ab}"
SNAP_NEW="${SNAP_NEW:-$OUT_DIR/cfg-new.json}"
SNAP_OLD="${SNAP_OLD:-$OUT_DIR/cfg-old.json}"

# Arme: Label|Image|Config-Snapshot. Alternierend, damit ein Drift ueber die Zeit
# nicht auf einen einzelnen Arm faellt.
ARMS_DEFAULT="N1|$NEW_IMG|$SNAP_NEW|O1|$OLD_IMG|$SNAP_OLD|O2|$OLD_IMG|$SNAP_OLD|N2|$NEW_IMG|$SNAP_NEW"
ARMS="${ARMS:-$ARMS_DEFAULT}"

mkdir -p "$OUT_DIR"
LOG="$OUT_DIR/ab.log"
RAW="$OUT_DIR/ab-engine.log"
COMPOSE_BAK="$OUT_DIR/compose.backup"

export API_KEY="${API_KEY:-$(grep '^API_KEY=' .env | cut -d= -f2)}"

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

set_image(){                      # image:-Zeile in compose.yaml umstellen
  local img="$1"
  sed -i -E "s|^    image: localhost/strata:.*|    image: $img|" compose.yaml
  log "  compose.yaml image: -> $img"
}

restore_cfg(){                    # pro Arm die Config seines Images einspielen
  local snap="$1"
  if [ -f "$snap" ]; then
    cp "$snap" "$CFG"
    log "  Config-Snapshot: $(basename "$snap")"
  else
    log "  KEIN Config-Snapshot $snap - vorhandene Config bleibt"
  fi
}

show_engine(){                    # welche Engine laeuft wirklich, und womit
  podman exec "$NAME" bash -lc '
    cat /opt/strata/terminal/engine/BUILD.json 2>/dev/null \
      || cat /opt/strata/engine/BUILD.json 2>/dev/null || echo "  kein BUILD.json"
    pid=$(pgrep -f "engine/strata --serve" | head -1)
    [ -z "$pid" ] && { echo "  Engine-Lauf nicht gefunden"; exit 0; }
    echo "  argv: $(tr "\0" " " < /proc/"$pid"/cmdline)"' 2>&1 | tee -a "$LOG"
  log "  RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
  curl -fs -H "Authorization: Bearer $API_KEY" http://127.0.0.1:8090/metrics 2>/dev/null \
    | python3 -c 'import json,sys
h=(json.load(sys.stdin).get("hardware") or {})
if h: print("  GPU: frei %.0f MiB  %.0f/%.0f W  %.0f C  tok_s_mean %.1f" % (
    (h.get("gpu_mem_total",0)-h.get("gpu_mem_used",0))/1048576,
    h.get("gpu_power",0), h.get("gpu_power_limit",0), h.get("gpu_temp",0),
    h.get("tok_s_mean",0)))' \
    2>&1 | tee -a "$LOG"
}

sweep(){
  local tag="$1" t0 dur
  t0=$(date +%s)
  log "  Sweep $tag (Stufen: $STAGES, ROUNDS=$ROUNDS)"
  { echo "### $tag  $(date '+%F %T')"; ROUNDS=$ROUNDS python3 tests/bench-context.py \
      http://127.0.0.1:8090 strata 400 $STAGES 2>&1; } >> "$LOG"
  dur=$(( $(date +%s) - t0 + 2 ))
  # Nur die Zeilen des Sweeps selbst. Der Nachweis ist die Prompt-Groesse: der Bench
  # liest pro Stufe ~STAGE Tokens, eigene Anfragen (der OpenCode-Dienst haengt an
  # demselben Modell!) liegen weit daneben. Decode: der Bench will 400 Tokens, eine
  # eigene Antwort hat meist andere Zahlen. Gefiltert wird ZUSAETZLICH, das Rohprotokoll
  # bleibt erhalten - verworfene Zeilen sind der Beleg fuer Gegenverkehr.
  {
    echo "### $tag  $(date '+%F %T')"
    podman logs --since "${dur}s" "$NAME" 2>&1 \
      | grep -aE "reading the prompt|done: [0-9]+ tokens"
  } >> "$RAW"
  log "  Sweep $tag fertig (${dur}s)"
}

compact(){                      # Messzeilen pro Arm, nach Stufengroesse gefiltert
  STAGES="$STAGES" RAW="$RAW" python3 - >> "$LOG" <<'PY'
import os, re
stages = [int(x) for x in os.environ["STAGES"].split()]
pat = re.compile(r"reading the prompt: ([\d,]+) of ([\d,]+) tokens, (\d+) s")
dec = re.compile(r"done: (\d+) tokens in (\d+) s \(([\d.]+) tok/s\)")
keep_p, keep_d, other = [], [], []
for line in open(os.environ["RAW"], errors="replace"):
    line = line.strip()
    m = pat.search(line)
    if m:
        total = int(m.group(2).replace(",", ""))
        if any(0.75*s <= total <= 1.25*s for s in stages):
            keep_p.append("%9d tokens in %3s s -> %7.1f tok/s" % (
                total, m.group(3), total / max(int(m.group(3)), 1)))
        else:
            other.append(line)
        continue
    m = dec.search(line)
    if m:
        n = int(m.group(1))
        if 300 <= n <= 430:
            keep_d.append("done %4d tokens in %3s s -> %6s tok/s" % (n, m.group(2), m.group(3)))
        else:
            other.append(line)
print("\n### Prefill (Engine-Log, Prompt der Stufen, letzte Zeile pro Stufe = Gesamtzahl)")
for x in keep_p: print("  " + x)
print("\n### Decode (Engine-Log, Output 300-430 Tokens = der Bench)")
for x in keep_d: print("  " + x)
print("\n### Nicht zugeordnet (Gegenverkehr, eigener Dienst): %d Zeilen" % len(other))
PY
}

final_start(){                    # der Stand, der bleiben soll: neues Image, neue Config
  set_image "$NEW_IMG"
  restore_cfg "$SNAP_NEW"
  podman compose up -d --force-recreate >>"$LOG" 2>&1
  wait_healthy
  show_engine
}

DONE=0
cleanup(){
  if [ "$DONE" != 1 ] && [ "${KEEP_TEST_IMAGE:-0}" != 1 ]; then
    log "Nachlauf (Trap): neues Image wieder hochfahren"
    final_start
  fi
}
trap cleanup EXIT INT TERM

log "== A/B-Start: Stufen '$STAGES', ROUNDS=$ROUNDS"
log "   LEAD: ${LEAD}s bis der erste Container recreated wird"
sleep "$LEAD"
[ -f "$COMPOSE_BAK" ] || cp compose.yaml "$COMPOSE_BAK"
for s in "$SNAP_NEW" "$SNAP_OLD"; do
  [ -f "$s" ] || { log "FEHLT: Config-Snapshot $s (vor dem Lauf anlegen)"; exit 1; }
done

arms_list(){                    # die flache Liste (Label|Image|Snapshot...) in eine Zeile pro Arm
  local IFS='|'
  local -a a
  read -ra a <<< "$ARMS"
  local i
  for ((i=0; i<${#a[@]}; i+=3)); do
    [ -n "${a[i]:-}" ] && printf '%s|%s|%s\n' "${a[i]}" "${a[i+1]:-}" "${a[i+2]:-}"
  done
}
log "   Arme:"; arms_list | sed 's/^/     /' | tee -a "$LOG"

while IFS='|' read -r arm img snap; do
  [ -z "$arm" ] && continue
  log "-- Arm $arm  image=$img  snapshot=$(basename "${snap:-none}")"
  restore_cfg "$snap"
  set_image "$img"
  podman compose up -d --force-recreate >>"$LOG" 2>&1
  wait_healthy || continue
  show_engine
  sweep "$arm"
done < <(arms_list)

# Kompression der Engine-Logzeilen fuer den schnellen Vergleich
compact

DONE=1
log "== Messlauf durch. Produktion auf das neue Image zuruecksetzen:"
final_start
[ "${KEEP_TEST_IMAGE:-0}" = 1 ] || { cp "$COMPOSE_BAK" compose.yaml; log "compose.yaml wiederhergestellt"; }
set_image "$NEW_IMG"
podman compose up -d --force-recreate >>"$LOG" 2>&1
wait_healthy
show_engine
log "Ergebnisse: $LOG und $RAW"
