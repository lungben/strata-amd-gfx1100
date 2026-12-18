# AGENTS.md — Strata (Qwen3.8-Flash-Next) auf Podman

Strata 0.2.34 (Tag-Pin) als Podman-Dienst: Qwen3.8-Flash-Next **IQ3_S**, 262144 Kontext
mit KV-Streaming, int8-KV, MTP, Vision per CPU-Encoder. Port **8090**.
AMD RX 7900 XTX (gfx1100) über HIP.

## Befehle

```bash
podman compose build                      # Erstbuild ~5 min (10 GB ROCm + Engine-Compile);
                                          # Rebuilds mit Cache Sekunden. Log: build.log
                                          # Bild 7,18 GB (der ROCm-Testkram wird in derselben
                                          # RUN weggenommen, Falle 24). Wer die RUN mit dem
                                          # Engine-Bau aendert, zahlt ROCm-Rad + Engine-Compile
                                          # neu - genau das war am 2026-12-05 der Fall.
podman compose up -d                      # Alltag. Nach Image-Neubau: --force-recreate, siehe unten
podman logs -f strata-iq3s
podman compose stop

# Konfiguration ändern: REINSTALL=1 in .env setzen, up -d, dann REINSTALL=0
# Engine-Flags ändern: ENGINE_ARGS in .env setzen (siehe Fallen 9), up -d
# Fuer diese Kiste neu kalibrieren: CALIBRATE=1 in .env, up -d --force-recreate
# (15-30 min, Dienst nicht erreichbar), danach CALIBRATE=0 und up -d. Siehe Falle 11
# Nach Systemstart (Desktop): ./start.sh = down + up + Health-Wait; ./start.sh --down = nur Cleanup
# Stoppen + RAM/VRAM freigeben: ./stop.sh (down + Anzeige verfuegbarer RAM; Locale-Falle:
# RAM-Werte aus /proc/meminfo holen, free heisst auf deutsch nicht "Mem:")
# Werte im laufenden Container prüfen:
python3 -c "import json;print(json.load(open('/var/lib/strata-data/config/strata-iq3_s.json')))"

# Zweiter Dienst Qwen4-35B-A3B (Port 8091, eigenes Volume, immer nur EINS auf der Karte):
./use-model.sh q4                      # stoppt Flash-Next, fährt Qwen4 hoch, wartet /health
./use-model.sh iq3s                    # zurück zur Produktion (der Assistent hängt an 8090)
./tests/q4-install.sh                  # nur installieren (Engine, trunk40, Pack, MTP) - ohne GPU-Load,
                                       # Produktion läuft dabei weiter (SETUP_ONLY=1)
podman compose -p strata-q4 --env-file .env.q4 -f compose.q4.yaml logs -f strata-q4
podman compose -p strata-q4 --env-file .env.q4 -f compose.q4.yaml up -d --force-recreate
                                       # ohne -p und --env-file interpoliert podman-compose die
                                       # Produktions-.env (deren ENGINE_ARGS sind fuer Qwen4 falsch)

# Platz im Podman-Speicher (Storage-Verzeichnis war vor dem Aufraeumen 66 GB):
du -sh ~/.local/share/containers/storage
podman images -f dangling=true                # hängende Bilder eines Neubaus: loeschen bringt
                                              # fast nichts, die Ebenen sind geteilt (12,4 GB virtual)
podman rmi ghcr.io/ggml-org/llama.cpp:full-rocm   # am 2026-12-05 geloescht (25,7 GB): das Bild nutzt
                                              # weder docker-compose.yml noch docker-compose-vulkan.yml
                                              # (beide server-rocm / server-vulkan), und kein Container
                                              # darauf zeigte. Vor dem Loeschen immer beide pruefen:
                                              #   for c in $(podman ps -a --format '{{.Names}}'); do
                                              #     podman inspect $c --format '{{.Image}}'; done
                                              #   grep -rn "full-rocm" ~/podman/llamacpp
podman rmi localhost/strata:<alter-tag>       # der echte Platz sitzt in den MARKIERTEN Alt-Bildern
                                              # (eigene venv-/Engine-Ebenen): 0.2.1-ab + amd-gfx1100-0145
                                              # entfernt am 2026-11-06 = 66 -> 42 GB. Am 2026-12-05
                                              # weiter aufgeraeumt: q4-test (12,6 GB) und das Doppel-Tag
                                              # new-0222 geloescht.
                                              # Stand 2026-12-05 abends: es gibt KEINEN lokalen
                                              # Rollback-Anker mehr. 0.2.22-ab (eb0f8f7df042) und das
                                              # fuer den Schnitt gesetzte 0.2.28-ab (10ea006cff09) sind
                                              # weg, ebenso llama.cpp:server-rocm (e7b7f6789957) - die
                                              # beiden letzten nicht von dieser Session geloescht
                                              # (Nachweis: um 20:03 noch in `podman images`, danach weg,
                                              # auch als Bild-ID nicht mehr vorhanden; NVMe +17 GB).
                                              # Rollback auf ein aelteres Strata-Release heisst jetzt:
                                              # `STRATA_REF=v0.2.22 podman compose build` (Engine-Compile
                                              # neu, ~5-10 min). llama.cpp zieht server-rocm beim
                                              # naechsten Start selbst neu (23 GB).
                                              # Nie `podman system reset` - wirft alles weg (Falle 17)
```

**Git-Standorte (Stand 2026-12-18).** Drei Remotes: `origin` = `https://github.com/lungben/strata-amd-gfx1100`
(oeffentlich, MIT), `github` = dieselbe Repo per SSH, `local` = `lungwitz@synology:/volume1/public/git/strata`.
**Push auf GitHub ist von dieser Kiste nicht moeglich** — die SSH-Key-Kombination aus `~/.ssh/config`
 gehoert nur der Synology, der Schluessel (`~/.ssh/id_ed25519.pub`) ist bei GitHub nicht registriert,
und es gibt weder Credential-Helfer noch Token noch `gh`. Nach dem Registrieren des Keys:
`git push github main`.
Die **NAS hat eine andere Geschichte** als `main`: der Umbau fuer die Oeffentlichkeit (LAN-IPs durch
Platzhalter, MIT-Lizenz, Commit `22ad023`) hat einen neuen Stamm erzeugt, deshalb ist dort ein
Fast-forward nicht moeglich. Am 18.12. mit `--force` ueberschrieben; die alte Vorgeschichte liegt auf
der NAS als Tag **`vor-umbau-2026-12-18`** (= `a92333a`) weiter bereit, zusaetzlich der alte Zweig
`strata0.2` (`4e581fa`). Von Hand nachpruefen: `git ls-remote local`.

**Platte aufgeraeumt am 2026-12-05 (vorher 70 GiB frei, am Abend 166 GiB, 86 % belegt).**
Davon gehen auf diese Session zurück: Qwen4-Cache bei llama.cpp (35 GB), `llama.cpp:full-rocm`
(25,7 GB), MTP-Quellmaterial (5,7 GB), Handbau-Reste (1,1 GB), `q4-test`-Bild (12,6 GB) und das
Doppel-Tag `new-0222`. Die restlichen ~17 GB fielen beim Verschwinden von `0.2.22-ab` und
`server-rocm`, das **nicht** von dieser Session ausgelöst wurde (siehe Anker-Notiz oben).
Geloescht — `q4-test`-Bild
(12,6 GB) und Doppel-Tag `new-0222`, die Handbau-Reste des Qwen4-Versuchs (`q4-test/packs` 782 MB,
`q4-test/mtp` 281 MB, nirgends gemountet), `llama.cpp:full-rocm` (25,7 GB, siehe oben) und das
MTP-Quellmaterial `/var/lib/strata-data/mtp/{tensors,mtp-q2_0.gguf,*-inventory*,mtp-manifest.json}`
(5,7 GB). **`mtp/rt` ist geblieben** — das braucht die Engine. Ein spaeterer `REINSTALL=1` laedt die
MTP-Tensoren neu (upstreams `tools/mtp_fetch.py` prueft gegen gepinnte Hashes) und baut `rt` erneut.

**Aufgeraeumt am 2026-12-18 (Update-Tag):** altes Bild `3e62af86f827` (0.2.28) geloescht —
**echte ~7 GB**, weil der Neubau auch venv/ROCm/Engine neu gebaut hat (Falle 24). Dazu die
sechs haengenden Zwischen-Ebenen des neuen Builds (`podman rmi 1f15541e9dd2`) — die brachten
wie erwartet **nichts**, die Ebenen sind mit dem Bild geteilt. Im q4-Volume: die ungenutzte
alte Engine `0.1.74.1-…-hip-rx7900` geloescht (Netto nur **~126 MB**, die ROCm-Bibliotheken
der beiden Versionen waren hart verlinkt — `du` schrieb sie vorher der ersten Version zu),
der DFlash2-Pack (222 MB) nach dem Test, und der Handbau-Bestand vom 4.12. unter
`/var/lib/strata-data/q4-test/` (`driver.sh`, `mtp_probe*.sh`, `log/`, `out/`, `config/`,
`entrypoint/`, `profiles/`) — dort liegen jetzt nur noch `models/` (in Gebrauch) und
`README-NICHT-LOESCHEN.txt`. Stand: **303 GB frei**.

**Qwen4-Shards jetzt nur noch einmal (2026-12-05):** die Shards lagen byte-identisch zweimal auf der
Platte (per `cmp` geprueft) — hier unter `/var/lib/strata-data/q4-test/models/` (ext4, im Gebrauch von
Strata) und im llama.cpp-HF-Cache `~/podman/llamacpp/models/models--unsloth--Qwen4-35B-A3B-GGUF/`
(35 GB, gebraucht ueber `LLAMA_CACHE=/models` von den Presets `qwen4_35b` / `qwen4_35b_1m`).
**Hardlinks waren nicht moeglich:** `/home/benjamin` ist ecryptfs, `/var/lib/strata-data` ist ext4 —
`ln` meldet „Ungueltiger Link ueber Gerategrenzen hinweg", obwohl beides auf derselben NVMe liegt.
Entschieden: die **llama.cpp-Kopie ist geloescht** (inkl. `mmproj-BF16.gguf`, 0,8 GB). llama.cpp kann
Qwen4 damit nicht mehr laden — die Presets stehen dort weiter als Messdokumentation, ein Start versucht
neu zu laden; zurueckzuholen mit `~/podman/llamacpp/models/pre-download-qwen4-35b.sh`. In den
llama.cpp-Dateien (`models/models.ini`, `AGENTS.md`) ist das vermerkt.

Alle Mess-/Testskripte brauchen den Key in der Umgebung — sie lesen `STRATA_API_KEY`
oder `API_KEY`, **nicht** die `.env`:

