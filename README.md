# Strata — Qwen3.8-Flash-Next auf AMD (Podman)

Lokaler LLM-Server: **Qwen3.8-Flash-Next IQ3_S** mit [Strata](https://github.com/Niko1221/Strata)
0.1.42 auf einer **AMD RX 7900 XTX** (gfx1100, HIP/ROCm). OpenAI-kompatible API auf
**Port 8090**, 131072 Kontext, int8-KV-Cache, MTP, Bildverstehen über CPU-Encoder.

Gemessene Werte auf dieser Maschine: **~64 Token/s Decode**, 500–3400 Token/s Prefill,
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
# {"status": "ok", "max_context": 131072, "model": "qwen3.8-flash-next-iq3_s",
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

---

## Konfiguration

Alles in `.env` (Vorlage und ausführliche Kommentare: `.env.example`).

| Variable | Standard | Bedeutung |
|---|---|---|
| `API_KEY` | — | Pflicht bei LAN-Zugriff. Erzeugen: `openssl rand -hex 32` |
| `STRATA_DATA_DIR` | `/var/lib/strata-data` | Muss auf ext4 liegen, sonst kein `O_DIRECT` |
| `CONTEXT` | `131072` | `262144` ist möglich und getestet, kostet im mittleren Bereich den halben Prefill |
| `MODEL` | `IQ3_S` | Auch `Q2_0`, `IQ2_XS`, `IQ3_XXS` — andere Quantisierungen brauchen anderen Download |
| `KV` | `int8` | KV-Cache-Quantisierung: `int8`, `q4_0` oder `k8v4`. In diesem Setup nicht durchgemessen |
| `VISION_TOKENS` | `300` | Mehr bringt messbar nichts (siehe [docs/VISION.md](docs/VISION.md)) |
| `PLE_IO` | `auto` | `auto` wählt `direct` wenn möglich, sonst `mmap` |
| `REINSTALL` | `0` | Nur zum Umkonfigurieren auf `1` setzen, danach wieder auf `0` |

**Konfiguration ändern** (z. B. Kontext auf 262144):

```bash
sed -i 's/^CONTEXT=131072/#CONTEXT=131072/; s/^#CONTEXT=262144/CONTEXT=262144/' .env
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

---

## Weiterführende Dokumente

| Datei | Inhalt |
|---|---|
| [docs/PLAN.md](docs/PLAN.md) | Architektur-Entscheidungen, ecryptfs-Befund, Kontext-Budget |
| [docs/PERFORMANCE.md](docs/PERFORMANCE.md) | Messwerte, Kontextmaximum, Vergleich zu llama.cpp |
| [docs/COMPARISON-27B.md](docs/COMPARISON-27B.md) | Direktvergleich Flash-Next gegen Qwen3.8-27B |
| [docs/VISION.md](docs/VISION.md) | Bildtoken-Messung (300 gegen 500) |
| [AGENTS.md](AGENTS.md) | Kurznotizen für Automatisierung/Agenten (Fallen, Grenzen) |
