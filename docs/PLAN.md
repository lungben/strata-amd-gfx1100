# Strata-Setup-Plan — Qwen3.8-Flash-Next IQ3_S auf Podman

**Ziel:** Strata (https://github.com/Niko1221/Strata) als Podman-Dienst neben dem bestehenden
llama.cpp-Setup betreiben — Qwen3.8-Flash-Next **IQ3_S**, **131072 Token Kontext**, **INT8-KV**,
MTP-Speculative-Decoding, Vision (CPU-Encoder), erreichbar im LAN.

**Stand:** 2026-10-11 · geprüft gegen Strata-Repo `main` = Tag **`v0.1.42`** (Commit `61b3fb5`, `MIN_ENGINE 0.1.42`)

*Historischer Plan. Der laufende Stand ist davon abgewichen: jetzt 0.2.11 und
**262144** Token Kontext mit KV-Streaming (`--kv-resident 131072`). Aktuell Messwerte und
Begründung in `docs/PERFORMANCE.md`, Betriebsdetails in `AGENTS.md`.*

---

## 1. Getroffene Entscheidungen

| # | Frage | Entscheidung |
|---|---|---|
| 1 | Port | **8090** (8080 = llama-server, 8081 = llama-embed, beide belegt) |
| 2 | Erreichbarkeit | **`0.0.0.0` + API-Key** (Stratas eigene Regel: nie ohne Key ins Netz) |
| 3 | Modell | **IQ3_S** (83,6 GB Download) mit Fit-Gate → Fallback IQ3_XXS, siehe §8 |
| 4 | Vision | **ja**, auf AMD als CPU-Encoder (`--vision cpu`) |
| 5 | Strata-Release | gepinnt auf **v0.1.42** (Repo hat 1.787 Commits, `MIN_ENGINE` ist 0.1.42) |

---

## 2. Verifizierte Ausgangslage

### 2.1 Host (gemessen, nicht angenommen)

| Punkt | Wert |
|---|---|
| GPU | PCI `1002:744C` → `card1` / `renderD128`, 24 GB VRAM (Navi 31, gfx1100) |
| iGPU | Raphael → `card2` / `renderD129`, 512 MB (von Strata als nicht unterstützt ignoriert) |
| GPU-Zugriff | `/dev/kfd` + `/dev/dri` vorhanden; Benutzer in Gruppen `render` (992) und `video` (44) |
| CPU | Ryzen 7 7800X3D, 8 Kerne / 16 Threads, **AVX2 vorhanden** (normaler Engine-Pfad) |
| RAM | MemTotal 62,0 GiB (64 GB), aktuell ~52 GiB frei |
| Swap | 2 GiB |
| Kernel | 7.0.0-38-generic (Ubuntu-24.04-Basis → Linux Mint 22.x) |
| Podman | 4.9.3 + podman-compose 1.0.6 (gleiche Provider-Kette wie `~/podman/llamacpp`) |
| Storage | `/` und `/home` = dieselbe NVMe (`nvme0n1p5`), **241 GB frei** |
| IP | LAN-Adresse (DHCP, verkabelt) |

`podman system df`: 49,7 GB Images + 58,9 GB Container, davon **~107 GB reclaimable** —
bei Platznot: `podman image prune`.

### 2.2 Bestehende llama.cpp-Baseline (Vergleichsmaßstab)

| Modell | Port | Messung |
|---|---|---|
| Qwen3.8-Flash-Next **UD-IQ3_XXS** (3 Shards, 83 GB) | 8080 | **~24,5 tok/s** (141312 ctx, q8_0 KV, MTP Q4_K_M draft-2, threads=8) |
| Qwen3.8-27B UD-Q4_K_XL | 8080 | ~77 tok/s |
| nomic-embed (CPU) | 8081 | Embedding-Server |

Der Flash-Next-Server belegt die komplette VRAM (24,4 GB) → **vor Strata-Tests entladen**.

### 2.3 Strata-Repo — verifizierte Fakten

| Faktum | Quelle |
|---|---|
| `setup.sh` = `exec .venv/bin/python setup.py "$@"` | `setup.sh:41` |
| AMD/Linux: ROCm aus **TheRock-Wheels in `.venv`** (~10 GB, kein sudo), Index `gfx110X-dgpu`, Version `7.10.0a20251120` | `setup.py:1815-1834`, `AMD_HIP.md` |
| Engine wird lokal kompiliert (10–20 min, einmalig) → `engine/` + `BUILD.json` | `setup.py:2632` (`build_engine_hip`) |
| Offizielles `Dockerfile` ist **CUDA-only** (`nvidia/cuda:13.0.0-devel-ubuntu24.04`) → nicht brauchbar | `Dockerfile:42` |
| `docker-entrypoint.sh`-Muster: Config auf `/data/config/`, Engine im Image, `STRATA_EXECV=1` → Server = PID 1 | `docker-entrypoint.sh`, `setup.py:4400` |
| IQ3_S: 83,6 GB Download, `ram_gb` 62, `arena_gb` 50,3, 2 Shards von `ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF` | `setup.py:210` |
| Engine-Argumente bei 131072/int8: `--expert-cache auto --prefill auto --spec 4 --spec-min-p 0.5 --mtp <rt> --max-context 131072 --kv int8` | `setup.py:5571` |
| KV-Streaming ab 64K nur, wenn `ram ≥ ram_gb + kv + 1` | `setup.py:3516` (`kv_streaming_wanted`) |
| Low-RAM-Modus nur, wenn `ram < arena_gb + 10` | `setup.py:3465` (`low_ram_needed`, `LOW_RAM_HEADROOM_GB = 10`) |
| Vision auf AMD nur per CPU (`--vision cpu`, 300 img-Tokens, 700 MiB VRAM-Reserve) | `setup.py:307`, `2684` (`hip_vision`) |
| AMD + Linux-Desktop: `--vram-reserve-mib 3072` empfohlen, sonst killt der OOM-Killer den Compositor, wenn der Expert-Cache die VRAM füllt | `setup.py:4602` (#560/#516) |
| Portfreigabe ohne Key ist Sicherheitsregel Nr. 0 des Projekts | `docs/AI_SETUP.md` Schritt 0 |

---

## 3. Befund: vorhandenes Modell kann Strata nicht verwenden

Im Cache liegt **Unsloth UD-IQ3_XXS** (3 Shards, 83 GB):
`~/podman/llamacpp/models/models--unsloth--Qwen3.8-Flash-Next-GGUF/snapshots/*/UD-IQ3_XXS/Qwen3.8-Flash-Next-UD-IQ3_XXS-0000{1,2,3}-of-00003.gguf`

Strata lehnt diese Datei **explizit ab**, `setup.py:1579`:

> `SUPPORTED_GGUFS` = *"Strata runs ISTA-DASLab's GSQ-RCO files (Q2_0, IQ2_XS, IQ3_XXS, IQ3_S …) and
> Unsloth's UD-Q4_K_XL and UD-IQ4_XS **only: other GGUFs (Unsloth's UD-IQ3_XXS or UD-Q2_K_XL,
> K-quants) cannot be used**"*

`gguf_dir_problem()` (`setup.py:1601`) nennt genau diesen Fall:
*"the chosen shard is a GGUF Strata cannot run (Unsloth's UD-IQ3_XXS taken for IQ3_XXS by its name)"*

**Folge:** `--gguf-dir` existiert als Option, bringt hier aber nichts. Strata braucht die
GSQ-RCO-Dateien (2 Shards) aus dem ISTA-DASLab-Repo. Der Test in Schritt 0 (siehe §6) ist
deshalb **kostenlos**: Der Abbruch passiert vor jedem Download.

Für den Betrieb heißt das: **88 GB zusätzlicher Download** (83,6 Modell + ~5 MTP) auf die NVMe.
Nach einem erfolgreichen Strata-Test kann der alte UD-IQ3_XXS-Cache (83 GB) gelöscht werden —
nur wenn llama.cpp-Flash-Next nicht mehr gebraucht wird.

---

## 4. Architekturentscheidungen

| Entscheidung | Begründung |
|---|---|
| **Eigener Containerfile** auf `ubuntu:24.04` | Strata bringt ROCm selbst in die venv mit; ein `rocm/dev-*`-Basisimage wäre doppelt (~10 GB extra) und würde am ROCm-Pin vorbeikommen |
| **Engine + venv + Quellcode werden zur Build-Zeit erzeugt** | Genau das Muster des offiziellen Dockerfiles („the engine is part of the image"). `podman compose down && up -d` kompiliert nicht neu |
| **ROCm-Wheel + `build_engine_hip()` direkt aufrufen** | `setup.py:2632` / `2543` sind importierbare Funktionen; das offizielle Dockerfile macht es für CUDA genauso (`Dockerfile:72-102`) |
| **Nur Modell auf Volume** (`./data` → `/data`) | 88 GB auf NVMe, Image bleibt bei ~12 GB. Neuer Container = kein Download, kein Compile |
| **`STRATA_DATA=/data` + `XDG_CONFIG_HOME=/data/.config`** | sonst liegt `~/.config/strata/settings.json` (`setup.py:3698`) im Container-Write-Layer und ist nach `down/up` verloren |
| **`STRATA_EXECV=1`** | `setup.py:4400` macht den Server via `os.execv` zum PID 1 → `podman stop` sendet SIGTERM an den richtigen Prozess |
| **Port 8090** | 8080/8081 belegt (llama-server/llama-embed) |
| **`ulimits memlock=-1` + `cap_add IPC_LOCK`** | Die Engine pinnt Host-Speicher für die VRAM-Übergabe (steht auch im offiziellen Dockerfile) |
| **`--vram-reserve-mib 3072`** | Schützt den Desktop-Compositor vor dem OOM-Killer bei vollem Expert-Cache |
| **Kein `privileged`, kein `pids-limit`** | wie in den bestehenden llama.cpp-Compose-Files (podman-compose ignoriert `pids_limit` ohnehin) |

---

## 5. Dateien für `~/podman/strata`

### 5.1 `Containerfile` + `build-engine.py`

**Podman-spezifische Anpassung gegenüber dem offiziellen Strata-Dockerfile:**
Der Original-Build nutzt `RUN python - <<'PYEOF'` (Heredoc). **podman 4.9.3 kann keine
Heredocs in Containerfile-RUNs** — der Build bricht mit `Unknown instruction: "IMPORT"`
ab, weil der Heredoc-Body als Dockerfile-Anweisung geparst wird. Deshalb liegt das
Build-Skript als `build-engine.py` im Build-Kontext (`COPY` + `RUN`), nicht als Heredoc.
Zweite Stolperstelle: das Skript läuft dann aus `/tmp`, also muss der Strata-Root über
`sys.path` gesetzt werden (Python legt nur das Skript-Verzeichnis in den Pfad).

```dockerfile
# syntax=docker/dockerfile:1
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive PYTHONUNBUFFERED=1 LANG=C.UTF-8 \
    PIP_NO_CACHE_DIR=1 \
    STRATA_EXECV=1 STRATA_DATA=/data XDG_CONFIG_HOME=/data/.config
ARG STRATA_REF=v0.1.42
ARG GFX_ARCH=gfx1100
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl git libatomic1 libgomp1 \
      python3 python3-pip python3-venv unzip pciutils procps \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /opt/strata
RUN git clone --depth 1 --branch "$STRATA_REF" https://github.com/Niko1221/Strata.git . \
 && chmod +x setup.sh docker-entrypoint.sh
RUN python3 -m venv .venv \
 && .venv/bin/pip install --no-cache-dir --upgrade pip \
 && .venv/bin/pip install --no-cache-dir -r requirements.txt
COPY build-engine.py /tmp/build-engine.py
RUN .venv/bin/python /tmp/build-engine.py && rm -f /tmp/build-engine.py
RUN rm -rf build-hip /root/.cache
COPY entrypoint.sh /opt/strata/entrypoint.sh
RUN chmod +x /opt/strata/entrypoint.sh
VOLUME ["/data"]
EXPOSE 8090
ENTRYPOINT ["/opt/strata/entrypoint.sh"]
```

```python
# build-engine.py — dieselben setup.py-Funktionen, die der Host-Setup-Pfad nimmt
import os, sys
STRATA_ROOT = os.environ.get("STRATA_ROOT", "/opt/strata")
sys.path.insert(0, STRATA_ROOT)
os.chdir(STRATA_ROOT)
import setup
llama = setup.get_llama_cpp()
setup.build_engine_hip({"arch": os.environ.get("GFX_ARCH", "gfx1100")},
                       llama, vision=os.environ.get("GFX_VISION", "cpu"))
```

### 5.2 `entrypoint.sh`

```sh
#!/bin/sh
# Erster Start: Setup + Download + Pack + MTP. Spätere Starts: direkt Server.
set -e
cd /opt/strata

DATA="${STRATA_DATA:-/data}"
FAMILY="${FAMILY:-qwen}"
MODEL="${MODEL:-IQ3_S}"
CONTEXT="${CONTEXT:-131072}"
KV="${KV:-int8}"
VISION="${VISION:-cpu}"
HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-8090}"
API_KEY="${API_KEY:-}"
VRAM_RESERVE_MIB="${VRAM_RESERVE_MIB:-3072}"
KV_STREAMING="${KV_STREAMING:-auto}"
LOW_RAM="${LOW_RAM:-auto}"

# Stratas Regel Nr. 0: nie ohne Key ins Netz freigeben (docs/AI_SETUP.md)
if [ "$HOST" = "0.0.0.0" ] && [ -z "$API_KEY" ]; then
    echo "FEHLER: HOST=0.0.0.0 benoetigt ein API_KEY (in .env setzen)." >&2
    exit 1
fi

# qwen hat keinen family-Tag -> strata-<size>.json; andere families: strata-<family>-<size>.json
case "$FAMILY" in qwen) prefix="" ;; *) prefix="$FAMILY-" ;; esac
tag="${prefix}$(printf '%s' "$MODEL" | tr 'A-Z' 'a-z')"
cfg="$DATA/config/strata-$tag.json"
mkdir -p "$DATA/config" "$XDG_CONFIG_HOME"

if [ "${REINSTALL:-0}" = "1" ] || [ ! -f "$cfg" ]; then
    if [ "${REINSTALL:-0}" = "1" ]; then
        echo "REINSTALL=1: Setup laeuft erneut durch (Modell bleibt, nur Konfiguration)."
    else
        echo "Erster Start: Download ~84 GB + Pack + MTP + Serverstart. Dauert."
    fi
    set -- --setup --yes --backend hip \
        --family "$FAMILY" --model "$MODEL" --context "$CONTEXT" \
        --vision "$VISION" --kv "$KV" --low-ram "$LOW_RAM" \
        --kv-streaming "$KV_STREAMING" --vram-reserve-mib "$VRAM_RESERVE_MIB" \
        --data-dir "$DATA" --host "$HOST" --port "$PORT" \
        --no-start --no-browser
    [ -n "$API_KEY" ] && set -- "$@" --api-key "$API_KEY"
    .venv/bin/python setup.py "$@"
    cp -f "/opt/strata/strata-$tag.json" "$cfg"
fi

ln -sfn "$cfg" "/opt/strata/strata-$tag.json"
echo "Starte Strata: $MODEL / $CONTEXT Kontext / $KV KV / Vision $VISION -> Port $PORT"
exec .venv/bin/python setup.py --port "$PORT" --no-browser
```

### 5.3 `compose.yaml`

```yaml
services:
  strata:
    build:
      context: .
      dockerfile: Containerfile
      args:
        STRATA_REF: v0.1.42
        GFX_ARCH: gfx1100
    container_name: strata-iq3s
    restart: unless-stopped

    devices:
      - /dev/kfd      # ROCm/HIP
      - /dev/dri      # Karten
    group_add:
      - keep-groups
    cap_add:
      - IPC_LOCK     # wie llama-server
    ulimits:
      memlock:       # gepinnter Host-Speicher fuer die VRAM-Uebergabe
        soft: -1
        hard: -1
    security_opt:
      - no-new-privileges:true
    tmpfs:
      - /tmp

    env_file:
      - .env
    environment:
      MODEL: IQ3_S
      CONTEXT: "131072"
      KV: int8
      VISION: cpu
      HOST: 0.0.0.0
      PORT: "8090"
      VRAM_RESERVE_MIB: "3072"

    volumes:
      - ./data:/data:Z

    ports:
      - "8090:8090"

    healthcheck:
      test: ["CMD-SHELL", "curl -fs http://127.0.0.1:8090/health || exit 1"]
      interval: 30s
      timeout: 10s
      retries: 3
      start_period: 900s   # erster Start: Download + Modell-Laden (1-3 min, PC kann kurz haengen)
```

### 5.4 `.env` (gitignored)

```bash
# openssl rand -hex 32
STRATA_API_KEY=<64-hex-zeichen>
```

### 5.5 `.gitignore`

```
data/
.env
```

---

## 6. Ablauf

| # | Schritt | Kommando | Dauer |
|---|---|---|---|
| 0 | Vorprüfung + UD-IQ3_XXS-Gegenprobe | `podman run --rm … ./setup.sh --check`, dann `--gguf-dir`-Versuch | Sekunden |
| 1 | llama-server entladen (VRAM frei) | `podman stop llama-server` (oder `~/podman/llamacpp/unload-model.sh`) | — |
| 2 | Image bauen | `podman compose build` | **30–60 min** (10 GB ROCm + 10–20 min Compile + Bildencoder) |
| 3 | Erster Start: Download + Pack + MTP + Server | `podman compose up -d && podman logs -f strata-iq3s` | **~2 h @ 100 Mbit/s** (88 GB) |
| 4 | Smoke-Test | `curl -H "Authorization: Bearer $STRATA_API_KEY" http://127.0.0.1:8090/health` | 2 min |
| 5 | Benchmark gegen 24,5-tok/s-Baseline | siehe §7 | 1–2 h |
| 6 | Anbindung OpenCode / Open WebUI | baseURL `http://<server-ip>:8090/v1` | — |

**Zu Schritt 0** (erwartetes Ergebnis, vorab notiert):

```bash
# a) PC-Check im fertigen Image
podman run --rm --device=/dev/kfd --device=/dev/dri --group-add=keep-groups \
  localhost/strata:amd-gfx1100 ./setup.sh --check

# b) Gegenprobe: vorhandenes GGUF -- erwartete Ablehnung in Sekunden (kein Download)
podman run --rm --device=/dev/kfd --device=/dev/dri --group-add=keep-groups \
  -v ~/podman/llamacpp/models/models--unsloth--Qwen3.8-Flash-Next-GGUF/snapshots/<rev>/UD-IQ3_XXS:/models/ro:ro \
  localhost/strata:amd-gfx1100 \
  .venv/bin/python setup.py --setup --yes --backend hip --family qwen --model IQ3_XXS \
  --gguf-dir /models/ro --data-dir /tmp/strata-test --no-start
# -> "... is UD-IQ3_XXS, a GGUF Strata cannot run"
```

**Zu Schritt 3**: Nach dem Download lädt Strata 50+ GB in den RAM und pinnt VRAM — der PC
kann **1–3 Minuten** einfrieren. Dokumentiertes Normalverhalten, Fenster nicht schließen.
Der `/health`-Endpunkt antwortet **vor** dem API-Key-Gate (siehe offizielles Dockerfile:110).

---

## 7. Benchmark-Plan

1. **Decode:** 4K / 32K / 64K / 131K Kontext, `reasoning_effort: none`, je 300 Output-Tokens
2. **Prompt-Throughput** getrennt messen (Strata dokumentiert Read-Speed separat: >1000 tok/s) —
   das ist der eigentliche Strata-Trumpf gegenüber llama.cpp
3. **Ressourcen während des Laufs:** `free -h`, `cat /sys/class/drm/card1/device/mem_info_vram_used`,
   `iostat -x 5` (NVMe-Reads → PLE-Cache-Verhalten), `vmstat 1` (si/so → Paging)
4. **Vergleichsaufgabe:** dieselbe Agent-/Coding-Aufgabe mit Strata-IQ3_S und mit dem
   llama.cpp-IQ3_XXS (24,5 tok/s) — das ist aussagekräftiger als tok/s allein
5. **Tuning nur danach** (jeweils mit Messung davor/nachher):
   - `KV_STREAMING=on` (KV 1,8 GB in RAM → mehr Experten in VRAM, Kostet RAM-Reserve)
   - `VRAM_RESERVE_MIB` (1024 statt 3072, falls der Desktop stabil bleibt)
   - `--draft-vocab en` statt Default `cjk` (spart ~215 MiB VRAM)
   - `--pool-workers` (7800X3D hat keine P/E-Hybridstruktur → Default; Strata bietet auf AMD
     bewusst keine `--calibrate`-UI an, `AMD_HIP.md`)

---

## 8. Ressourcen-Budget bei 131072 / int8 (aus den Formeln in setup.py gerechnet)

```
KV-Speicher      = 131072 × 13 × 1056 B ≈ 1,80 GB
KV-Streaming     = 61,0 <  62 + 1,80 + 1 = 64,8   →  AUS (Default)
                   ⇒ KV bleibt in VRAM, dafür mehr Experten im VRAM-Cache
Low-RAM-Modus    = 61,0 >  50,3 + 10 = 60,3       →  NEIN (Experten werden in RAM kopiert)
PLE-Tabelle      = 28,8 GB auf NVMe, über Page-Cache gelesen
```

- **RAM:** ~50,3 GB Experten + ~5–8 GB Engine/OS/Buffers + 1,8 GB mmproj-Pfade → **sehr knapp, wenige GB Reserve**
- **VRAM (24 GB):** ~5 GB Dense/Buffers + 1,8 GB KV + 700 MiB Vision-Reserve + ~0,35 GB Draft-Vocab
  → Rest für `--expert-cache auto`, also rund ein Drittel der Experten
- **Fit-Gate für IQ3_S** (deine Bedingung „falls es passt"): Passt knapp — der Low-RAM-Modus greift
  nicht, aber der RAM-Engpass ist real. **Abbruchkriterien für den Wechsel auf IQ3_XXS:**
  - setup meldet `low-RAM mode` unerwartet, oder
  - `vmstat` zeigt während des Decodes `si/so > 0` (Paging), oder
  - der OOM-Killer beendet Compositor/Server
- **Fallback-Umschaltung:** `MODEL=IQ3_XXS REINSTALL=1 podman compose up -d`
  (IQ3_XXS: 75,8 GB Download, `arena_gb` 42,9 → ~7,4 GB mehr RAM-Luft, schneller)

---

## 9. Risiken

| Risiko | Gegenmaßnahme |
|---|---|
| 64 GB ist für IQ3_S die Untergrenze | Fit-Gate in §8, Fallback IQ3_XXS per Env-Variable |
| RAM-Druck → Paging/OSD-Killer | `swapoff -a` während Messungen, `vmstat si/so` beobachten, keine Parallel-Apps |
| Desktop friert/Schwarzbild beim Laden | `--vram-reserve-mib 3072` ist gesetzt (#560/#516) |
| ROCm-Build schlägt fehl | Strata nutzt ein System-ROCm ≥7 in `/opt/rocm`, falls vorhanden (hier nicht); sonst Alternative `rocm/dev-ubuntu-24.04:7.0` als Basisimage |
| Repo driftet | Tag-Pin `v0.1.42`; Update = Tag in `compose.yaml` ändern + `podman compose build` |
| Platte | 241 GB frei, Bedarf ~100 GB (12 GB Image + 88 GB Daten) — bei Bedarf `podman image prune` (~49 GB reclaimable) |
| Portkonflikt mit llama.cpp | eigener Port 8090, kein Eingriff in `~/podman/llamacpp` |

---

## 10. Erwartungswerte (ehrlich eingeordnet)

- Strata nennt für **RTX 5070 + Ryzen 7600 + 64 GB**: IQ3_S 53 tok/s, IQ2_XS 79 tok/s (NVIDIA)
- Für **AMD RX 9070 XT 16 GB + Ryzen 9 3900X + 47 GB** nennt Strata nur Q2_0/IQ2_XS/Coder
  (60/52/44 tok/s) — **keine IQ3_S-Zahl auf AMD veröffentlicht**
- Erwartung für die 7900 XTX: **20–35 tok/s** bei kurzem Kontext, bei 131K weniger.
  Das Ziel ist damit nicht roher Speed, sondern **IQ3_S-Qualität bei ~Baseline-Tempo**
  (Strata: IQ3_S „matches the full BF16 model on the published benchmarks").

---

## 11. Betriebsbefunde (aus der Inbetriebnahme, 2026-10-11)

### 11.1 ecryptfs: O_DIRECT geht nicht — der wichtigste Fund

Dein `/home/benjamin` ist ein **ecryptfs**-Mount (verschlüsseltes Overlay über `nvme0n1p5`).

Stratas PLE-Reader öffnet die 28,8-GB-n-gram-Tabelle mit
`::open(path, O_RDONLY | O_DIRECT)` (`src/platform/direct_file.cpp:309`) und hat
**keinen Fallback**. Gemessen:

```
$ python3 -c "import os; os.open('/home/benjamin/podman/strata/data/models/.../…-00002-of-00002.gguf', os.O_RDONLY|os.O_DIRECT)"
OSError: [Errno 22] Invalid argument
```

Folge ohne Gegenmaßnahme: Der Engine-Start stirbt, der Server meldet
`EngineDied`, und der Container (`restart: unless-stopped`) startet in einer
Schleife — 63 Restarts in wenigen Minuten beobachtet.

**Gegenmaßnahme 1 (automatisch):** `entrypoint.sh` prüft vor jedem Start selbst,
ob das Datenverzeichnis O_DIRECT kann, und setzt dann automatisch den passenden
PLE-I/O-Modus (`generate.cpp:689`: `--ple-io direct|mmap|ram`). Damit läuft der
Container auf jedem Dateisystem, ohne Handeingriff:

```
PLE-I/O: Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00002-of-00002.gguf -> Invalid argument (Dateisystem ohne O_DIRECT)
PLE-I/O: mmap (Dateisystem: kein O_DIRECT)
```

`PLE_IO=auto` (Default) | `direct` | `mmap` | `ram` erzwingt den Modus.

**Gegenmaßnahme 2 (empfohlen, noch offen):** Datenverzeichnis auf ext4 legen. Auf
ext4 funktioniert O_DIRECT (gemessen), damit gilt Stratas Default `direct` und es
gibt weder ecryptfs-Verschlüsselung pro Lesezugriff noch den mmap-Umweg.

### 11.2 Warum mmap allein nicht reicht (der 113K-Hänger)

Mit `--ple-io mmap` ist die Engine gestartet, liest aber die Tabelle über den
Page-Cache. Bei ~50 GB Experten im RAM passen die 28,8 GB Tabelle **nicht** mehr
hinein → jeder Prompt-Lookup geht über die verschlüsselte SSD. Gemessen:

| Prompt (echte Dateien) | Ergebnis |
|---|---|
| 60.012 Tokens | 1232 Tokens/s ✅ |
| 64.337 Tokens | 1203 Tokens/s ✅ |
| 113.087 Tokens | **Hänger → Engine stoppt sich selbst** |

Stall-Report aus `strata-iq3_s.log`:

```
no progress for 60 s during a request (reading the prompt (batched): layer 1 of the prompt chunk from token 0)
host idle for 107272 ms · 1 of 18 threads in state D (lock_mm_and_find_vma)
the engine is waiting for the drive … (#605)
→ "the engine stopped unexpectedly (exit code -6)"  (SIGABRT, vom Watchdog selbst ausgelöst, kein OOM)
memory: 51815 MiB resident, 11235 MiB RAM available; 74321 major page faults
```

`--ple-io ram` (die Empfehlung aus #605) scheidet aus: 28,8 GB zusätzlicher RAM
sind bei 62 GB Gesamtbedarf nicht möglich.

**Fazit:** Der Betrieb auf ecryptfs funktioniert bis ~64K Prompt-Tokens gut
(≈1200 Tokens/s). Für 128K-Kontextarbeit ist ext4 nötig.

### 11.3 Weitere Betriebsdetails

- **Setup wiederholt sich nicht:** Der Engine-Build steckt im Image
  (`engine/BUILD.json`: `0.1.42, hip, gfx1100, vision cpu`), der erste Start meldet
  „engine already built for this PC" und lädt nur noch das Modell.
- **HIPBLASLt-Tuningtabelle greift:** `gfx1100-hipblaslt-100200.txt` wurde erkannt
  (schnellere Prompts).
- **Vision:** CPU-Encoder gebaut und aktiv (`--vision`, mmproj BF16 im Datendir).
- **KV-Streaming bleibt aus** wie vorausberechnet: „it needs ~1.8 GB of RAM beside
  the ~62 GB IQ3_S uses, and this PC has 62" → KV bleibt in der VRAM.
- **Desktop-Schutz:** `--vram-reserve-mib 3072` ist gesetzt; die Karte meldet
  23.032/24.560 MB belegt (94 %) ohne Absturz des Desktops.
- **API-Key-Pflicht:** `/health` antwortet ohne Key, alles andere verlangt ihn
  (401 sonst). Der Entrypoint verweigert den Start bei `HOST=0.0.0.0` ohne Key.
- **`podman-compose` recreated nicht bei Image-Wechsel:** Nach einem Rebuild lief
  der alte Container mit dem alten Image weiter (63 Restarts). Abhilfe:
  `podman compose up -d --force-recreate` bzw. `down && up -d`.

---

## 12. Messwerte (erster Lauf, 2026-10-11)

| Kennzahl | Wert | Vergleich |
|---|---|---|
| Decode | **22,9 Tokens/s** (400 Tokens in 17,5 s) | llama.cpp UD-IQ3_XXS: ~24,5 tok/s — bei höherer Quantqualität (3,5-bit vs. 3-bit) |
| Prefill (echte Dateien, 64K) | **1203 Tokens/s** | Strata dokumentiert >1000 Tokens/s |
| Prefill (künstlich repetitiv) | 202.000 Tokens/s | nur als PLE-Demonstration, **kein realistischer Wert** |
| VRAM | 23.032 / 24.560 MB (94 %) | 7168 Experten im Cache = 13,59 GiB |
| RAM | ~51 von 61 GiB belegt, ~10 GiB verfügbar | wie prognostiziert (Expertenarena 50,3 GB) |
| Swap | 0,7–1,3 GB | klein, aber nicht null — Pool ist am Limit |
| Modellstart | ~3 min | „PC kann 1–3 min einfrieren" laut Doku, beobachtet |

Benchmark-Werkzeug: `tests/perf.py` (Prefill und Decode getrennt, Füllmaterial aus echten
Dateien, nicht aus repetitivem Text — s. 11.2).

---

## 13. Offener Schritt: Daten auf ext4

Voraussetzung: ein beschreibbares ext4-Verzeichnis. Außer `/tmp` ist auf diesem
System ohne sudo nichts beschreibbar; ein rootless-Podman-Volume läge ebenfalls auf
ecryptfs. Einmalig von dir ausführen:

```bash
sudo mkdir -p /var/lib/strata-data && sudo chown $USER /var/lib/strata-data
```

Dann hier:

```bash
cd ~/podman/strata
podman compose stop
sudo -u $USER mv data/* /var/lib/strata-data/     # ~87 GB, gleiche NVMe
sed -i 's|^#STRATA_DATA_DIR=|STRATA_DATA_DIR=|' .env
podman compose up -d --force-recreate
podman logs -f strata-iq3s                          # muss "PLE-I/O: direct" melden
```

Danach gilt Stratas Standard `direct` (ungepufferte 16-MiB-Reads am NVMe, kein
ecryptfs), und der 113K-Hänger sollte verschwunden sein. Kontrolle:

```bash
KEY=$(grep '^API_KEY=' .env | cut -d= -f2)
python3 tests/perf.py http://127.0.0.1:8090 strata 65536 400
```

**Rückweg:** Daten zurück nach `~/podman/strata/data` und `STRATA_DATA_DIR` in der
`.env` auskommentieren; der Entrypoint schaltet dann automatisch wieder auf `mmap`.