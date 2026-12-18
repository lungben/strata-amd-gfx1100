#!/bin/sh
# Entrypoint des Strata-Containers.
# Erster Start: Setup-Durchlauf (Download ~84 GB, Pack, MTP, Config) und danach Server.
# Spätere Starts: Config existiert auf dem Volume -> direkt Server.
set -e
# Layout des Images: ab v0.2.16 liegt setup.py, die Engine (engine/), das ausgelieferte
# Experten-Profil (data/) und die Config in terminal/, die Engine-QUELLEN eine Ebene
# hoeher.  Aeltere Tags legen alles direkt in den Repo-Root.
# Der cwd bleibt bewusst /opt/strata: die .venv liegt hier, und setup.py leitet ROOT
# aus dem Ort seiner eigenen Datei ab (__file__), nicht aus dem cwd.  Deshalb reicht
# der Pfad im Aufruf, und die lib_dirs einer Config aus einem alten Image bleiben
# unveraendert gueltig.
cd /opt/strata
SETUP=setup.py
IMGDIR=/opt/strata
if [ -f /opt/strata/terminal/setup.py ]; then
    SETUP=terminal/setup.py
    IMGDIR=/opt/strata/terminal
fi

DATA="${STRATA_DATA:-/data}"
FAMILY="${FAMILY:-qwen}"          # qwen | swift | coder | unsloth | qwen4-35b-a3b
MODEL="${MODEL:-IQ3_S}"           # Q2_0 | IQ2_XS | IQ3_XXS | IQ3_S | UD-Q4_K_XL ...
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
# Qwen4-35B-A3B (FAMILY=qwen4-35b-a3b): eigene Installer-Zweige in setup.py.
# GGUF_DIR = Ordner mit den eigenen Shard-Dateien (--gguf-dir), PLE = n-Gramm-Tabelle
# der .strata-Stufen (q4|q8). Beide nur gesetzt, wenn sie gemeint sind.
GGUF_DIR="${GGUF_DIR:-}"
PLE="${PLE:-}"
IS_Q4=0
case "$FAMILY" in qwen4-*) IS_Q4=1 ;; esac
# setup.py kennt fuer --vision nur yes|no|none|gpu|cpu. Ein "off" aus einer .env waere
# ein argparse-Fehler und liesse den Setup-Lauf abbrechen.
if [ "$VISION" = "off" ]; then VISION="none"; fi

# Stratas eigene Regel Nr. 0 (docs/AI_SETUP.md): nie ohne Key ins Netz freigeben.
if [ "$HOST" = "0.0.0.0" ] && [ -z "$API_KEY" ]; then
    echo "FEHLER: HOST=0.0.0.0 benoetigt ein API_KEY (in .env setzen, openssl rand -hex 32)." >&2
    exit 1
fi

# Die Config-Datei heisst bei qwen strata-<size>.json, bei anderen families strata-<family>-<size>.json.
case "$FAMILY" in qwen) prefix="" ;; *) prefix="$FAMILY-" ;; esac
tag="${prefix}$(printf '%s' "$MODEL" | tr 'A-Z' 'a-z')"
cfg="$DATA/config/strata-$tag.json"
# home() in setup.py ist der Ort von setup.py; dorthin schreibt es die Config.
img="$IMGDIR/strata-$tag.json"
mkdir -p "$DATA/config" "$XDG_CONFIG_HOME"

if [ "${REINSTALL:-0}" = "1" ] || [ ! -f "$cfg" ]; then
    if [ "${REINSTALL:-0}" = "1" ]; then
        echo "REINSTALL=1: Setup laeuft erneut durch (Modelldateien bleiben, nur Konfiguration)."
    else
        echo "Erster Start: lade Modell (~84 GB), bereite Pack und MTP vor. Das dauert."
    fi

    # Symlink vom Vorlauf entfernen, damit setup.py eine echte Datei schreibt
    # (sonst schreibt es durch den Symlink und der cp darunter kopiert eine Datei auf sich selbst).
    rm -f "$img"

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
    # Qwen4-35B-A3B: eigene Dateien verwenden statt herunterladen, und der MTP-Layer
    # wird nur geholt/gebaut, wenn er ausdrücklich genannt ist ("starting a model never
    # downloads the draft layer" - 0.2.28). DRAFTING=mtp heisst hier --mtp on.
    if [ -n "$GGUF_DIR" ]; then
        set -- "$@" --gguf-dir "$GGUF_DIR"
    fi
    if [ "$IS_Q4" = "1" ]; then
        case "${DRAFTING:-}" in
            mtp) set -- "$@" --mtp on ;;
            off) set -- "$@" --mtp off ;;
        esac
        if [ -n "$PLE" ]; then
            set -- "$@" --ple "$PLE"
        fi
    fi

    .venv/bin/python "$SETUP" "$@"
    cp -f "$img" "$cfg"
