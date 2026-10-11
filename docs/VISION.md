# Vision in Strata (Qwen3.8-Flash-Next IQ3_S)

Strata nutzt auf AMD den **CPU-Encoder** (`--vision cpu`): `engine/strata-vision`
liest das Bild mit `mmproj-Qwen3.8-Flash-Next-BF16.gguf` auf der CPU und schickt
dem Modell Bild-Token statt Pixel. Ein GPU-Encoder existiert für AMD noch nicht.

**Gemessen am 2026-10-11, RX 7900 XTX / 7800X3D, Strata 0.1.42 (HIP, gfx1100).**

---

## Antwort: Nein, 500 Bild-Token bringen hier nichts

Gemessen mit 11 Testbildern in drei Schwierigkeitsstufen, identische Bilder bei
beiden Werten:

| Teststufe | 300 Token (Default) | 500 Token |
|---|---|---|
| Standard (4 Bilder: Form, Zählen, Text, 1024²) | **4/4**, 4,4 s/Bild, Ø 291 Prompt-Token | **4/4**, 4,2 s/Bild, Ø 300 Prompt-Token |
| Hart (5 Bilder: 6-px-Schrift, 10-px-Zahl, 25-Zeilen-Tabelle, Legende, 12 Balken) | **5/5**, 3,2 s, Ø 264 | **5/5**, 4,3 s, Ø 343 |
| Dokument-Worst-Case (A4 900×1270, 7-px-Schrift) | **2/2**, 4,7 s, 308 Token | **2/2**, 5,9 s, **496** Token |
| **Gesamt** | **11/11** | **11/11** |

**Genauigkeit identisch. Kosten bei 500:** +26 % bis +34 % Kodierzeit und bis zu
+188 Kontext-Token pro großem Bild.

Der A4-Test ist der aussagekräftigste: Eine komplette Seite in 7-px-Schrift —
inklusive Fußzeile „Seite 7 von 12 - Abteilung 42" — wird bei 300 Token korrekt
gelesen. Es gibt auf dieser Hardware also noch Luft nach oben, bevor mehr Tokens
überhaupt etwas kaufen.

### Was 500 Token tatsächlich kostet, je nach Bildgröße

| Bild | Prompt-Token bei 300 | bei 500 | Differenz |
|---|---|---|---|
| 420×260 (eine Zahl) | 129 | 129 | 0 |
| 720×300 (Screenshot) | 230 | 230 | 0 |
| 820×300 (Feinschrift) | 259 | 259 | 0 |
| 900×640 (Tabelle) | 308 | 496 | +188 |
| 1000×520 (Diagramm) | 312 | 520 | +208 |
| 900×1270 (A4) | 308 | 496 | +188 |

Kleine Bilder erreichen die Grenze nicht — dort ändert sich **gar nichts**. Erst ab
~700×450 werden es echte Bild-Token, und dort sind es +190 bis +210.

---

## Einstellungen

```bash
# .env
VISION_TOKENS=300      # Stratas CPU-Vorgabe; 1024 wäre das GPU-Maximum
```

**Wichtig:** `setup.py` merkt sich einen einmal gesetzten Wert
(`vision_tokens()`, `setup.py:4431`, „a setup run again keeps it"). Ein leeres
`VISION_TOKENS=` stellt **nicht** auf 300 zurück — der alte Wert bleibt stehen.
Zum Ändern immer explizit setzen, dann `REINSTALL=1`, `podman compose up -d`, danach
`REINSTALL=0`. (`--force-recreate` ist hier nicht nötig — `.env`-Änderungen erledigt
podman-compose von selbst, siehe AGENTS.md, Falle 1.)

Nach dem Umschalten prüfen:

```bash
python3 -c "import json;print(json.load(open('/var/lib/strata-data/config/strata-iq3_s.json'))['vision'])"
# -> {'gpu': False, 'max_tokens': 300, ...}
```

### Wann 500 (oder mehr) doch sinnvoll wären

- Gescannte PDFs mit echter kleiner Schrift in hoher Auflösung (DPI > 200)
- Screenshots mit sehr feinen Details (Grafiken mit 6-px-Beschriftung)
- OCR-Anwendungen, bei denen ein Fehlschlag teurer ist als zwei Sekunden mehr

Dann ist 500 der vernünftige erste Schritt, **1024** der nächste — Setup warnt
dann selbst: *„on the CPU a picture takes longer to encode the more tokens it
gets (several seconds more at 1,024 than at 300)"*.

---

## Kostenrahmen

- **Zeit:** 1–6 s pro Bild (Kodieren + Prefill + Decode). Der Encoder läuft auf
  der CPU und konkurriert mit den Decode-Threads um die 8 Kerne, während die
  GPU ohnehin bei 99 % hängt.
- **Cache:** Derselbe Bild-Hash wird vom Server wiederverwendet — eine
  Wiederholung derselben Frage kostet **0,3 s** statt 4 s. Für Bildserien
  (Screenshots, mehrere Ansichten) ist das der eigentliche Hebel.
- **Kontext:** Bei 131.072 Kontext sind 200 Token pro Bild vernachlässigbar
  (0,15 %). Erst bei 20+ Bildern pro Chat wird es relevant.

## Testwerkzeuge

| Datei | Zweck |
|---|---|
| `tests/test_vision.py` | Basis-Test (Form, Zählen, Text, Auflösung, WebP, Cache) |
| `tests/vision_tokens_bench.py` | realistische Bilder, mittlere Schwierigkeit |
| `tests/vision_tokens_hard.py` | kleine Schrift, dichte Tabellen, Diagramme |
| `tests/vision_doc_test.py` | A4-Dokument mit 7-px-Schrift (Worst Case) |

Alle brauchen den API-Key:

```bash
cd ~/podman/strata
export API_KEY=$(grep '^API_KEY=' .env | cut -d= -f2)
python3 tests/vision_doc_test.py
```

## Formats

Getestet und funktionsfähig: **PNG** und **WebP** (WebP wird vom Server selbst
nach PNG konvertiert, 3,5 s, gleiches Ergebnis). Laut `serve/server.py` werden
JPEG/PNG/BMP/GIF direkt genommen; WebP/TIFF/AVIF via Pillow konvertiert.
Außerdem akzeptiert die API lokale Dateipfade und HTTP(S)-URLs als Bildquelle.