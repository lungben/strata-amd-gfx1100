#!/bin/sh
# Entrypoint des Strata-Containers.
# Erster Start: Setup-Durchlauf (Download ~84 GB, Pack, MTP, Config) und danach Server.
# Spätere Starts: Config existiert auf dem Volume -> direkt Server.
set -e
cd /opt/strata

DATA="${STRATA_DATA:-/data}"
FAMILY="${FAMILY:-qwen}"          # qwen | swift | coder | unsloth
MODEL="${MODEL:-IQ3_S}"           # Q2_0 | IQ2_XS | IQ3_XXS | IQ3_S
CONTEXT="${CONTEXT:-131072}"
KV="${KV:-int8}"                  # int8 | q4_0 | k8v4
VISION="${VISION:-cpu}"           # AMD: nur cpu (kein GPU-Encoder vorhanden)
VISION_TOKENS="${VISION_TOKENS:-}" # leer = Geraetevorgabe (CPU 300, GPU 1024)
HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-8090}"
API_KEY="${API_KEY:-${STRATA_API_KEY:-}}"   # STRATA_API_KEY als Alternative akzeptiert
VRAM_RESERVE_MIB="${VRAM_RESERVE_MIB:-3072}"
KV_STREAMING="${KV_STREAMING:-auto}"
LOW_RAM="${LOW_RAM:-auto}"

# Stratas eigene Regel Nr. 0 (docs/AI_SETUP.md): nie ohne Key ins Netz freigeben.
if [ "$HOST" = "0.0.0.0" ] && [ -z "$API_KEY" ]; then
    echo "FEHLER: HOST=0.0.0.0 benoetigt ein API_KEY (in .env setzen, openssl rand -hex 32)." >&2
    exit 1
fi

# Die Config-Datei heisst bei qwen strata-<size>.json, bei anderen families strata-<family>-<size>.json.
case "$FAMILY" in qwen) prefix="" ;; *) prefix="$FAMILY-" ;; esac
tag="${prefix}$(printf '%s' "$MODEL" | tr 'A-Z' 'a-z')"
cfg="$DATA/config/strata-$tag.json"
mkdir -p "$DATA/config" "$XDG_CONFIG_HOME"

if [ "${REINSTALL:-0}" = "1" ] || [ ! -f "$cfg" ]; then
    if [ "${REINSTALL:-0}" = "1" ]; then
        echo "REINSTALL=1: Setup laeuft erneut durch (Modelldateien bleiben, nur Konfiguration)."
    else
        echo "Erster Start: lade Modell (~84 GB), bereite Pack und MTP vor. Das dauert."
    fi

    # Symlink vom Vorlauf entfernen, damit setup.py eine echte Datei schreibt
    # (sonst schreibt es durch den Symlink und der cp darunter kopiert eine Datei auf sich selbst).
    rm -f "/opt/strata/strata-$tag.json"

    set -- --setup --yes --backend hip \
        --family "$FAMILY" --model "$MODEL" --context "$CONTEXT" \
        --vision "$VISION" --kv "$KV" --low-ram "$LOW_RAM" \
        --kv-streaming "$KV_STREAMING" --vram-reserve-mib "$VRAM_RESERVE_MIB" \
        --data-dir "$DATA" --host "$HOST" --port "$PORT" \
        --no-start --no-browser
    if [ -n "$API_KEY" ]; then
        set -- "$@" --api-key "$API_KEY"
    fi
    if [ -n "$VISION_TOKENS" ]; then
        set -- "$@" --vision-tokens "$VISION_TOKENS"
    fi

    .venv/bin/python setup.py "$@"
    cp -f "/opt/strata/strata-$tag.json" "$cfg"
fi

# --- Config-Rettung -----------------------------------------------------------------
# Der Server startet mit --config /opt/strata/strata-<tag>.json, einem Symlink auf die
# Volume-Kopie. Schreibt Strata selbst in diese Datei (GET/POST /config, oder von Hand
# im Container), ersetzt der Schreibvorgang (Temp-Datei + rename) den Symlink durch eine
# echte Datei im Image-Layer - die Aenderung ist beim naechsten Recreate verloren.
# Gemessen: POST /config {"fit_max_tokens": true} meldet "changed", die Volume-Kopie bleibt
# unveraendert. Deshalb zurueck ins Volume holen, bevor der Symlink hergestellt wird.
# Das Zeitstempel-Kriterium laesst einen bewusst in der Volume-Kopie geaenderten Wert gewinnen.
img="/opt/strata/strata-$tag.json"
if [ -f "$img" ] && [ ! -L "$img" ] && [ "$img" -nt "$cfg" ]; then
    echo "Config-Aenderung aus dem laufenden Betrieb zurueck ins Volume uebernommen."
    cp -f "$img" "$cfg"