```bash
export API_KEY=$(grep '^API_KEY=' .env | cut -d= -f2)
python3 tests/perf.py http://127.0.0.1:8090 strata 65536 400  # Prefill/Decode getrennt
python3 tests/bench-context.py                                # Kontext-Skalierung, 3 Runden, Median.
                                                                # OHNE Argumente laeuft das Skript die
                                                                # Defaultstufen 1k/32k/64k/128k — fuer die
                                                                # Vergleichsstufen der Doku ausdruecklich:
                                                                # ... http://127.0.0.1:8090 strata 400 1024 49152 94208 117760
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

**Live-Decode seit 0.2.22 ist schneller als die A/B-Tabellen von damals:** im Normalbetrieb
(OpenCode-Session, überwiegend warmer Prompt-Cache) stehen 68–114 tok/s in den `done:`-Zeilen,
`tok_s_mean` 77,9 — die tabellierten 60–65 stammen vom kalten A/B am Update-Tag. Nicht
verwechseln: Prefix-Reuse und kurze Antworten heben den Live-Wert, ein kalter Vergleich bleibt
die einzige belastbare Grundlage für Flag-Entscheidungen.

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
zurück, nur wenn die Image-Datei jünger ist (vier Fälle durchgetestet). **Das rettet nur einen
Neustart desselben Containers** (`stop`/`start`, `restart`): die Datei liegt im beschreibbaren
Layer genau dieses Containers, ein Recreate (`up -d`, `rm` + `run`) wirft den Layer weg und mit
ihm die Änderung. Jede Änderung wirkt ohnehin erst ab dem nächsten Modell-Start. Von Hand gesetzte Keys überleben einen Setup-Lauf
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

**10. `settings.json` liegt im Volume — aber über `XDG_CONFIG_HOME`, nicht über `~`.**
Das Image setzt `XDG_CONFIG_HOME=/data/.config`, also landet
`<Datenverzeichnis>/.config/strata/settings.json` von selbst auf der NVMe. Ein Mount auf
`/root/.config/strata` (wie hier zuerst angenommen, weil `HOME=/root`) ist überflüssig und
wurde wieder entfernt. Inhalt: `data_dir`, `installs`, und `calibration` mit den gemessenen
Werten pro Hardware-Schlüssel (`setup.py:4170`). Beim `REINSTALL=1` holt
`setup_calibration()` (`setup.py:4187`) sie in die neu geschriebene Config zurück.

**11. `--calibrate` braucht den Config-Symlink — sonst installiert es ein zweites Modell.**
`setup.py --calibrate` sucht Installationen über `installed_configs()`, das
`/opt/strata/strata-*.json` durchsucht. Den Symlink dorthin legt erst `entrypoint.sh` an.
Ohne ihn (Wegwerf-Container mit `--entrypoint …/python setup.py --calibrate --no-start --yes`)
fällt `setup.py` in den kompletten Setup-Durchlauf und nimmt mit `--yes` die Empfehlungen:
gemessen am 2026-10-11 — 47 GB IQ3_XXS geladen, Pack gebaut, `run-iq3_xxs.sh` geschrieben,
**keine** Messung. Richtig: `CALIBRATE=1` in `.env`, dann läuft die Messung im normalen
Container zwischen `ENGINE_ARGS` und dem Server-Start.

Die Messung schreibt an zwei Orte, und nur einer ist dauerhaft: `settings.json` ins Volume
(Falle **10**), die `args` der Config aber mit `write_config()` (Temp + rename,
`setup.py:4186`) — das ersetzt den Symlink durch eine echte Datei im **Image-Layer dieses
Containers**. Die Config-Rettung von `entrypoint.sh` läuft vor der Messung und greift hier
nicht; ein Recreate wirft die Werte weg (genau so verloren: pcie-frac 0,35 / spec-min-p 0,70 /
adapt-* nach dem zweiten Recreate). `entrypoint.sh` kopiert die Config deshalb direkt nach der
Messung zurück ins Volume, und die Werte stehen zusätzlich in `ENGINE_ARGS`.

**12. Die Engine-Hilfe steht auf STDERR, und sie ist nicht vollständig.**
`strata --help` schreibt 0 Zeilen nach stdout und 241 nach stderr. Die
`ENGINE_ARGS`-Prüfung (Falle **9**) las nur stdout → `known` war leer, die Prüfung ein
Blindgänger, Tippfehler wären durchgerutscht. Außerdem fehlen in der Hilfe Flags, die die
Engine sehr wohl annimmt: `--pcie-frac`, `--adapt-every`, `--adapt-swaps`, `--adapt-decay`
(stammen aus der Kalibrierung). Erlaubt sind deshalb: Hilfe (stdout **und** stderr) ∪ Flags
aus dem `calibration`-Eintrag von settings.json ∪ Flags, die bereits in `args` stehen.

**13. Der Router-DNS blockiert das PyPI-CDN — und `podman compose build` meldet einen
Erfolg, der keiner ist.** Gemessen am 2026-10-18: der Router-DNS lieferte
für `files.pythonhosted.org` die Fake-Antwort `0.0.0.0`/`::` (Adblock-Liste) → pip bricht mit
Connection refused, waehrend GitHub laeuft. `podman compose build` gab trotzdem **Exit 0**
(`BUILD_OK`), obwohl buildah mit `Error: building at STEP 8` abbrach — Nachweis ist immer die
Bild-ID (Falle **1**). podman-compose 1.0.6 reicht `extra_hosts` **nicht** an den Build durch.
Helfen: Allow-List im Router (hier gemacht) oder manuell mit sauberem Exit-Code:
`podman build -f Containerfile --build-arg STRATA_REF=… --build-arg GFX_ARCH=gfx1100 --dns 1.1.1.1 --dns 8.8.8.8 -t localhost/strata:amd-gfx1100 .`
danach `up -d --force-recreate`.

**14. Ein GPU-Hang nimmt den Desktop mit — und sieht aus wie ein Systemabsturz.**
Gemessen am 2026-10-20, 16:34:08: `ring gfx_0.0.0 timeout` → `MES failed to respond to
msg=RESET` → `failed to halt cp gfx` → `GPU reset begin!` → `MODE1 reset` →
**`VRAM is lost due to GPU reset!`** → `device wedged, but recovered through reset`. Das
war **kein** Kernel-Panic, kein OOM, kein Thermal-/MCE-Eintrag, kein VRAM-Allokationsfehler —
der Rechner lief danach weiter (Benchmarks und Tool-Aufrufe gingen durch). Kaputt war nur Xorg:
mit dem VRAM verliert der Desktop seinen Framebuffer, das Bild steht, und man schaltet hart
aus (hier 6 min später, `Power key pressed short.`). Die Engine starb mit
`verify: launch: unspecified launch failure` und der Server startete sie selbst neu.

Einordnung: Der Kernel nennt als Verursacher-Queue `Process Xorg pid … thread Xorg:cs0` — das
ist **nur die Queue, deren Fence zuerst ablief**; bei totem MES steht die ganze GPU. Der Hang
lag zeitlich im **Decode/MTP-Pfad** (60k-Kontext, `--spec 4`), nicht im Prefill — der
122k-Bench davor lief sauber durch. Erster Vorfall in den aufgezeichneten Boots, also kein
Muster. Solange Monitore an der Karte haengen, gilt: `VRAM_RESERVE_MIB` **nicht** senken
(schuetzt nur den Compositor, nicht die Session). Entkoppeln geht nur, wenn der Desktop
komplett auf der iGPU laeuft (`card2`, Ausgaenge `DP-4/5/6`, `HDMI-A-2`).

Nachschauen (Label des vorigen Boots, `--list-boots`):
`journalctl -b -1 -k | grep -E "ring gfx_0\.0\.0 timeout|GPU reset|wedged"` und
`journalctl -b -1 | grep -aE "engine had stopped|verify:|Power key"`.

**15. DRM-Connector-Namen sind kartenuebergreifend global — und `video=…:e` baut Geister.**
Die iGPU-Ausgaenge heissen nicht `DP-2`, sondern zaehlen hinter der diskreten Karte weiter:
hier `card1` = `DP-1/2/3` + `HDMI-A-1`, `card2` (iGPU) = **`DP-4/5/6`** + `HDMI-A-2`.
Ein umgesteckter Monitor braucht deshalb neue Namen in `drm.edid_firmware=` **und**
`video=` (kommagetrennte Paare sind erlaubt, mehrere `video=` ebenso). Beide Monitore melden
hier uebrigens `edid=0B`, die 256-Byte-EDID aus `/lib/firmware/edid/XB270HU.bin` liegt im
initramfs — nach Aenderungen `update-grub` **und** `update-initramfs -u`.

Die Falle: ein `video=DP-2:e` auf einem **leeren** Ausgang plus injizierter EDID laesst X dort
einen angeschlossenen Bildschirm sehen (hier 2560x1440, 598x336 mm) — in Cinnamon erscheint
der Monitor doppelt, der Desktop reicht bis 8960 px, und der Mauszeiger verschwindet in einen
Bereich ohne Bild. Sofortfix ohne Reboot: `xrandr --output DisplayPort-1 --off`; dauerhaft
den Eintrag fuer den nicht mehr benutzten Ausgang aus der Cmdline nehmen.

**16. `ulimits: memlock` in podman ist BYTES — und der User-Manager deckelt bei ~7,75 GiB.**
crun liest den Wert als Byte, nicht als kB (`ulimit -l` zeigt dagegen kB). Ein `memlock: -1`
scheitert, sobald die harte Grenze der Session endlich ist: hier `Max locked memory
8319877120` (≈7,75 GiB, vom systemd-User-Manager geerbt; rootlos kann der Container sie
nicht anheben). Symptom: Container startet nicht, `Exited (139)`, im Journal
`crun: setrlimit 'RLIMIT_MEMLOCK': Operation not permitted: OCI permission denied`.
Aktuell gesetzt: **6000000000 B** (5,59 GiB, unter der Grenze). Die Engine pinnt trotzdem
fehlerfrei — `cap_add: IPC_LOCK` umgeht die Grenze.

**17. Nach einem Hart-Aus bleibt ein Container-Leichnam in podmans Storage.**
`podman ps -a` zeigt nichts, `podman inspect <id>` sagt „no such object", aber
`podman run --name=…` meldet „name already in use" und `podman compose up -d` scheitert mit
`no container with name or ID`. Dazu bleibt ein Overlay-Rest
(`~/.local/share/containers/storage/overlay/<id>/merged`, „directory not empty"), der ein
`podman rm -f` blockiert. Fix: Rest-Verzeichnis löschen, dann
`podman create --replace --name=<name> <irgendein-image> true` (ersetzt den DB-Eintrag),
Test-Container entfernen, `podman compose up -d`. `podman system migrate` half **nicht**.
**Nicht** `podman system reset` nehmen — das wirft alle Images weg (Strata-Image 12,3 GB).

**18. Setup lässt KV-Streaming auf 64 GB nie an — und `KV_STREAMING=on` schreibt den
falschen Wert.** `kv_streaming_wanted()` (`setup.py:5823`) verlangt
`ram >= MODELS[model]["ram_gb"] + kv + 1`; für IQ3_S steht dort `ram_gb: 62`, der PC hat
62 → bei 131072 sind es 64,8 und bei 262144 66,6, also immer abgelehnt. Im Setup-Log
steht nur die Zeile `KV streaming off: it needs ~3.6 GB of RAM beside the ~62 GB IQ3_S
uses …`. Das Flag gehört deshalb in `ENGINE_ARGS` (Fallen 1 und 9). `KV_STREAMING=on`
in `.env` wird von `entrypoint.sh` zwar als `--kv-streaming on` an setup.py
durchgereicht, schreibt aber das Setup-Default `--kv-resident 32768`, nicht den
gewünschten Wert — das ENGINE_ARGS-Flag gewinnt zwar (entrypoint entfernt gleiche Flags
zuerst), ist aber verwirrend. Nachweis, dass Streaming wirklich aktiv ist: es gibt dafür
**keine** Logzeile; sichtbar ist es an der Expert-Cache-Größe beim Start
(`filling the GPU's expert cache (7075 experts, 13.42 GiB of VRAM)` bei 262144 —
ohne Flag wären es 6152/11,68 GiB) und an `MemAvailable`, das um die KV-Größe sinkt.
Der Marker-Wert ist Versionsabhängig (0.2.11: 7001/13,28 GiB, 0.2.6: 7133/13,53 GiB) —
die Größenordnung entscheidet, nicht die exakte Zahl.
**Nachtrag 2026-11-06 (0.2.11):** Die RAM-Regel ist gelockert — `kv_streaming_need_gb()`
(`setup.py:6432`) nimmt jetzt das Minimum aus `ram_gb + kv + 1` (66,6) und
`arena_gb + 10 + kv` (**63,9**); der PC meldet 65,0 GB, die Hürde ist also **erfüllt**.
`setup.py` schreibt dann aber hartkodiert `--kv-resident 32768` (`setup.py:11032`), nicht
131072 — ENGINE_ARGS bleibt also Pflicht und gewinnt auch (entrypoint entfernt gleiche
Flags zuerst). Neu ist nur, dass der Setup-Lauf das Flag überhaupt setzt; Verwirrung
zwischen `KV_STREAMING=on` und ENGINE_ARGS bleibt.

