# AGENTS.md — Strata (Qwen3.8-Flash-Next) auf Podman

Strata 0.1.42 (Tag-Pin) als Podman-Dienst: Qwen3.8-Flash-Next **IQ3_S**, 131072 Kontext,
int8-KV, MTP, Vision per CPU-Encoder. Port **8090**. AMD RX 7900 XTX (gfx1100) über HIP.

## Befehle

```bash
podman compose build                      # Erstbuild ~5 min (10 GB ROCm + Engine-Compile);
                                          # Rebuilds mit Cache Sekunden. Log: build.log
podman compose up -d                      # Alltag. Nach Image-Neubau: --force-recreate, siehe unten
podman logs -f strata-iq3s
podman compose stop

# Konfiguration ändern: REINSTALL=1 in .env setzen, up -d, dann REINSTALL=0
# Engine-Flags ändern: ENGINE_ARGS in .env setzen (siehe Fallen 9), up -d
# Nach Systemstart (Desktop): ./start.sh = down + up + Health-Wait; ./start.sh --down = nur Cleanup
# Werte im laufenden Container prüfen:
python3 -c "import json;print(json.load(open('/var/lib/strata-data/config/strata-iq3_s.json')))"
```

Alle Mess-/Testskripte brauchen den Key in der Umgebung — sie lesen `STRATA_API_KEY`
oder `API_KEY`, **nicht** die `.env`:

```bash
export API_KEY=$(grep '^API_KEY=' .env | cut -d= -f2)
python3 tests/perf.py http://127.0.0.1:8090 strata 65536 400  # Prefill/Decode getrennt
python3 tests/bench-context.py                                # Kontext-Skalierung, 3 Runden, Median
python3 tests/test_vision.py                                  # Vision Basis
python3 tests/vision_tokens_hard.py                           # kleine Schrift, dichte Tabellen
python3 tests/vision_doc_test.py                              # A4-Worst-Case
```

`/health` antwortet **ohne** API-Key (Gate liegt danach) — gut für den Healthcheck.

Praxis-Performance (nicht Benchmark) messen: `GET /metrics` liefert `totals` für die ganze
Session (Prompt-/Decode-ms, `reused`) — die `requests`-Liste enthält aber nur ~12 Datensätze,
unabhängig von `requests_kept`. Die große Stichprobe steckt in den Logs: `done: N tokens in
T s (R tok/s)` plus `reading the prompt: A of B tokens, C s`. Die `done`-Wandzeit ist auf
ganze Sekunden gerundet, bei <20 Output-Tokens entsteht Teilungsrauschen (1 Token / 5 s
ergaben 1415 tok/s). Gegenprobe der laufenden Auslastung: `hardware` in `/metrics`
(GPU-Takt, VRAM, Power, PCIe).

---

## Fallen, die beim Nachmessen Zeit kosten

**1. `--force-recreate` braucht man nur nach einem Image-Neubau — nicht bei `.env`.**
Gemessen mit Wegwerf-Projekten (podman-compose 1.0.6):

| Änderung | `up -d` ohne Flag |
|---|---|
| nichts | Container bleibt unangetastet (Start-Zeit identisch) |
| `.env` — Variable ist in `compose.yaml` referenziert (`environment:`) | **recreated korrekt**, neue ID und neue Werte |
| `.env` — Variable steht **nur** in `env_file:` | **lässt den Container laufen** ← die Falle |
| `compose.yaml` | **recreated korrekt** |
| Image neu gebaut, gleicher Tag | **lässt das alte Image laufen** ← die Falle |

Der Vergleich läuft über podman-composes eigenen `config-hash`, die Image-ID ist ihm egal.
Der Hash deckt die **interpolierte compose-Config** ab — der Inhalt einer `env_file` gehört
nicht dazu. Kontrolltest am 2026-10-11 (Wegwerfprojekt, alpine, Container-ID verglichen):
Variable nur in `env_file:` → kein Recreate; dieselbe Variable zusätzlich in `environment:`
→ Recreate. **Deshalb muss jede Variable, die einen Neustart auslösen soll, in
`compose.yaml` unter `environment:` stehen** — `ENGINE_ARGS` ist aus diesem Grund dort
nachgetragen worden.

Symptom im letzten Fall: `entrypoint.sh`/`Containerfile` geändert, gebaut, gestartet — und das
Log zeigt weiter das alte Verhalten. Nachweis: `podman inspect <name> --format '{{.Image}}'`
gegen `podman images` vergleichen.

