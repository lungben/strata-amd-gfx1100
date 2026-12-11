# Strata — Qwen3.8-Flash-Next auf AMD (Podman)

Lokaler LLM-Server: **Qwen3.8-Flash-Next IQ3_S** mit [Strata](https://github.com/Niko1221/Strata)
0.2.22 auf einer **AMD RX 7900 XTX** (gfx1100, HIP/ROCm). OpenAI-kompatible API auf
**Port 8090**, 262144 Kontext (131k KV-Zellen in der VRAM, der Rest des KV-Caches in RAM),
int8-KV-Cache, MTP, Bildverstehen über CPU-Encoder. Gepinnt ist der Tag in
`compose.yaml` und `Containerfile` (`STRATA_REF`).

Gemessene Werte auf dieser Maschine: **~65–69 Token/s Decode** (reine Generation),
1400–8800 Token/s Prefill je nach Kontext,
Bildangaben werden zuverlässig gelesen. Details in [docs/PERFORMANCE.md](docs/PERFORMANCE.md).

---

## Voraussetzungen

| | |
|---|---|
| GPU | AMD RX 7900 XT/XTX (gfx1100). Andere AMD-Architektur: `GFX_ARCH` in `compose.yaml` ändern |
| RAM | 64 GB. Der Dienst belegt dauerhaft ~51 GiB (Experten-Arena), KV-Cache in der VRAM |
| Platte | ~90 GB auf **ext4**. Das verschlüsselte Home (ecryptfs) funktioniert nicht — siehe unten |
| Software | Podman + podman-compose. Kein System-ROCm nötig (kommt in die venv des Images) |

**Wichtig:** Strata und der llama.cpp-Server (`~/podman/llamacpp`) teilen sich dieselbe
Grafikkarte. Es kann **immer nur einer von beiden** laufen.

---

## Ersteinrichtung

```bash
# 1. Datenverzeichnis auf ext4 anlegen (einmalig, NICHT im Home)
sudo mkdir -p /var/lib/strata-data && sudo chown $USER /var/lib/strata-data

# 2. Konfiguration anlegen
cp .env.example .env
sed -i "s|API_KEY=.*|API_KEY=$(openssl rand -hex 32)|" .env

# 3. Image bauen (~5 min: 10 GB ROCm + Engine kompilieren)
podman compose build

# 4. Starten — beim ersten Start lädt der Dienst ~78 GB Modell (insgesamt ~87 GB Daten,
#    10–15 min bei schneller Leitung)
podman compose up -d
```

Bereit ist der Dienst, wenn `/health` `"loaded": true` meldet. Der Endpunkt antwortet
schon früher mit HTTP 200 — das entscheidende Feld ist `loaded`:

```bash
curl -s http://127.0.0.1:8090/health
# {"status": "ok", "max_context": 262144, "model": "qwen3.8-flash-next-iq3_s",
#  "images": true, "api_key": true, "loaded": true, "service": "strata"}
```

Der Modell-Download ist im Log sichtbar:

```bash
podman logs -f strata-iq3s
```

---

## Alltagsbetrieb

```bash
podman compose up -d                    # starten (läuft der Container schon: tut nichts)
podman compose stop                     # stoppen
podman logs -f strata-iq3s              # Log
podman ps --format "table {{.Names}}\t{{.Status}}"
```

`--force-recreate` ist im Alltag **nicht** nötig. Es wird nur nach einem Image-Neubau nötig:
podman-compose vergleicht nur seine eigene Konfiguration, nicht die Image-ID. Nach
`podman compose build` läuft deshalb das alte Image weiter, bis das Flag gesetzt wird.
Gemessen mit einem Wegwerf-Image: ohne Flag `MARKER=v1`, mit Flag `MARKER=v2`.

| Was du geändert hast | Kommando |
|---|---|
| nichts — nur neu starten | `podman compose up -d` |
| `.env` (Kontext, Modell, Vision-Tokens, Key) | `podman compose up -d`, zusätzlich `REINSTALL=1` — siehe unten |
| `compose.yaml` | `podman compose up -d` |
| `Containerfile` oder `entrypoint.sh` (also Image-Neubau) | `podman compose build && podman compose up -d --force-recreate` |

Nach dem Neustart braucht das Laden des Modells 1–3 Minuten; der PC kann dabei kurz hängen.

### Nach einem Systemstart (Desktop-Knopf)

Nach einem Neustart läuft kein Container. `./start.sh` räumt erst auf (`podman compose down`)
und fährt Strata dann hoch, bis das Modell wirklich bereit ist. Als Knopf auf dem Schreibtisch:

```bash
cp strata.desktop ~/Schreibtisch/ && chmod +x ~/Schreibtisch/strata.desktop
```

Das Skript prüft vorher, ob die NVMe mit den Modelldaten hängt und ob ein anderer Container
die Grafikkarte belegt — beides häufige Startbrüche — und meldet das Ergebnis auch als
Desktop-Benachrichtigung, falls das Terminal schon zu ist. `./start.sh --down` räumt nur auf.

Stoppen und Speicher freigeben: `./stop.sh`. Es nimmt den ganzen Container (`down`, nicht nur
`stop`) — die ~51 GB eingeloggter RAM und ~24 GB VRAM sind erst frei, wenn er weg ist — und
meldet danach den frei verfügbaren RAM (vorher ~8 GiB, nachher ~58 GiB). Die Engine bekommt
dabei SIGTERM und schreibt noch das gelernte Expertenprofil auf Disk. Der Page-Cache der
Modelldateien wird bewusst nicht geleert; der Kernel gibt ihn bei Bedarf selbst frei.

---

## Zwei Modelle auf einer Karte: Qwen4-35B-A3B umschalten

Auf der RX 7900 XTX passt **immer nur ein Modell** in die VRAM (die Monitore hängen an
der Karte). Deshalb ist Qwen4-35B-A3B (UD-Q4_K_XL, 35B mit 3 aktiven Milliarden) ein
**zweiter, abschaltbarer Dienst** mit eigenem Port, eigenem Datenverzeichnis und eigener
`.env.q4` — nicht ein zweiter laufender Dienst:

```bash
./use-model.sh q4        # Qwen4-35B-A3B, Port 8091  (stoppt zuerst Flash-Next)
./use-model.sh iq3s      # Qwen3.8-Flash-Next IQ3_S, Port 8090 (zurueck zur Produktion)
```

Das Skript hält ~20 s an, bevor es den anderen Container stoppt, fährt dann den
gewünschten hoch und wartet, bis `/health` antwortet. Es bricht ab, solange ein
Messlauf (`tests/ab-*.sh`) läuft.

**Wichtig für den eigenen Arbeitsalltag:** der Assistent läuft auf dem Modell, das
`use-model.sh q4` herunterfährt — die laufende Unterhaltung endet mit dem Stop. Also
umschalten, wenn nichts mehr offen ist.

Der erste Start von `strata-q4` installiert: er erkennt die zwei vorhandenen
Shard-Dateien (kein erneuter Download), holt die vorgebaute Engine der Geometrie
`q4_lite` für die RX 7900 (209 MB, aus dem signierten Update-Feed), baut daraus die
Trunk-Ansicht (~24 GB) und den Pack und legt den MTP-Laufzeit-Layer an. Das ist Arbeit
für Disk und CPU, der Port ist solange zu. Ohne die ~26 GB vorbereitete Dateien auf der
NVMe startet nichts. Sie liegen unter `/var/lib/strata-data/q4-test/models` — trotz des
Namens die **einzige** Kopie dieser GGUFs auf dem Rechner (die zweite im llama.cpp-Cache ist
2026-12-05 gelöscht). Warum der Ordner nicht gelöschter Testkram ist, steht dort in
`README-NICHT-LOESCHEN.txt`; ein Umbenennen verlangt den Pfad in `.env.q4` (`Q4_MODEL_DIR`)
und danach ein Recreate des q4-Dienstes.

Für die Installation allein (ohne das Modell auf die Karte zu lassen) gibt es
`SETUP_ONLY=1` in `.env.q4`, eingerichtet von `./tests/q4-install.sh`. Das ist der Weg,
während der Produktionsdienst läuft.

---

## Konfiguration

Alles in `.env` (Vorlage und ausführliche Kommentare: `.env.example`).

| Variable | Standard | Bedeutung |
|---|---|---|
| `API_KEY` | — | Pflicht bei LAN-Zugriff. Erzeugen: `openssl rand -hex 32` |
| `STRATA_DATA_DIR` | `/var/lib/strata-data` | Muss auf ext4 liegen, sonst kein `O_DIRECT` |
| `CONTEXT` | `262144` | Volle trainierte Länge. Zusammen mit `--kv-resident 131072` in `ENGINE_ARGS` (KV-Streaming): 131k KV-Zellen in der VRAM, der Rest in gepinntem RAM. Ohne dieses Flag kostet 262144 im mittleren Bereich den halben Prefill |
| `MODEL` | `IQ3_S` | Auch `Q2_0`, `IQ2_XS`, `IQ3_XXS` — andere Quantisierungen brauchen anderen Download |
| `KV` | `int8` | KV-Cache-Quantisierung: `int8`, `q4_0` oder `k8v4`. In diesem Setup nicht durchgemessen |
| `VISION_TOKENS` | `300` | Mehr bringt messbar nichts (siehe [docs/VISION.md](docs/VISION.md)) |
| `PLE_IO` | `auto` | `auto` wählt `direct` wenn möglich, sonst `mmap` |
| `REINSTALL` | `0` | Nur zum Umkonfigurieren auf `1` setzen, danach wieder auf `0` |

**Konfiguration ändern** (Beispiel: zurück auf 131072 ohne KV-Streaming):

```bash
sed -i 's/^CONTEXT=262144/#CONTEXT=262144/; s/^# CONTEXT=131072/CONTEXT=131072/' .env
sed -i 's/ --kv-resident 131072//' .env      # sonst streamt die Engine weiter
sed -i 's/^REINSTALL=0/REINSTALL=1/' .env
podman compose up -d
# danach REINSTALL wieder auf 0 — sonst schreibt setup.py die Config bei jedem Start neu
```

Das `REINSTALL=1` ist hier der entscheidende Teil, nicht das Startkommando: `.env`-Änderungen
erledigt podman-compose von selbst. Aber `setup.py` schreibt seine Config nur neu, wenn es
umkonfiguriert wird — ohne das Flag starten die alten Werte aus `/data/config` weiter.

Einmal gesetzte Werte merkt sich Strata: ein **leeres** `VISION_TOKENS=` setzt **nicht**
auf den Standard zurück. Immer explizit den gewünschten Wert hinschreiben.

### Laufende Anfragen ohne Umkonfiguration anpassen

Ein Teil der Einstellungen liegt nicht in `.env`, sondern in Stratas Laufzeit-Config
(`/data/config/strata-iq3_s.json`) und lässt sich über den Dienst selbst lesen und schreiben:

```bash
curl -s -H "Authorization: Bearer $API_KEY" http://127.0.0.1:8090/config | python3 -m json.tool
curl -s -X POST -H "Authorization: Bearer $API_KEY" -H "Content-Type: application/json" \
     -d '{"set": {"fit_max_tokens": true}}' http://127.0.0.1:8090/config
```

Dazu gehören `fit_max_tokens` (ein zu großes `max_tokens` kürzen statt mit 400 ablehnen —
hier aktiviert), `reasoning_budget_tokens` (Denkbudget jeder Anfrage), `sampling.*`
(Standardwerte für Anfragen ohne Sampling-Angabe) oder `idle_unload_s`. **Wirksam wird
jede Änderung erst ab dem nächsten Modell-Start**, die Antwort sagt das:

```bash
podman restart strata-iq3s     # danach 1–3 Minuten Ladezeit
```

Netzwerk- und Sicherheits-Keys (`host`, `api_key`, `cors_origins`) sowie die Engine-Argumente
sind bewusst nicht auf diesem Weg änderbar — die gehören in `.env`.

### Engine-Flags abstimmen (`ENGINE_ARGS`)

Die Engine-Argumente schreibt `setup.py` selbst. Handgesetzte Flags in der Config überleben
ein `REINSTALL=1` **nicht** — zurückgeholt werden daraus nur `--expert-profile` und
`--expert-profile-save` (`setup.py:3926`). Deshalb gibt es in `.env` die Variable
`ENGINE_ARGS`: `entrypoint.sh` schreibt sie bei **jedem** Start in die Config, prüft die
Flag-Namen gegen die Engine-Hilfe und verwirft unbekannte (ein Tippfehler kann den Dienst
nicht crash-loopen). Im Log steht, was gesetzt wurde:

```bash
podman logs strata-iq3s 2>&1 | grep ENGINE_ARGS
# ENGINE_ARGS gesetzt: --expert-profile-save /data/packs/iq3_s/profile-learned.bin
```

**Aktiv: `--expert-profile-save`.** Die Engine lernt während des Betriebs, welche Experten
die Unterhaltung in der VRAM-Stufe braucht. Ohne dieses Flag ist dieses Wissen nach jedem
Neustart weg, und der Start läuft wieder mit dem ausgelieferten Profil. Gespeichert wird
alle 10 Minuten zwischen Anfragen und beim sauberen `podman stop`. Upstream misst für ein
eigenes Profil das **2,5–3,1-fache** gegenüber dem ausgelieferten (256K auf einer 16-GB-Karte).

Nach der ersten Speicherung **kann** `--expert-profile` auf die gelernte Datei zeigen — dann
startet der Dienst mit der Rangfolge für diesen Rechner statt mit der allgemeinen:

```bash
ls -l /var/lib/strata-data/packs/iq3_s/profile-learned.bin   # 196 KB, wird alle 10 min aktualisiert
ENGINE_ARGS=--expert-profile /data/packs/iq3_s/profile-learned.bin --expert-profile-save /data/packs/iq3_s/profile-learned.bin
```

**Ausprobiert, auf dieser Kiste ohne Gewinn** (Prefill 1178 gegen 1192, Decode 50,8 gegen
51,1 tok/s). Der Experten-Cache hält 7168 von rund 12000 Experten — bei 86 % Treffern ist die
Rangfolge nicht der Engpass. Upstreams 2,5–3,1× gelten für 16-GB-Karten bei 256K, wo der Cache
anteilig viel kleiner ist. Auf fremdem Traffic war die Trefferquote mit gelerntem Profil sogar
niedriger (62 % gegen 79 %), weil es sich auf das eigene Arbeitsmuster spezialisiert. Der
Dienst startet deshalb weiter mit dem ausgelieferten Profil; die Datei wird trotzdem
gepflegt, denn der Cache ist mit 7075 Experten jetzt etwas knapper als bei 131072 (7170) —
ohne KV-Streaming wären es bei 262144 sogar nur 6152.

**`--calibrate`** misst die Rechner-abhängigen Werte neu: `--pcie-frac` (Anteil der fehlenden
Experten, die kopiert statt per CPU gerechnet werden), `--spec-min-p` (wie sicher der
Draft-Ebene ein weiteres geratenes Token sein darf), `--pool-workers` (CPU-Threads) und die
Cache-Anpassung. Kosten: **15–30 Minuten**, der PC ist dabei beschäftigt und der Dienst nicht
erreichbar. Behalten wird ein Wert nur, wenn er mehr als 3 % schneller ist.

Gemacht wird das über `.env` — **nicht** über einen Wegwerf-Container:

```bash
# in .env:  CALIBRATE=1
podman compose up -d --force-recreate     # kalibriert beim Start, dann normal hochfahren
# danach in .env wieder:  CALIBRATE=0
```

Der Umweg über `podman run --entrypoint … setup.py --calibrate` ist eine Falle: ohne den
Config-Symlink, den erst `entrypoint.sh` anlegt, findet `setup.py` keine Installation und
läuft den kompletten Setup-Durchlauf — gemessen: 47 GB IQ3_XXS heruntergeladen und ein
zweites Modell installiert, statt zu messen.

**Ergebnis des Laufs vom 2026-10-11**, seitdem in `ENGINE_ARGS` gesetzt:

| Wert | Vorher | Gemessen | Messrunde (Median) |
|---|---|---|---|
| `--pcie-frac` | 0,55 (Default) | **0,35** | 71,4 tok/s gegen 64,2 bei 0,55 |
| `--spec-min-p` | 0,5 | **0,70** | 73,8 gegen 72,1 |
| `--pool-workers` | 7 | 7, bestätigt | 73,1 gegen 69,5 / 65,4 / 51,2 bei 5 / 4 / 2 |
| Cache-Anpassung | Default | **`--adapt-every 1 --adapt-swaps 80 --adapt-decay 0.97`** | **81,7** gegen 75,4 tok/s |

Effekt im Benchmark (3 Runden, Median, wie weiter oben gemessen): Decode 63,9 → **68,2** tok/s
bei 1k Kontext, 61,1 → **63,4** bei 49k, 58,2 → **60,3** bei 92k, 59,6 → **60,6** bei 116k.
Prefill 497 → **505**, 1154 → **1185**, 2270 → **2346**, 3403 → **3547** Tokens/s.
Durchhaltend **+2 bis +7 %** über den ganzen Kontext.

Die Werte stehen absichtlich in `ENGINE_ARGS` und nicht nur in der Config: `setup.py` schreibt
sie beim Kalibrieren in `args`, dabei ersetzt sein Schreibvorgang den Config-Symlink durch eine
Datei im Image-Layer — ein Recreate wirft die Messung also wieder raus. `entrypoint.sh` holt sie
direkt nach der Messung ins Volume zurück, und `ENGINE_ARGS` stellt sie bei jedem Start sicher.
Die Messung selbst merkt sich Strata zusätzlich in `settings.json`; das Image setzt
`XDG_CONFIG_HOME=/data/.config`, die Datei liegt also von selbst im Volume
(`<Datenverzeichnis>/.config/strata/settings.json`) und `setup.py` holt sie bei einem
`REINSTALL=1` über `setup_calibration()` (`setup.py:4187`) zurück.

**Gesetzt: `--kv-resident 131072` (KV-Streaming).** Bei `CONTEXT=262144` hält die Engine
131.072 KV-Zellen je Attention-Layer in der VRAM (1,80 GB — exakt wie bei 131072) und legt
den ganzen KV-Cache zusätzlich in gepinntem RAM; die freiwerdende VRAM geht an die
Experten. Der Experten-Cache hält dadurch **7075 statt 6152** Experten, und der in
[docs/PERFORMANCE.md](docs/PERFORMANCE.md) gemessene halbe Prefill bei ~96k verschwindet:
Prefill und Decode bis 117k liegen im Messrauschen des 131072er-Betriebs, ein kalter
185k-Prompt liest mit 1.459 Tokens/s so schnell wie ein kalter 115k-Prompt in der VRAM-Stufe
(1.457). Gestreamt wird erst oberhalb von 131k — kürzere Unterhaltungen laufen unverändert.
Der Preis ist RAM: 3,6 GB festgehalten, freier RAM fällt von ~9,1 auf ~5,2 GiB.

**Ausgemessen und nicht gesetzt:**

| Flag | Befund auf dieser Kiste |
|---|---|
| `--kv-grow` | Bewirkt nichts. Bei 131072: 7168 Experten, Prefill 1177 gegen 1192 Tokens/s (Rauschen). Bei 262144: ebenfalls 6152 — exakt der Wert ohne Flag. `--expert-cache auto` bemisst an `--max-context`, unabhängig davon, wie viel KV davon erreicht wird |
| `--expert-profile` auf das gelernte Profil | Neutral: Prefill 1178 gegen 1192, Decode 50,8 gegen 51,1 Tokens/s. Bei 7168 von rund 12000 Experten ist die Rangfolge nicht der Engpass |
| `--conversation-cache-mib` | Strata empfiehlt das erst ab **24 GiB freiem RAM** (`AGENT_CACHE_FREE_GB`); hier sind es 8,6 GiB. Der Tipp wurde beim Setup deshalb nie gedruckt |
| `--batch` | Braucht VRAM pro Slot — die Karte ist bei 24,4/25,75 GiB |
| `--vram-elastic` | NVIDIA-only |

---

## Den Dienst ansprechen

```bash
KEY=$(grep '^API_KEY=' .env | cut -d= -f2)

curl -s http://127.0.0.1:8090/v1/chat/completions \
  -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
  -d '{"model": "qwen3.8-flash-next-iq3_s",
       "messages": [{"role": "user", "content": "Hallo!"}],
       "max_tokens": 200, "reasoning_effort": "medium"}'
```

Im LAN: `http://<rechner-ip>:8090/v1`. Jeder Client, der OpenAI-redet, funktioniert ohne
Anpassung (Open WebUI, Continue, …). `reasoning_effort`: `none`, `low`, `medium`, `high` —
unbekannte Werte geben 400 zurück statt still auf einen Default zu fallen.

**In OpenCode** ist der Dienst bereits als Standard-Modell eingerichtet
(`~/.config/opencode/opencode.jsonc`, Key in `~/.config/opencode/strata.key`).
Auswahl in OpenCode: `/models` → `strata/qwen3.8-flash-next-iq3_s`.
Dort steht `limit.context: 262144` — OpenCode compaktiert bei diesem Wert, nicht bei dem,
was der Server kann. Nach einer Änderung an der Datei braucht OpenCode einen Neustart
(`opencode service restart`); der Dienst läuft auf diesem Modell, der Neustart wirft also
auch die eigene Sitzung.

### Open WebUI auf einem anderen Rechner

Verbunden über die **verkabelte** Schnittstelle — `enp14s0` hat die Default-Route
(metric 100), das WLAN `wlp15s0` steht daneben bei metric 600:

| Feld | Wert |
|---|---|
| URL | `http://<server-ip>:8090/v1` (LAN-Adresse dieser Maschine, hier die verkabelte `enp14s0`) |
| API-Key | identisch zu `API_KEY` in `.env` |
| Modell | kommt automatisch aus `/v1/models`: `qwen3.8-flash-next-iq3_s` |

Pro Modell: `max_tokens` **32000**, alle Felder mit dem Zusatz `(Ollama)` **leer** lassen,
Funktionsaufruf *Auto*, Reasoning Effort *Standard* (leer), Streaming an.

Open WebUI hat bei einer OpenAI-Verbindung **kein einstellbares Kontextfenster pro Modell** —
die Modellgrenze kommt vom Server. Der Ersatz ist die Kontextverdichtung:
*Einstellungen → Experience → Interface → „Schwellwert für Kontextverdichtung"* auf
**100000**. Oberhalb verdichtet sie die ältesten rund 60 % der Unterhaltung. Nicht zu
verwechseln mit dem RAG-Kontextfenster unter *Einstellungen → Documents* (Standard 2048).

Durchgetestet mit diesem Server: Bildanhnge als base64-`data:`-URL werden gelesen, Streaming
funktioniert, Denkprozesse kommen als `reasoning_content` zurück, `tools`/`tool_choice` werden
unterstützt. `reasoning_effort` akzeptiert nur `none`/`low`/`medium`/`high`/`xhigh` — alles
andere ist HTTP 400, kein stiller Fallback.

**Firewall:** `ufw` ist aktiv. Ob 8090 durchgereicht wird, lässt sich nur von der anderen
Maschine aus prüfen:

```bash
curl -s -m 5 http://<server-ip>:8090/health     # auf dem anderen Rechner ausfuehren
# /health antwortet ohne Key. Bei Timeout oder keine Verbindung:
sudo ufw allow from <client-ip> to any port 8090 proto tcp
```

---

## Messen und testen

Die Skripte in `tests/` lesen den Key aus der Umgebung, nicht aus `.env` — erst exportieren.
`perf.py` und `bench-context.py` brauchen nur die Python-Standardbibliothek, die vier
Vision-Skripte zusätzlich **Pillow** (`python3 -m pip install pillow`).

```bash
export API_KEY=$(grep '^API_KEY=' .env | cut -d= -f2)

python3 tests/perf.py http://127.0.0.1:8090 strata 65536 400  # Prefill und Decode getrennt
python3 tests/bench-context.py                               # Durchsatz über Kontextstufen
python3 tests/test_vision.py                                 # Bildverstehen, Grundprüfung
python3 tests/vision_tokens_hard.py                          # kleine Schrift, dichte Tabellen
python3 tests/vision_doc_test.py                             # A4-Dokument, Worst Case
```

`tests/perf.py` und `tests/bench-context.py` benutzen echte Dateien aus `~/podman/llamacpp`
als Füllmaterial. Künstlich wiederholter Text würde die Vorhersage-Tabelle des Modells
treffen und viel zu hohe Werte zeigen.

Vergleichsmessungen gegen llama.cpp: nur mit gestopptem Strata-Container, und llama-server
vor **jeder** Kontextstufe neu starten (`podman restart llama-server`).

---

## Wenn etwas nicht läuft

| Symptom | Ursache und Hilfe |
|---|---|
| Container startet immer wieder neu (`RestartCount` steigt) | Datenverzeichnis kann kein `O_DIRECT` → auf ext4 umziehen oder `PLE_IO=mmap` setzen. Zählen: `podman inspect strata-iq3s --format '{{.RestartCount}}'` |
| Änderungen an `.env` zeigen keine Wirkung | `REINSTALL=1` fehlt — `setup.py` übernimmt alte Werte aus `/data/config`. Image-Neubau dagegen braucht `--force-recreate` |
| Decode nur ~23 Token/s | Daten liegen auf ecryptfs, Engine läuft mit `mmap` → Daten auf ext4 legen |
| Ab ~113k Prompt-Tokens bricht die Anfrage ab | Folgen des `mmap`-Fallbacks, siehe Zeile darüber |
| HTTP 401 | Key vertippt, oder beim Auslagern in eine Datei ein Newline mit übernommen |
| HTTP 400 „Kontextüberschreitung" | Prompt zu lang. Faustregel hier: 2,8 Token pro Wort (Code dichter als Prosa). `max_tokens` allein ist seit aktiviertem `fit_max_tokens` kein Grund mehr für 400 |
| Änderung über `POST /config` war nach einem Recreate weg | Der Schreibvorgang ersetzt den Symlink `/opt/strata/strata-<modell>.json` durch eine echte Datei im Image-Layer. `entrypoint.sh` holt sie beim nächsten Start ins Volume zurück |
| llama.cpp startet nicht / OOM | Strata läuft noch — GPU ist belegt. `podman compose stop` |
| Anderer Rechner kommt nicht an Port 8090 heran | `ufw` ist aktiv. Test von der anderen Maschine: `curl -s -m 5 http://<server-ip>:8090/health` (antwortet ohne Key). Freischalten: `sudo ufw allow from <client-ip> to any port 8090 proto tcp`. Benutzen Sie die verkabelte Adresse (`enp14s0`, sie hat die Default-Route), nicht die WLAN-Adresse |

---

## Weiterführende Dokumente

| Datei | Inhalt |
|---|---|
| [docs/PLAN.md](docs/PLAN.md) | Architektur-Entscheidungen, ecryptfs-Befund, Kontext-Budget |
| [docs/PERFORMANCE.md](docs/PERFORMANCE.md) | Messwerte, Kontextmaximum, Vergleich zu llama.cpp |
| [docs/COMPARISON-27B.md](docs/COMPARISON-27B.md) | Direktvergleich Flash-Next gegen Qwen3.8-27B |
| [docs/VISION.md](docs/VISION.md) | Bildtoken-Messung (300 gegen 500) |
| [AGENTS.md](AGENTS.md) | Kurznotizen für Automatisierung/Agenten (Fallen, Grenzen) |
