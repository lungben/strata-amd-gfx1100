#!/bin/bash
#
# Strata stoppen und den Speicher freigeben: Die Engine haelt ~51 GB RAM
# (fest eingeloggt, nicht evictbar) und ~24 GB VRAM. Frei ist das erst, wenn
# der Container weg ist - deshalb down, nicht nur stop.
#
#   ./stop.sh
#
# down entfernt auch den Container und das Netzwerk, start.sh findet danach
# einen sauberen Zustand. Die Engine ist PID 1 im Container und erhaelt
# SIGTERM; dabei wird das gelernte Expertenprofil noch auf Disk geschrieben.
#
# Der Page-Cache der Modelldateien (bis ~84 GB) wird bewusst NICHT geleert:
# der Kernel gibt ihn bei Bedarf selbst frei, und ein drop_caches macht nur
# den naechsten Start langsamer.

set -u

cd "$(dirname "$(readlink -f "$0")")" || exit 1

CONTAINER=strata-iq3s

# Meldung auch als Desktop-Benachrichtigung (wie in start.sh).
notify() {
    command -v notify-send >/dev/null 2>&1 && notify-send "$@" >/dev/null 2>&1
}

# frei verfuegbarer RAM in GiB. Bewusst /proc/meminfo und nicht free: dessen
# Beschriftung ("Mem:" vs. "Speicher:") haengt vom Locale ab, der awk-Abgleich
# auf "Mem:" lieferte auf dieser deutschen Installation leer zurueck (gemessen).
avail() { awk '/^MemAvailable/{printf "%.1f", $2/1048576}' /proc/meminfo; }

echo "== Stoppen (die Engine loesst den geloggten RAM, das kann 10-30 s dauern)"
vor=$(avail)
# Der zweite Dienst (Qwen4, eigenes Compose-Projekt strata-q4) haelt ebenso VRAM und
# RAM. Wer "RAM/VRAM freigeben" sagt, meint beide - sonst stehen die ~37 GB der
# Qwen4-Engine weiter im Speicher.
if [ "$(podman ps -q --filter name='^strata-q4$' | wc -l)" = "1" ]; then
    echo "-- zweiter Dienst strata-q4 laeuft mit, wird zuerst gestoppt"
    podman compose -p strata-q4 --env-file .env.q4 -f compose.q4.yaml down \
        || echo "WARNUNG: strata-q4 nicht sauber gestoppt (podman ps -a pruefen)"
fi
podman compose down || {
    echo "FEHLER: podman compose down"
    notify -u critical "Strata: Stoppen fehlgeschlagen" "podman compose down"
    exit 1
}

# Der Container ist mit down weg; der Kernel gibt den eingeloggten RAM kurz
# danach frei. Warten, bis der Wert sich nicht mehr bewegt (max. ~20 s).
prev=""
for _ in $(seq 1 10); do
    jetzt=$(avail)
    [ "$jetzt" = "$prev" ] && break
    prev=$jetzt
    sleep 2
done

if podman ps -a --format '{{.Names}}' | grep -qx "$CONTAINER"; then
    echo "FEHLER: Container $CONTAINER existiert noch."
    notify -u critical "Strata: Stoppen unvollstaendig" "Container $CONTAINER ist noch da."
    exit 1
fi

echo "== RAM verfuegbar: ${vor} GiB -> ${jetzt} GiB"
notify "Strata gestoppt" "Speicher frei: ${jetzt} GiB RAM verfuegbar."
echo "Fertig. Neustart: ./start.sh"