fi

# --- Config-Rettung -----------------------------------------------------------------
# Der Server startet mit --config <neben setup.py>/strata-<tag>.json (ab v0.2.16 also
# terminal/strata-<tag>.json), einem Symlink auf die
# Volume-Kopie. Schreibt Strata selbst in diese Datei (GET/POST /config, oder von Hand
# im Container), ersetzt der Schreibvorgang (Temp-Datei + rename) den Symlink durch eine
# echte Datei im Image-Layer - die Aenderung ist beim naechsten Recreate verloren.
# Gemessen: POST /config {"fit_max_tokens": true} meldet "changed", die Volume-Kopie bleibt
# unveraendert. Deshalb zurueck ins Volume holen, bevor der Symlink hergestellt wird.
# Das Zeitstempel-Kriterium laesst einen bewusst in der Volume-Kopie geaenderten Wert gewinnen.
if [ -f "$img" ] && [ ! -L "$img" ] && [ "$img" -nt "$cfg" ]; then
    echo "Config-Aenderung aus dem laufenden Betrieb zurueck ins Volume uebernommen."
    cp -f "$img" "$cfg"
fi

ln -sfn "$cfg" "$img"

# --- Layout-Pfade: die Config an das Layout dieses Images anpassen -------------------
# Die Config enthaelt absolute Pfade: exe, vision.exe, cwd, log, das ausgelieferte
# Experten-Profil (--expert-profile) und die hipBLASLt-Tabelle (env). Ein Image <=0.2.11
# schreibt sie in den Repo-Root, ab v0.2.16 liegen sie in terminal/. Ueberlebt die
# Volume-Kopie ein Upgrade, zeigt der Server sonst auf eine Engine-Datei, die es in
# diesem Image nicht mehr gibt (gemessen an der 0.2.11-Config: exe=/opt/strata/engine/
# strata, --expert-profile /opt/strata/data/expert-profile.bin,
# STRATA_HIPBLASLT_TUNING=/opt/strata/tools/hip/gfx1100-hipblaslt-100200.txt).
# Umgezogen wird nur, was im aktuellen Layout wirklich existiert; lib_dirs bleiben
# unberuehrt, weil die .venv bewusst im Repo-Root liegt. Die Umziehung ist zweirichtig:
# im alten Layout (root = /opt/strata) holt sie ein terminal/ aus der Config zurueck,
# im neuen zieht sie alles aus dem alten Root nach terminal/. Beide Durchlaeufe sind
# idempotent, ein bereits passender Pfad bleibt stehen.
.venv/bin/python - "$cfg" "$IMGDIR" <<'PY'
import json, os, sys

path, root = sys.argv[1], sys.argv[2].rstrip("/")
try:
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
except (OSError, ValueError) as exc:
    print(f"Layout-Pfade: Config nicht lesbar ({exc}) - uebersprungen")
    sys.exit(0)

OLD = "/opt/strata"                 # Root eines Images <= 0.2.11
moved = []


def rel_of(value):
    """/opt/strata/... -> Pfadteil ohne Root, sonst None.

    Ein fuehrendes "terminal/" faellt weg, und das macht die Umziehung
    zweirichtig: Upgrade aus dem alten Layout (dann nach terminal/ hin) genauso
    wie ein Rollback auf ein 0.2.11-Image, das terminal/ nicht kennt."""
    if not isinstance(value, str) or not value.startswith(OLD + "/"):
        return None
    rel = value[len(OLD) + 1:]
    if rel == "terminal":
        return ""
    return rel[len("terminal/"):] if rel.startswith("terminal/") else rel


