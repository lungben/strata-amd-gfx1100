#!/usr/bin/env bash
# Erster Start von Qwen4-35B-A3B: NUR installieren, Modell bleibt von der Karte fern.
#
#   ./tests/q4-install.sh                 # Form-Engine + trunk-Ansicht + Pack + MTP-Laufzeit
#   LEAD=30 ./tests/q4-install.sh         # Vorlauf fuer die letzte eigene Anfrage
#
# Was hier passiert (setup.py, 0.2.28): die vorgebaute Form-Engine der Geometrie
# q4_lite holen (Component strata-q4-lite, hip/rx7900, ~209 MB aus dem signierten
# Feed), die zwei UD-Q4_K_XL-Shards erkennen (Gruppen-Groesse, kein erneuter Down-
# load), daraus die trunk-Ansicht trunk40.gguf (~24 GB) und den Pack bauen, den
# MTP-Laufzeit-Layer aus den Draft-Tensoren bauen, Tokenizer vorbereiten.
#
# Warum ein Wegwerf-Container und nicht compose: der Eintrag hat restart=unless-
# stopped, ein Setup-Lauf endet aber mit Exit 0 - compose wuerde ihn sofort wieder
# starten, und der zweite Durchlauf haette die Config schon und wuerde versuchen,
# das Modell auf die GPU zu laden. --rm umgeht das.
#
# RAM-Waechter: der Produktionsdienst haelt ~53 GiB fest, hier entstehen ~26 GB
# Schreibseiten. Fällt MemAvailable unter die Grenze, wird NUR der Setup-Container
# gestoppt - der Produktionsdienst bleibt stehen (Falle 16/18: RAM ist die Grenze).
# Abbruche sind ungefaehrlich: setup.py prueft jede Datei erneut gegen Groesse und
# SHA-256 und macht den Schritt beim naechsten Lauf fertig.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

NAME="${NAME:-strata-q4-install}"
ENVF="${ENVF:-.env.q4}"
DATA_DIR="${Q4_DATA_DIR:-/var/lib/strata-data/q4}"
MODEL_DIR="${Q4_MODEL_DIR:-/var/lib/strata-data/q4-test/models}"
IMG="${IMG:-localhost/strata:amd-gfx1100}"
LEAD="${LEAD:-20}"
RAM_FLOOR_MIB="${RAM_FLOOR_MIB:-1200}"        # unter diesem MemAvailable: Setup stoppen
OUT="${OUT:-/tmp/opencode/q4-install.log}"

log(){ printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" | tee -a "$OUT"; }

[ -f "$ENVF" ] || { echo "fehlt: $ENVF" >&2; exit 2; }
mkdir -p "$DATA_DIR"

free_mib(){ awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo; }
free_disk_gib(){ df -Pm "$DATA_DIR" | awk 'NR==2{print int($4/1024)}'; }

log "== Qwen4-Installation (SetupOnly), Bild $IMG"
log "   Datenverzeichnis: $DATA_DIR   Modelldateien: $MODEL_DIR"
log "   Startbedingungen: RAM frei $(free_mib) MiB, Disk frei $(free_disk_gib) GiB"
if [ "$(free_disk_gib)" -lt 30 ]; then
    log "ABBRUCH: unter 30 GiB frei auf $(df -Ph "$DATA_DIR" | awk 'NR==2{print $NF}') - erst aufraeumen"
    exit 1
fi
log "   Produktion: $(podman ps --filter name=strata-iq3s --format '{{.Status}}')"
log "   ${LEAD}s Vorlauf"
sleep "$LEAD"

podman run -d --name "$NAME" \
    --device /dev/kfd --device /dev/dri \
    --group-add keep-groups --cap-add IPC_LOCK \
    --ulimit memlock=6000000000:6000000000 \
    --security-opt no-new-privileges:true \
    --env-file "$ENVF" \
    -e HOST=0.0.0.0 -e PORT=8091 -e SETUP_ONLY=1 \
    -v "$DATA_DIR":/data:Z \
    -v "$MODEL_DIR":/data/models:Z \
    --entrypoint /opt/strata/entrypoint.sh \
    "$IMG" >>"$OUT" 2>&1
if [ "$(podman ps -q --filter name="^${NAME}$" | wc -l)" != "1" ]; then
    log "ABBRUCH: Setup-Container laeuft nicht"
    podman ps -a --filter name="^${NAME}$" --format '{{.Status}}' | tee -a "$OUT"
    exit 1
fi
SETUP_LOG="${OUT%.log}-container.log"
podman logs -f "$NAME" > "$SETUP_LOG" 2>&1 &
LOGGER=$!
log "   Setup-Container laeuft ($NAME), Protokoll: $SETUP_LOG"

# Waechter: RAM nie unter die Grenze kommen lassen, sonst den Setup beenden.
LOW=0
while podman ps -q --filter name="^${NAME}$" | grep -q .; do
    mib=$(free_mib)
    if [ "${mib:-0}" -lt "$RAM_FLOOR_MIB" ]; then
        LOW=$((LOW+1))
        log "   WARNUNG: RAM frei ${mib} MiB (Grenze ${RAM_FLOOR_MIB}) - Versuch $LOW"
        if [ "$LOW" -ge 3 ]; then
            log "   -> Setup-Container gestoppt, Produktion bleibt stehen"
            podman stop "$NAME" >>"$OUT" 2>&1
            break
        fi
    else
        LOW=0
    fi
    sleep 20
done

kill "$LOGGER" 2>/dev/null
sleep 1
log "== Setup-Container beendet. Ergebnis:"
podman ps -a --filter name="^${NAME}$" --format '   {{.Status}}' 2>/dev/null | tee -a "$OUT" || true
log "   Wichtiges aus dem Protokoll:"
grep -aE "custom build|engine:|Model file|model file|tokenizer|trunk|pack|MTP|pictures|warn|WARNING|ERROR|error|Step |step " "$SETUP_LOG" 2>/dev/null \
    | tail -25 | sed 's/^/     /' | tee -a "$OUT"
log "   Config: $(ls -1 "$DATA_DIR"/config/ 2>/dev/null | tr '\n' ' ')"
log "   Präparierte Dateien:"
du -sh "$DATA_DIR"/* 2>/dev/null | sed 's/^/     /' | tee -a "$OUT"
log "   RAM frei: $(free_mib) MiB   Disk frei: $(free_disk_gib) GiB"
podman rm -f "$NAME" >>"$OUT" 2>&1 || true
log "   Weiter: SETUP_ONLY=0 in $ENVF und dann ./use-model.sh q4"
