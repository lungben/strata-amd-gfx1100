#!/usr/bin/env bash
# Zweites Qwen4-Fenster: die Engine aus dem Feed (0.1.74.1) gegen unsere Kalibrierung.
#
#   ./tests/q4-tune.sh                    # fuenf Arme, je drei perf.py-Stufen
#   ARMS="P0::P1::pcie" ./tests/q4-tune.sh
#
# Messform ist die vom 4.12. (alte Handbau-Reihe), damit die Zahlen vergleichbar bleiben:
# tests/perf.py mit Ziel 65536 / 131072 / 262144 Prompt-Tokens und 400 Output-Tokens.
# Die Decode-Zeile von perf.py misst mit 60-Token-Prompt, NACHDEM die Stufe den
# Kontext gefuellt hat - das ist die Zahl hinter dem Tor (">= 90 tok/s bei 262144").
# Alter Stand (Handbau 0.1.73-PR, gelerntes Profil, kv-resident 131072, Kalibrierung):
#   Prefill 3378 / 3506 / 3393   Decode 95,7 / 90,7 / 84,0
#
# Arme = "Label:EngineArgs-Key:Extras"  mit den Bedeutungen
#   pcie   -> Kalibrierung aus der Flash-Next-Produktion (--pcie-frac 0,35 --adapt-*)
#   kvr131 -> --kv-resident 131072 statt der elastischen 32768 aus setup.py
#   prof   -> das gelernte Profil vom 4.12. statt des uniformen 40x256
#   nomtp  -> qwen4_mtp_mode=off (der reine MTP-Anteil)
#
#Wie immer: detachiert starten, dann keine eigene Anfrage mehr (der OpenCode-Dienst
#haengt am Produktionsmodell, und das Skript faehrt es runter). Der Trap stellt am
#Ende in jedem Fall die Produktion wieder her.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

Q4NAME="${Q4NAME:-strata-q4}"
ENVF="${ENVF:-.env.q4}"
CFG="${CFG:-/var/lib/strata-data/q4/config/strata-qwen4-35b-a3b-ud-q4_k_xl.json}"
LEARNED="${LEARNED:-/data/models/profile-learned-2026-12-04.bin}"
TARGETS="${TARGETS:-65536 131072 262144}"
OUT_DIR="${OUT_DIR:-/tmp/opencode/q4-tune}"
LOG="$OUT_DIR/tune.log"
RAW="$OUT_DIR/engine.log"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-600}"
SETTLE="${SETTLE:-30}"
LEAD="${LEAD:-25}"

ARMS_DEFAULT="P0::;P1::pcie;P2::pcie,kvr131;P3::pcie,kvr131,prof;P4::pcie,kvr131,nomtp"
ARMS="${ARMS:-$ARMS_DEFAULT}"
if [ -z "${BASE_ARGS:-}" ]; then BASE_ARGS="--max-context 262144"; fi

mkdir -p "$OUT_DIR"
export API_KEY="${API_KEY:-$(grep '^API_KEY=' "$ENVF" | cut -d= -f2)}"

log(){ printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$LOG"; }
compose_q4(){ podman compose -p strata-q4 --env-file "$ENVF" -f compose.q4.yaml "$@"; }

set_env(){
  local line="$1"
  [ -z "$line" ] && return 0
  sed -i "/^$(printf '%s' "${line%%=*}")=/d" "$ENVF"
  printf '%s\n' "$line" >> "$ENVF"
}

set_mtp_mode(){                     # DRAFTING in .env.q4: der Entrypoint schreibt daraus
  local mode="$1"                     # bei Qwen4 den Config-Schluessel qwen4_mtp_mode.
  case "$mode" in on) set_env "DRAFTING=mtp" ;; off) set_env "DRAFTING=off" ;; esac
}

set_spec(){                          # qwen4_mtp_spec: der Launcher uebersetzt das in
  python3 - "$CFG" "$1" <<'PY'       # --mtp <rt> --spec K --spec-min-p 0,5. ENGINE_ARGS
import json, os, sys                 # mit --spec verliert, die Launcher-Flags kommen
path, k = sys.argv[1], int(sys.argv[2])   # hinten in der argv und gewinnen.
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

args_for(){                          # Extras -> ENGINE_ARGS
  local extras="$1"; shift
  set -- "$@" $BASE_ARGS             # der Kontext steht hier ausdruecklich in jedem Arm:
  case ",$extras," in                # ein --max-context aus einem frueheren Fenster bleibt
    *,pcie,*)     set -- "$@" --pcie-frac 0.35 --adapt-every 1 --adapt-swaps 80 --adapt-decay 0.97 ;;
  esac                               # sonst in der Config stehen (der Entrypoint schreibt
  case ",$extras," in *,kvr131,*) set -- "$@" --kv-resident 131072 ;; esac   # ENGINE_ARGS in args)
  case ",$extras," in *,prof,*)   set -- "$@" --expert-profile "$LEARNED" ;; esac
  [ $# -gt 0 ] && printf '%s' "$*" || true
}