**19. OpenCode Compaktiert bei `limit.context`, nicht bei dem, was der Server kann.**
`~/.config/opencode/opencode.jsonc` → `providers.strata.models…limit.context` war auf
131072 gesetzt, während der Server schon 262144 meldete (`/health` →
`max_context`). Solange der Wert kleiner ist, merkt der Nutzer von einer höheren
Server-Kontextlänge nichts. **Ist jetzt auf 262144 gesetzt.** Nach der Änderung:
OpenCode-Neustart (`opencode service restart`), `opencode debug config` liest nur die
Datei, nicht den laufenden Service. Tückisch: der OpenCode-Dienst läuft auf diesem
Modell — der Neustart wirft auch die eigene Session, also nicht mitten in einer Aufgabe
machen.

**20. Temperatur 0 ist hier nicht reproduzierbar — Antwortvergleiche taugen nicht als Messgröße.**
Gemessen 2026-11-06: dieselbe Anfrage (`temperature: 0`, Greedy, 220 Tokens) liefert **im
selben Start** bei beiden Wiederholungen unterschiedlichen Text, nach einem Recreate ebenfalls.
Drei feste Prompts, als Hashes verglichen — alle vergleichen unterschiedlich. Der Effekt ist
**drafter- und versionsunabhängig**; ein DFlash2-Test lief zuerst fälschlich als „der Drafter
ändert den Text" durch dasselbe Rauschen. Ungeprüfte Hypothese: die Cache-Anpassung aus der
Kalibrierung (`--adapt-every 1 --adapt-swaps 80`) setzt ständig Experten zwischen RAM und VRAM
um, und upstreams dünne Blockauswahl in der Attention sitzt auf hauchdünnen Abständen
(< 1e-3 bei 75–93 % der Queries, Known problems 0.2.11). **Praktische Folge:** kein
„byte-identical"-Vergleich zwischen Versionen oder Flags — verglichen wird über Tempo
(A/B, mehrere Läufe), und Aussagen aus den Release-Notes über Bit-Identität gelten für diese
Maschine nicht. Wer doch Reproduzierbarkeit braucht, nimmt `--adapt-every`/`--adapt-swaps`
zunächst aus ENGINE_ARGS und prüft, ob es ruhig wird.