fi

ln -sfn "$cfg" "/opt/strata/strata-$tag.json"

# --- PLE-I/O-Patch ----------------------------------------------------------------
# Der PLE-Reader oeffnet die 28,8-GB-n-gram-Tabelle mit O_DIRECT
# (src/platform/direct_file.cpp: `::open(path, O_RDONLY | O_DIRECT)`) und hat KEINEN
# Fallback: auf Dateisystemen ohne O_DIRECT stirbt der Engine-Start mit
# "DirectFile: cannot open ...", der Container startet in einer Restart-Schleife.
# Betroffen ist jedes verschluesselte Home (ecryptfs).
#
# Umgekehrt gilt: der mmap-Weg braucht die Tabelle im Page-Cache, und bei ~50 GB
# Experten im RAM passen die 28,8 GB nicht mehr hinein. Dann geht jeder Prompt-
# Lookup ueber die (verschluesselte) SSD, und ab ~100K Prompt-Tokens meldet der
# Engine-Watchdog "no progress for 60 s" und beendet sich selbst (gemessen).
# Der dauerhafte Fix ist ein Datenverzeichnis auf ext4 (STRATA_DATA_DIR in .env),
# dann ist O_DIRECT wieder moeglich und der Default `direct` gilt.
#
# PLE_IO=auto (Default): direct, wenn O_DIRECT kann, sonst mmap.
# PLE_IO=direct|mmap|ram: erzwingen. Wird bei jedem Start gesetzt, damit ein
# zwischenzeitliches REINSTALL=1 den Wert nicht zuruecksetzt.
PLE_IO="${PLE_IO:-auto}"
.venv/bin/python - "$cfg" "$PLE_IO" <<'PY'
import json, os, sys

path, wanted = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
except (OSError, ValueError) as exc:
    print(f"PLE-I/O: Config nicht lesbar ({exc}) - uebersprungen")
    sys.exit(0)

args = cfg.get("args") or []
target = next((args[i + 1] for i, a in enumerate(args)
               if a == "--ple-gguf" and i + 1 < len(args)), None)

direct_ok = False
if target and os.path.exists(target):
    try:
        os.close(os.open(target, os.O_RDONLY | os.O_DIRECT))
        direct_ok = True
    except OSError as exc:
        print(f"PLE-I/O: {os.path.basename(target)} -> {exc.strerror} "
              f"(Dateisystem ohne O_DIRECT)")

if wanted in ("direct", "mmap", "ram"):
    mode = wanted
    if mode == "direct" and not direct_ok:
        mode = "mmap"
        print("PLE-I/O: PLE_IO=direct verlangt, aber O_DIRECT geht nicht -> mmap")
elif wanted == "auto":
    mode = "direct" if direct_ok else "mmap"
else:
    mode = "direct" if direct_ok else "mmap"
    print(f"PLE-I/O: PLE_IO={wanted!r} unbekannt -> auto")

have = args[args.index("--ple-io") + 1] if (
    "--ple-io" in args and args.index("--ple-io") + 1 < len(args)) else None
fs_note = "O_DIRECT moeglich" if direct_ok else "kein O_DIRECT"
if have == mode:
    print(f"PLE-I/O: {mode} (Dateisystem: {fs_note})")
else:
    args = [a for i, a in enumerate(args)
            if not (a == "--ple-io" or (i > 0 and args[i - 1] == "--ple-io"))]
    args += ["--ple-io", mode]
    cfg["args"] = args
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=1)
    os.replace(tmp, path)
    print(f"PLE-I/O: {have or 'Default'} -> {mode} (Dateisystem: {fs_note})")
PY