wait_health(){
  local t0 cur; t0=$(date +%s)
  until curl -fs http://127.0.0.1:8091/health >/dev/null 2>&1; do
    sleep 5; cur=$(date +%s)
    [ $((cur - t0)) -gt "$HEALTH_TIMEOUT" ] && { log "  /health nicht erreichbar nach ${HEALTH_TIMEOUT}s"; return 1; }
  done
  log "  gesund nach $(( $(date +%s) - t0 ))s, warte ${SETTLE}s"
  sleep "$SETTLE"
}

show_engine(){
  podman exec "$Q4NAME" bash -lc '
    pid=$(pgrep -f "strata --serve" | head -1)
    [ -z "$pid" ] && { echo "  Engine-Lauf nicht gefunden"; exit 0; }
    echo "  argv: $(tr "\0" " " < /proc/"$pid"/cmdline)"' 2>&1 | tee -a "$LOG"
  log "  RAM frei: $(awk '/MemAvailable/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)"
}

sweep(){
  local tag="$1" target t0 dur
  t0=$(date +%s)
  for target in $TARGETS; do
    { echo "### $tag / Ziel $target  $(date '+%F %T')"
      python3 tests/perf.py http://127.0.0.1:8091 qwen4-35b-a3b "$target" 400 2>&1
    } >> "$LOG"
    log "   Stufe $target fertig"
  done
  dur=$(( $(date +%s) - t0 + 2 ))
  { echo "### $tag  $(date '+%F %T')"
    podman logs --since "${dur}s" "$Q4NAME" 2>&1 | grep -aE "reading the prompt|done: [0-9]+ tokens|expert cache|filling"
  } >> "$RAW"
}

restore_production(){
  log "== Produktion wieder hoch"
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

log "== Qwen4-Tuning-Fenster. LEAD ${LEAD}s, dann faehrt $Q4NAME-Partner runter"
sleep "$LEAD"
podman compose stop >>"$LOG" 2>&1

# Die Flags aus der Kalibrierung stehen in KEINER Engine-Hilfe (Falle 12) - ohne
# Freigabe wuerfe der Entrypoint sie still aus ENGINE_ARGS.
set_env "ENGINE_ARGS_ALLOW=--pcie-frac --adapt-every --adapt-swaps --adapt-decay --expert-profile --kv-resident --max-context"
set_env "SETUP_ONLY=0"
set_mtp_mode on

arms_list(){
  local IFS=';'
  local -a groups
  read -ra groups <<< "$ARMS"
  local g old f
  for g in "${groups[@]}"; do
    [ -z "$g" ] && continue
    old="$IFS"; IFS=':'
    local -a fld
    read -ra fld <<< "$g"
    IFS="$old"
    printf '%s|%s|%s\n' "${fld[0]:-}" "${fld[1]:-}" "${fld[2]:-}"
  done
}
log "   Arme:"; arms_list | sed 's/^/     /' | tee -a "$LOG"

while IFS='|' read -r arm spec extras; do
  [ -z "${arm:-}" ] && continue
  ea="$(args_for "$extras")"
  log "-- Arm $arm  spec=${spec:-gleich}  extras=${extras:-none}  ENGINE_ARGS='${ea}'"
  [ -n "$spec" ] && set_spec "$spec"
  if [ -n "$ea" ]; then set_env "ENGINE_ARGS=$ea"; else sed -i '/^ENGINE_ARGS=/d' "$ENVF"; fi
  case ",$extras," in *,nomtp,*) set_mtp_mode off ;; *) set_mtp_mode on ;; esac
  compose_q4 up -d --force-recreate >>"$LOG" 2>&1
  if ! wait_health; then
    podman logs --tail 30 "$Q4NAME" 2>&1 | tee -a "$LOG"
    continue
  fi
  show_engine
  sweep "$arm"
done < <(arms_list)

sed -i '/^ENGINE_ARGS=/d' "$ENVF"
set_mtp_mode on
set_spec 3                          # Upstream-Standard zurueck (Arme haben ihn ggf. geaendert)
DONE=1
log "== Messlauf durch"
restore_production
log "Ergebnisse: $LOG und $RAW"