def fix(value, kind="file"):
    """Der gleiche Pfad im aktuellen Layout, wenn es ihn gibt; sonst der alte."""
    rel = rel_of(value)
    if rel is None:
        if value == OLD:                       # cwd war frueher genau der Repo-Root
            rel = ""
        else:
            return value                       # gehoert nicht zum Images-Root (/data, /data/...)
    new = os.path.join(root, rel).rstrip("/")     # rel == "" ist das Layout-Root selbst
    if new == value:
        return value
    ok = {"file": lambda p: os.path.exists(p),
          "dir": lambda p: os.path.isdir(p),
          # Log: die Datei entsteht erst beim Laufen, aber das Verzeichnis muss da sein
          "log": lambda p: os.path.isdir(os.path.dirname(p))}[kind]
    if ok(new):
        moved.append(f"{value} -> {new}")
        return new
    print(f"Layout-Pfade: {value} waere umzuziehen nach {new}, dort fehlt die Datei")
    return value


fix_map = {"exe": "file", "cwd": "dir", "log": "log"}
for key, kind in fix_map.items():
    if cfg.get(key):
        cfg[key] = fix(cfg[key], kind)
if isinstance(cfg.get("vision"), dict) and cfg["vision"].get("exe"):
    cfg["vision"]["exe"] = fix(cfg["vision"]["exe"])

# --expert-profile / --expert-profile-save: nur Werte im Images-Root anfassen, ein
# gelerntes Profil im Volume (/data) bleibt, wie es ist.
for key in ("args", "args_written"):
    args = cfg.get(key) or []
    for i, a in enumerate(args):
        if a in ("--expert-profile", "--expert-profile-save") and i + 1 < len(args):
            args[i + 1] = fix(args[i + 1])

env = cfg.get("env")
if isinstance(env, dict):
    for k, v in list(env.items()):
        env[k] = fix(v)

if not moved:
    sys.exit(0)
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=1)
os.replace(tmp, path)
print("Layout-Pfade angepasst: " + "; ".join(moved))
PY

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
    .venv/bin/python - "$cfg" "$ENGINE_ARGS" "$IMGDIR/engine/strata" <<'PY'
import glob, json, os, shlex, subprocess, sys

path, raw = sys.argv[1], sys.argv[2]
engine = sys.argv[3] if len(sys.argv) > 3 else "/opt/strata/engine/strata"
try:
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
except (OSError, ValueError) as exc:
    print(f"ENGINE_ARGS: Config nicht lesbar ({exc}) - uebersprungen")
    sys.exit(0)


def resolve_engine():
    """Die Engine, deren --help die Flags kennen muss.

    Bei einem selbst gebauten Image ist das cfg["exe"] (eine Datei). Qwen4-35B-A3B
    laeuft dagegen auf einer Component-Engine ("component:strata-q4-lite/..."), die
    unter components/shapes/<shape>/engine/<version>-<plattform>-<backend>/ liegt.
    Die Hilfe EINER Engine ist ausserdem nicht die der anderen: die q4-Ausfuehrung
    kennt andere Flags als die von Qwen3.8-Flash-Next.
    """
    exe = (cfg.get("exe") or "").strip()
    if exe and not exe.startswith("component:") and os.path.exists(exe):
        return exe
    if exe.startswith("component:"):
        ref = exe[len("component:"):]
        comp, _, program = ref.partition("/")
        program = program or "strata"
        base = os.environ.get("STRATA_COMPONENTS_DIR") or os.path.join(
            os.environ.get("XDG_DATA_HOME") or os.path.join(
                os.path.expanduser("~"), ".local", "share"),
            "strata", "components")
        found = []
        for pat in (os.path.join(base, "engine", "*"),
                    os.path.join(base, "shapes", "*", "engine", "*")):
            found += [d for d in glob.glob(pat) if os.path.isdir(d)]
        for d in sorted(found, reverse=True):        # Namen beginnen mit der Version
            for cand in (os.path.join(d, program), os.path.join(d, "strata")):
                if os.path.exists(cand):
                    return cand
        print(f"ENGINE_ARGS: Component-Engine {exe} nicht unter {base} gefunden")
    return engine if os.path.exists(engine) else None