# --- ENGINE_ARGS: zusaetzliche Engine-Flags ---------------------------------------
# setup.py schreibt "args" selbst und verwirft handgesetzte Flags bei einem Setup-Lauf
# (REINSTALL=1) - zurueckgeholt werden daraus nur --expert-profile und
# --expert-profile-save (setup.py:3926). Deshalb setzt entrypoint.sh ENGINE_ARGS bei
# JEDEM Start in die Config: idempotent, und die .env bleibt die einzige Wahrheit.
#
# Bekannte Hebel (Engine --help): --kv-grow, --kv-resident N, --lookup-chain K,
# --expert-profile-save P, --prompt-cache-tail, --conversation-cache-mib N.
# Unbekannte Flags werden verworfen, damit ein Tippfehler den Dienst nicht
# crash-loopen laesst (die Engine bricht bei einem unbekannten Flag sofort ab).
if [ -n "${ENGINE_ARGS:-}" ]; then
    .venv/bin/python - "$cfg" "$ENGINE_ARGS" <<'PY'
import json, os, shlex, subprocess, sys

path, raw = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
except (OSError, ValueError) as exc:
    print(f"ENGINE_ARGS: Config nicht lesbar ({exc}) - uebersprungen")
    sys.exit(0)

want = shlex.split(raw)
if not want:
    sys.exit(0)

# Gegen Tippfehler: die Flag-Namen gegen die Engine-Hilfe pruefen (nur --help, ohne
# Grafikkarte). Laesst sich die Hilfe nicht lesen, wird ungeprueft fortgefahren.
env = dict(os.environ)
if cfg.get("lib_dirs"):
    extra = ":".join(cfg["lib_dirs"])
    env["LD_LIBRARY_PATH"] = extra + (":" + env["LD_LIBRARY_PATH"]
                                      if env.get("LD_LIBRARY_PATH") else "")
known = set()
try:
    out = subprocess.run(["/opt/strata/engine/strata", "--help"], env=env,
                         capture_output=True, text=True, timeout=90).stdout
    known = {t for line in out.splitlines() for t in line.split() if t.startswith("--")}
except Exception as exc:
    print(f"ENGINE_ARGS: Engine-Hilfe nicht lesbar ({exc}) - ohne Pruefung")

if known:
    bad = [t for t in want if t.startswith("--") and t not in known]
    if bad:
        print(f"ENGINE_ARGS: verworfen, die Engine kennt diese Flags nicht: {' '.join(bad)}")
        want = [t for t in want if t not in bad]
    if not want:
        sys.exit(0)

# Vorhandene Version derselben Flags (inkl. Wert) entfernen, damit nichts doppelt
# steht und der Wert aus der .env gewinnt. Wer einen Flag aus der .env wieder
# ausbaut, bekommt ihn auch aus der Config wieder raus: der vorherige Wert wird
# in der Config gemerkt (entrypoint_engine_args) und zurueckgeschrieben. Ohne das
# blieb der alte Wert stehen - gemessen: --expert-profile zeigte nach dem Ausbau
# von ENGINE_ARGS weiter auf das gelernte Profil, obwohl setup.py das
# ausgelieferte Profil geschrieben haette.
orig = list(cfg.get("args") or [])
prev = cfg.get("entrypoint_engine_args") or {}


def value_of(args, flag):
    for i, a in enumerate(args):
        if a == flag:
            if i + 1 < len(args) and not args[i + 1].startswith("--"):
                return args[i + 1]
            return None                      # Flag ohne Wert (boolean)
    return "__absent__"


def strip(args, names):
    out, i = [], 0
    while i < len(args):
        if args[i] in names:
            i += 2 if (i + 1 < len(args) and not args[i + 1].startswith("--")) else 1
            continue
        out.append(args[i])
        i += 1
    return out


want_flags = [t for t in want if t.startswith("--")]
new_prev = {}
for f in want_flags:                          # den echten Originalwert bewahren
    if f in prev:
        new_prev[f] = prev[f]
    else:
        v = value_of(orig, f)
        new_prev[f] = None if v == "__absent__" else v

args = strip(orig, set(prev) | set(want_flags))
restore = []
for f, old in prev.items():                   # nicht mehr gesetzte Flags zurueck
    if f not in want_flags and old is not None:
        restore += [f, old]
cfg["args"] = args + restore + want
cfg["entrypoint_engine_args"] = new_prev
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=1)
os.replace(tmp, path)
print("ENGINE_ARGS gesetzt: " + " ".join(want))
PY
fi

echo "Starte Strata: $MODEL / $CONTEXT Kontext / $KV KV / Vision $VISION -> Port $PORT"
exec .venv/bin/python setup.py --port "$PORT" --no-browser