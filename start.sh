#!/bin/bash
#
# Strata starten, wie man es nach einem Neustart braucht: erst aufraeumen, dann hochfahren.
# Gedacht fuer den Desktop-Knopf "Start Strata" (Doppelklick in Linux Mint).
#
#   ./start.sh            starten
#   ./start.sh --down     nur aufraeumen (Container + Netzwerk weg)
#
# Nach dem Hochfahren laedt das Modell 1-3 Minuten; erst dann antwortet die API.

set -u

cd "$(dirname "$(readlink -f "$0")")" || exit 1

CONTAINER=strata-iq3s
HEALTH_URL=http://127.0.0.1:8090/health
WAIT_S=420                      # Modell-Laden dauert 1-3 min, Puffer grosszuegig

# Meldung auch als Desktop-Benachrichtigung: das Terminal kann beim Doppelklick
# schon wieder zu sein, wenn der Fehler auftritt.
notify() {
    command -v notify-send >/dev/null 2>&1 && notify-send "$@" >/dev/null 2>&1
}
fail() {
    echo "FEHLER: $1"
    notify -u critical "Strata: Start fehlgeschlagen" "$1"
    exit 1
}

# ---------------------------------------------------------------- 1. Aufraeumen
# down statt stop: erwischt auch halb fertige Container und das Netzwerk. Danach
# ist ein Neuanlegen sicher, --force-recreate ist dann nicht mehr noetig.
echo "== Aufraeumen"
podman compose down || fail "podman compose down"

if [ "${1:-}" = "--down" ]; then
    echo "Fertig (nur aufgeraeumt)."
    exit 0
fi

# ------------------------------------------------------- 2. Datenverzeichnis pruefen
# Liegt auf der NVMe, nicht im Home. Nach einem Reboot kann es fehlen, wenn das
# Laufwerk nicht eingebunden ist - dann startet die Engine sinnlos durch und laeuft
# im langsamen mmap-Fallback oder gar nicht.
DATA_DIR=$(grep -E '^STRATA_DATA_DIR=' .env 2>/dev/null | cut -d= -f2-)
if [ -n "$DATA_DIR" ] && [ ! -d "$DATA_DIR" ]; then
    fail "Datenverzeichnis $DATA_DIR nicht gefunden. Laeuft die NVMe?"
fi

# ---------------------------------------------------------- 3. GPU-Konflikt pruefen
# Strata braucht die Grafikkarte praktisch allein. Andere laufende Container mit
# GPU-Zugriff (llama-server, comfyui, ollama, ...) machen den Start unmoeglich.
# Hinweis: podman 4.9.3 liefert .HostConfig.Devices leer, deshalb steht der
# Abgleich auf dem Inspect-JSON selbst.
busy=""
for c in $(podman ps --format '{{.Names}}'); do
    [ "$c" = "$CONTAINER" ] && continue
    if podman inspect "$c" 2>/dev/null | grep -qE '"/dev/(dri|kfd)"'; then
        busy="$busy $c"
    fi
done
if [ -n "$busy" ]; then
    fail "GPU noch belegt von:$busy. Erst diesen Dienst stoppen, z.B. podman stop$busy"
fi

# ------------------------------------------------------------------- 4. Starten
echo "== Starten"
podman compose up -d || fail "podman compose up"

# ------------------------------------------------- 5. Warten bis das Modell bereit ist
echo "== Modell laedt (1-3 Minuten, der Rechner kann dabei kurz hoeren)"
deadline=$((SECONDS + WAIT_S))
while [ $SECONDS -lt $deadline ]; do
    # /health antwortet schon frueh mit 200; das entscheidende Feld ist "loaded".
    if curl -s -m 5 "$HEALTH_URL" | grep -qE '"loaded":[[:space:]]*true'; then
        echo "== bereit: $HEALTH_URL"
        notify "Strata laeuft" "Modell ist bereit, API auf Port 8090."
        exit 0
    fi

    # Frueh abbrechen statt vier Minuten zu warten: Container gestorben oder in der
    # Absturzschleife. "created" bewusst nicht hier - direkt nach up -d kann der
    # Container kurz in diesem Zustand sein, das ist kein Fehler.
    info=$(podman inspect "$CONTAINER" --format '{{.State.Status}} {{.RestartCount}}' 2>/dev/null || echo "fehlt 0")
    status=${info%% *}
    restarts=${info##* }
    case "$status" in
        exited | dead)
            echo "--- letzte Logzeilen ---"
            podman logs --tail 15 "$CONTAINER" 2>&1
            fail "Container ist '${status}'. O_DIRECT moeglich? Siehe AGENTS.md (PLE_IO)."
            ;;
    esac
    if [ "${restarts:-0}" -gt 0 ]; then
        echo "--- letzte Logzeilen ---"
        podman logs --tail 15 "$CONTAINER" 2>&1
        fail "Container startet zum ${restarts}. Mal neu. O_DIRECT moeglich? Siehe AGENTS.md (PLE_IO)."
    fi
    sleep 5
done

echo "--- letzte Logzeilen ---"
podman logs --tail 15 "$CONTAINER" 2>&1
fail "Modell nach ${WAIT_S}s nicht bereit. Weiteres Log: podman logs -f $CONTAINER"