engine = resolve_engine()
if engine is None:
    print("ENGINE_ARGS: keine Engine zum Pruefen gefunden - Flags ohne Pruefung gesetzt")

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
    # Die Engine schreibt ihre Hilfe auf STDERR, nicht auf STDOUT (gemessen:
    # --help -> 0 Zeilen stdout, 241 Zeilen stderr). Nur stdout gelesen haette
    # `known` leer gelassen, und die Pruefung unten waer ein Blindgaenger gewesen.
    proc = subprocess.run([engine, "--help"], env=env,
                          capture_output=True, text=True, timeout=90)
    known = {t for line in (proc.stdout + proc.stderr).splitlines()
             for t in line.split() if t.startswith("--")}
except Exception as exc:
    print(f"ENGINE_ARGS: Engine-Hilfe nicht lesbar ({exc}) - ohne Pruefung")

# Die Hilfe ist nicht vollstaendig: --pcie-frac und --adapt-every/-swaps/-decay stehen
# nicht darin, obwohl die Kalibrierung sie schreibt und die Engine sie annimmt (gemessen
# 2026-10-11: "tuned for this PC: --pcie-frac 0.35, ... --adapt-decay 0.97"). Erlaubt
# sind deshalb auch Flags, die die Kalibrierung fuer diesen Rechner gemessen hat
# (settings.json, bei XDG_CONFIG_HOME=/data/.config also im Volume) und solche, die
# bereits in args stehen.
allowed = set(known)
for p in [os.path.join(os.environ.get("XDG_CONFIG_HOME") or
                       os.path.join(os.path.expanduser("~"), ".config"),
                       "strata", "settings.json")]:
    try:
        with open(p, encoding="utf-8") as f:
            for rec in (json.load(f).get("calibration") or {}).values():
                allowed |= set(rec.get("settings") or {})
    except (OSError, ValueError):
        pass
allowed |= {a for a in (cfg.get("args") or []) if a.startswith("--")}
# Flags, die die Hilfe nicht nennt, die die Engine aber annimmt (--pcie-frac, --adapt-*
# aus der Kalibrierung): ueber ENGINE_ARGS_ALLOW freigeben. Noetig, weil die Hilfe pro
# Engine unterschiedlich ist und die settings.json-Kalibrierung nur der Flash-Next-Engine
# gehoert - ohne diese Freigabe haette die Pruefung sie still aus ENGINE_ARGS geworfen.
allowed |= {t for t in shlex.split(os.environ.get("ENGINE_ARGS_ALLOW") or "")
            if t.startswith("--")}

if allowed:
    bad = [t for t in want if t.startswith("--") and t not in allowed]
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

# --- VRAM_RESERVE_MIB: die Ruecklage, die die Karte fuer andere Programme frei haelt ----
# setup.py merkt sich den Wert als "user_args" in der Config und schreibt ihn bei JEDEM
# Start zurueck ("the person's own value: kept by every later setup run and start",
# setup.py:7577). Die .env-Variable ist auf diesem Weg ein Blindgaenger: gemessen
# 2026-11-06 - ENGINE_ARGS --vram-reserve-mib 2048 -> Engine lief mit 3072, und
# VRAM_RESERVE_MIB=2048 in der .env ohne REINSTALL=1 ebenfalls mit 3072 (der Wert
# erreicht setup.py nur im Setup-Zweig, entrypoint.sh:48). Also setzt entrypoint.sh
# args UND user_args, damit die .env die einzige Wahrheit bleibt.
#
# Messwerte dieser Kiste (2026-11-06, 92k/115k, ROUNDS=2):
#   3072 MiB -> 6940-6972 Experten (13,2 GiB), Prefill 1397-1404 / 4562-4569, frei 2,1 GiB
#   2048 MiB -> 7502 Experten (14,2 GiB), Prefill 1381-1387 / 4507,           frei 0,8 GiB
#   1536 MiB -> 7767 Experten (14,7 GiB), Prefill 1377 / 4529,                frei 0,3 GiB
# Kleinere Ruecklage holt +12 % Experten und +1,4 Prozentpunkte Trefferquote, aber kein
# messbares Tempo - und der Puffer faellt unter den Bedarf von X plus einem Monitor
# (Grundpegel der dGPU im gestoppten Zustand: 949 MiB). Deshalb bleibt 3072.
if [ -n "${VRAM_RESERVE_MIB:-}" ]; then
    .venv/bin/python - "$cfg" "$VRAM_RESERVE_MIB" <<'PY'