Frühere Notiz hier („recreated bei `.env`-Änderungen NICHT") war zu pauschal — sie stimmte
genau für den einen Fall, der damals auffiel (`VISION_TOKENS` nur in `env_file:`, Fallen **2`).
`CONTEXT` und `REINSTALL` sind in `compose.yaml` referenziert und recreaten zuverlässig.

**2. `setup.py` merkt sich einmal gesetzte Werte** (`setup.py:4431`).
Leeres `VISION_TOKENS=` setzt **nicht** auf den Default zurück — der alte Wert bleibt.
Zum Zurücksetzen den Wert explizit setzen, dann `REINSTALL=1`.

**3. `REINSTALL=1` nicht dauerhaft auf 1 lassen** — setup.py schreibt die Config dann
bei *jedem* Containerstart neu.

**4. Benchmarken brauchen ein frisches Modell im llama.cpp-Server.**
Innerhalb einer gefüllten KV-Session kollabiert der 27B auf ~13 statt 71 tok/s
(GTT-Spill bei 129 MiB VRAM-Headroom). Vor **jeder** Kontextstufe
`podman restart llama-server`. Sonst misst man den Kollaps, nicht das Modell.

**5. Füllmaterial für Prefill-Messungen muss echte Dateien sein.**
Stratas N-Gramm/PLE-Tabelle trifft bei künstlich repetitivem Text (derselbe Satz
tausendfach) praktisch jeden Token: 202.000 tok/s gemessen statt realer ~1.200.
`tests/perf.py` und `tests/bench-context.py` nutzen deshalb Dateien aus `~/podman/llamacpp`.

**6. Tokens-pro-Wort ist hier 2,8, nicht 1,6.** Code und INI tokenisieren deutlich
dichter als Prosa. Bei zu optimistischer Schätzung → HTTP 400 (Kontextüberschreitung).

**7. `podman inspect --format '{{json .HostConfig.Devices}}'` liefert `[]`** — auch bei
Containern mit `devices:` in compose.yaml (getestet an strata-iq3s mit `/dev/kfd`+`/dev/dri`,
podman 4.9.3). GPU-Nutzer erkennt man über das rohe Inspect-JSON:
`podman inspect <c> | grep -E '"/dev/(dri|kfd)"'`. So macht es `start.sh`.

**8. `POST /config` schreibt in den Image-Layer, nicht ins Volume.**
Der Server läuft mit `--config /opt/strata/strata-<tag>.json`, einem Symlink auf die
Volume-Kopie (`entrypoint.sh:76`). Stratas Schreibvorgang (Temp-Datei + rename) ersetzt den
Symlink durch eine **echte Datei im Image**. Tückisch: `GET /config` zeigt den neuen Wert und
der POST meldet `"changed": [...]` — die Volume-Kopie bleibt aber unverändert, und nach einem
Recreate ist die Änderung weg. `entrypoint.sh` holt sie deshalb vor dem Symlink ins Volume
zurück, nur wenn die Image-Datei jünger ist (vier Fälle durchgetestet). Jede Änderung wirkt
ohnehin erst ab dem nächsten Modell-Start. Von Hand gesetzte Keys überleben einen Setup-Lauf
(`carry_over`, `setup.py:3875` übernimmt alles außerhalb von `SETUP_KEYS`) — **außer**
Engine-Optionen in `args`, die werden nicht zusammengeführt.

**9. Engine-Flags gehören in `ENGINE_ARGS`, nicht direkt in die Config.**
`setup.py` schreibt `args` selbst, von Hand eingetragene Flags überleben ein `REINSTALL=1`
nicht (zurückgeholt werden nur `--expert-profile` und `--expert-profile-save`, `setup.py:3926`).
`entrypoint.sh` setzt deshalb die `.env`-Variable `ENGINE_ARGS` bei **jedem** Start in die
Config: Flag-Namen gegen `strata --help` geprüft, unbekannte werden verworfen und im Log
gemeldet (ein Tippfehler kann sonst eine Restart-Schleife bauen). Der vorherige Wert jedes Flags
wird in `entrypoint_engine_args` gemerkt und zurückgeschrieben, wenn der Flag aus der `.env`
verschwindet — ohne das blieb `--expert-profile` auf dem gelernten Profil stehen, obwohl
`setup.py` wieder das ausgelieferte geschrieben hätte. Wirkt ab dem nächsten Recreate, und
`ENGINE_ARGS` muss dafür in `compose.yaml` stehen (Fallen **1**).

**10. `~/.config/strata/settings.json` liegt im Image-Layer, nicht im Volume.**
Dort merkt sich Strata PC-abhängige Entscheidungen, darunter das Ergebnis von `--calibrate`
(`setup.py:4170`). `compose.yaml` bindet deshalb `<Datenverzeichnis>/settings` nach
`/root/.config/strata` ein. Ohne den Mount wäre die Messung beim nächsten `REINSTALL=1` weg:
die Config wird dabei neu geschrieben, und `setup_calibration()` (`setup.py:4187`) holt die
gemessenen Werte aus genau dieser settings.json zurück.

---

## Hardware- und Betriebsgrenzen

**Datenverzeichnis muss auf ext4 liegen, nicht im ecryptfs-Home.**
`/home/benjamin` ist ecryptfs → kein `O_DIRECT`. Stratas PLE-Reader öffnet die
28,8-GB-Tabelle mit `O_DIRECT` **ohne Fallback** (`src/platform/direct_file.cpp:309`)
und stirbt beim Start. `entrypoint.sh` fängt das ab (prüft O_DIRECT, setzt dann
`--ple-io mmap`), aber mmap kostet: Decode 23 statt 65 tok/s und bei ~113k
Prompt-Tokens bricht der Engine-Watchdog ab. Deshalb `STRATA_DATA_DIR=/var/lib/strata-data`
in `.env` (einmalig `sudo mkdir -p /var/lib/strata-data && sudo chown $USER …`).

**RAM ist die eigentliche Grenze.** IQ3_S braucht ~50,3 GB Expertenarena fest im
RAM (~51 von 61 GiB), KV liegt in der VRAM. Es läuft **nicht neben** dem
llama.cpp-Server (VRAM-Kollision) und nicht neben dem Embed-Server.

**262144 Kontext funktioniert, kostet aber Prefill.** Der KV-Cache nimmt 1,8 GB
mehr VRAM, wodurch der Expert-Cache von 13,59 auf 11,68 GiB schrumpft (7168 → 6152
Experten). Bei ~96k Kontext halbiert das den Prefill (2.270 → 1.153 tok/s), bei
kurzen Kontexten kostet es ≤3 %. Aktiv ist 131072, `262144` steht auskommentiert
in `.env`. Umschalten ändert `--max-context`, nicht `--rope-scaling` — 262144 ist
exakt die trainierte Länge.

**Vision-Tokens:** 300 ist der Default und reicht (11/11 Testbilder bei 300 **und**
500, inkl. A4 mit 7-px-Schrift). 500 kostet +26–34 % Kodierzeit ohne Genauigkeitsgewinn.

---

## Durchsatz-Hebel (gemessen am 2026-10-11)

A/B jeweils mit `tests/perf.py … 49152 400`; Ausgangswert Prefill **1192** / Decode **51,1** tok/s.

| Hebel | Befund |
|---|---|
| `--kv-grow` | **keine Wirkung.** 131072: 7168 Experten, Prefill 1177. 262144: ebenfalls **6152** — exakt der Wert ohne Flag. `--expert-cache auto` bemisst an `--max-context`, nicht am erreichten Kontext. Der 262144-Nachteil lässt sich damit nicht beheben |
| `--expert-profile` → gelerntes Profil | **neutral.** Prefill 1178, Decode 50,8. Auf fremdem Traffic sogar niedrigere Trefferquote (62 % gegen 79 %) — das Profil spezialisiert sich auf dieses Arbeitsmuster. Bei 7168 von ~12000 Experten und 86 % Hit ist die Rangfolge nicht der Engpass; upstreams 2,5–3,1× gelten für 16-GB-Karten bei 256K |
| `--expert-profile-save` | **drin, bisher ohne messbaren Nutzen.** Kostet nichts (196 KB alle 10 min), ist aber die Voraussetzung für den Fall, dass 262144 je aktiviert wird (dann nur 6152 Experten) |
| `--conversation-cache-mib` | **nicht machbar.** Strata will ~24 GiB freien RAM (`AGENT_CACHE_FREE_GB = 24`, `setup.py:4550`); hier sind 8,6 GiB verfügbar. Der zugehörige Setup-Tipp wurde deshalb nie gedruckt |
| `--batch`, `--vram-elastic` | VRAM pro Slot (Karte bei 24,4/25,75 GiB) bzw. NVIDIA-only |

**Offen, nicht gemessen:** `--calibrate` misst `pcie-frac`, `spec-min-p`, `pool-workers` und die
Cache-Anpassung auf dieser Kiste (15–30 min, PC beschäftigt, behält nur >3 %, überlebt Updates).
Im Container: `setup.py --calibrate --no-start --yes` per `--entrypoint
/opt/strata/.venv/bin/python`. `update_installed_engine` lädt oder baut dabei nichts — der
`hip`-Zweig vergleicht nur den `src`-Hash in `engine/BUILD.json`, und der passt zum Image-Pin.
Decode liegt bei 296–320 W von 327 W, die Karte ist **power-limitiert** — `spec-min-p` ist
deshalb der wahrscheinlichste Gewinn. Ebenfalls offen: `--kv-resident N` (kostet gepinnten RAM)
und `--lookup-chain K`.

---

## Modell-Kompatibilität

Strata nimmt **nicht** jede GGUF. `setup.py:1579` erlaubt nur ISTA-DASLab-GSQ-RCO
(Q2_0, IQ2_XS, IQ3_XXS, IQ3_S) und Unsloth UD-Q4_K_XL / UD-IQ4_XS.
Der Unsloth **UD-IQ3_XXS** im llama.cpp-Cache wird abgewiesen — `--gguf-dir`
scheitert mit „is UD-IQ3_XXS, a GGUF Strata cannot run" (vor dem Download, in Sekunden).
IQ3_S ist ein anderes Modellformat (2 Shards, eigener Pack), nicht austauschbar.

---

## Architektur-Wissenswertes

**Image enthält die Engine, Volume enthält die Daten.** `/opt/strata` (Quellcode,
`.venv` mit ROCm ~10 GB, `engine/`) liegt im Image; `/data` (Modelle, Pack, MTP,
Config) auf der NVMe. `--strata-ref`/`STRATA_REF` pinnt den Release.

**Warum ein eigenes Containerfile:** Das offizielle Strata-Dockerfile ist CUDA-only
(`FROM nvidia/cuda`). ROCm kommt hier aus Stratas eigener TheRock-Installation in die
venv — kein sudo, kein System-ROCm. `build-engine.py` ruft `setup.build_engine_hip()`
direkt auf (analog zum offiziellen Dockerfile für CUDA). **podman 4.9.3 kann keine
Heredocs im Containerfile** — deshalb liegt das Skript als Datei im Kontext.

**`entrypoint.sh`** übersetzt Env-Variablen in setup.py-Flags, ruft beim ersten Start
den Setup-Durchlauf und danach `exec setup.py --port …` (Server wird PID 1, damit
SIGTERM ankommt). Der PLE-I/O-Patch am Ende ist selbstheilend und idempotent.

**Geteilte GPU mit `~/podman/llamacpp`.** Beide Dienste wollen dieselbe VRAM — immer
nur einen gleichzeitig starten. Ports: Strata 8090, llama-server 8080, Embed 8081.

**Anbindung an OpenCode** (`~/.config/opencode/opencode.jsonc`, Commits `fbac9e3`, `50892e7`):

- **Standard-Modell** ist `"model": "strata/qwen3.8-flash-next-iq3_s"` — ohne `--model` läuft
  Strata. In der Lade-Reihenfolge schlägt dieser Key die zuletzt benutzte Auswahl.
- Provider `strata` → `http://127.0.0.1:8090/v1`, Modell-ID **`qwen3.8-flash-next-iq3_s`**
  (was `/v1/models` meldet; Strata akzeptiert beliebige Namen, die echte ID ist aber sauberer).
- `modalities.input` ist **explizit** auf `["text","image"]` gesetzt. Ohne Angabe entsteht aus
  einem Custom-Provider `capabilities.input = []`; die Bildanhang-Pfade hängen dann am
  Capability-Default statt an einer Aussage. Nach der Änderung prüfen:
  `opencode debug config` → `providers.strata.models…capabilities`.
- API-Key kommt aus **`~/.config/opencode/strata.key`** per `{file:…}` — nicht in die
  Config, die ist versioniert. Die Datei enthält den Key **ohne abschließenden Newline**;
  ein Newline landet im `Authorization`-Header und ergibt 401.
- Varianten `none`/`low`/`medium`/`high`. Strata mappt `high` **und** `xhigh` beide auf
  `xhigh` (`serve/frontend.py:134`); unbekannte Werte sind 400, kein stiller Fallback.
- Aus dem llama.cpp-Provider ist `qwen3.8_flash_next` entfernt — in `models.ini` bleibt
  der Eintrag, der llama.cpp-Server kann das Modell also weiterhin laden.
- Config-Änderungen braucht **OpenCode-Neustart** (`opencode service restart`). Verifiziert: ein
  um 09:23 gestarteter Service hat eine später geänderte Config ignoriert und weiter das alte
  Modell benutzt. `opencode debug config` **liest die Dateien direkt** und zeigt die neue Config
  auch dann — als Beweis für den laufenden Service taugt es nicht. Gegenprobe ohne Neustart:
  `opencode run --standalone` startet einen frischen Process mit frischer Config.

---

## Dokumentation

| Datei | Inhalt |
|---|---|
| `README.md` | Anleitung für den menschlichen Nutzer: Einrichtung, Betrieb, API, Fehlerbild |
| `docs/PLAN.md` | Plan, Architektur-Entscheidungen, ecryptfs-Befund, Kontext-Budget |
| `docs/PERFORMANCE.md` | Messwerte, Kontextmaximum, Vergleich zu llama.cpp |
| `docs/COMPARISON-27B.md` | Head-to-Head Flash-Next vs. 27B |
| `docs/VISION.md` | Bild-Token-Messung (300 vs. 500) |