**Nachtrag 2026-12-18 (0.2.34): upstream nennt jetzt selbst die Ursache — und der
dafür gedachte Schalter ist bei uns unbenutzbar.** 0.2.34 schreibt zu
`STRATA_REPEATABLE=1`: ohne ihn laeuft „ein Experte, der nicht auf der Karte liegt, je nach
freiem RAM auf CPU oder GPU, so the words can change from run to run". Das ist die
bestaetigte Erklaerung und ersetzt die `adapt-*`-Vermutung oben. Nachgemessen mit
**`tests/repro-check.py`** (3x dieselbe greedy-Anfrage, Hash von Antwort **und** Denkblock):
0.2.28 zweigt der Denkblock bei Zeichen 164 / 51 ab, 0.2.34 bei 164 / 172, **mit
`STRATA_REPEATABLE=1` weiterhin bei 164** — der Schalter bringt hier also nichts, kostet
aber den Decode: 400 Token nach 49k-Prompt **6,4 tok/s statt 55,9**, repro-Läufe 10 tok/s
statt 55–84. Bei ~5 GiB freiem RAM pinnt er die Experten und laesst sie staendig umziehen
(#2065-Muster). `STRATA_REPEATABLE=0` steht deshalb ausdruecklich in `.env`. Nachtrag zur
Messmethodik: bei denkenden Modellen sitzt die Antwort in `message.content`, der Denkblock
in `message.reasoning_content`; ein leerer `content` mit `finish_reason=length` heisst nur,
dass `max_tokens` komplett im Denkblock draufgegangen ist.

---

**21. `VRAM_RESERVE_MIB` aus der `.env` ist ein Blindgänger — setup.py merkt sich seinen eigenen Wert.**
Der Flag steckt als `user_args` in der Config (`["--vram-reserve-mib","3072"]`), und setup.py
schreibt ihn bei **jedem** Start und jedem Setup-Lauf zurück („the person's own value: kept by
every later setup run and start", `setup.py:7577`). Nachgemessen 2026-11-06: `--vram-reserve-mib
2048` in ENGINE_ARGS → die Config zeigte 2048, die **Engine lief mit 3072**; `VRAM_RESERVE_MIB=2048`
in der `.env` ohne `REINSTALL=1` → ebenfalls 3072 (der Wert erreicht setup.py nur im Setup-Zweig,
`entrypoint.sh:48`). Auch `compose.yaml` hatte den Wert hartkodiert, war aus der `.env` also gar
nicht erreichbar. Jetzt: `compose.yaml` referenziert `${VRAM_RESERVE_MIB:-3072}` (Recreate-Trigger,
Falle 1) und entrypoint.sh setzt **args + user_args + args_written** der Config bei jedem Start.
Wer den Wert testet, prüfe immer die Engine-argv, nicht die Config:
`podman exec strata-iq3s bash -lc 'tr "\0" " " < /proc/$(pgrep -f "engine/strata --" | head -1)/cmdline'`.

**Was die Rücklage kostet (gemessen 2026-11-06, 92k/115k, `ROUNDS=2`):**

| Rücklage | Expert-Cache | Trefferquote | Prefill 92k / 115k | Decode | freier VRAM nach dem Bench |
|---|---|---|---|---|---|
| **3072** (drin) | 6940–6972 / 13,2 GiB | 94,5–94,8 % | 1397–1404 / 4562–4569 | 61–63 | 2185 MiB |
| 2048 | 7502 / 14,2 GiB | 95,3–96,1 % | 1381–1387 / 4507 | 61–62 | 769 MiB |
| 1536 | 7767 / 14,7 GiB (+12 %) | 96,0–96,2 % | 1377 / 4529 | 61–62 | 344 MiB |

Senken holt **+12 % Experten und +1,4 Prozentpunkte Trefferquote, aber kein Tempo** — die Karte ist
power-limitiert (323/327 W) und der Prefill in dieser Größenordnung nicht experten-limitiert.
Grundpegel der dGPU im gestoppten Zustand (X + ein Monitor): **949 MiB**. Bei 1536 bleiben nach
einem Bench nur 344 MiB frei — unter dem X-Bedarf, genau der Bereich von #2065 (Auslagern nach RAM,
Decode auf wenige tok/s) und Falle 14. **3072 bleibt.**

**22. Der eigene OpenCode-Dienst misst in jedem GPU-Fenster mit — ein A/B braucht ein fenster
ohne eigene Turns.**
Jede eigene Antwort ist eine Anfrage an dasselbe Modell: im Engine-Log standen beim
0.2.28-A/B Prompts mit 85.000 bis 205.000 Tokens von mir selbst. Die erste Messung
berichtete Prefill 606/s und Decode 3,7 t/s — **Warteschlangenzeit hinter meinen Turns**,
nicht Engine-Leistung (dieselbe Engine lieferte in denselbe Minuten 3.200/s und 75 t/s).
Ein Messlauf muss also detachiert gestartet werden (`setsid nohup`), und danach darf **keine
eigene Anfrage** mehr folgen — auch keine „Status?"-Nachricht mitten im Fenster. Nachweis im
Nachhinein: die Prompt-Größen im Engine-Log (der Bench liest ~Stufengroesse, eigene Anfragen
liegen weit daneben). `tests/ab-image.sh` filtert deshalb nach Prompt-Größe (Stufe ±25 %) und
Output (300-430 Tokens) und meldet die Zahl der nicht zugeordneten Zeilen.

**23. Armenlisten mit `sed 's/||/\n/g'` sind ein Blindgänger, wenn die Liste einfache `|`
trennt.** Der erste Arm verschluckt die ganze Zeile (`snapshot=cfg-new.json|O1|…`), die
übrigen Arme laufen nie — der Lauf sieht komplett aus und enthält nur einen Arm. Zerlegen mit
`read -ra` und drei Feldern pro Zeile, und die Armenliste **vor** dem Messlauf trocken ausgeben.

**24. `rm -rf` in einer eigenen RUN-Ebene macht ein Bild nicht kleiner.** Aufraeumen des
ROCm-Testkrams (4,8 GB in `_rocm_sdk_devel`) als RUN *nach* dem ROCm-Install: das Bild meldet
weiter 12,2 GB, und das Löschen des Alt-Bildes gab nichts frei — die schwere Ebene bleibt,
darüber liegen nur Whiteouts. Nachweis: `df` unveraendert, und die Overlay-Ebene
`~/.local/share/containers/storage/overlay/<id>/diff/...` mit den 8,2 GB lag weiter da.
Richtig: der `rm` muss **in derselben RUN** wie die Installation stehen (im Containerfile jetzt
an `build-engine.py` haengend), dann landen die Dateien gar nicht in einer Ebene. Preis: die
Ebene ist damit veraendert, der Build installiert ROCm neu (~10 GB Rad) und compiliert die Engine
erneut (gemessen 5 min, `podman compose build`, Cache fuer alles davor erhalten).
**Nachweis, dass es so funktioniert:** Bild `3e62af86f827` meldet **7,18 GB statt 12,2 GB**, im
Container `_rocm_sdk_devel` 3,5 GB, Engine 0.1.75.0, `ldd` 0 fehlende Bibliotheken, `hipcc` +
`lib/llvm` + `include/` vorhanden; NVMe 166 -> **171 GiB frei** (+4,6 GiB).
**Die Regel gilt fuer JEDE spaetere RUN, nicht nur fuer den ROCm-Schnitt.** Nach demselben
Muster war auch das Wegwerfen des Build-Baums (`terminal/build-hip`, `build-vision*`) eine eigene
RUN unter dem Engine-Bau: die Build-Ebene misst 6,35 GB, jene Aufräum-RUN nur **3,58 kB** — lauter
Whiteouts. Nachgemessen in der Zwischen-Ebene (`podman images -a`, dann `podman run --rm --entrypoint
bash <zwischen-id> du -sh ...`): `build-hip` 137 MB + `build-vision` 2,8 MB, `/root/.cache` gab es
gar nicht (`PIP_NO_CACHE_DIR=1`). Beide `rm` stecken jetzt in der Bau-RUN; der Gewinn von ~140 MB
fällt erst beim nächsten Build an (dafür wurde am 2026-12-05 bewusst NICHT neu gebaut — 140 MB gegen
10 GB ROCm-Nachbezug plus Engine-Compile).
Zwei Nebenbefunde: `du -sh ~/.local/share/containers/storage` ohne root **unterschreibt**
(13 GB statt 50 GB, etliche Overlay-Verzeichnisse sind für den Nutzer nicht lesbar) — `df` oder
`du` mit root benutzen. Und: das Bild im laufenden Container ist nicht das, was das Tag anzeigt
(Falle 1), auch das blockiert das Löschen einer Ebene.

---

**25. Seit 0.2.34 ist `DRAFTING=mtp` in der `.env` die einzige Bremse gegen DFlash2 — und der Entrypoint loggt nichts, wenn sie already holds.**
`strata_control/drafting.py`: `auto` nimmt DFlash2 auf **jedem** Backend mit DFlash2-Code
(`DFLASH2_BACKENDS = cuda, hip, metal, sycl`), sobald das Modell Flash-Next heisst. gfx1100
steht bei upstream **nicht** in der getesteten Menge (`_TESTED` = gfx1151, gfx1201, sm_120/121,
arc_a), `AUTO_MTP` kennt nur gfx1201 — `auto` will DFlash2 also auch auf unserer Karte.
Zusätzlich verschiebt 0.2.34 den Drafter-Download zur **Installation** („Starting a model
never downloads"): ein `REINSTALL=1`-Setup-Lauf kann die 0,8 GB ungefragt holen, und dann
fallen `--mtp`, `--spec` und unser `--spec-min-p` weg (eine Anfrage gleichzeitig).
Ohne Pack im Volume bleibt Auto bei MTP (NOT_DOWNLOADED) — `/var/lib/strata-data/dflash2/`
existiert hier nicht, nachpruefbar. Der Entrypoint schreibt den Config-Key bei jedem Start,
**aber schweigt**, wenn er schon den richtigen Wert hat (`if cfg.get("drafting") == mode:
sys.exit(0)`) — eine fehlende `drafting gesetzt:`-Logzeile heisst also nicht „Schluessel
fehlt". Nachweis ist die Engine-argv: `--mtp /data/mtp/rt` da und kein `--draft dflash2`.

**26. `--kv-grow` an der RX 7900 auf Linux nicht setzen — upstream lässt es auf Linux bewusst bleiben.**
0.2.34 schaltet KV-Wachstum nur auf Windows-AMD-Karten und schreibt den Grund: „Linux keeps
the K/V allocated up front, **because an RX 7900 XT faulted in 5 of 30 starts there**". Der
hipMemAddressReserve-Startfehler aus 0.2.30 (R9700, jeder zweite Start mit `--kv-grow`) ist
gefixt, an der Linux-Regel ändert das nichts. Der Flag gehört deshalb **nicht** in
`ENGINE_ARGS` — er ist auch nie drin gewesen.

**27. Der gelernte Expert-Profil sitzt in der Engine-argv, die Config nennt weiter das ausgelieferte — Nachweis argv, nicht Config (verwandt mit Falle 21).**
Seit 0.2.34 (upstream #9638: „a learned expert profile was saved but never reused") tauscht
der Start beim Start das Leseprofil gegen das gelernte aus: Config `args` zeigen
`--expert-profile /opt/strata/terminal/data/expert-profile.bin`, die argv der laufenden Engine
`--expert-profile /data/packs/iq3_s/profile-learned.bin`. Wir setzen in `ENGINE_ARGS` nur
`--expert-profile-save`, das Austauschen macht der Start selbst. Fuer Messlaeufe heisst das:
ein **Bildervergleich seit 0.2.34 ist immer zugleich ein Vergleich „gelerntes gegen
ausgeliefertes Profil"** — welches lief, steht nur in
`tr "\0" " " < /proc/$(pgrep -f "engine/strata --serve"|head -1)/cmdline`.

---

**28. Der Qwen4-Dienst hält an seiner Volume-Component fest — ein Strata-Update bringt ihm nichts.**
Nach dem Sprung auf 0.2.34 läuft der q4-Dienst (GGUF **UD-Q4_K_XL**) unverändert auf
`/var/lib/strata-data/q4/components/shapes/q4_lite/engine/0.1.74.1-linux-x86_64-hip-rx7900`
(Nachweis: die Engine-argv des Containers zeigt genau diesen Pfad, nicht
`/opt/strata/terminal/engine`). Upstream nimmt `strata-q4-lite` zwar aus allen Paketen und
schiebt die **.strata-Stufen** (Compact/Balanced/Ultra) auf die main-Engine
(`strata models move-to-main`, `--check` sagt vorher, ob ein Config-File umzieht) — ein
**installierter GGUF-Bau bleibt aber, wo er ist**. Praktische Folgen:

* Die Qwen4-Tempo-Gewinne von 0.2.33/0.2.34 (RX 7900: Prompt ×1,15 … ×2,00, Schreiben
  +17 … +29 %) sind bei uns **nicht angekommen** — die q4-Engine ist 0.1.74.1, das Bild hat
  nur die Flash-Next-Engine 0.1.84 gebaut.
* Ein Update des Bildes ändert daran nichts. Die Component holen/updaten: der
  Engine-Schritt läuft im **Setup-Pfad** (`qwen4_engine_first` → `engine_step`), also
  `REINSTALL=1` in `.env.q4` + Neustart des q4-Dienstes (Falle 3: danach wieder auf 0).
  Das kann auch die Route neu entscheiden und trunk40/Pack neu vorbereiten — Messfenster
  mit stehender Flash-Next-Produktion ist dafür falsch, `use-model.sh` bzw.
  `tests/q4-bench.sh` (Trap) ist der richtige Rahmen.
* Von Hand die Component-Löschen ist der billigste Test NICHT: ohne Package im Volume und
  ohne Setup-Lauf startet der Dienst gar nicht erst.

**Nachtrag 2026-12-18 (Abend): der Setup-Pfad holt die neue Engine sehr wohl — 104 s.**
`REINSTALL=1` in `.env.q4` + `up -d --force-recreate` (Produktion runter) zieht
`strata-q4-lite-0.1.84-linux-x86_64-hip-rx7900` in dieselbe Shape-Component
(`shapes/q4_lite/engine/0.1.84-...`, 193 MB, eigene ROCm-Laufzeit, hipBLASLt 100200,
`vision: gpu` für gfx1100/01/02). Der Config-Key `exe` bleibt dabei
`component:strata-q4-lite` — **Nachweis ist wieder die argv**, nicht die Config. Die alte
0.1.74.1 (798 MB) bleibt außer Gebrauch im Volume liegen — **am Abend des 18.12. geloescht**
(Netto ~126 MB, die ROCm-Bibliotheken beider Versionen waren hart verlinkt). Ein q4-Rollback
heisst jetzt: Setup-Lauf (`REINSTALL=1`), der die Component wieder aus dem Feed holt. Derselbe Lauf meldet
„Updating the draft layer to Qwen's new version (about 1.7 GB to fetch, one time)" und holt
den MTP-Layer aus Qwens BF16-Checkpoint (ModelScope) neu — gemessen **+35 % Decode**
(78,2 → 105,3 t/s), Prefill unverändert. Details `docs/PERFORMANCE.md`, Abschnitt
„Qwen4 auf Engine 0.1.84 geholt".

**29. Ein Leiter-Arm, der `ENGINE_ARGS` überschreibt, verliert die Kalibrierung — und löscht sie am Ende aus der `.env`.**
`tests/q4-bench.sh` setzte für die Kontextstufen `ENGINE_ARGS=--max-context <ctx>` und
nahm damit alles andere raus; beim 2026-12-18-Lauf fuhren die Arme 524288 und 1048576
`--kv-resident 32768` und das uniforme `expert-profile-40x256.bin` statt
`--kv-resident 131072` plus gelerntem Profil (Nachweis: Engine-argv pro Arm). Der
Aufräum-Satz `sed -i '/^ENGINE_ARGS=.*max-context/d'` war auch der Grund, weshalb
`.env.q4` seine kalibrierte `ENGINE_ARGS`-Zeile nach dem Fenster vom 5.12. verloren hatte —
sie stand danach nur noch in der Config. Behoben: Basis wird vor dem Leiter gelesen
(`ENGINE_BASE`), jeder Arm hängt `--max-context` daran, und `restore_envq4` (auch im Trap)
schreibt die Basis zurück. `.env.q4` nennt die Kalibrierung jetzt wieder ausdrücklich.
**Nachtrag derselbe Abend: der Leiter hinterlässt auch eine Leiche in der Config.** Nach dem
1M-Fenster standen `--max-context 1048576` (und ein altes `--spec 2`) in den `args` der
q4-Config — der nächste Start wäre mit 1 Mio. Kontext und dem dazu bemessenen Expert-Cache
hochgekommen, obwohl `CONTEXT=262144` in `.env.q4` steht (setup.py schreibt die args nur im
Setup-Lauf neu). Gegenmittel: `.env.q4` nennt `--max-context 262144` jetzt in `ENGINE_ARGS`
(entrypoint.sh entfernt die vorhandene Version desselben Flags bei jedem Start), und die
Leiter-Skripte streichen den Basis-Kontext vorher (`strip_ctx` / `arm_args`), damit nicht
zwei da stehen.

**30. Unsloth hat die Qwen4-GGUFs am 7.12. neu hochgeladen — gleiche Größe, anderer Inhalt
(Shard 1). Für Strata folgenlos, für `graft_mtp.py` nicht.**
Nachgefragt am 18.12.: der Commit „Official Qwen4 MTP update" (7.12., DFlash2-Dateien am
9.12.) hat `UD-Q4_K_XL` ersetzt. **Größen unverändert**, Shard 1 sha256 unterschiedlich
(HF `df7f699d…`, unser Bestand vom 4.12. `c70ce391…`), Shard 2 identisch (`419b9385…`).
Strata stört das nicht: sein Drafter kommt aus Qwens **BF16-Checkpoint**
(`tools/mtp_fetch.py`, gemeldet als `qwen4-bf16:e45bb9529f2e…`), nicht aus dem eingebauten
MTP-Layer der GGUF — der Setup-Lauf hat ihn am 18.12. auf die neue Fassung gestellt. Wer die
bytegleiche Vorlage will (z. B. für den llama.cpp-Weg): `MTP/graft_mtp.py` patcht vor Ort,
aber damit ändert sich der Quell-Digest in `trunk40.gguf.prepared.json` — **trunk40 (24 GB)
und der Pack** bauen neu. Seit 9.12. liegen zusätzlich **DFlash2-Drafter** für Qwen4 im Repo
(`MTP/dflash-Qwen4-35B-A3B-Q8_0.gguf` 431 MB, `Q4_K_M` 240 MB); 0.2.33 kann DFlash2 auch für
Qwen4 — gemessen am 18.12. (Falle **31**): **−20 % Decode**, MTP bleibt.

**31. DFlash2 gibt es seit 0.2.33 AUCH für Qwen4 — der Entrypoint behauptete das Gegenteil,
und gemessen ist es ein Verlust von 20 %.**
Nachgemessen 2026-12-18 (`tests/q4-dflash2.sh`, A/B/A/B, Engine 0.1.84/gfx1100):
Decode-Median 100,0/105,6 t/s (MTP) gegen **82,1/82,7** (DFlash2), bei 1M 108,8 gegen
**86,1** — Prefill gleich. Der VRAM-Preis wäre klein (Control-Plan: 0,41 GB, weniger als der
MTP-Layer), entschieden: **MTP bleibt**, der Pack (222 MB) wurde wieder gelöscht — ohne Pack
bleibt auch `auto` beim MTP. Der einzige Weg, der funktioniert: Config-Key
**`drafting: "dflash2"`** plus `qwen4_mtp_mode: "off"`. Zwei Blindgänger:
(a) ein eigenes `--draft-model` in `user_args`/`args` fällt im Zweig `q4_lite_draft_mode`
auf Nicht-Cuda still auf MTP zurück (`NOT_THIS_CARD`);
(b) die Engine loggt bei MTP „Drafting: MTP (DFlash2 is for Qwen3.8-Flash-Next only)" —
seit 0.2.33 falsch, Nachweis ist das Control-Log („drafting: DFlash2 alone") und die argv.
`entrypoint.sh` schreibt jetzt beide Keys, wenn `DRAFTING=dflash2` in `.env.q4` steht
(wirksam ab dem nächsten Build; das alte Verhalten war ein `sys.exit(0)` mit Kommentar
„gibt es für Qwen4 nicht"). Hole-Skript fuer den Pack: `tests/q4-dflash2-fetch.sh`
(222,7 MB selq4-Pack, laeuft ohne GPU).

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
RAM (~51 von 61 GiB). Seit dem Umstieg auf 262144 mit KV-Streaming liegt zusätzlich
der **ganze** KV-Cache in gepinntem RAM (3,60 GB) — `MemAvailable` fällt damit von
~9,1 auf **~5,2 GiB** im Betrieb. Es läuft **nicht neben** dem llama.cpp-Server
(VRAM-Kollision) und nicht neben dem Embed-Server.

**262144 Kontext läuft mit KV-Streaming praktisch kostenlos (gemessen 2026-10-26).**
Ohne Streaming kostet 262144 Prefill, weil der KV-Cache 1,8 GB mehr VRAM belegt und
der Expert-Cache von 13,59 auf 11,68 GiB schrumpft (7168 → 6152 Experten; bei ~96k
halbiert das den Prefill). Mit `--kv-resident 131072` bleiben 131.072 KV-Zellen je
Layer in der VRAM (1,80 GB, exakt wie bei 131072) und die darüberliegende Hälfte
liegt in RAM: der Expert-Cache hält **7075 Experten / 13,42 GiB** statt 6152 —
also 1,3 % unter dem 131072er-Wert (7170), nicht 14 % darunter. Prefill/Decode bis
117k liegen im Rauschboden des 131072er-Laufs, der kalte 185k-Prefill (54k Zellen
gestreamt) ist so schnell wie der kalte 115k-Prefill in der VRAM-Stufe
(1.459 gegen 1.457 tok/s). Bis an die Decke gemessen: kalter Prefill bleibt bis
253k Kontext konstant **~1.440/s**, Decode fällt sanft auf **~58 tok/s** bei 250k
(63 bei 115k). Details in `docs/PERFORMANCE.md`,
Abschnitt „262144 mit KV-Streaming".

Aktiv: `CONTEXT=262144` + `--kv-resident 131072` (in `ENGINE_ARGS`). Umschalten
ändert `--max-context`, nicht `--rope-scaling` — 262144 ist exakt die trainierte
Länge, und das ist im Modell selbst nachlesbar, nicht nur an setup.py festgemacht:
`qwen4exp.context_length = 262144` im Header von
`/var/lib/strata-data/models/IQ3_S/…-00001-of-00002.gguf` (dort stehen auch
`general.architecture = qwen4exp` und `rope.freq_base = 1e7`). Bis 262144 ist alles
in-distribution, es werden keine Rotary-Winkel extrapoliert. Darüber (393216/524288)
nur mit `--rope-scaling linear|yarn`, experimentell.

**KV-Streaming stößt an die memlock-Grenze, nicht an die RAM-Grenze.** `--kv-resident`
legt den **ganzen** KV-Cache zusätzlich in gepinntem RAM (Help-Text: „keep N cells of
each QSA layer in VRAM … and the whole K/V in pinned RAM"). Bei 262144 sind das 3,60 GB —
passt unter die memlock-Obergrenze des Containers von 6.000.000.000 B (Falle **16**). Bei
524288 wären es ~7,2 GB, also **darüber**; das wäre vor einem Versuch anzuheben (was der
rootlose User-Manager nicht zulässt, Falle 16). **Nicht gemessen**, nur aus Help-Text und
Grenzen gerechnet.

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
| `--calibrate` (gemessen am 2026-10-11) | **drin, +2 bis +7 %.** Messlauf 15–30 min über `CALIBRATE=1` in `.env`. Ergeben: `--pcie-frac 0.35` (gegen Default 0,55; 71,4 gegen 64,2 tok/s), `--spec-min-p 0.70` (gegen 0,5; 73,8 gegen 72,1), `--adapt-every 1 --adapt-swaps 80 --adapt-decay 0.97` (**81,7 gegen 75,4** tok/s). `--pool-workers` bestätigt 7 (73,1; 5/4/2 Kerne bringen 69,5/65,4/51,2). Im Benchmark danach: Decode 63,9→68,2 @1k, 61,1→63,4 @49k, 58,2→60,3 @92k, 59,6→60,6 @116k; Prefill 497→505, 1154→1185, 2270→2346, 3403→3547 |
| `STRATA_HIP_WMMA=1` (Env in `.env`, seit 0.1.45) | **drin, +17–18 % Prefill, Decode neutral.** Gemessen am 2026-10-18, A/B auf gleichen Stufen: Prefill 1238/1786/3638 → **1466/2109/4242** tok/s (@49k/92k/116k), Decode-Median 61,9/60,1/59,9 → 61,4/59,5/60,3 (Streu­band). Was er tut: Prompt-Attention (QSA) läuft auf den Matrix-Kernen (`v_wmma_f32_16x16x16_f16`, FP16 hi+lo wie der CUDA-Tensor-Core-Kernel), 7,2–7,5× der portablen FP32-Kernel; mit ihm ist der Experten-Ring im Prompt-Pfad 96 statt 384 Slots (docs/AMD_HIP.md). **Achtung 1: nicht bit-identical** — upstream schaltet ihn nie automatisch ein, weil sich die Output-Bits ändern; Greedy-Text zweigt ab Token ~50 anders ab (wie CUDA-Tensor-Core-Attention). Alle „byte-identical"-Notizen gelten nur ohne ihn. **Achtung 2: upstream deklariert „gfx12 only"** (RDNA4) — unser gfx1100-Gewinn ist unbestätigtes Neuland; ein Teil könnte vom Ring-96-Effekt kommen (isolierbar mit `STRATA_PREFILL_RING=96` ohne WMMA). Log fehlerfrei, Antworten im Spot-Check korrekt. Änderung braucht `--force-recreate` (nur in `env_file`, Falle 1) |
| `STRATA_SCORES_THREAD=1` (Env in `.env`, seit 2026-10-20) | **drin, +10 % Prefill ab ~65k Kontext, Decode neutral.** A/B am 2026-10-20 (kalt, je zwei Läufe, `ROUNDS=1`): 118.924 Tokens 1353/1359 → **1488/1490** tok/s (+10,0 %); 49.162 Tokens 1427/1434 → 1475/1479 (+3,2 %, Scorer dort aber **nicht** aktiv — der Wert ist der Rauschboden zwischen zwei Boots). Engagement steht im Log: `qsa exact thread: … nq=256 active_blocks=16385 capacity=32770`. Greift ab **16.385 Index-Blocks** (Blockgröße 4) = **> ~65.540 Prompt-Tokens**, dazu ≥64 Queries und gfx1100; darunter exakt 0 %. Scores bit-identisch (upstream: 223,7 Mio. Werte geprüft). **Achtung:** upstreams Coding-Pilot (2 Aider-Aufgaben) war im Gesamtverlauf **3,27 % langsamer**, der Pfad ging dort bewusst nicht in Produktion — bei uns nicht als A/B gemessen, also beobachten. `STRATA_SCORES_THREAD_TRACE=1` nur zur Diagnose (eine Logzeile pro Host-Thread). Die gfx1100-hipBLASLt-Tabelle ist davon unabhängig **schon automatisch aktiv** (`prefill gemm: hipBLASLt tuning enabled (26 rows, gfx1100, version 100200)`, setup.py wählt sie zur venv-Version 1.2.0) — dort gibt es nichts zu holen |
| `--kv-resident 131072` (in `ENGINE_ARGS`, seit 2026-10-26) | **drin, zusammen mit `CONTEXT=262144`.** KV-Streaming: 131.072 KV-Zellen je QSA-Layer in der VRAM (1,80 GB), der ganze KV-Cache zusätzlich in gepinntem RAM (3,60 GB bei 262k), die freigewordene VRAM geht an die Experten. Expert-Cache **6152 → 7075** (11,68 → 13,42 GiB) gegenüber 262144 ohne Flag; 1,3 % unter dem Wert von 131072 (7170 / 13,60 GiB). A/B am selben Tag, gleicher Korpus, `ROUNDS=2`: Prefill @1k/49k/92k/116k **438/1484/2230/4755 (131072) → 579/1465/2204/4729** = ≤1,3 % (= Rauschboden), Decode-Median 66,4/54,1/60,3/60,5 → 65,3/58,3/62,2/63,1. Kalt (`ROUNDS=1`, Prompt-Cache leer): 115.443 Tokens **1457/s**, 185.638 Tokens **1459/s** — die 54k gestreamten Zellen kosten im Prefill nichts. Decode @185k warm 59,9 gegen 63,1 @115k (−5 %, Kontextlänge + Streaming). **Preis ist RAM, nicht Tempo:** `MemAvailable` 9,1 → 5,2 GiB. Setup selbst lässt das Flag **nie** setzen (`setup.py:5823`: 62 GB Modell + 3,6 GB KV + 1 > 62 GB RAM), deshalb gehört es in `ENGINE_ARGS`; `KV_STREAMING=on` würde das falsche 32768 schreiben |
| `--batch`, `--vram-elastic` | VRAM pro Slot (Karte bei 24,4/25,75 GiB) bzw. NVIDIA-only |
| `VRAM_RESERVE_MIB` senken (2048 / 1536) | **geprüft, bleibt auf 3072** (2026-11-06). Senken gibt VRAM frei an die Experten: 6940–6972 → 7502 → 7767 (13,2 → 14,2 → 14,7 GiB), Trefferquote 94,5 → 96,1 %. **Tempo bleibt gleich** (Prefill 92k/115k: 1397–1404/4562–4569 gegen 1381–1387/4507 gegen 1377/4529 = Rauschen), weil die Karte power-limitiert ist (323/327 W) und der Prefill hier nicht experten-limitiert ist. Preis ist der Puffer: frei nach dem Bench 2185 → 769 → **344 MiB**, während X plus ein Monitor 949 MiB Grundpegel braucht (Falle 21) |
| Fork `nicejunjie/Strata-rdna3` | **nicht übernommen, erneut geprüft 2026-11-26.** Fork-Basis laut README Upstream 0.2.3 / Engine 0.1.48 (bei uns 0.2.22 / 0.1.69, 148 Sterne, keine Releases/Tags, nur `main`; letzte Commits 2026-11-20). Von seinen ~45 Env-Schaltern kennt unser Binary **~31** (WMMA, `STRATA_SELECT_WMMA`, GDN-chunked, `PF_FUSED`, `HC_UPMIX`, `QFUSE`, `PA_FAST`, `QSA_ROWS`, `KV_HOST_DMA`, `ADAPT_OVERLAP` …). Sein Register-Top-k (`STRATA_TOPK_SPLIT_MIN`, „256K-Decode +5–9 %") ist bei uns als `block_topk_reg_kernel<33/66>` + `STRATA_TOPK_REG_MIN_BLOCKS` **schon drin**. Fork-eigen und für eine Karte relevant wären nur `GR_RDNA_Q8/A8`, `WAIT_FUSE`, `ROUTE_PUBLISH`, `PA_KLDS`, `COMBINE_CPU`, `RDNA_MMVQ_WAVE`, `KFDQ` (Idle-Power) — der Rest ist Zwei-Karten- (`TP_*`, `DP_PREFILL`, `REFILL_*`) oder k-quant-spezifisch (wir laufen IQ3). Upstream hat die RDNA3-Kernel-Linie in 0.2.19/0.1.65 übernommen („zero environment variables needed", 1,44–2,10× Prefill, +17–22 % Decode) und 0.2.20/0.1.66 Wave32-WMMA + DP4A nachgeliefert — der damalige Vorsprung ist aufgeholt (unser 0.2.11→0.2.22-Sprung: +90–131 % Prefill). Am 2026-11-06 auf 0.2.11 nachgemessen: `STRATA_SELECT_WMMA=1` +2,4 % Prefill @92k (1397 → 1431/1430), @115k neutral; `STRATA_ENGINE_NICE=0` neutral — **nice +5 bleibt drin** (schützt den Desktop). Nicht übertragbar: sein `--vram-reserve-mib 512` + `--kv-resident 32768` + `--conversation-cache-mib 8192` (bei uns Monitore an der Karte, ~5 GiB MemAvailable, Falle 14/21), `--pool-workers 12` (bei uns 7 optimal), `presence_penalty 0`, 128-GB-Kiste. A/B der übernehmbaren Schalter auf 0.2.22 (6 Arme, 2 Sweeps, `.env` per Trap restauriert, Engine-Env verifiziert): Prefill 49k 2974 (Basis) gegen 2987/3010/2998/2997, A2-Drift 2967; Decode 70,3 gegen 70,6/70,0/69,4/69,3, A2 69,0 — **alles im Rauschboden, kein Schalter übernommen**. Details `docs/PERFORMANCE.md`, Abschnitt „Fork-Settings auf 0.2.22 nachgemessen" |

**Warum `spec-min-p` und die Cache-Anpassung etwas bringen und `--expert-profile` nichts:**
Decode liegt bei 296–320 W von 327 W, die Karte ist **power-limitiert**. Weniger geratene, aber
verworfene Tokens (`spec-min-p` hoch) und weniger Cache-Roulette (`adapt-*`) sparen genau die
Arbeit, die die Karte am Limit kostet. Die Rangfolge der Experten ist bei 7168 von ~12000
Experten und 86 % Hit nicht der Engpass.

**Offen, nicht gemessen:** `--lookup-chain K`, `--prompt-cache-tail`, und ob sich die
95 Experten, die `--kv-resident 131072` gegenüber 131072 kostet (7170 → 7075), mit
einem expliziten `--expert-cache N` zurückholen lassen — bei 90 % Trefferquote und
power-limitierter Karte vermutet der Betreiber nichts dahinter.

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

**Update:** `STRATA_REF` in `compose.yaml` und `Containerfile` ändern,
`podman compose build`, dann `up -d --force-recreate` (gleicher Image-Tag = Falle 1).
Volume, Pack, MTP, settings.json-Kalibrierung und ENGINE_ARGS bleiben erhalten.
Gemessen am 2026-10-12 beim Sprung 0.1.42 → 0.1.43: bereit nach 30 s, Kalibrierwerte
(0.35 / 0.70 / adapt-*) unverändert gültig, keine Regression (Prefill 1196,
Decode 59,3 @49k, beides im üblichen Streuband). Die Speed-Gewinne von 0.1.43 sind
RDNA4-only (gfx1200) — gfx11 behält laut Release-Notes das 0.1.42-Verhalten; relevant
für diese Karte sind der RX-7000-Fix (#1712: Text-Prompt direkt nach einem Bild
konnte crashen) und der NaN-Guard (#879, kostet ≤0,2 %).

Gemessen am 2026-10-16 beim Sprung 0.1.43 → 0.1.44.1: bereit nach 15 s, Config und
Kalibrierwerte unverändert, keine Regression. bench-context (1k/49k/92k/116k): Prefill
507/1195/2349/3566 (vorher 505/1185/2346/3547), Decode-Median 68,2/63,1/61,0/62,3
(vorher 68,2/63,4/60,3/60,6) — alles im Streuband, @116k leicht (+3 %). Antworten
laut Release-Notes byte-identical zu 0.1.43.1 auf GSQ-RCO-Packs (Default-Änderungen
betreffen nur RDNA4 und Unsloth-Dateien). Relevant hier: Vision-Cache-Fix #2228 (Bild
in langer Konversation verliert den Cache nicht), ROCm-Start-Retry bei hsa_exception,
`STRATA_COMMIT_BATCH` (bit-identical, engine-weit). 0.1.44.1 ist der Hotfix gegen 0.1.44
(AVX2-Crash alter CPUs, CUDA-12.0/12.1-Build, M2-Metal — hier alle irrelevant).

Gemessen am 2026-10-18 beim Sprung 0.1.44.1 → 0.1.45: bereit nach 40 s, Config und
Kalibrierwerte unverändert (pcie-frac 0.35 / spec-min-p 0.70 / adapt-*, 7168 Experten).
Sauberer **A/B gegen das alte Image** (als dangle gelassen, selber Container, gleiche
Stufen, ROUNDS=1): Prefill 49k/92k/116k **1207/1754/3525 (alt) → 1229/1783/3626 tok/s
(neu)** = +2 bis +3 %, Decode warm unverändert. Antworten laut Release-Notes byte-identical
zu 0.1.44.1 (Identitäts-Tests auf allen GPUs, inkl. HIP). Relevant hier: AMD-Long-Prompt-
Kernels (#1749/#1943), Server-Overhead (Tool-Call-Parsing, Tokenisierung ab gemeinsamem
Prefix), Prometheus-Gauges gemittelt (#2341). Opt-in `STRATA_HIP_WMMA=1` (nur auf gfx1201
gemessen) hier getestet und **drin**: +17–18 % Prefill auf gfx1100, Decode neutral —
Details in der Durchsatz-Tabelle.
**Wichtig zum Vergleichen:** die Tabellenwerte von 2026-10 (2349/s @92k) gelten für den
Korpus-Stand von damals; mit dem heutigen `~/podman/llamacpp` lesen BEIDE Versionen
~1750/s @92k. Versionsvergleiche also immer A/B, nie gegen alte Tabellen. Außerdem:
die 116k-Prefillwerte enthalten Prefix-Reuse (jede Stufe beginnt mit dem Corpus der
vorherigen — im Log: 90k Tokens in 7 s), sind für große Stufen also optimistischer als
ein kalter Real-Turn. Build lief hier nicht über compose (Falle **13**).

Gemessen am 2026-10-20 beim Sprung 0.1.45 → 0.2.1 (Engine 0.1.46): bereit nach ~30 s,
Config und Kalibrierwerte unverändert (pcie-frac 0.35 / spec-min-p 0.70 / adapt-*),
hipBLASLt-Tabelle weiter automatisch verdrahtet, `STRATA_SCORES_THREAD` auf gfx1100
weiterhin opt-in. Experten-Cache **7141 → 7137** (13,55 → 13,54 GiB): der neue Fit-Check
zählt den MTP-Draft-Head mit, kostet hier also 4 Slots. Direkter A/B (gleiche Stufen,
ROUNDS=1, Prefill-Werte mit Prefix-Reuse wie oben): Prefill 1k/49k/92k/116k
**531/1494/2242/4809 (alt) → 551/1478/2224/4764 (neu)**, Decode 63,2/63,4/63,6/62,0 →
67,7/63,6/63,1/61,6 — **alles im Streuband**. Kalter 115k-Prefill als eigene Stufe
(kein Reuse): **1423 → 1455 tok/s (+2,2 %)**. Für gfx1100 bringt 0.2 also keinen
messbaren Durchsatz; die Release-Gewinne (fused IQ +16–19 %, WMMA default, Queue-Prime)
sind RDNA4/R9700.
Was 0.2.1 für diese Karte dennoch mitbringt: (a) der WMMA-Prompt-Kernel fällt bei einem
Launch-Fehler auf FP32 zurück, statt den Prozess zu verlieren (`g_wmma_failed` in
`qsa_prompt_attn.cu`); (b) `user_args`/`args_written` + `carry_user_args` halten
handgesetzte Engine-Optionen über Setup-Läufe hinweg — greift nur im Setup-Pfad, unser
ENGINE_ARGS-Weg bleibt unberührt; (c) die MTP-Draft-Head-Diagnose sagt jetzt, was bei
Platzmangel zu ändern ist. **Kein Fix für den Hang vom 2026-10-20:** die Änderungen in
`verify.cpp`/`verify_kernels.cu` sind fast alle NVIDIA (sm120, sm70; side mixer auf HIP = 0).
**Neu in 0.2:** `docker-entrypoint.sh` liegt unter `docker/entrypoint.sh` — der
Containerfile-Build bricht sonst bei `chmod +x` ab (jetzt mit Existenzprüfung).
`STRATA_SCORES_THREAD=1` wird nicht mehr geloggt: die Ansage erscheint nur bei ungesetztem
Wert oder mit `STRATA_SCORES_THREAD_TRACE=1`. Das Fehlen der Zeile heißt also **nicht**,
dass der Scorer aus ist — Bedingung im Code unverändert (`active_blocks >= 16385`, `nq >= 64`).

Gemessen am 2026-10-26 beim Sprung 0.2.1 → 0.2.6 (Engine 0.1.50): Build wieder über
compose (Router-Allow-List für PyPI wirkt, Falle **13** nicht mehr aktiv; Nachweis über
Bild-ID), bereit nach 40 s, Kalibrierwerte und ENGINE_ARGS unverändert, Experten-Cache
**7170** in BEIDEN Bildern (alt wie neu, identischer Stand). A/B (ROUNDS=1, Stufen
1k/49k/92k/116k, Prefix-Reuse wie oben; 0.2.1 im zweiten, 0.2.6 im ersten Durchlauf,
1k-Streuung 408–591 = Rauschboden auf winziger Stufe): Prefill
**556/1485/2219/4772 (alt) → 467/1483/2189/4750 (neu)**, Rest im Streuband (≤1,6 %).
Decode an diesem Tag durch die eigene OpenCode-Session auf dem Modell kontaminiert
(22–50 tok/s, beide Bilder reproduzierbar gleich) — nur der Delta ist brauchbar, der ist
neutral. Vision 4/4. Für gfx1100 also erneut **kein Durchsatzgewinn** — 0.2.4–0.2.6 sind
fast alles DeepSeek/App/Terminal (upstream: „Qwen engines stay at 0.1.50"). Der Grund,
warum sich der Sprung von 0.2.1 trotzdem lohnt, sitzt in 0.2.2/0.2.3:
(a) **HIP-Spec-Hang-Fix** (0.1.47): seltenes Hängen des ersten Verify-Fensters bei IQ3_S
auf HIP (~1 von 5 auf Strix Halo) — das Host-Flag für den ersten Graph-Launch wird jetzt
vor dem Launch gesetzt (`STRATA_VERIFY_EARLY_PLE_FLAG`, Default an). Ob der Hang vom
2026-10-20 dieser war, ist unbestätigt (dort: `ring gfx timeout`/MES, GPU-seitig).
(b) `STRATA_SPEC_WATCH=<sekunden>` meldet stalled Spec-Loops mit Stage — hier als
**`STRATA_SPEC_WATCH=120` in `.env`** dauerhaft drin (nur `env_file`, wirkt erst ab
Recreate; Falle **1**). (c) NaN-Rettung #3465: nicht-finite Logits brechen die Request
nicht mehr ab (Retry über den batched Pfad). (d) Tool-Call-Parsing-Fix (0.1.48, Port
PR #3556) — relevant seit OpenCode-Tool-Calls über Strata. (e) Engine läuft auf PCs mit
Baukasten-Radeon jetzt automatisch nice +5 (Log: „engine priority: nice +5") — entlastet
den Desktop. Nicht genutzt: Conversation-Cache-Autosizing (0.1.48, 40 % über Safety-Floor)
feuert hier offenbar nicht (kein Log, freier RAM zu knapp); HC_Q8/8192-Chunk-Defaults sind
gfx1151-spezifisch (`STRATA_GFX1151_CHUNK`). **Upstream testet RX 7000 seit 0.2.3 nicht
mehr auf echter Hardware** („Known limits") — für uns nur bei neuen Defaults relevant,
A/B zeigt nichts Auffälliges. **Logzeilen-Falle erweitert:** auch die
hipBLASLt-Tuning-Zeile erscheint in 0.2.6 nicht mehr im Log; Fehlen heißt nicht
deaktiviert — Nachweis läuft über Tempo (92k-Prefill 2189/s ≈ Alt-Wert; ohne WMMA wären
es ~1750/s) und über Format-Strings im Engine-Binary. Altes Bild als
`localhost/strata:0.2.1-ab` vorgehalten. (**am 2026-11-06 gelöscht** — der Vergleich ist
abgeschlossen; nur `0.2.6-ab` bleibt als Rollback, siehe Update-Abschnitt 0.2.11.)

Gemessen am **2026-11-06 beim Sprung 0.2.6 → 0.2.11** (Engine 0.1.57; das
0.2.6-Image meldete in `engine/BUILD.json` übrigens **0.1.51**, nicht 0.1.50): Build wieder
über compose, bereit nach **30–35 s**, Config/ENGINE_ARGS/Kalibrierwerte unverändert,
hipBLASLt-Tabelle weiter auf `gfx1100-hipblaslt-100200.txt` (der ROCm-Pin ist identisch:
`ROCM_VERSION_DEFAULT 7.10.0a20251120` in setup.py 0.2.6 **und** 0.2.11 — die neue
Community-Tabelle `gfx1100-hipblaslt-100500.txt` braucht ROCm 7.13 und ist ein separates
Experiment). Vision 4/4. Pillow 13.0.0 ist drin (`pip show pillow`). Neu im Log, beides
ungefährlich: `Drafting: MTP (the DFlash2 drafter isn't downloaded yet)` und
`engine priority: nice +5`.

**Erster Sprung mit messbarer Regression auf gfx1100 — Prefill −3,2 … −4,0 %, Decode
neutral.** A/B gegen das alte Image am selben Tag, selber Container, gleiche Stufen, kalt
(`ROUNDS=1`), Arme alternierend, je zwei Läufe (Streuung *innerhalb* eines Arms < 0,3 %):

| Stufe | 0.2.6 (0.1.51) | 0.2.11 (0.1.57) | Δ |
|---|---|---|---|
| Prefill 49k | 1464 / 1467 | 1419 / 1417 | −3,2 % |
| Prefill 92k | 2192 / 2192 | 2120 / 2089 | −4,0 % |
| Prefill 115k (Prefix-Reuse) | 4730 / 4731 | 4569 / 4572 | −3,4 % |
| Decode 1k/49k/92k/115k | 64,8–67,3 / 58–65 / 61 / 62–65 | 60–65 / 56–61 / 61 / 60–62 | neutral (im Streuband) |

Zwei Erklärungen sind **ausgeschlossen**, beide nachgemessen: (a) der kleinere
Expert-Cache (auto: 7133/13,53 GiB alt gegen 7001/13,28 GiB neu — 132 Experten, 196 MiB,
passt verdächtig zur neuen 256-MiB-Rückstellung für „late allocations"). Mit
`--expert-cache 7075` in ENGINE_ARGS füllt die Engine **7221 Experten / 13,69 GiB** und ist
damit größer als je zuvor — der Prefill ändert sich nicht (1392/2122/4596 = Rauschen).
(b) `STRATA_DEFAULTS=026` (upstreams „altes Verhalten"-Schalter) stellt die
Cache-Größe wieder auf 7133, der Prefill bleibt aber 4 % darunter. Die Differenz steckt
also in den Kernels 0.1.52–0.1.57, nicht in einem schaltbaren Default. Bewusst **angenommen**:
Der Verlust wiegt kleiner als die Gegenleistung (#4677 behaltene Prompt-Caches bei langen
Unterhaltungen auf Linux/HIP: 4/16 → 0/16 Fallbacks, #2518 83 % → 100 % gehaltener Prefix,
Tool-Call-Härtung, Pillow-Sicherheitsfix). **Wer das Geld zurückwill:** Bild
`localhost/strata:0.2.6-ab` ist vorgehalten, `image:` in `compose.yaml` umstellen +
`up -d --force-recreate` (compose.yaml-Änderung recreatet zuverlässig, Falle **1**).

**Zwei Build-Fallen in diesem Sprung:** `setup.sh` ist ab v0.2.11 **nicht mehr im Repo** —
das harte `chmod +x setup.sh` im Containerfile hätte den Build abbrechen lassen (jetzt mit
Existenzprüfung, wie bei `docker-entrypoint.sh` seit 0.2). Und `strata_control/drafting.py`:
Der Konfig-Key `drafting` fehlt bei uns → `auto`, und Auto will auf gfx1100 DFlash2
(Einstufung **„untested"**, getestet sind nur sm_120/121, gfx1151, gfx1201, arc_a). Ohne
lokalen Pack entscheidet `decide()` auf **NOT_DOWNLOADED → MTP**, es bleibt also alles beim
MTP. DFlash2 wäre trotzdem einen Versuch wert (IQ3_S: +8,4 %/+4,0 % Decode auf Strix Halo,
+7,9 % greedy auf RTX PRO 5000): 1,2 GB von Hugging Face + Pack lokal bauen. Preis:
`--spec-min-p` ist MTP-only und wird dann **aus den args gestrichen**, `--spec` wird durch
das DFlash2-Fenster ersetzt, ein Request gleichzeitig, und #5153 (Snapshot-Fehler ohne MTP)
ist offen. VRAM spart es kaum — die Planungsgrößen sind mtp 1082 MiB gegen dflash2 890 MiB;
die 5,2 GB sind **Disk**.

**DFlash2 ist getestet und verworfen — und die Falle ist real:** Nach dem Pack-Holen
(`strata_control.drafting_fetch.ensure("/data")`, **17 s** für 1,2 GB) lag er unter
`<Datenverzeichnis>/dflash2/`, und **Auto wählte auf gfx1100 DFlash2** — nach dem nächsten
Recreate wäre der Dienst stillschweigend ohne MTP und ohne unser `--spec-min-p` gestartet
(Nachweis: Log `drafting: DFlash2 alone`, Engine-argv ohne `--mtp`). Messung: Prefill
neutral, Decode neutral bis −4 %, Lang-Decode 67,8 t/s (MTP) gegen 66,5 und 63,2 (DFlash2),
und die frei werdende MTP-VRAM wandert **nicht** in den Expert-Cache (6972 → 6979). Deshalb
neu: **`DRAFTING=mtp` in `.env`** und entrypoint.sh schreibt den Config-Schlüssel `drafting`
bei jedem Start (REINSTALL=1 würde ihn sonst löschen → Auto → DFlash2). Der Test-Pack ist
anschließend **wieder gelöscht** (499 MB); ohne Pack bleibt auch Auto beim MTP
(NOT_DOWNLOADED). Zahlen in `docs/PERFORMANCE.md`, Abschnitt „DFlash2 statt MTP".

Gemessen am **2026-11-26 beim Sprung 0.2.11 → 0.2.22** (Engine 0.1.57 → 0.1.69): Build
über compose, gesund nach 40 s, Vision 4/4, Config/ENGINE_ARGS/Kalibrierwerte
unverändert, `drafting: mtp`, hipBLASLt-Tabelle und ROCm-Pin identisch, Experten-Cache
6972 → 6917 (13,23 → 13,13 GiB). **Erster echter Tempo-Gewinn auf gfx1100:** kalter
A/B (`ROUNDS=1`, zwei Läufe pro Arm, alternierend) Prefill 49k/92k/115k
**1426/2144/4634 → 2947/4987/8828 t/s** (+108/+131/+90 %); Engine-Log-Decode
60,1 → 65,5–69,2 t/s. Die `bench-context.py`-Decode-Zahl steigt bei 49k/92k
(21 → 37 t/s), fällt aber bei 115k (47 → 37 t/s), weil die neue Engine beim warmen
Decode konstant ~4 s Prefix-Cache-Prüfung braucht und die alte bei der kumulativen
Stufe nur ~2 s — die reine Generation ist nicht langsamer. Details in
`docs/PERFORMANCE.md`, Abschnitt „Update 0.2.11 → 0.2.22".

**Layout-Umstellung ab 0.2.16:** `setup.py`, Engine, Profil, Tabelle und Config liegen
jetzt unter `/opt/strata/terminal/`. Die `.venv` bleibt bewusst im Repo-Root
(`lib_dirs`!), deshalb in `entrypoint.sh` nicht ins `terminal/` wechseln, sondern
`SETUP`/`IMGDIR` auflösen und `.venv/bin/python "$SETUP"` aufrufen — zwei Anläufe
scheiterten mit `.venv/bin/python: not found` bzw. `can't open file
'/opt/strata/setup.py'` (Commits `68bf30e`, `14cbb8c`). Der Layout-Block ist
zweirichtig und idempotent; für den A/B wurden die Config-Snapshots
`cfg-0211.json`/`cfg-0222.json` je Arm eingespielt. Rollback:
`localhost/strata:0.2.11-ab` (Image-ID `65648272c12f`), `image:` in `compose.yaml`
umstellen + `up -d --force-recreate`. 0.2.6-ab bleibt.

Gemessen am **2026-12-05 beim Sprung 0.2.22 → 0.2.28** (Control 0.2.28, selbst gebaute
Engine **0.1.75.0**): Build über compose, gesund nach **31 s**, Vision **4/4**,
Expert-Cache **6917 / 13,13 GiB** (unverändert), ROCm-Pin und hipBLASLt-Tabelle
unverändert. **Config bytegleich** zum alten Stand — Snapshot gegen Snapshot, keine
Flag-Differenz; Kalibrierwerte und ENGINE_ARGS bleiben gültig. A/B gegen das alte Bild
(`tests/ab-image.sh`, kalt, Arme neu/alt/alt/neu): Prefill 48k/92k/116k
**3132–3176 / 4698–4710 / 8571–8687 (alt, 0.1.69) → 3169 / 4706 / 8582 (neu, 0.1.75.0)**
= ±1 % (Rauschboden), Decode-Median Engine-Log 68,3 → **66,1 t/s** (−2,8 %, im Streuband).
**Für gfx1100 erneut neutral** — der Sprung bringt nichts an Tempo, aber die Control-
Verbesserungen seit 0.2.23 und die Qwen4-Unterstützung (0.2.26+, siehe Abschnitt
Qwen4-35B-A3B). Rollback-Anker: **`localhost/strata:0.2.22-ab`** (Image `eb0f8f7df042`)
— existiert seit 2026-12-05 nicht mehr, siehe Aufraeum-Notiz weiter oben.
Der erste Messlauf dieses Sprungs war **ungültig** (Falle **22**: eigener Dienst im
Messfenster, dazu Falle **23**: nur ein Arm gelaufen) — Zahlen oben stammen aus dem
zweiten, sauberen Lauf.

**Nachtrag zum selben Sprung (Falle 1, von innen erwischt):** nach dem Build lief der
Produktionscontainer weiter auf dem 16:17-Bild dieses Tages (`0762933165c8`), waehrend das Tag
`amd-gfx1100` schon auf dem 17:02-Bild (`10ea006cff09`) stand. Nachweis: `podman inspect strata-iq3s
--format '{{.Image}}'` gegen `podman images`, und `grep -c SETUP_ONLY /opt/strata/entrypoint.sh` = 0 im
laufenden Container gegen 11 im markierten Bild. Beide Bilder sind 0.2.28 / Engine 0.1.75.0, der A/B
bleibt gueltig. Erledigt am 2026-12-05 mit `up -d --force-recreate` (gesund nach 40 s). Nebenbefund:
das haengende Bild liess sich erst danach loeschen — der laufende Container war sein Beleger.

Gemessen am **2026-12-18 beim Sprung 0.2.28 → 0.2.34** (Control 0.2.34, selbst gebaute
Engine **0.1.84**, src `36add7a735d235d4`): Build über compose, gesund nach **31 s**, Vision
**4/4**, Expert-Cache **6914 / 13,12 GiB** (vorher 6917 / 13,13), ROCm-Pin (7.10.0a20251120)
und hipBLASLt-Tabelle unverändert, **Config-`args` identisch** zum Snapshot, `drafting: mtp`.
A/B gegen das alte Bild (`tests/ab-image.sh`, kalt, Arme neu/alt/alt/neu, Meldung
„Nicht zugeordnet: 0 Zeilen" = Fenster sauber): Prefill 48k/92k/116k
**3176 / 4714 / 8661 (alt, 0.1.75.0) → 3157 / 4712 / 8579 (neu, 0.1.84)** = ±0 bis −0,9 %,
Decode-Median aus dem Engine-Log 67,1 → 66,3 t/s (−1,2 %) — **erneut neutral auf gfx1100**,
und das deckt sich mit upstreams eigener Aussage (Flash-Next 0.1.83 → 0.1.84: gleiche Tokens,
gleiche Logits, Tempo x0,997 bis x1,010). Die großen Qwen4-Gewinne aus 0.2.33/0.2.34
(RX 7900: Decode +17 … +29 %, Prompt ×1,15 … ×2,00) betreffen **Qwen4, nicht Flash-Next** —
upstream schreibt das ausdrücklich. Bild **`0ce9afa02219`**, 7,14 GB (alt 7,18 GB).
**Kein Rollback-Anker gesetzt** (bewusst, Platte): das alte Bild wurde durch den Neubau nur
dangle (`3e62af86f827`) und war als Bild-ID-Arm trotzdem messbar; Rollback heißt
`STRATA_REF=v0.2.28 podman compose build` + `up -d --force-recreate`. Stand nach dem Lauf:
das alte Bild hängt **weiter unmarkiert** in `podman images -a` (12 days, 7,18 GB virtual —
`podman image exists 3e62af86f827` ist der Nachweis), plus sechs Zwischen-Ebenen des neuen
Builds. Weil der Neubau auch venv/ROCm/Engine neu gebaut hat, sind die Ebenen des alten
Bildes **nicht** geteilt: `podman rmi 3e62af86f827` gibt echten Platz (AGENTS-Falle 24),
solange kein Container darauf zeigt — der Produktionscontainer läuft schon auf dem neuen. Neu im Betrieb:
Falle **25** (`auto` = DFlash2 für Flash-Next, `DRAFTING=mtp` ist jetzt Pflicht), Falle **26**
(`--kv-grow` auf Linux/RX 7900 faultet), Falle **27** (gelerntes Expert-Profil steckt in der
Engine-argv, nicht in der Config). Neu gemessen und **abgelehnt**: `STRATA_REPEATABLE=1`
(Falle 20, Nachtrag: bringt keine Reproduzierbarkeit und kostet den Decode im Faktor 9).
Zwei Build-Nebenbefunde: `terminal/requirements.txt` ist zwischen 0.2.28 und 0.2.34
**bytegleich** (die venv-Ebene wäre inhaltlich gleich, wird aber durch die Clone-Ebene neu
gezogen), und `ldd` der Engine meldet in BEIDEN Bildern dieselben vier „not found"
(`libhipblas`, `librocblas`, `libhipblaslt`, `libamdhip64`) — die kommen zur Laufzeit über
`lib_dirs`, ein Blindgänger als Fehlerquelle.

**Warum ein eigenes Containerfile:** Das offizielle Strata-Dockerfile ist CUDA-only
(`FROM nvidia/cuda`). ROCm kommt hier aus Stratas eigener TheRock-Installation in die
venv — kein sudo, kein System-ROCm. `build-engine.py` ruft `setup.build_engine_hip()`
direkt auf (analog zum offiziellen Dockerfile für CUDA). **podman 4.9.3 kann keine
Heredocs im Containerfile** — deshalb liegt das Skript als Datei im Kontext.

**`entrypoint.sh`** übersetzt Env-Variablen in setup.py-Flags, ruft beim ersten Start
den Setup-Durchlauf und danach `exec .venv/bin/python "$SETUP" --port …` (Server wird
PID 1, damit SIGTERM ankommt). `SETUP`/`IMGDIR` werden aus dem Layout des Images
abgeleitet; der cwd bleibt bei `/opt/strata` wegen der `.venv`. Der PLE-I/O-Patch am
Ende ist selbstheilend und idempotent.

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

## Qwen4-35B-A3B: zweiter, umschaltbarer Dienst (gemessen 2026-12-05)

Zweiter Strata-Dienst auf demselben Image, eigenem Volume, Port **8091**: `compose.q4.yaml`
(Compose-Projekt `strata-q4` — der Name ist Pflicht, sonst greift ein `down` dieses
Dienstes die Produktion im Projekt `strata`), `.env.q4`, Umschalter `./use-model.sh q4|iq3s`.
Modell: `unsloth/Qwen4-35B-A3B-GGUF` **UD-Q4_K_XL** (35B, 3 aktiv), 1M Kontext.
Der Container wird bei jedem `use-model.sh q4` neu angelegt (der alte ist weg) und benutzt
dabei das aktuelle Bild — der ROCm-Schnitt aus Falle 24 ist fuer Qwen4 ungefaehrlich: die
q4-Engine kommt als Component aus dem Volume (`/var/lib/strata-data/q4/components/`) mit
**eigener** ROCm-Laufzeit, die venv des Bildes ist im q4-Weg nur der Python-Interpreter fuer
`setup.py`. Volume, Pack, `trunk40.gguf` und MTP-Laufzeit sind von dem Schnitt nicht betroffen.

**Der Upstream-Pfad funktioniert auf gfx1100 vollständig** — der eigene Handbau aus dem
PR-Zweig ist hinfällig. Erster Start (`./tests/q4-install.sh`, **2,5 min**, Produktion läuft
dabei weiter): `setup.py` erkennt unsere Shard-Dateien über die Größe (kein Download), holt
die **vorgebaute Form-Engine `strata-q4-lite` 0.1.74.1, Variante `rx7900`** aus dem
signierten Feed (eigene ROCm-Laufzeit dabei, **hipBLASLt 100200** mit passender Tabelle
`gfx1100-hipblaslt-100200.txt`), baut `trunk40.gguf` (24,1 GB), Pack, MTP-Laufzeit-Layer
(BF16-Route) und legt das uniforme Profil `expert-profile-40x256.bin` an.

**Messwerte** (Details in `docs/PERFORMANCE.md`): Prefill bis 1M **kontextunabhängig schnell**
(4190/6565/6583 t/s @63k/126k/251k, 2486 t/s @1M — 1,9× der alte Handbau), Decode nach
Kalibrierung 85/89/71 t/s @63k/126k/251k, im Kaltpfad 76 t/s @262k, 69 t/s @524k,
61 t/s @1M. **1048576 läuft auf der vorgebauten 0.1.74.1** (die 0.1.75-Grenze aus
`ENGINE_FEATURE_MIN` gilt nur für die `.strata`-Stufen, nicht für den GGUF-Weg).
Freier RAM bei 1M Kontext: 24,4 GiB (Produktion steht dann).

**Gefundene Fallen:**

- **Der Launcher gewinnt bei Spec-Flags.** `--spec`/`--spec-min-p` gehören **nicht** in
  ENGINE_ARGS: der Start übersetzt die Config-Keys `qwen4_mtp` + `qwen4_mtp_mode` +
  `qwen4_mtp_spec` hinten in die argv (`--mtp <rt> --spec K --spec-min-p 0,5`) und
  überstimmt damit alles Vorherige. Kette also über `qwen4_mtp_spec` (Test: `tests/q4-tune.sh`).
- **MTP aus bekommt man nur über `DRAFTING=off` in `.env.q4`**, nicht über den Config-Key:
  der Entrypoint schreibt `qwen4_mtp_mode` bei jedem Start aus `DRAFTING` (bei Qwen4 statt
  `drafting`). Ein Test, der nur `qwen4_mtp_mode` setzt, wird überschrieben.
- **ENGINE_ARGS bleibt in `args` der Config stehen.** Nach einem Fenster mit
  `ENGINE_ARGS=--max-context 1048576` lief der nächste Arm mit 1048576 — der Context steuert
  aber die Größe des Expert-Caches (`auto` bemisst an `--max-context`, Falle 18). Jedes
  Messfenster muss den Kontext also ausdrücklich selbst setzen.
- **Hilfe der q4-Engine lückenhaft wie immer:** `--vram-reserve-mib` fehlt in der Hilfe
  (204 Zeilen), wird aber akzeptiert (18 Fundstellen im Binary); `--pcie-frac`/`--adapt-*`
  ebenso. Ohne `ENGINE_ARGS_ALLOW` würfe der Entrypoint sie raus.
- **`serve` hängt `--conversation-cache-mib ~12 GB` an** (bei 62 GiB RAM). Mit stehender
  Produktion (5 GiB frei) darf das Qwen4-Modell trotzdem nicht starten — es will die VRAM.
- **memlock:** bei 1M Kontext mit `--kv int8` pinnt die Engine den ganzen KV-Cache
  (~12,4 GB nach upstreams eigener Rechnung) und liegt damit über unserem `ulimit
  memlock=6000000000` — funktioniert trotzdem, weil `cap_add: IPC_LOCK` die weiche Grenze
  umgeht. Präzisierung zu Falle 18: die Engine hat auch bei Flash-Next schon 10,31 GiB
  gepinnt, gemessen an der Grenze gescheitert ist nichts.
- **Wechsel-Regel:** der Assistent hängt an Port 8090. `use-model.sh q4` beendet die eigene
  Unterhaltung; Messfenster (`tests/q4-bench.sh`, `tests/q4-tune.sh`) fahren am Ende immer
  die Produktion wieder hoch (Trap).
- **Füllmaterial der Bänke:** der Korpus (`~/podman/llamacpp`) sind 17 Dateien ≈ **35.000
  echte Tokens**. Darüber wiederholt `bench-context.py`/`perf.py` den Text — große Stufen
  sind also optimistisch (Prefix-Reuse plus PLE-Treffer). Gilt für alle großen Zahlen in
  dieser Datei, nicht nur für Qwen4.

**Nachtrag 2026-12-18 (Bild 0.2.34, q4-Dienst zuerst unverändert gemessen):** der q4-Container
startet nach dem Bild-Update gesund in **15–21 s** und läuft weiter auf seiner
Volume-Component **0.1.74.1** (`shapes/q4_lite/engine/…-hip-rx7900`), weder Umzug noch
eine Fehlermeldung — siehe neue Falle **28**. Werte dieses Fensters (Arm A,
`qwen4_mtp_spec 3`, Stufen 1k/48k/251k, Engine-Log): Prefill 48k **4373/s**, 251k
**4338/s**, Decode-Median **78,2 t/s**; Leiter 524288 **3266/s**, 1048576 **2477/s**
(letztere beide Arm-Arme **ohne** unsere Kalibrierung, Falle **29** — die Zahl ist also zu
pessimistisch für den späteren Betrieb). Der Vergleich gegen die Tabelle vom 5.12. ist
**kein** Versionsvergleich: andere Stufen, anderer Korpus-Stand, andere Arme — gemessen
werden Versionsunterschiede nur A/B im selben Fenster.

**Abends desselben Tages auf 0.1.84 geholt** (`REINSTALL=1` in `.env.q4`, 104 s Setup, dann
A/B mit identischen Flags): Prefill unverändert (48k **4373/s**, 251k **4338/s**, 1M
**2406/s**), Decode-Median **78,2 → 105,3 t/s**, Bank-Decode 1k 87,8 → 97,6 / 48k 48,7 →
57,9 / 251k 34,6 → 38,5. Zwei Dinge änderten sich im selben Fenster: die Engine
(0.1.74.1 → 0.1.84) **und** der MTP-Draft-Layer — der Setup-Lauf meldet „Updating the draft
layer to Qwen's new version (about 1.7 GB)" und holt ihn aus Qwens offiziellem
BF16-Checkpoint. Upstream nennt für die neue MTP-Fassung die mittlere akzeptierte
Kettenlänge **2,51 → 3,07** (UD-Q4_K_XL, 3 Drafts), der Gewinn sitzt in Draft 2 und 3 —
`--spec 3` schöpft das aus, eine saubere Trennung Engine/Drafter ist nicht mehr möglich
(altes `mtp-rt` beim Update ersetzt). Upstreams Prompt-Gewinne (×1,15 … ×2,00 auf RX 7900)
sind auf der GGUF-Route **nicht** angekommen. Zahlen: `docs/PERFORMANCE.md`,
„Qwen4 auf Engine 0.1.84 geholt".

---

## Dokumentation

| Datei | Inhalt |
|---|---|
| `README.md` | Anleitung für den menschlichen Nutzer: Einrichtung, Betrieb, API, Fehlerbild |
| `docs/PLAN.md` | Plan, Architektur-Entscheidungen, ecryptfs-Befund, Kontext-Budget |
| `docs/PERFORMANCE.md` | Messwerte, Kontextmaximum, Vergleich zu llama.cpp |
| `docs/COMPARISON-27B.md` | Head-to-Head Flash-Next vs. 27B |
| `docs/VISION.md` | Bild-Token-Messung (300 vs. 500) |