import json, os, sys

path, mib = sys.argv[1], sys.argv[2].strip()
if not mib.isdigit():
    print(f"VRAM_RESERVE_MIB: '{mib}' ist keine Zahl - uebersprungen")
    sys.exit(0)
try:
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
except (OSError, ValueError) as exc:
    print(f"VRAM_RESERVE_MIB: Config nicht lesbar ({exc}) - uebersprungen")
    sys.exit(0)

def put(args):
    if not args:
        return False
    if "--vram-reserve-mib" in args:
        i = args.index("--vram-reserve-mib") + 1
        if args[i] == mib:
            return False
        args[i] = mib
    else:
        args.extend(["--vram-reserve-mib", mib])
    return True

changed = put(cfg.get("args")) | put(cfg.get("user_args")) | put(cfg.get("args_written"))
if not changed:
    sys.exit(0)
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=1)
os.replace(tmp, path)
print(f"VRAM-Ruecklage gesetzt: {mib} MiB (args + user_args)")
PY
fi

# --- DRAFTING: MTP oder DFlash2 ----------------------------------------------------
# Seit 0.2.10 gibt es neben dem MTP-Layer den kleineren DFlash2-Drafter. Entschieden
# wird ueber den Config-Schluessel "drafting": auto | mtp | dflash2 | off, Default
# "auto". Vorsicht: Auto nimmt DFlash2, sobald dessen Pack im Volume liegt
# (<Datenverzeichnis>/dflash2/) - gemessen 2026-11-06 auf gfx1100: "drafting: DFlash2
# alone (--draft dflash2, --draft-conf 0.7)", dabei fallen --mtp, --spec und unser
# kalibriertes --spec-min-p weg. Auf dieser Karte ist das ein schlechtes Tauschgeschaeft
# (kein Tempogewinn, anderer Greedy-Text), und ein Setup-Lauf (REINSTALL=1) schreibt
# den Schluessel nicht - danach stuende wieder "auto" drin. Deshalb setzt entrypoint.sh
# DRAFTING bei JEDEM Start, genauso wie ENGINE_ARGS das fuer die Flags tut.
if [ -n "${DRAFTING:-}" ]; then
    .venv/bin/python - "$cfg" "$DRAFTING" <<'PY'
import json, os, sys

path, mode = sys.argv[1], sys.argv[2].strip().lower()
MODES = ("auto", "mtp", "dflash2", "off")
if mode not in MODES:
    print(f"DRAFTING: '{mode}' ungueltig, erlaubt sind {' '.join(MODES)} - uebersprungen")
    sys.exit(0)
try:
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
except (OSError, ValueError) as exc:
    print(f"DRAFTING: Config nicht lesbar ({exc}) - uebersprungen")
    sys.exit(0)

# Qwen4-35B-A3B hat einen anderen Schalter als die Qwen-Modelle: bei Qwen4 heisst der
# Schluessel "qwen4_mtp_mode" (auto | on | off) neben dem Pfad-Key "qwen4_mtp" (den
# schreibt setup.py). DFlash2 GIBT ES AUCH FUER QWEN4 (seit 0.2.33; gemessen 2026-12-18
# an der q4-Engine 0.1.84/gfx1100: --draft-tap und die 512-weite DF2P-Geometrie sind
# drin, decodiert aber -20 % gegen MTP - deshalb bleibt MTP). Der Control-Weg dafuer ist
# der allgemeine "drafting"-Key: drafting=dflash2 + qwen4_mtp_mode=off. Achtung: die
# Engine meldet im Log trotzdem "Drafting: MTP (DFlash2 is for Qwen3.8-Flash-Next only)",
# wenn MTP gewaehlt ist - die Zeile ist irrefuehrend, Nachweis ist "drafting: DFlash2
# alone" im Control-Log und die Engine-argv (--draft dflash2, kein --mtp).
is_q4 = (str(cfg.get("exe") or "").startswith("component:strata-q4")
         or str(cfg.get("arch") or "").startswith("qwen4exp")
         or any(str(k).startswith("qwen4_") for k in cfg))
if is_q4:
    want = {"mtp": "on", "off": "off", "auto": "auto", "dflash2": "off"}[mode]
    before = (cfg.get("qwen4_mtp_mode"), cfg.get("drafting"))
    if mode == "dflash2":
        cfg["drafting"] = "dflash2"
    else:
        cfg.pop("drafting", None)      # ohne diesen Key nimmt die Control den Qwen4-eigenen Weg
    cfg["qwen4_mtp_mode"] = want
    if (cfg.get("qwen4_mtp_mode"), cfg.get("drafting")) != before:
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(cfg, f, indent=1)
        os.replace(tmp, path)
        print(f"qwen4_mtp_mode gesetzt: {want}" + (", drafting: dflash2" if mode == "dflash2" else ""))
    sys.exit(0)

if cfg.get("drafting") == mode:
    sys.exit(0)
cfg["drafting"] = mode
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=1)
os.replace(tmp, path)
print(f"drafting gesetzt: {mode}")
PY
fi

# --- Kalibrierung (CALIBRATE=1) ----------------------------------------------------
# setup.py --calibrate misst pcie-frac, spec-min-p, pool-workers und die Cache-Anpassung
# auf dieser Karte und schreibt sie in args. 15-30 min, der Dienst ist in der Zeit nicht
# erreichbar. Gemessen am 2026-10-11: --pcie-frac 0.35, --spec-min-p 0.70,
# --adapt-every 1, --adapt-swaps 80, --adapt-decay 0.97, 75,4 -> 81,7 tok/s.
#
# Zwingend HIER und nicht in einem Wegwerf-Container: der Symlink oben muss existieren.
# Ohne /opt/strata/strata-<tag>.json findet installed_configs() keine Installation, und
# setup.py faellt in den kompletten Setup-Durchlauf zurueck. Gemessen: ein Wegwerf-Container
# mit --calibrate --no-start --yes hat statt zu kalibrieren IQ3_XXS heruntergeladen
# (47 GB) und ein zweites Modell installiert.
#
# Die Messung landet an zwei Orten, und nur einer davon ist dauerhaft:
#   settings.json  -> XDG_CONFIG_HOME=/data/.config (steht im Image), also im Volume.
#   args der Config-> write_config() (setup.py:4186, Temp + rename) ersetzt den Symlink
#                    durch eine echte Datei im Image-Layer DIESES Containers. Die
#                    Config-Rettung oben laeuft VOR der Kalibrierung und greift hier nicht,
#                    und ein Recreate wirft den Layer weg - gemessen: nach dem zweiten
#                    Recreate waren die gemessenen Werte spurlos aus der Config verschwunden.
# Deshalb hier direkt zurueck ins Volume, bevor der Server startet.
if [ "${CALIBRATE:-0}" = "1" ]; then
    echo "Kalibriere fuer diese Kiste (15-30 min, der Server laeuft erst danach hoch) ..."
    .venv/bin/python "$SETUP" --calibrate --no-start --yes \
        || echo "Kalibrierung fehlgeschlagen - der Server startet mit den bisherigen Werten."
    if [ -f "$img" ] && [ ! -L "$img" ]; then
        cp -f "$img" "$cfg"
        ln -sfn "$cfg" "$img"
        echo "Kalibrierung ins Volume uebernommen: $cfg"
    fi
fi

# SETUP_ONLY=1: nur installieren und die Config anschauen, das Modell NICHT starten.
# Noetig fuer den ersten Qwen4-Start: der schreibt ~26 GB vorbereitete Dateien und
# holt die Form-Engine, waehrend auf der Karte schon ein anderes Modell laeuft. Ohne
# dieses Flag wuerde der Container danach das Qwen4-Modell auf die GPU laden und dem
# laufenden Dienst die VRAM wegnehmen (Monitore haengen an der Karte, Falle 14).
if [ "${SETUP_ONLY:-0}" = "1" ]; then
    echo "SETUP_ONLY=1: Installation beendet, der Server wird nicht gestartet."
    [ -f "$cfg" ] && echo "Config: $cfg"
    exit 0
fi

echo "Starte Strata: $MODEL / $CONTEXT Kontext / $KV KV / Vision $VISION -> Port $PORT"
exec .venv/bin/python "$SETUP" --port "$PORT" --no-browser