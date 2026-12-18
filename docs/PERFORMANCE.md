# Performance — Strata IQ3_S auf RX 7900 XTX (Podman)

Vergleichsbasis: `~/podman/llamacpp/performance.md` (llama.cpp, Vulkan, Unsloth-Fork-Prebuilt
`b10840-mix-d5c17a0`, `qwen3.8_flash_next`, UD-IQ3_XXS + MTP-Head Q4_K_M draft-2).

**Stand: 2026-10-11** · Engine 0.1.42 (HIP, gfx1100, aus dem Image gebaut) · Strata v0.1.42
· Kontext 131072 · KV int8 (in VRAM, KV-Streaming aus) · `--spec 4 --spec-min-p 0.5 --mtp`
· `--expert-cache auto` (7168 Experten, 13,59 GiB VRAM) · `--ple-io direct`

*Nachtrag 2026-10-12: Update auf v0.1.43 ohne Regression bestätigt (Prefill 1196,
Decode 59,3 @49k, im Streuband). Die Speed-Gewinne des Releases sind RDNA4-only;
gfx1100 verhält sich wie bisher. Alle Tabellen hier bleiben gültig.*

*Nachtrag 2026-10-16: Update auf v0.1.44.1 ohne Regression bestätigt. bench-context
(1k/49k/92k/116k): Prefill 507/1195/2349/3566, Decode-Median 68,2/63,1/61,0/62,3 —
gegen die Kalibrier-Werte von 0.1.43 (505/1185/2346/3547 bzw. 68,2/63,4/60,3/60,6)
im Streuband, bei 116k Kontext Decode +3 %.*

*Nachtrag 2026-10-18: Update auf v0.1.45, keine Regression — Antworten laut Release-Notes
byte-identical zu 0.1.44.1. Direkt-A/B gegen das alte Image (gleiche Maschine, gleiche
Stufen, ROUNDS=1): Prefill 49k/92k/116k 1207/1754/3525 → 1229/1783/3626 tok/s (+2 bis +3 %),
Decode warm unverändert. Zwei Lehrstücke: (1) die Tabellenwerte oben gelten für den
Korpus-Stand von 2026-10 — mit dem heutigen Inhalt von `~/podman/llamacpp` lesen BEIDE
Versionen ~1750/s bei 92k; Versionsvergleiche immer A/B, nie gegen alte Tabellen.
(2) `bench-context.py` ohne Argumente misst die Defaultstufen 1k/32k/64k/128k, nicht die
Stufen dieser Tabelle. Die 116k-Werte enthalten Prefix-Reuse (90k Tokens in 7 s aus dem
Prompt-Cache, weil jede Stufe denselben Corpus-Präfix nutzt).*

*Nachtrag 2026-10-18: `STRATA_HIP_WMMA=1` (Env in `.env`, opt-in seit 0.1.45, upstream nur
auf R9700 gemessen) auf gfx1100 aktiviert. A/B auf gleichen Stufen: Prefill 1238/1786/3638
→ 1466/2109/4242 tok/s (49k/92k/116k, **+17–18 %**), Decode-Mediane unverändert
(61,9/60,1/59,9 → 61,4/59,5/60,3). Log fehlerfrei, Antworten im Spot-Check korrekt.
Damit liegt die neue Prefill-Messlatte bei ~1470/2110/4240.*

---

## Test-Bedingungen

| Parameter | Wert |
|---|---|
| GPU | AMD Radeon RX 7900 XTX (24.560 MB nutzbar), GPU-Busy während Decode **99 %** |
| CPU | Ryzen 7 7800X3D, ~59 % Auslastung während Decode (≈ 4,7 von 8 Kernen) |
| RAM | 64 GB — Strata nutzt ~51 GiB resident (Expertenarena 50,3 GB) |
| Backend | HIP (ROCm 7.10.0a20251120 aus Stratas TheRock-Installation), gfx1100 |
| Datenverzeichnis | `/var/lib/strata-data` (**ext4**, O_DIRECT möglich) |
| KV-Cache | int8, in VRAM; Streaming aus (RAM reicht nicht: 62 GB Modell + 1,8 GB KV) |
| MTP | Strata `--spec 4 --spec-min-p 0.5 --mtp rt` (Default des Setups) |
| Messmethode | `tests/perf.py` (Prefill/Decode getrennt) und `tests/bench-context.py` (3 Runden, Median) |

**Füllmaterial:** echte Dateien aus `~/podman/llamacpp` (Markdown, Python, INI) — kein
künstlich repetitiver Text. Das ist wichtig: Stratas PLE-Tabelle trifft bei Wiederholung
praktisch jeden Token, was den Prefill um Faktor 60 schöngeredet (202.000 tok/s gemessen).

---

## Ergebnis 1: Decode (Antwort-Generierung)

3 Runden je Kontextgröße, 500 Output-Tokens, Median. Der Prompt liegt in der zweiten
Anfrage im Engine-Cache, die Zeit ist also echte Decode-Zeit bei gefülltem Kontext.

| Kontext (Tokens) | Prefill | Decode (3 Runden) | Median |
|---|---|---|---|
| 1.001 | 2,0 s (497 tok/s) | 52,4 / 63,9 / 64,6 | **63,9 tok/s** |
| 49.281 | 42,7 s (1.154 tok/s) | 52,9 / 61,1 / 62,6 | **61,1 tok/s** |
| 94.594 | 41,7 s (2.270 tok/s) | 24,2 / 58,2 / 59,8 | **58,2 tok/s** |
| 117.599 | 34,6 s (3.403 tok/s) | 40,5 / 59,6 / 60,1 | **59,6 tok/s** |

Längere Einzelläufe: **65,1 tok/s** (1.904 Tokens) und **67,4 tok/s** (1.500 Tokens).

**Decode ist über den ganzen Kontext nahezu flach: 63,9 → 59,6 tok/s (−7 % von 1K auf 118K).**
Die erste Runde nach einem Prefill ist jeweils langsamer (24–40 statt 58–64) — der Prefill
verdrängt Teile des Expert-Caches, der Median fängt das ab.

*Nach der [Kalibrierung](#kalibrierung-calibrate-auf-dieser-kiste-gemessen-2026-10-11) vom
2026-10-11 liegt diese Messlatte bei 68,2 / 63,4 / 60,3 / 60,6 tok/s.*

---

## Ergebnis 2: Prefill (Kontext lesen)

| Kontext | Strata (gemessen) | llama.cpp (performance.md) | Faktor |
|---|---|---|---|
| ~1.000 Tokens | 497 tok/s | ~19 tok/s (warm) | **26×** |
| ~49.000 Tokens | 1.154 tok/s | — | — |
| ~95.000 Tokens | 2.270 tok/s | — | — |
| ~118.000 Tokens | 3.403 tok/s | — | — |

Der Prefill skaliert bei Strata mit der Kontextgröße (größere Chunks amortisieren besser);
bei 118K ist ein **kompletter Turn-Kontext in 35 Sekunden** gelesen.

**Praktische Folge:** Ein 64K-Kontext, der über llama.cpp gelesen würde, braucht dort
**~56 Minuten** allein für das Einlesen (64.000 / 19 tok/s). Bei Strata: **~42 Sekunden**.

---

## Ergebnis 3: Praxisbetrieb (Live-Messung, nicht Benchmark)

Die Benchmarks oben messen kalte Einzelläufe. Diese Zahlengruppe stammt aus dem echten
Betrieb: **168 Anfragen einer einzigen OpenCode-Sitzung**, Kontext von 0,3k auf 97k wachsend.
Quelle: `podman logs strata-iq3s` (`done:`-Zeilen) und `GET /metrics`.

### Decode — Benchmark bestätigt, im Hochkontext leicht darüber

| Kontextband (Tokens) | n | Median | min | max |
|---|---|---|---|---|
| 0–2.000 | 18 | 65,2 | 45,2 | 84,3 |
| 30.000–50.000 | 37 | 68,0 | 61,6 | 80,9 |
| 50.000–70.000 | 53 | 67,0 | 52,4 | 79,9 |
| 70.000–90.000 | 36 | 63,2 | 51,3 | 79,2 |
| 90.000–110.000 | 13 | 67,5 | 60,1 | 79,8 |

Gesamt über 154 Anfragen mit ≥50 Output-Tokens: **Median 66,5 tok/s**, Mittel 67,1,
p10 61,0 / p90 73,8, Spannweite 45,5–84,3. Über die Sitzung kein Abfall
(71,9 → 65,5 tok/s, folgt nur dem Kontextwachstum).

Der Benchmark sagt für denselben Kontext 58,2–59,6 tok/s voraus — die Praxis liegt
**6–15 % darüber**. Ursache: im Betrieb arbeitet die Engine auf warmem Expert-Cache
(86,1 % Treffer median), der Benchmark hat den Cache mit dem Riesen-Prefill teilweise verdrängt.

### Prefill — die Benchmark-Zahlen treten im Betrieb praktisch nie auf

Von 8,69 Mio Prompt-Tokens waren **7,95 Mio (91,4 %) bereits im KV-Cache**. Nur 8,6 %
werden tatsächlich gelesen. Deshalb:

| Blickwinkel | Wert |
|---|---|
| Auf die neuen Tokens gerechnet, über die ganze Sitzung | **983 tok/s** |
| Pro Anfrage, Median | 141 tok/s |
| Große Nachladung: 8.192 neue Tokens in 7,6 s | **1.080 tok/s** |
| Wandzeit pro Turn (Prompt lesen) | Median **1 s**, max 77 s |

Der Median von 141 tok/s pro Anfrage ist kein Defekt: Typische Turns bringen nur 20–300
neue Tokens mit, deren Zeit von der fixen KV-Cache-Restore-Laufzeit dominiert wird
(20 Tokens in 300 ms). Die 497–3.403 tok/s aus Ergebnis 2 gelten für **kalten** Prefill —
im Betrieb ist die relevante Größe die Wandzeit pro Turn, und die liegt bei ~1 Sekunde.

### Engine-Gesundheit während der Sitzung

`--ple-io direct` aktiv (Schnellpfad, nicht der mmap-Fallback). Expert-Cache 86,1 % Treffer
(63,8–95,7 %), PCIe-Nachladung 7–14 % der gerouteten Experten. GPU 100 % Auslastung,
24,7 / 25,75 GiB VRAM, 57 °C, **320 W von 327 W Limit** — die Karte liegt dauerhaft am
Power-Limit, das ist der Grund, warum 66 tok/s und nicht mehr kommt. PCIe Gen4 ×16, Pfad 4/4.
Kein Watchdog-Timeout, keine Evacuation, keine NVMe-Reads im Decode.

### Zwei Betriebsbefunde (kein Performance-Problem)

1. **1× Antwort ohne Text:** die Antwort erreichte `max_tokens` *während des Denkens*.
   Abhilfe: `reasoning_budget_tokens` setzen (im Request oder in `strata-iq3_s.json`).
2. **2× HTTP 400:** Prompt 98.511 + `max_tokens` 32.573 > 131.072. Strata kürzt nie
   still. Abhilfe: `"fit_max_tokens": true` in `strata-iq3_s.json` — kürzt auf den Rest.
   **Umgesetzt** (11.10.): über `POST /config` gesetzt, Container neu gestartet. Nachweis:
   Request mit `max_tokens=200000` bei 21 Prompt-Tokens antwortet jetzt mit HTTP 200 und
   `finish_reason: stop` statt 400.

---

## Direkter Vergleich

| Kennzahl | llama.cpp UD-IQ3_XXS | Strata IQ3_S | Verhältnis |
|---|---|---|---|
| **Decode @ ~1k** | 24,5 tok/s | **63,9 tok/s** | **2,6×** |
| **Decode @ Kontext 131K–141K** | 22,8 tok/s (ctx 141312, ~1k Prompt) | **59,6 tok/s** (117.599 Tokens *gefüllt*) | **2,6×** |
| **Prefill** | ~19 tok/s | **497–3.403 tok/s** | **26–179×** |
| GPU-Auslastung (Decode) | 45–50 % | **99 %** | — |
| CPU-Zeit pro Token | 488 ms (6,5/8 Kerne) | ~59 % Systemlast | — |
| NVMe-Reads (Decode) | ~0 MiB/s | **0 MB/s** | — |
| Vision | mmproj im RAM | CPU-Encoder, aktiv | — |
| Kontext (getestet) | 141.312 | **131.072** | −7 % |
| Modell-Quant | UD-IQ3_XXS (3-bit, Unsloth Dynamic) | **GSQ-RCO IQ3_S (3,5-bit)** | Strata *besser* |
| RAM-Bedarf | mmap/Page-Cache, flexibel | **~51 GiB resident**, nicht evictbar | Strata *hungriger* |
| MoE-Layout | 35 von 48 Layern CPU (Latenz-bound) | GPU 99 % busy, CPU-GPU-Overlap | — |

### Ehrliche Einschränkungen

1. **Unterschiedliche Modelldateien.** Strata nutzt GSQ-RCO IQ3_S (3,5-bit, laut Strata
   BF16-nah), llama.cpp Unsloth UD-IQ3_XXS (3-bit). Strata hat also die *teurere* Quant
   und ist trotzdem 2,6× schneller — der Engine-Vorteil ist also größer als die
   Rohzahlen zeigen.
2. **llama.cpp bei gefülltem Langkontext nie gemessen.** Die 22,8 tok/s dort stammen aus
   `ctx-size = 141312` mit ~1k Prompt. Eine ehrlich gefüllte Messung wäre bei
   19 tok/s Prefill ≈ 1 Stunde Prefill — praktisch nicht durchführbar. Die 2,6× beim
   Langkontext-Vergleich sind daher gegen einen *kurzen* llama.cpp-Kontext gerechnet.
3. **Speicher ist der Preis.** Strata kopiert die Expertenarena (50,3 GB) fest in den RAM;
   llama.cpp mappt sie und lässt den Page-Cache evicten. Auf 64 GB ist beides knapp,
   aber Stratas Reserve ist die kleinere — 736 MB–1,3 GB Swap beobachtet.
4. **Datenverzeichnis muss ext4 sein.** Auf ecryptfs (verschlüsseltes Home) fiel Strata
   auf `--ple-io mmap` zurück: Decode **22,9 tok/s** statt 65, und ab ~113K Prompt-Tokens
   brach der Engine-Watchdog ab. Siehe docs/PLAN.md §11.

---

## Was ist wofür besser — Fazit

**Ja, Strata ist signifikant besser, aber nicht aus den Gründen, die man zuerst vermutet:**

- **Decode:** 2,6× schneller (65 statt 24,5 tok/s) — und das bei *besserer* Quantisierung.
  Der Grund ist nicht die Quantisierung, sondern dass die Pipeline nicht mehr
  latency-bound ist: llama.cpp kam mit 48 Layer CPU↔GPU-Handoffs und 488 ms CPU-Zeit pro
  Token nicht über 45 % GPU-Auslastung hinaus, Strata hält die GPU bei 99 %.
- **Prefill: der eigentliche Unterschied.** 26–179× schneller. Das verändert nicht die
  Benchmark-Zahl, sondern die Nutzbarkeit: Mit llama.cpp ist ein 64K-Agentenkontext
  eine knappe Stunde Lesezeit, mit Strata 42 Sekunden.
- **Kontext-Skalierung:** Strata verliert von 1K auf 118K nur 7 % Decode, weil KV int8
  in der VRAM bleibt und die Aufmerksamkeit des Hybridmodells (12 QSA-Layer) begrenzt
  ist. Wo llama.cpp ein cf4_0-KV braucht, um 262K zu passen, bleibt Strata bei int8/131K.

**Nicht besser:** Speicher-Ökonomie. Strata ist mit ~51 GiB festem RAM-Bedarf weniger
flexibel; ein zweites Modell parallel (z. B. der Embedding-Server) ist mit Strata nicht
möglich. Für den Router-Betrieb mit fünf Modellen bleibt llama.cpp die bessere Wahl —
Strata ist der Spezialist für *ein* großes Modell mit großem Kontext.

---

---

## Kontextmaximum: 262144 läuft (gemessen)

**Setup empfiehlt 128K, weil seine RAM-Regel den KV-Cache gegen RAM rechnet**
(`setup.py:3678`: `arena_gb + ctx × 13 × 1056 B + 24 GB` → bei 262K: ~78 GB > 62 GB).
Die Regel modelt den KV-Cache auf der RAM-Seite; auf dieser Maschine liegt er in der
VRAM (`KV streaming off`). Setup hält den Wert trotzdem — mit Warnung, wie sie auch
hier erschien:

> `[!] 256K with IQ3_S needs ~78 GB of RAM by setup's estimate … Kept as you chose: it may be slower or run out of RAM under load. 128K is the recommended size.`

**Empirisch: 262144 startet, lädt und antwortet — ohne OOM, ohne Fehler.**
`restarts=0`, `health=healthy`, Engine-Start mit `--max-context 262144`, **ohne**
`--rope-scaling` (262144 ist exakt die trainierte Länge des Modells).

### Was die doppelte Kontextlänge kostet

| Konfiguration | Expert-Cache in VRAM | KV in VRAM |
|---|---|---|
| `--max-context 131072` | 7168 Experten = **13,59 GiB** | 1,80 GB (131.072 × 13,7 KB) |
| `--max-context 262144` | 6152 Experten = **11,68 GiB** | 3,60 GB (262.144 × 13,7 KB) |

Der KV-Cache nimmt die 1,8 GB zusätzlich aus dem VRAM-Budget, und **weniger Experten
passen in den Cache** — das ist der eigentliche Preis, nicht der RAM.

### Messwerte bei `--max-context 262144`

| Kontext (gefüllt) | Prefill | Decode (Median) |
|---|---|---|
| 1.001 | 482 tok/s | 62,2 tok/s |
| 96.475 | 1.153 tok/s (83,6 s) | 54,4 tok/s |
| 192.889 | 1.760 tok/s (109,6 s) | 51,6 tok/s |
| **245.946** | **3.374 tok/s (72,9 s)** | **44,6 tok/s** |

Speicher im Betrieb: 52 GiB resident, ~9,8 GiB verfügbar, 1,0 GB Swap, VRAM 23.102/24.560 MB.

### Vergleich 131072 vs. 262144

| Kontext | Prefill @131.072 | Prefill @262.144 | Decode @131.072 | Decode @262.144 |
|---|---|---|---|---|
| ~1K | 497 tok/s | 482 tok/s (−3 %) | 63,9 tok/s | 62,2 tok/s (−3 %) |
| ~96K | 2.270 tok/s | 1.153 tok/s (**−49 %**) | 58,2 tok/s | 54,4 tok/s (−7 %) |
| ~118–193K | 3.403 tok/s | 1.760 tok/s (−48 %) | 59,6 tok/s | 51,6 tok/s (−13 %) |

**Lesart:** Bei kurzen Kontexten sind beide Konfigurationen praktisch gleich (≤3 %).
Der Unterschied entsteht im mittleren Bereich (~100K), wo die kleinere Expert-Cache
bei 262.144 **den Prefill etwa halbiert**. Wer dauerhaft >100K-Kontexte verarbeitet,
zahlt das; wer selten über 64K kommt, zahlt fast nichts und bekommt die doppelte
Kontextlänge als Reserve.

> **Diese Messung gilt für „KV komplett in der VRAM" und ist damit überholt.** Mit
> `--kv-resident 131072` bleibt der Expert-Cache bei 262144 so groß wie bei 131072,
> und der halbe Prefill verschwindet — siehe [262144 mit KV-Streaming](#262144-mit-kv-streaming-der-preis-ist-ram-nicht-tempo-gemessen-2026-10-26).
> Die Zahlen oben bleiben als Referenz für die Konfiguration ohne Streaming stehen
> (und als Beleg dafür, dass der Preis an der Expert-Cache-Größe hängt, nicht am RAM).

### Umstellen

```bash
cd ~/podman/strata
# Rueckweg auf 131072 (dann in ENGINE_ARGS auch --kv-resident 131072 entfernen):
sed -i 's/^CONTEXT=262144/# CONTEXT=262144/;s/^# CONTEXT=131072/CONTEXT=131072/' .env
# in ENGINE_ARGS den Eintrag "--kv-resident 131072" loeschen, sonst streamt die
# Engine auch bei 131072 (dann aber ohne Nutzen: N == max-context)
sed -i 's/ --kv-resident 131072//' .env
REINSTALL=1 podman compose up -d && sed -i 's/^REINSTALL=1/REINSTALL=0/' .env
```

`REINSTALL=1` lässt setup.py die Konfiguration neu schreiben — **ohne** die 84 GB
Modelldateien erneut zu laden (~1 min statt ~15 min). Danach `REINSTALL` wieder auf 0
setzen, sonst schreibt setup.py bei jedem Start neu.

### Jenseits von 262144

Strata kennt `--context 393216` und `524288`, beide **außerhalb der trainierten Länge**
(262.144). Die trainierte Länge ist direkt im Modell ablesbar, nicht nur bei setup.py:
im GGUF-Header von `…-IQ3_S-00001-of-00002.gguf` steht `qwen4exp.context_length =
262144` (dazu `general.architecture = qwen4exp`, `rope.freq_base = 1e7`,
`rope.dimension_count = 64`). `--max-context 262144` ist also die volle native Länge —
es werden keine Rotary-Winkel extrapoliert, kein Qualitätsverlust. Nachlesen ohne
zusätzliche Tools (Header bis zum KV-Ende parsen):

```bash
python3 - /var/lib/strata-data/models/IQ3_S/*00001-of-00002.gguf <<'PY'
import struct, sys
fh = open(sys.argv[1],'rb'); fh.read(4)
_, _, nkv = struct.unpack('<IQQ', fh.read(20))
def rd(t):
    f={0:'<B',1:'<b',2:'<H',3:'<h',4:'<I',5:'<i',6:'<f',7:'<?'}
    if t in f: return struct.unpack(f[t], fh.read(struct.calcsize(f[t])))[0]
    if t==8:
        n=struct.unpack('<Q', fh.read(8))[0]; return fh.read(n).decode('utf-8','replace')
    if t==9:
        et=struct.unpack('<I', fh.read(4))[0]; n=struct.unpack('<Q', fh.read(8))[0]
        return [rd(et) for _ in range(n)]
    if t==10: return struct.unpack('<Q', fh.read(8))[0]
    if t==11: return struct.unpack('<q', fh.read(8))[0]
    if t==12: return struct.unpack('<d', fh.read(8))[0]
for _ in range(nkv):
    k = rd(8); v = rd(struct.unpack('<I', fh.read(4))[0])
    if any(s in k for s in ('context_length','rope','architecture')): print(k,'=',v)
PY
```

Setup ergänzt bei 393216/524288 automatisch `--rope-scaling yarn` (Standard) — die
Rotary-Winkel werden extrapoliert. Setup markiert das als *experimental*, und die
Positionen waren nie trainiert, die Antwortqualität kann also leiden. Speicherlich
wäre es möglich (KV 5,4 GB bei 393K, 7,2 GB bei 524K — der Expert-Cache bliebe bei
~9–10 GiB), aber es ist der Bereich, in dem Strata selbst keine Empfehlung gibt.

---

## 262144 mit KV-Streaming: der Preis ist RAM, nicht Tempo (gemessen 2026-10-26)

Der obige Nachteil von 262144 sitzt **allein** in den 1.016 Experten, die aus dem
VRAM-Cache fehlen. Strata kann den KV-Cache teilen: `--kv-resident N` hält **N
KV-Zellen je QSA-Layer in der VRAM** und legt den **ganzen** KV-Cache zusätzlich in
gepinnten RAM; die freigewordene VRAM geht an den Experten-Cache. Mit
`--kv-resident 131072` bei `--max-context 262144` steht exakt die KV-Menge in der
VRAM, die bei `CONTEXT=131072` drin lag — und ein Kontext von N Zellen oder weniger
wird per Definition **nicht** gestreamt (Engine-Hilfe), das Verhalten bis 131k ist
also unverändert.

### Speicher

| Konfiguration | KV in VRAM | KV in gepinntem RAM | Expert-Cache |
|---|---:|---:|---|
| `131072`, KV ganz in VRAM (Alter Stand) | 1,80 GB | — | 7170 / 13,60 GiB |
| `262144`, KV ganz in VRAM | 3,60 GB | — | 6152 / 11,68 GiB |
| **`262144` + `--kv-resident 131072`** | **1,80 GB** | **3,60 GB** | **7075 / 13,42 GiB** |

KV-Rechnung: 13 Layern × 1.056 B = **13.728 B pro Kontext-Token** (12 QSA-Layer +
Draft-Layer) → 1,80 GB bei 131k, 3,60 GB bei 262k. Der Experten-Slot kostet
1,94 MiB (13,42 GiB / 7075).

Betriebs-RAM: `MemAvailable` fällt von ~9,1 GiB (KV in VRAM) auf **~5,2 GiB** unter
Last. Die 6-GB-memlock-Obergrenze (Falle 16) ist nicht das Hindernis — `cap_add:
IPC_LOCK` umgeht sie.

### A/B am selben Tag, gleicher Korpus, `tests/bench-context.py`, `ROUNDS=2`

Stufen aufsteigend, also mit Prefix-Reuse ab der zweiten Stufe (wie immer in dieser
Doku; absolute Werte deshalb nur innerhalb eines Arms vergleichbar):

| Kontext | Prefill 131072 | Prefill 262144 + Streaming | Decode 131072 | Decode 262144 + Streaming |
|---|---:|---:|---:|---:|
| 999 | 438/s | 579/s | 66,4 | 65,3 |
| 49.162 | 1.484/s | 1.465/s (−1,3 %) | 54,1 | 58,3 |
| 91.827 | 2.230/s | 2.204/s (−1,2 %) | 60,3 | 62,2 |
| 115.443 | 4.755/s | 4.729/s (−0,5 %) | 60,5 | 63,1 |
| 185.638 | — (Kontext zu klein) | 3.713/s | — | 59,9 |

Prefill-Deltas liegen im Rauschboden zwischen zwei Boots (vgl. `STRATA_SCORES_THREAD`:
49k ±3 % von Boot zu Boot). Die Decode-Werte der Streaming-Stufe sind durchweg
leicht höher — bei nur zwei Runden pro Stufe und der bekannten Cache-Churn der
Ersten Runde (21–46 tok/s vor der zweiten) ist das Streuband, kein Gewinn.

**Kalte Prompts** (jeweils frischer Container, Prompt-Cache leer, `ROUNDS=1`):

| Prompt | gelesen | Prefill | Hinweis |
|---|---:|---:|---|
| 115.443 | 79,2 s | **1.457/s** | komplett innerhalb des 131k-Fensters, wie früher |
| 185.638 | 127,2 s | **1.459/s** | 54.566 Zellen über dem Fenster, aus RAM |

Der Sprung über die Streaming-Grenze kostet im Prefill **nichts** messbar. Im Log
während des 185k-Lesens: Experten-Cache 54,1 % Treffer (kalter Cache, deshalb die
eine niedrige Decode-Runde danach 34,6), der Folge-Request mit Prompt-Cache:
4 s Lesen, 57,8 tok/s bei 90,1 % Trefferquote.

### Bis an die Decke: 250K bis 253K Kontext (gemessen 2026-10-26)

Wieder kalter Start (frischer Container, `ROUNDS=1`), dann warme Runden bei
demselben Prompt (`ROUNDS=3`). Der Korpus wird für große Stufen wiederholt — die
Prefill-Zahlen sind deshalb leicht optimistisch, das Muster aber eindeutig:

| Prompt | Prefill (kalt) | Decode warm | Trefferquote Experten-Cache |
|---|---:|---:|---|
| 115.443 (Referenz, ganz in VRAM) | 1.457/s | 63,1 | — |
| 185.638 (54.566 Zellen gestreamt) | 1.459/s | 59,9 | 54,1 % kalt / 90,1 % warm |
| 249.542 (118.470 Zellen gestreamt) | **1.438/s** | **58,3** (3 Runden: 35,8 / 58,3 / 59,1) | 55,7 % kalt / 89,8–94,9 % warm |
| 253.372 (97 % der Kontextdecke) | **1.443/s** (175,6 s Lesezeit) | 54,8 (eine kalte Runde) | 69,4 % kalt / 92,2 % warm |

Der Prefill bleibt bis zur Decke **konstant ~1.440 Tokens/s** — die Hälfte des
KV-Caches in RAM ändert an der Lesezeit nichts. Der Decode fällt sanft von ~63
(115k) über ~60 (185k) auf **~58 tok/s** bei 250k, also −7 % über den gesamten
Bereich; das ist Kontextlänge plus Streaming, kein Einbruch.

Praxiswert: ein **voller** 250k-Turn von Grund auf kostet ~175 s Lesezeit. Ein
normaler OpenCode-Turn liest dagegen fast nur den neuen Anhang — bei 249.565 von
249.572 Tokens waren es **4 s**.

Dazu der Verbrauch: Expert-Cache 7075–7106 Experten (13,42–13,48 GiB, von Boot zu
Boot leicht unterschiedlich), VRAM gesamt 23,94 GB, `MemAvailable` ~5,8 GiB.

**Einordnung:** Das bestätigt upstream — der KV-Block-Cache in der VRAM ist pro GiB
fast wertlos (`docs/RESEARCH_RUNS.md`, 262k-Kontext: `--kv-resident 8192 / 32768 /
131072` → 29,54 / 29,46 / 29,49 tok/s bei 92,6 / 94,5 / 95,7 % Block-Hit), und der
KV-Read läuft über den Loan/Prefetch. Auf AMD läuft der Pfad bei RX 6900 XT und
2× MI50 mit `--kv-resident 32768`, und ein Community-Bench auf **derselben Karte**
(RX 7900 XTX) nutzt ihn ebenfalls.

### Umstellen

```bash
cd ~/podman/strata
# .env: CONTEXT=262144 und in ENGINE_ARGS: --kv-resident 131072
# ein einmaliges REINSTALL=1 fuer --max-context, danach REINSTALL=0
podman compose up -d
```

`--kv-resident` gehört in `ENGINE_ARGS` (überlebt jeden Start, Fallen 9 und 1),
**nicht** in die Config-`args` von Hand. Bis 0.2.6 setzte `setup.py` das Flag nämlich **nie**
von selbst: `kv_streaming_wanted()` (`setup.py:5823`) verlangte
`ram >= 62 GB (IQ3_S) + 3,6 GB KV + 1` und der PC hat 62 — im Log stand
`KV streaming off: it needs ~3.6 GB of RAM beside the ~62 GB IQ3_S uses`.
Seit 0.2.11 gilt `kv_streaming_need_gb()` (`setup.py:6432`) = Minimum aus 66,6 und
`arena_gb + 10 + kv` = **63,9 GB** — die Hürde ist erfüllt, Setup setzt das Flag jetzt
von selbst, aber mit dem hartkodierten Default **32768**, nicht 131072
(`setup.py:11032`). ENGINE_ARGS bleibt also Pflicht (das Flag dort gewinnt).
`KV_STREAMING=on` in `.env` funktioniert zwar (entrypoint.sh gibt es als
`--kv-streaming` an setup.py weiter), schreibt aber ebenfalls **32768** — verwirrend, aber wirkungslos.

**Nicht vergessen:** OpenCode begrenzt das Modell in
`~/.config/opencode/opencode.jsonc` über `limit.context`. Solange dort 131072 steht,
compaktet OpenCode bei 131k, egal was der Server kann. Ist jetzt auf **262144** gesetzt
(`providers.strata.models.qwen3.8-flash-next-iq3_s.limit.context`); wirksam wird das erst
nach `opencode service restart` — und der Dienst läuft auf genau diesem Modell, der
Neustart wirft also auch die eigene Session.

### Nicht geprüft

Ob 262144 + Streaming die **Antwortqualität** im Bereich >131k hält, ist eine andere
Frage als Tempo: 262144 ist die trainierte Länge, der KV bleibt int8 — es ändert
sich nur der Speicherort. Nadeltests über 131k hinweg wurden nicht gefahren.

---

## Update 0.2.6 → 0.2.11: Prefill −3,4 %, Decode neutral (gemessen 2026-11-06)

Erster Update-Sprung, der auf dieser Karte **Tempo kostet**. A/B gegen das alte Image
(`localhost/strata:0.2.6-ab`), selber Container, selber Korpus, kalt (`ROUNDS=1`), Arme
alternierend (alt–neu–alt–neu), Stage-Streuung innerhalb eines Arms < 0,3 %:

| | Engine | Prefill 49k | Prefill 92k | Prefill 115k* | Decode-Median |
|---|---|---|---|---|---|
| 0.2.6 (Alt) | 0.1.51 | **1464 / 1467** | **2192 / 2192** | **4730 / 4731** | 64,8 / 58–65 / 61 / 62–65 |
| 0.2.11 (Neu) | 0.1.57 | 1419 / 1417 | 2120 / 2089 | 4569 / 4572 | 60–65 / 56–61 / 61 / 60–62 |
| Δ | | **−3,2 %** | **−4,0 %** | **−3,4 %** | neutral (Streuband) |

\* 115k beginnt mit dem Korpus der 92k-Stufe, enthält also Prefix-Reuse — für beide Arme gleich.
Decode ist der warme `max_tokens=400`-Lauf pro Stufe; die erste Runde jeder Stufe ist durch die
eigene OpenCode-Sitzung auf dem Modell kontaminiert (20–48 tok/s), deshalb Median-Spannen.

**Zwei naheliegende Erklärungen wurden nachgemessen und sind es nicht:**

| Versuch | Expert-Cache beim Start | Prefill 49k / 92k / 115k |
|---|---|---|
| 0.2.11, `--expert-cache auto` | 7001 Experten / 13,28 GiB | 1417 / 2089 / 4572 |
| 0.2.11, `--expert-cache 7075` | **7221 / 13,69 GiB** (größter Wert bisher) | 1392 / 2122 / 4596 = Rauschen |
| 0.2.11, `STRATA_DEFAULTS=026` | 7133 / 13,53 GiB (Alt-Wert) | 1389 / 2108 / 4579 |
| 0.2.6, auto (Referenz) | 7133 / 13,53 GiB | 1467 / 2192 / 4731 |

Der kleinere Automatik-Cache (132 Experten, 196 MiB — verdächtig nah an der neuen
256-MiB-Rückstellung für „late allocations" aus 0.2.11) ist also **nicht** die Ursache, und
upstreams Default-Rückkehr `STRATA_DEFAULTS=026` holt das Tempo nicht zurück. Die
Differenz steckt in den Prefill-Kernels der Engine 0.1.52 … 0.1.57; für gfx1100 schreibt
upstream zu diesen Versionen nichts (die Geschwindigkeitsarbeit heißt RDNA4/CUDA/Intel).

**Entscheidung: trotzdem drin.** Kaufpreis 3–4 % Prefill, Gegenleistung sind die
Betriebsfixes, die im OpenCode-Alltag eher mehr als 4 % ausmachen: #4677 (verworfene
Fortsetzungen langer Unterhaltungen, Linux/HIP 4/16 → 0/16), #2518 (gehaltener Prefix
83 % → 100 %), Tool-Call-Härtung (0.2.8: 92,9 % → 98,3 % gelesene Calls; #4701/#5040
abgeschnittene Datei-Argumente), memlock-Softlimit (#4671) und der Pillow-Sicherheitsfix
(GHSA-78g4-xqwv-q3g8). Rückweg: `image: localhost/strata:0.2.6-ab` in `compose.yaml` +
`up -d --force-recreate`.

**Weitere Nachweise am neuen Stand:** Vision 4/4, `/health` nach 30–35 s, Engine-Version
über `engine/BUILD.json` (nicht über `--version`), hipBLASLt-Tabelle unverändert
`gfx1100-hipblaslt-100200.txt` (ROCm-Pin `7.10.0a20251120` in beiden Versionen identisch),
Pillow 13.0.0, MTP-Anahme in der Sitzung 974/1761 Drafts, GPU bei 327/327 W (power-limitiert).

## Update 0.2.11 → 0.2.22: Prefill fast verdoppelt, Decode rein minimal besser (gemessen 2026-11-26)

Elf Upstream-Releases auf einmal, der erste echte Geschwindigkeitsgewinn seit 0.2.6.
A/B gegen das alte Image (`localhost/strata:0.2.11-ab`), selber Container, selber
Korpus, kalt (`ROUNDS=1`), je zwei Läufe pro Arm, Arme alternierend (neu–alt–alt–neu).

| | Engine | Prefill 49k | Prefill 92k | Prefill 115k* |
|---|---|---|---|---|
| 0.2.11 (Alt) | 0.1.57 | 1426 / 1412 | 2144 / 2128 | 4634 / 4597 |
| 0.2.22 (Neu) | 0.1.69 | **2947 / 2972** | **4987 / 4897** | **8828 / 8613** |
| Δ | | **+108 %** | **+131 %** | **+90 %** |

\* Die 115k-Stufe enthält wie zuvor Prefix-Reuse aus der 92k-Stufe — für beide Arme
gleich. Die Lesezeiten im Engine-Log bestätigen den Sprung (49k: 35 s → 16 s), es ist
also kein Zählartefakt der `usage`-Statistik.

**Decode braucht zwei Spalten.** `tests/bench-context.py` misst die komplette
HTTP-Anfrage (Prefix-Cache-Prüfung + Generation), das Engine-Log `done: … tok/s`
nur die Generation:

| Stufe | Bench alt | Bench neu | Engine-Log alt | Engine-Log neu |
|---|---|---|---|---|
| 49k | 20,9 / 21,1 | 37,0 / 37,2 | 60,1 t/s | 65,5 t/s |
| 92k | 27,8 / 27,4 | 37,7 / 37,7 | — | 69,2 t/s |
| 115k | 47,4 / 46,1 | 37,6 / 37,5 | — | 65,8 t/s |

Die reine Generation ist also **nicht langsamer**, eher 9–15 % schneller. Dass die
Bench-Zahl bei 115k zurückgeht, kommt vom Prefix-Cache: die neue Engine braucht beim
warmen Decode konstant ~4 s zum Wiederlesen/Prüfen des Prefix, die alte bei der
kumulativen 115k-Stufe nur ~2 s (bei 49k dagegen 12 s). Neue Themen profitieren
stark, sehr lange Verläufe mit großem gemeinsamem Prefix zahlen diese ~2 s mehr.

**Einordnung:** Der Prefill-Gewinn steckt sehr wahrscheinlich in 0.2.14 (Strata-eigene
Prompt-Kernels auf AMD) und 0.2.19 (RDNA3-Prefill/Decode), nicht in einer
Default-Umstellung: `ENGINE_ARGS`, 262144, KV-Streaming, `--spec 4`, MTP und die
Kalibrierwerte sind in beiden Armen identisch. Der Experten-Cache schrumpft leicht
(6972 → 6917 Experten, 13,23 → 13,13 GiB), erklärt den Sprung aber nicht.

**Betriebsnachweise am neuen Stand:** gesund nach 40 s, Engine 0.1.69
(`engine/BUILD.json`), Vision 4/4, alle ENGINE_ARGS im Engine-argv wiedergefunden,
`drafting: mtp`, hipBLASLt-Tabelle `gfx1100-hipblaslt-100200.txt` unverändert
(ROCm-Pin `7.10.0a20251120`), `MemAvailable` 4,8–6,0 GiB. Ab 0.2.16 liegen
`setup.py`, Engine, Profil, Tabelle und Config unter `/opt/strata/terminal/`; die
`.venv` bleibt bewusst im Repo-Root, damit die `lib_dirs` der Config gültig bleiben.
`entrypoint.sh` zieht diese Pfade in beide Richtungen um, der Wechsel zurück auf
0.2.11 funktioniert also ohne manuelles Eingreifen (vorher den Config-Snapshot
`cfg-0211.json` einspielen).

**Entscheidung: drin.** Rückweg wie immer `image: localhost/strata:0.2.11-ab` in
`compose.yaml` + `up -d --force-recreate`; das Bild bleibt vorgehalten.

### DFlash2 statt MTP: kein Gewinn, deshalb auf `mtp` festgenagelt (gemessen 2026-11-06)

Der Pack lag nach `strata_control.drafting_fetch.ensure("/data")` im Volume
(1,2 GB von Hugging Face, **17 s** bis zum fertigen Runtime-Pack
`/data/dflash2/qwen3.8-flash-next-dflash2.q4_0.pack`) — **nach dem Test wieder gelöscht**
(499 MB). Damals reichte er, damit **Auto auf dieser Karte DFlash2** wählt: der Log sagt
`drafting: DFlash2 alone (--draft dflash2, --draft-conf 0.7)`, und
in der Engine-Zeile fehlen `--mtp`, `--spec 4` und unser kalibriertes `--spec-min-p 0.70`
(MTP-only-Flags, der Drafter-Pfad entfernt sie). Messung mit `ROUNDS=2`,
Stufen 1k/49k/92k/116k, dazu eine lange Decode-Stichprobe (1 Prompt, 1200 Tokens, temp 0):

| Arm | Prefill 1k/49k/92k/115k | Decode-Median | Lang-Decode | Draft-Anahme |
|---|---|---|---|---|
| MTP, Vorlauf | 551 / 1411 / 2129 / 4570 | 64,8 / 58,4 / 60,9 / 61,9 | — | 55,3 % |
| **MTP** (`--spec 4`, `--spec-min-p 0.70`) | 560 / 1402 / 2108 / 4462 | 63,0 / 56,4 / 59,7 / 63,5 | **67,8 t/s** | 56,7 % |
| DFlash2 (`--spec 6`, `--draft-conf 0.7`) | 564 / 1420 / 2132 / 4594 | 62,5 / 57,5 / 62,3 / 61,3 | 66,5 t/s | 57,5 % |
| DFlash2, zweiter Lauf | 577 / 1422 / 2134 / 4591 | 60,9 / 55,9 / 60,3 / 60,1 | 63,2 t/s | 52,8 % |

Expert-Cache beim Start: MTP **6972 / 13,23 GiB**, DFlash2 **6979 / 13,24 GiB** — die
freikommende MTP-Grafikspeicher geht also **nicht** in die Experten, der erhoffte
Zweitnutzen bleibt aus. Ergebnis: Prefill neutral, Decode neutral bis leicht schlechter,
Annahmequote vergleichbar. **Bleibt auf MTP**, jetzt dauerhaft: `DRAFTING=mtp` in `.env`,
entrypoint.sh schreibt `drafting` in die Config (ein `REINSTALL=1` würde den Schlüssel
sonst löschen und damit Auto reaktivieren). Der Test-Pack ist gelöscht — ein Umstieg wäre
nur noch dieser eine Wert plus Recreate, dazu 1,2 GB Download (17 s bis zum Runtime-Pack).

### Fork `nicejunjie/Strata-rdna3`: geprüft, nicht übernommen (zuletzt 2026-11-26)

<https://github.com/nicejunjie/Strata-rdna3> — private Anpassung von Strata für **eine oder zwei
RX 7900 XTX** (gfx1100), ein Autor, MIT, inzwischen 148 Sterne. Die Fork-README beschreibt
unverändert Upstream **0.2.3 / Engine 0.1.48** als Basis; bei uns läuft **0.2.22 / Engine 0.1.69**
(Release vom 2026-11-25). Es gibt **keine Releases oder Tags** — der Fork wird nur von `main`
gebaut (letzte Commits 2026-11-20). Seine Schlagzeile: Prefill **3.541/s** und Decode **114/s**
mit IQ3_S auf **einer** 7900 XTX, über **7.000/s** mit zwei. Bei uns standen am 6.11. noch
~1.400/s (92k) und 60 tok/s in der Doku; inzwischen sind es **2.947/s kalt bei 49k** und
**68–114 tok/s im Live-Betrieb** (Mittel 78, /metrics `tok_s_mean 77,9`).

**Wichtige Änderung seit dem 6.11.: upstream hat nachgezogen.** 0.2.19 (Engine 0.1.65) liefert
RDNA3-Prefill „out of the box, **zero environment variables needed**" (1,44–2,10× Prefill,
+17–22 % Decode auf RX 7900 XT, u. a. der `PF_F16=2`- Kernel aus der Fork-Liste), 0.2.20
(0.1.66) Wave32-WMMA-Prefill (70,7 TFLOPS) + LUT16-DP4A-Decode (451–583 GB/s). Unser eigener
Sprung 0.2.11 → 0.2.22 brachte +90/+131/+90 % Prefill. Der Fork ist also nicht mehr voraus,
sondern basiert auf einer deutlich älteren Engine.

**Warum die Zahlen nicht vergleichbar sind:**

| Punkt | Fork | Wir |
|---|---|---|
| Karten | 1–2 × 7900 XTX an **PCIe 4.0 x8** | 1 × 7900 XTX an **x16** (gemessen: 16 GT/s, 16 lanes) |
| CPU / RAM | Ryzen 9 9950X3D2 (16C/32T), 128 GB | Ryzen 7 7800X3D (8C/16T), 62 GB |
| Messtext | synthetische Lager-Datensätze, danach **Python-Code** (MTP-Annahme ~79 % gegen ~61 % bei Prosa, **+15–37 % Decode**) oder Prosa | gemischter Korpus, Decode ohne Spekulations-Begünstigung |
| Sampling | Default `presence_penalty 0` (kostet Code-Decode nichts, upstream-Karte: 1,5) | OpenCode sendet eigene Werte |
| VRAM-Rücklage | `--vram-reserve-mib 512` (Karte hängt nicht am Desktop) | **3072** — Monitore hängen an der Karte (Falle 14) |
| KV-Streaming | `--kv-resident 32768` | `--kv-resident 131072` (262144 Kontext, Fall 18) |
| `--pcie-frac` | **0** (nichts streamen, alle Experten bleiben liegen) | **0,35** (kalibriert: 71,4 gegen 64,2 tok/s) |

**Was davon ist schon in unserer Engine?** Von den ~45 Umgebungs-Schaltern seiner 1-GPU-Konfiguration
kennt unser Binary (Engine **0.1.69**, Stand 2026-11-26) **~31**: `STRATA_HIP_WMMA`,
`STRATA_SELECT_WMMA`, `STRATA_QSA_ROWS`, `STRATA_GR_RDNA`, `STRATA_GDN_*` (chunked, PP, CONVL2,
NOY, HEAD), `STRATA_PF_FUSED` / `_F16` / `_GEMM` / `_PAD` / `_HCDOWN`, `STRATA_HC_UPMIX`,
`STRATA_PA_FAST`, `STRATA_QFUSE`, `STRATA_VERIFY_QDEDUP`, `STRATA_ADAPT_OVERLAP`,
`STRATA_KV_HOST_DMA`, `STRATA_STAGER_RING`, `STRATA_PREFILL_RING`, `STRATA_MEGAKERNEL` …
Sein WMMA-Pfad stammt ursprünglich von `xyzzing/Strata` und ist seit 0.1.45/0.2.1 in upstream.

**Wichtigste Korrektur zum Stand vom 6.11.:** sein `STRATA_TOPK_SPLIT_MIN` („register top-k,
256K-Decode +5–9 % pro Fenster") ist **nicht mehr fork-eigen** — unser Binary enthält
`block_topk_reg_kernel<33/66>` und den Knopf `STRATA_TOPK_REG_MIN_BLOCKS` (Nachweis: `strings`
auf `/opt/strata/terminal/engine/strata`). Der Name ist anders, die Kernel-Arbeit ist da.
Ebenfalls schon drin: `--tensor-parallel` fehlt zwar, aber das braucht ohnehin eine zweite Karte.

Fork-eigen und für **eine** Karte mit IQ3_S allenfalls relevant: `STRATA_GR_RDNA_Q8` /
`STRATA_GR_RDNA_A8` (int8-Hyper-Connection-Lesarten, Genauigkeitsrisiko), `STRATA_WAIT_FUSE`,
`STRATA_ROUTE_PUBLISH`, `STRATA_PA_KLDS`, `STRATA_COMBINE_CPU`, `STRATA_RDNA_MMVQ_WAVE`,
`STRATA_PREFILL_MMQ_TILE_ROWS` (nur k-quants), `STRATA_KFDQ` (Idle-Leistung, hier mit einer Karte
und Default-Queues kein Thema). Der Rest (`TP_*`, `DP_PREFILL`, `REFILL_*`, `PEER_TRANSPORT`) ist
Zwei-Karten-Sache. Schalter, die unsere Engine kennt, aber wir nicht setzen, lassen sich **ohne den
Fork** testen — genau das tut der A/B-Lauf unten.

Bereits aktiv sind bei uns (Engine-Environment des laufenden Prozesses, 2026-11-26):
`STRATA_HIPBLASLT_TUNING=gfx1100-hipblaslt-100200.txt`, `STRATA_HIP_WMMA=1`,
`STRATA_SCORES_THREAD=1`, `STRATA_SPEC_WATCH=120`, `STRATA_EXECV=1`, `STRATA_NO_ACQUIRE=1`.

**Nachgemessen auf dieser Kiste** (92k/115k, `ROUNDS=2`, identischer Korpus, Recreate je Arm):

| Arm | Prefill 92k / 115k | Decode-Median 92k / 115k |
|---|---|---|
| Grundlinie (0.2.11, alles wie gehabt) | 1397 / 4532 | 57,9 / 61,9 |
| `STRATA_SELECT_WMMA=1` (QSA-Auswahl auf Matrix-Kernen) | **1431 / 1430** @92k (+2,4 %), 4551 / 4542 @115k (+0,3 %) | 63,0 / 60,4 und 61,5 / 61,4 |
| `STRATA_ENGINE_NICE=0` (nice +5 aus) | 1395 / 4551 = neutral | 60,7 / 61,3 = neutral |

Der `nice +5`-Nachteil, den der Fork meldet (2 von 4 Starts langsam auf einem 9950X3D2 mit iGPU),
tritt **hier nicht auf** — und nice +5 schützt unseren Desktop, also bleibt es an.
`STRATA_SELECT_WMMA=1` ist ein echter, kleiner Gewinn (+2,4 % Prefill @92k, durch zwei
Recreates bestätigt; @115k im Rauschen). Bewusst **nicht** übernommen: der Schalter kommt bisher
nicht in `.env`, weil der Effekt an der unteren Kante des Rauschbodens liegt und der Expert-Cache
von Lauf zu Lauf 6940–6972 Experten schwingt — wer ihn will, setzt ihn in `.env` (nur `env_file`,
also `--force-recreate`, Falle 1).

**Der eigentliche Hebel, den sein Setup zeigt, ist nicht der Fork, sondern die VRAM-Rücklage:**
512 MiB gegen unsere 3072 MiB. Bei gleichem Engine-Stand wäre der Expert-Cache damit deutlich
größer, und der Prefill läuft experten-limitiert. Das ist **kein Fork-Thema**, sondern eine
Hardware-Entscheidung: solange Monitore an der 7900 XTX hängen, ist 3072 gesetzt (Falle 14; der
GPU-Hang vom 2026-10-20 hat den Desktop mit gerissen). Entkoppeln ginge nur mit dem Desktop
komplett auf der iGPU (`card2`, Ausgänge `DP-4/5/6`) — dann wäre
`VRAM_RESERVE_MIB` senken und neu kalibrieren (`CALIBRATE=1`) der nächste Schritt, nicht dieser Fork.

**Fazit (Stand 2026-11-26): kein Umstieg.** Der Fork lohnt sich für sein Setup (**zwei** 7900 XTX
— die Tensor-Parallel-Pfade sind der eigentliche Grund für 7.000/s), für unsere eine Karte bringt
er nichts, was nicht schon in 0.2.22 wäre. Seine Engine-Basis ist 0.1.48 gegen unsere 0.1.69;
Upstream 0.2.19/0.2.20 haben die RDNA3-Kernel-Linie übernommen, unser 0.2.22-Sprung hat den
Prefill-Vorsprung aufgeholt. Der Umstieg würde einen eigenen Build von `main` bedeuten (keine
Releases/Tags, rocWMMA-Header `1ab208f4`, `-DSTRATA_MMQ_KQUANTS=ON`, Layout noch vor 0.2.16)
und unsere Container-Integration, Kalibrierung und ENGINE_ARGS kosten — ohne die Fixes, wegen derer
wir auf 0.2.22 sind (#4677 Prompt-Caches, Tool-Call-Härtung, Pillow-Sicherheitsfix, Hip-Spec-Hang).
Der sinnvolle Weg ist, die **Einstellungen** des Forks auf der vorhandenen Engine zu testen.

### Fork-Settings auf 0.2.22 nachgemessen: alles im Rauschboden (2026-11-26)

`tests/ab-env.sh` fährt sechs Arme: je Arm ein Recreate mit den Test-Schaltern in der `.env`,
zwei Sweeps mit `podman restart` dazwischen (Prompt-Cache leeren), Stufen 1k/49k/92k,
`ROUNDS=2`. Die `.env` wird per Trap zurückgesetzt; vor jedem Sweep wird die **Umgebung des
Engine-Prozesses** geprüft (`/proc/<pid>/environ`), nicht die Config — alle Test-Schalter kamen
nachweislich an. Decode-Werte stammen aus den `done: 400 tokens …`-Zeilen des Engine-Logs, nicht
aus `/metrics`.

| Arm | Prefill 49k (2 Sweeps) | Prefill 92k* | Decode 1k / 49k / 92k | Decode gesamt |
|---|---|---|---|---|
| A — Basis | 2951 / 2996 (⌀ 2974) | 4953 / 5024 (⌀ 4989) | 72,5 / 69,6 / 68,9 | **70,3** |
| B — `STRATA_SELECT_WMMA=1` | 2985 / 2989 (⌀ 2987) | 5022 / 4977 (⌀ 5000) | 72,9 / 69,6 / 69,2 | **70,6** |
| C — `STRATA_ADAPT_OVERLAP=1` | 2999 / 3021 (⌀ 3010) | 5022 / 5025 (⌀ 5024) | 71,9 / 69,7 / 68,4 | **70,0** |
| D — `STRATA_QSA_ROWS=1` + `STRATA_KV_HOST_DMA=1` | 3000 / 2996 (⌀ 2998) | 5026 / 5043 (⌀ 5035) | 70,3 / 70,5 / 67,2 | **69,4** |
| E — alle vier | 2999 / 2994 (⌀ 2997) | 5039 / 5028 (⌀ 5034) | 70,9 / 69,0 / 68,0 | **69,3** |
| A2 — Basis erneut (Drift) | 2982 / 2952 (⌀ 2967) | 5011 / 4997 (⌀ 5004) | 71,0 / 67,3 / 68,6 | **69,0** |

\* Der 92k-Korpus beginnt mit dem 49k-Korpus; der Wert enthält also Prefix-Reuse und ist nur
innerhalb **dieses** Laufs vergleichbar, nicht als kalter 92k-Prefill (dafür: A-1 49k = 2951/s).

**Lesart:**

- Drift A → A2: Prefill **−0,2 %**, Decode **−1,9 %**. Alle Arms liegen in diesem Band:
  Prefill 49k +0,5 … +1,2 %, Prefill 92k +0,2 … +0,9 %, Decode +0,4 … −1,5 %. Das ist kein
  messbarer Gewinn.
- `STRATA_SELECT_WMMA=1` war am 6.11. auf 0.2.11 noch **+2,4 % Prefill @92k** — jetzt neutral.
  Die Engine-Environment zeigt WMMA auf 0.2.22 bereits aktiv (`STRATA_HIP_WMMA=1`); der
  Zusatzschalter ist durch die Upstream-Kernelarbeit (0.2.19/0.2.20) überflüssig geworden.
- `STRATA_ADAPT_OVERLAP=1` (Fork setzt es, wir haben bereits `--adapt-every 1 --adapt-swaps 80`)
  bringt hier nichts; die Arme mit QSA-Rows/KV-DMA und der Kombi-Arm liegen eher unter der Basis.
- **Entscheidung: keine der Schalter kommt in die `.env`.** Der Fork bleibt nicht übernommen;
  die Unterschiede zwischen Fork und dieser Kiste sind RAM/CPU-/Zwei-Karten-Bedingungen, nicht
  Kernel, die uns fehlen.

Rohdaten: `/tmp/opencode/strata-ab/ab.log` (Bench-Tabellen, Engine-Env pro Arm) und
`ab-engine.log` (252 Logzeilen). Nach dem Lauf steht der Dienst wieder auf Basis-ENGINE_ARGS
(`--pcie-frac 0.35 --spec-min-p 0.70 --adapt-*`, `--kv-resident 131072`, `VRAM_RESERVE_MIB=3072`).

### VRAM-Rücklage: 3072 MiB ist zu viel für die Sicherheit, aber richtig für die Karte (gemessen 2026-11-06)

Ausgangspunkt: Ein Monitor hängt an der iGPU (`card2`, `DP-4`), einer an der 7900 XTX (`card1`,
`DP-1`) — die Karte bleibt für Spiele. Ist die Rücklage von 3072 MiB damit zu groß?

**Der echte Bedarf ist klein.** Im gestoppten Zustand gemessen: die dGPU belegt mit X, Compositor
und einem Monitor **949 MiB** von 24.560 MiB. Die Rücklage ist also gut das Dreifache dessen, was
der Desktop auf dieser Karte hält.

**Sie kostet aber nichts an Tempo.** Drei Stufen, identischer Korpus, `ROUNDS=2`, je ein Lauf:

| Rücklage | Expert-Cache beim Start | Trefferquote (warm) | Prefill 92k / 115k | Decode 92k / 115k | freier VRAM nach dem Bench |
|---|---|---|---|---|---|
| **3072** (aktuell) | 6940–6972 / 13,2 GiB | 94,5–94,8 % | 1397–1404 / 4562–4569 | 60,8–62,1 / 61,7–62,5 | 2185 MiB |
| 2048 | 7502 / 14,2 GiB | 95,3–96,1 % | 1381–1387 / 4507 | 60,9–62,1 / 61,7 | 769 MiB |
| 1536 | 7767 / 14,7 GiB (**+12 %**) | 96,0–96,2 % | 1377 / 4529 | 61,5–62,3 / 62,3 | **344 MiB** |

Die Experten werden also tatsächlich mehr (+12 %) und die Trefferquote steigt um 1,4 Punkte —
**der Durchsatz bleibt im Rauschboden**. Grund: die Karte sitzt beim Decode bei 323 von 327 W
(power-limitiert), und der Prefill ist in dieser Cache-Größenordnung nicht experten-limitiert
(upstream zeigt den Effekt erst, wenn der Cache **halbiert** wird, ab ~96k Kontext).

**Und der Preis ist real:** bei 1536 bleiben nach einem Bench nur 344 MiB frei — unter dem
gemessenen X-Bedarf von 949 MiB. Das ist der Bereich, vor dem die Engine selbst warnt
(„only N MiB of VRAM free … the driver can page GPU memory to system RAM, decode falls to a few
tok/s", #2065) und in dem ein GPU-Hang den Desktop mitnimmt (Falle 14). **3072 bleibt.**
Sinnvoll wäre eine Senkung nur, wenn **beide** Monitore an der iGPU hängen — dann fällt der
dGPU-Grundpegel auf nahe null, und die frei werdenden ~2,5 GiB gehen in die Experten.

**Nebenbefund (Falle 21):** dieser Wert war aus der `.env` gar nicht zu ändern. `compose.yaml`
hatte `VRAM_RESERVE_MIB: "3072"` hartkodiert, und selbst als Variable gewinnt setup.py: der Wert
steht als `user_args` in der Config und wird bei jedem Start zurückgeschrieben (`setup.py:7577`).
Nachgewiesen: `--vram-reserve-mib 2048` in ENGINE_ARGS → Config 2048, **Engine 3072**; `.env` ohne
`REINSTALL=1` → ebenfalls 3072. Jetzt schreibt entrypoint.sh bei jedem Start `args` **und**
`user_args`. Kontrolle immer über die Engine-argv, nicht über die Config:

```
podman exec strata-iq3s bash -lc 'tr "\0" " " < /proc/$(pgrep -f "engine/strata --" | head -1)/cmdline' \
  | grep -oE "\-\-vram-reserve-mib [0-9]+"
```

### Temperatur 0 ist auf dieser Maschine nicht reproduzierbar (gemessen 2026-11-06)

Ausgelöst durch die Frage „ändert DFlash2 den Text?". Drei feste Prompts (220 Tokens,
`temperature: 0`, Greedy), als Hashes verglichen:

| Vergleich | Ergebnis |
|---|---|
| zwei identische Anfragen **im selben Start**, MTP | alle drei Antworten **unterschiedlich** |
| selber Drafter, **nach Recreate** | ebenfalls unterschiedlich |
| MTP gegen DFlash2 | nicht auswertbar — die Streuung ist größer als der Effekt |

Ein einzelner DFlash2-Lauf sah zuerst nach einem abgerissenen Antworttext aus
(`Beim Dekodieren eines Mixture-of` …), das war **kein Drafter-Effekt**: derselbe Bruch
taucht in MTP-Läufen ebenfalls auf. Warum es hier springt, ist **ungeprüft**; naheliegend
sind die Cache-Anpassung aus der Kalibrierung (`--adapt-every 1 --adapt-swaps 80`, also
ständige Umbesetzung der Experten zwischen RAM und VRAM) zusammen mit upstreams bekannter
Empfindlichkeit der dünnen Blockauswahl in der Attention (Known problems 0.2.11:
Abstände unter 1e-3 bei 75–93 % der Queries, Chunk-Größe bewegt einzelne Agent-Prompts).

**Praktische Folge:** „bit-identical"-Aussagen aus den Release-Notes gelten für diese
Maschine nicht als Messgröße. Versionsvergleiche laufen deshalb über **Tempo**, nicht über
Text-Hashes — und wer Reproduzierbarkeit braucht (Regressionstests, Antwortvergleiche),
muss die Anpassung zuerst deaktivieren (`--adapt-every`/`--adapt-swaps` aus ENGINE_ARGS
nehmen) und dann messen, ob es ruhig wird.

---

## Update 0.2.22 → 0.2.28: neutral auf gfx1100 (gemessen 2026-12-05)

`STRATA_REF` in `compose.yaml` und `Containerfile` auf **v0.2.28**, Build über compose,
gesund nach 31 s. Bild `0762933165c8`, Rollback-Anker **`localhost/strata:0.2.22-ab`**
(Image `eb0f8f7df042`, Engine 0.1.69).

| | 0.2.22 (alt) | 0.2.28 (neu) |
|---|---|---|
| Control (Terminal) | 0.2.22 | 0.2.28 |
| Engine (selbst gebaut, `engine/BUILD.json`) | 0.1.69 | **0.1.75.0** |
| ROCm-Pin der venv | 7.10.0a20251120 | identisch |
| hipBLASLt-Tabelle | `gfx1100-hipblaslt-100200` | identisch |
| Expert-Cache beim Start | 6917 / 13,13 GiB | **6917 / 13,13 GiB** |
| Config (`args`, `exe`, Keys) | — | **bytegleich** zum alten Snapshot |
| `drafting` | mtp | mtp |

Der Config-Vergleich ist gemacht, nicht vermutet: Snapshots beider Stände
(`cfg-old.json` / `cfg-new.json`) gegeneinander gestellt — keine Flag-Differenz, keine
neue Keys. Die Kalibrierwerte (0,35 / 0,70 / adapt-*) und `ENGINE_ARGS` bleiben also
unverändert gültig.

### A/B gegen das alte Bild (neu/alt/alt/neu, kalt, `ROUNDS=1`)

Neues Werkzeug **`tests/ab-image.sh`**: zwei Bilder am selben Volume, ArmenListe
alternierend, pro Arm Config-Snapshot, Nachweis welcher Engine wirklich läuft über
`engine/BUILD.json` **und** die Engine-argv (Falle 21), Messung nur aus dem Engine-Log.

Prefill aus `tests/bench-context.py` (Stufen 47.978 / 89.274 / 112.328 Prompt-Tokens,
die großen Stufen enthalten Prefix-Reuse der vorherigen — siehe Abschnitt „Reproduzieren"):

| Arm | Engine | 48k | 92k | 116k | Decode (Engine-Log, Median) |
|---|---|---|---|---|---|
| N1 (neu) | 0.1.75.0 | 3152/s | *1795/s* | 8630/s | 65,1 t/s |
| O1 (alt) | 0.1.69 | 3132/s | 4710/s | 8687/s | 68,7 t/s |
| O2 (alt) | 0.1.69 | 3176/s | 4698/s | 8571/s | 68,0 t/s |
| N2 (neu) | 0.1.75.0 | 3169/s | 4706/s | 8582/s | 66,1 t/s |

**Ergebnis: neutral.** Prefill in allen drei Stufen innerhalb von ±1 % (Rauschboden),
Decode −2,8 % (66,1 gegen 68,3 t/s Mittel aus O1/O2) — im üblichen Streuband, die
Engine-Log-Einzelwerte streuen von 62,5 bis 69,0 t/s. *Der 92k-Wert von N1 ist
verworfen: mein eigener OpenCode-Verkehr lag in diesem Fenster (siehe Falle unten).*

Im selben Stand geprüft: **Vision 4/4**, Live-Decode im Normalbetrieb 71–82 t/s
(`done:`-Zeilen, Expert-Cache-Treffer 88–90 %), `MemAvailable` 6,0 GiB, freie VRAM
1901 MiB — alle Werte wie beim Vorgänger.

### Zwei Messfallen, die dieser Lauf gezeigt hat

1. **Der eigene Dienst misst mit.** Jede eigene Antwort ist eine Anfrage an dasselbe
   Modell — im Engine-Log standen Prompts mit 85.000 bis 205.000 Tokens von mir
   selbst, und die Bank-Messwerte des ersten Laufs (Prefill 606/s, Decode 3,7 t/s)
   waren **Warteschlangenzeit hinter meinen eigenen Turns**, nicht Engine-Leistung.
   Ein A/B-Fenster darf deshalb keine eigenen Turns enthalten: Skript detachiert
   starten, Antwort beenden, auf die Fertig-Meldung warten. `tests/ab-image.sh` filtert
   die Engine-Zeilen zusätzlich nach Stufengröße (Prompt ±25 %, Output 300–430 Tokens)
   und zählt verworfene Zeilen als Beleg für Gegenverkehr.
2. **`arms_list` mit `sed 's/||/\n/g'` ist ein Blindgänger**, wenn die Liste einfache
   `|`-Trenner hat: der erste Arm verschluckt die ganze Zeile, die übrigen laufen nie.
   Getestet wird das mit einer trockenen Ausgabe der Armenliste.

## Update 0.2.28 → 0.2.34: neutral auf gfx1100, aber der gelernte Expert-Profil läuft jetzt (gemessen 2026-12-18)

`STRATA_REF` in `compose.yaml` und `Containerfile` auf **v0.2.34**, Build über compose,
gesund nach 31 s. Neues Bild **`0ce9afa02219`** (7,14 GB, das alte 7,18 GB). **Kein
Rollback-Anker gesetzt** (Platte): Rückbau heißt `STRATA_REF=v0.2.28 podman compose build`.
Der alte Stand lief als **dangle** weiter (`3e62af86f827`) und war damit A/B-Arm, ohne ein
markiertes Bild zu kosten.

| | 0.2.28 (alt) | 0.2.34 (neu) |
|---|---|---|
| Control (Terminal) | 0.2.28 | 0.2.34 |
| Engine (selbst gebaut, `engine/BUILD.json`) | 0.1.75.0 (`95783972cb5f9782`) | **0.1.84** (`36add7a735d235d4`) |
| ROCm-Pin der venv | 7.10.0a20251120 | identisch |
| hipBLASLt-Tabelle | `gfx1100-hipblaslt-100200` | identisch |
| Expert-Cache beim Start | 6917 / 13,13 GiB | 6914 / 13,12 GiB |
| Config-`args` | — | **identisch** zum Snapshot (`cfg-old.json` gegen `cfg-new.json`, keine Flag-Differenz) |
| `drafting` | mtp | mtp (`.env` zwingt ihn; `auto` wäre jetzt DFlash2, siehe AGENTS.md) |
| Build-Baum im Bild | weg | weg; `_rocm_sdk_devel` 3,5 GB; `ldd` 4× „not found" (identisch zum alten Bild — die vier Bibliotheken kommen über `lib_dirs`) |

### A/B gegen das alte Bild (neu/alt/alt/neu, kalt, `ROUNDS=1`, 0 Gegenverkehr)

`tests/ab-image.sh` mit `OLD_IMG=3e62af86f827` (Bild-ID des dangle-Gewordenen) und in
**beiden** Armen demselben Config-Snapshot, damit die `args` nachweislich gleich sind.
Vier Arme, je ein Sweep 48k/92k/116k; das Skript meldet **„Nicht zugeordnet … 0 Zeilen"** —
dieses Fenster war sauber (Falle 22).

| Arm | Engine | 48k | 92k | 116k | Decode (Engine-Log, Median von 3 × 400 Token) |
|---|---|---|---|---|---|
| N1 (neu) | 0.1.84 | 3179/s | 4716/s | 8532/s | 65,8 t/s |
| O1 (alt) | 0.1.75.0 | 3176/s | 4717/s | 8664/s | 67,7 t/s |
| O2 (alt) | 0.1.75.0 | 3173/s | 4711/s | 8658/s | 66,4 t/s |
| N2 (neu) | 0.1.84 | 3135/s | 4709/s | 8626/s | 66,7 t/s |

| Mittel neu gegen Mittel alt | 48k | 92k | 116k | Decode |
|---|---|---|---|---|
| | 3157 / 3174 = **−0,6 %** | 4712 / 4714 = **±0 %** | 8579 / 8661 = **−0,9 %** | 66,3 / 67,1 = **−1,2 %** |

**Ergebnis: neutral**, deckt sich mit dem, was upstream für Flash-Next selbst meldet
(0.1.83 → 0.1.84 „same tokens and the same logits", Tempo x0,997 bis x1,010). Die
Kernel-Arbeit von 0.2.33/0.2.34 (Qwen4-Decode-Attention ohne Lane-Scorer, auf RX 7900
+17 … +29 %) betrifft Qwen4, **nicht** Flash-Next — upstream schreibt das ausdrücklich.

Im selben Stand geprüft: **Vision 4/4**, Live-Decode im Normalbetrieb 71,6–81,7 t/s
(`done:`-Zeilen, Expert-Cache-Treffer 86,6–89,4 %), `perf.py` 49k/400: Prefill 3223/s,
Decode 55,9 t/s. `MemAvailable` 5,1 GiB, freie VRAM 1481 MiB unter Last.

### Nebenbefund: der gelernte Expert-Profil wird jetzt benutzt (upstream #9638)

Die Config nennt weiter `--expert-profile /opt/strata/terminal/data/expert-profile.bin`
(ausgeliefertes Profil), die **Engine-argv** seit 0.2.34 aber
`--expert-profile /data/packs/iq3_s/profile-learned.bin` — also das gelernte Profil, das
`--expert-profile-save` seit langem schreibt. Upstream-Fix #9638: „a learned expert
profile was saved but never reused". Für uns heißt das:

* **Nachweis immer über die Engine-argv**, nicht über die Config (Falle 21 gilt auch hier).
* Der A/B oben ist damit **kein reiner Image-Vergleich**: die N-Arme fuhren das gelernte,
  die O-Arme das ausgelieferte Profil. Da die Differenz trotzdem im Rauschboden liegt, ist
  das für die Bewertung egal — aber eine künftige Profil-Frage muss gegen *gelernt vs.
  ausgeliefert* gemessen werden, nicht gegen „neu vs. alt".
* `ENGINE_ARGS` ist davon unberührt: wir setzen nur `--expert-profile-save`; das Austauschen
  des Lesepfads macht der Start selbst.

### Reproduzierbarkeit: `STRATA_REPEATABLE=1` gemessen und abgelehnt (2026-12-18)

Neues Werkzeug **`tests/repro-check.py`**: dieselbe greedy-Anfrage (`temperature 0`) drei
mal, verglichen wird über SHA-256 von Antwort **und** Denkblock (`message.content` /
`message.reasoning_content`) plus die Position der ersten Abweichung. Nebenbefund aus dem
ersten Lauf: bei 700 Output-Tokens bleibt `content` leer und `finish_reason=length` — der
Denkblock frisst das Budget. Das ist kein Fehler, nur ein Testartefakt: Output-Tokens
erhöhen, wenn eine echte Antwort verglichen werden soll.

| Stand | Ergebnis (3 Läufe, Prompt ~4k) | Decode 49k/400 |
|---|---|---|
| 0.2.28, Engine 0.1.75.0 | unterschiedlich, Denkblock zweigt bei **Zeichen 164 / 51** ab | — |
| 0.2.34, Engine 0.1.84 | unterschiedlich, **Zeichen 164 / 172** | 55,9 t/s |
| 0.2.34 **mit `STRATA_REPEATABLE=1`** | **immer noch unterschiedlich**, Zeichen 164 | **6,4 t/s** (repro-Läufe 10,1–20,7 t/s) |

Upstream erklärt die Streuung jetzt selbst (und bestätigt damit unsere Falle 20 von
innen): ein Experte, der nicht auf der Karte liegt, läuft je nach freiem RAM auf CPU oder
GPU, „so the words can change from run to run". Der Schalter kostet auf dieser Maschine
aber sofort die Hälfte des Tempos — eher mehr: **Faktor 9** im Decode-Test. Bei ~5 GiB
freiem RAM pinnt er die Experten und lässt sie ständig umziehen (das Muster von #2065).
**Entscheidung: nicht übernommen**, `STRATA_REPEATABLE=0` steht ausdrücklich in `.env`,
damit ein späterer upstream-Defaultwechsel uns nicht erwischt. Falle 20 bleibt bestehen:
verglichen wird weiter über Tempo, nie über Antwort-Bits.

## Qwen4-35B-A3B (UD-Q4_K_XL) als zweiter Dienst: 1M Kontext, Prefill deutlich schneller, Decode unter Flash-Next-Niveau nicht (gemessen 2026-12-05)

Zweiter Dienst auf derselben Karte (Port 8091, `compose.q4.yaml`, Umschalten über
`./use-model.sh`). Modell: `unsloth/Qwen4-35B-A3B-GGUF` UD-Q4_K_XL, 35B mit 3 aktiven
Milliarden. Betrieb, Installation und Fallen: `AGENTS.md`, Abschnitt
„Qwen4-35B-A3B: zweiter, umschaltbarer Dienst".

**Warum der Upstream-Weg jetzt reicht:** der in `AGENTS.md` dokumentierte rdna_gr-Fehler
(falsche Hyper-Connection-Dimensionen im Drafter, workaround `STRATA_GR_RDNA=0`) ist in
0.2.26 behoben (`dee3201df`, `da92a291e`). Die vorgebaute Engine der Geometrie `q4_lite`
kommt aus dem signierten Feed als **0.1.74.1 / Variante `rx7900`**, mit eigener
ROCm-Laufzeit und der zu unserer venv passenden hipBLASLt-Tabelle (100200). Ein eigener
Engine-Bau ist nicht mehr nötig.

### Installation

`./tests/q4-install.sh` (SETUP_ONLY, Modell lädt nicht, Produktion läuft weiter): **2,5 min**.
Erkennt die vorhandenen Shards (36 GB), schreibt `trunk40.gguf` (24,1 GB), Pack
(`iq_pack.py --compat-bf16`), MTP-Laufzeit aus der BF16-Route (1,72 GB Draft-Layer),
uniformes Expertenprofil `expert-profile-40x256.bin`.

### MTP-Kette und Kalibrierung (Arme aus `tests/q4-tune.sh`)

Messform wie am 4.12. (alter Handbau): `tests/perf.py` mit Ziel 65536 / 131072 / 262144
Prompt-Tokens, Decode separat mit 60-Token-Prompt, **nachdem** die Stufe den Kontext gefüllt
hat. Große Stufen enthalten Prefix-Reuse der vorherigen Stufe (Korpus kumulativ, dazu
Korpusgrenze von ~35.000 echten Tokens — siehe Anmerkung unten).

| Arm | Engine-Flags | Prefill 63k / 126k / 251k | Decode 63k / 126k / 251k |
|---|---|---|---|
| alter Handbau 0.1.73-PR (Referenz 4.12.) | spec 2, gelernt, kvr 131072, Kalibrierung | 3378 / 3506 / 3393 | **95,7 / 90,7 / 84,0** |
| P0 Feed 0.1.74.1 | Upstream-Standard (verworfen: `--max-context`-Rest aus dem Vorfenster) | 4070 / 6487 / 6554 | 79,1 / 86,5 / 70,5 |
| P1 | + Kalibrierung (pcie-frac 0,35, adapt-*) | 4252 / 6660 / 6672 | 80,8 / 86,6 / 68,9 |
| P2 | + `--kv-resident 131072` | 4217 / 6617 / 6670 | 81,1 / 84,4 / 69,5 |
| P3 | + gelerntes Profil vom 4.12. (spec 4) | 4221 / 6605 / 6633 | 86,3 / 85,0 / 70,3 |
| S2 | spec 2, gelernt, kvr 131072, Kalibrierung | 4190 / 6565 / 6583 | 85,2 / 89,3 / 71,3 |
| S3 | spec 3 (Upstream-Standard) | 4195 / 6563 / 6585 | 86,2 / 82,0 / 69,1 |
| N0 | **MTP aus** (`DRAFTING=off`) | 4243 / 6619 / 6620 | 67,7 / 68,8 / 58,8 |

Drei Ergebnisse:

1. **MTP ist es wert:** ohne Drafter 67,7/68,8/58,8 gegen 85-86/82-89/69-71 mit —
   **+25 bis +30 %**.
2. **Die Kettenlänge ist egal geworden.** spec 2 / 3 / 4 liegen innerhalb von ±5 %
   (85,2-86,3 / 82,0-89,3 / 69,1-71,3). Beim alten Handbau war spec 4 ein Verlust von
   ~25 % (75,8/73,4/67,2 gegen 95,7/90,7/84,0) — genau das war der rdna_gr-Fehler.
   Upstream Default (spec 3) bleibt drin.
3. **Kalibrierung, elastischer KV und das gelernte Profil bringen zusammen nur ~3 %**
   (P0→P3). Die Kalibrierwerte der Flash-Next-Kiste schaden nicht, sind aber kein Hebel.

### Kontextleiter (`tests/q4-bench.sh`, Engine-Log, Decode = `done:`-Werte)

| Kontext | Prefill | Decode (Engine-Log) | freier RAM |
|---|---|---|---|
| 262144 | 4409/s @251k | 90,8 @1k · 79,7 @49k · **76,0 @251k** | 33,0 GiB |
| 524288 | 3305/s @502k | 91,4 @1k · **69,4 @502k** | 30,2 GiB |
| 1048576 | 2486/s @1,0M | 91,0 @1k · **61,1 @1,0M** | 24,4 GiB |

1M läuft auf der vorgebauten 0.1.74.1 (die `context_1m`-Grenze „ab 0.1.75" gilt nur für die
`.strata`-Stufen, nicht für den GGUF-Weg). Der Prefill fällt mit dem Kontext nur moderat
(4409 → 3305 → 2486/s), der Decode sanft (76 → 69 → 61 t/s). Expert-Cache 6713 Experten /
13,06 GiB, Treffer 91,6-97,7 %. `--conversation-cache-mib 12032` hängt `serve` automatisch an.

### Einordnung gegen Flash-Next IQ3_S (Produktion)

| | Flash-Next IQ3_S | Qwen4 UD-Q4_K_XL |
|---|---|---|
| Kontextmaximum | 262144 | **1048576** (gemessen) |
| Prefill @49k/92k/116k | 3132-3176 / 4698-4710 / 8571-8687 | 4362 / — / — (4409 @251k) |
| Decode @kurz / @251k | 66-69 t/s (A/B 0.2.28) · 71-82 t/s im Live-Betrieb | **85-91 t/s** / 71-76 t/s |
| Engine-RAM | ~53 GiB (MemAvailable 5,2 GiB) | ~29 GiB (MemAvailable 33 GiB) |
| Qualität (Agent-Code) | **FrontierCode-AA 27,1 %** | 16,1 % (Index 25 gegen 28) |

**Entscheidung:** Flash-Next bleibt der Standard für die Arbeit (Agenten-Coding,
Werkzeugaufrufe), Qwen4 ist der **Umschalt-Dienst für sehr lange Kontexte** — 4× Kontext,
schnellerer Prefill, halber RAM-Hunger, dafür spürbar schwächer in Code-Aufgaben. Das
Tor aus dem Plan („Decode ≥ 90 t/s bei 262144") reißt auch der beste Arm (71,3 t/s bei
251k, 89,3 bei 126k) — gemessen an der Vergleichszahl des alten Handbaus (84,0) ist die
Feed-Engine beim Decode sogar 15 % schlechter, beim Prefill aber ~2× schneller.


---

### Nachtrag zum Bild-Update 0.2.34: der Qwen4-Dienst hat seine alte Engine behalten (2026-12-18)

Nach dem Update des gemeinsamen Bildes startet `strata-q4` wieder gesund in **15–21 s**,
läuft aber weiter auf der Component aus dem Volume —
`components/shapes/q4_lite/engine/0.1.74.1-linux-x86_64-hip-rx7900/strata` (Nachweis:
Engine-argv). Upstream entfernt `strata-q4-lite` aus allen Paketen und schiebt die
**.strata-Stufen** auf die main-Engine (`strata models move-to-main`, mit `--check` als
Trockentest), ein **installierter GGUF-Bau bleibt aber auf seinem alten Stand**. Folge:
die gemeldeten Qwen4-Gewinne auf RX 7900 (Prompt ×1,15 … ×2,00, Schreiben +17 … +29 %,
MTP draftet 4 statt 3 Token) sind bei uns **nicht aktiv**.

Messfenster an dem Tag (`tests/q4-bench.sh`, Arm A = `qwen4_mtp_spec 3`, ROUNDS 1):

| Arm | Stufen | Prefill (Engine-Log) | Decode (Engine-Log, Median) |
|---|---|---|---|
| A | 48.103 / 251.619 | 4373/s · 4338/s | 78,2 t/s |
| ctx524288 | 502.953 | 3266/s | 90,7 t/s (2 Werte) |
| ctx1048576 | 1.005.662 | 2477/s | 90,1 t/s (2 Werte) |

**Diese Zahlen sind kein Versionsvergleich** gegen die Tabelle vom 5.12. (andere Stufen,
anderer Korpus-Stand, andere Arme) und die beiden Leiter-Arme liefen außerdem **ohne**
unsere Kalibrierung: der Leiter setzte `ENGINE_ARGS=--max-context …` und verlor dabei
`--kv-resident 131072` und das gelernte Profil (die Arme fuhren 32768 und das uniforme
40×256). Behoben in `tests/q4-bench.sh` (Basis wird gehalten und im Trap zurückgeschrieben)
und in `.env.q4` wieder explicit gesetzt — AGENTS.md, Falle 29. Wer die neuen Qwen4-Kernel
will: Engine-Schritt im Setup-Pfad des q4-Dienstes (`REINSTALL=1` in `.env.q4`,
Messfenster mit stehender Produktion vermeiden, AGENTS.md Falle 28).

### Qwen4 auf Engine 0.1.84 geholt: Schreiben +35 %, Prompt unverändert (2026-12-18)

Zweites Fenster am selben Tag (`/tmp/opencode/q4-engine-update.sh`, Produktion runter,
`REINSTALL=1` in `.env.q4`, dann Messung, dann Produktion hoch). Der Setup-Lauf holt in
**104 s** die `strata-q4-lite` **0.1.84 / Variante `rx7900`** in die Shape-Component
(`shapes/q4_lite/engine/0.1.84-linux-x86_64-hip-rx7900`, 193 MB, eigene ROCm-Laufzeit,
hipBLASLt 100200, `vision: gpu` für gfx1100/01/02) und meldet dabei:
**„Updating the draft layer to Qwen's new version (about 1.7 GB to fetch, one time)"** —
der MTP-Draft-Layer wird aus Qwens offiziellem BF16-Checkpoint (ModelScope) neu geholt,
weil Unsloth/Qwen am **7.12.** eine **neue MTP-Fassung** veröffentlicht haben. Der Key
`exe` bleibt `component:strata-q4-lite`, die argv zeigt die neue Version (Falle 28).

A/B gegen das Morgen-Fenster: identische Flags (argv verglichen: pcie-frac 0,35, adapt-*,
`--kv-resident 131072`, gelernte Profil, `--spec 3`), identische Stufen, ROUNDS 1:

| Stand | Engine + Drafter | Prefill 48k / 251k (Engine-Log) | Decode-Median (Engine-Log) |
|---|---|---|---|
| morgens 15:47 | 0.1.74.1 + MTP von Qwens **alter** Fassung | 4373 / 4338 | **78,2 t/s** (n=3) |
| abends 16:34 | **0.1.84** + MTP von Qwens **neuer** Fassung | 4373 / 4338 | **105,3 t/s** (n=3, 96–108) |

Bank-Decode derselben Stufen (`bench-context.py`, warmer Cache): 1k **87,8 → 97,6**,
48k **48,7 → 57,9**, 251k **34,6 → 38,5** t/s. Kontextleiter 1.048.576 (jetzt **mit**
Kalibrierung): Prefill 2477 → **2406/s**, Decode-Median 90,1 → **110,2** (n=2, min 69).

Zwei Aussagen:

1. **Der Decode-Sprung ist real, aber nicht allein der Engine zuzuordnen.** Im selben
   Fenster wechselten Engine (0.1.74.1 → 0.1.84) **und** Draft-Layer. Die neue MTP-Fassung
   ist der wahrscheinlichere Hauptgewinn: unsloths eigene numbers zeigen die mittlere
   akzeptierte Kettenlänge **2,51 → 3,07** bei 3 Drafts (UD-Q4_K_XL), der Gewinn sitzt in
   Draft 2 und 3 — unser `--spec 3` schöpft das aus. Eine saubere Trennung wäre nur mit
   dem alten `mtp-rt` möglich, und das ist beim Update ersetzt worden.
2. **Der Prompt ist auf der GGUF-Route unverändert** (4373/s @48k, 4338/s @251k, auf die
   Sekunde gleich; 1M 2477 → 2406/s = −3 %). Upstreams „Prompt ×1,15 … ×2,00 auf RX 7900"
   (0.2.33/0.2.34) ist bei uns **nicht** angekommen — diese Zahlen gehören zu den
   `.strata`-Stufen, nicht zum installierten GGUF-Bau.

Preis: 193 MB neue Component (die alte 0.1.74.1 bleibt mit 798 MB im Volume liegen, ist
aber außer Gebrauch — `podman`-Volume, löschen ginge, kostet nur den Rollback).

**Zu den GGUF-Dateien selbst (gefunden beim Nachfragen, 18.12.):** Unsloth hat die
UD-Q4_K_XL-Shards am 7.12. neu hochgeladen („Official Qwen4 MTP update"). **Größen identisch,
Inhalt von Shard 1 nicht**: HF-LFS-Summe `df7f699d…`, unsere (Download 4.12.)
`c70ce391…`; Shard 2 ist identisch (`419b9385…`). Für Strata **kein Handlungsbedarf** —
der Drafter kommt aus dem BF16-Checkpoint, nicht aus dem eingebauten MTP-Layer der GGUF.
Ein Nachrüsten mit `MTP/graft_mtp.py` (lädt nur die MTP-Bytes) würde den Quell-Digest in
`trunk40.gguf.prepared.json` ändern und damit trunk40 (24 GB) und den Pack neu auslösen;
nötig ist es nur, wenn wieder der llama.cpp-Weg das Modell laden soll. Seit dem 9.12. liegen
zusätzlich **DFlash2-Drafter** für Qwen4 im Repo (`MTP/dflash-Qwen4-35B-A3B-Q8_0.gguf`
431 MB / `Q4_K_M` 240 MB) — 0.2.33 kann DFlash2 für Qwen4, bei uns läuft MTP, ungetestet.

### DFlash2 statt MTP am Qwen4: −18 … −22 % Decode (gemessen 2026-12-18)

0.2.33 brachte DFlash2 auch für Qwen4-35B-A3B, und die q4-Engine 0.1.84 kann es auf unserer
Karte (`--draft-tap` und die 512-weite DF2P-Geometrie sind im Binary, der Control-Plan nennt
**0,41 GB VRAM** — weniger als der MTP-Layer). Getestet mit `tests/q4-dflash2.sh`
(A/B/A/B im selben Fenster, Stufen 1k/48k/251k und 1M, ROUNDS 1, Engine-argv verglichen):

| Arm | Drafter | Prefill 48k / 251k | Decode-Median (Engine-Log) |
|---|---|---|---|
| M1 / M2 | MTP, `--spec 3` | 4373 / 4194–4265 | **100,0 / 105,6 t/s** (n=3) |
| D1 / D2 | **DFlash2** (`--spec 5`, `--draft-conf 0,35`, `--draft-tap block-input`) | 4373 / 4338 | **82,1 / 82,7 t/s** (n=3) |
| 1M-M3 | MTP | 1,0M: 2417 | **108,8 t/s** |
| 1M-D3 | DFlash2 | 1,0M: 2447 | **86,1 t/s** |

Bank-Decode derselben Stufen: 1k 94,8/101,8 (MTP) gegen **79,8/80,0** (DFlash2), 48k
55,9/57,7 gegen **50,4/50,5**, 251k 36,8/38,4 gegen **35,0/35,2**. Prefill unverändert.

**Entscheidung: MTP bleibt.** Der Pack bleibt nicht liegen (`/var/lib/strata-data/q4/dflash2/`
wurde gelöscht) — ohne Pack bleibt auch `auto` beim MTP. Zwei Fallen dabei:

* Nur der Config-Key **`drafting: "dflash2"`** (plus `qwen4_mtp_mode: "off"`) geht den
  richtigen Weg. Ein eigenes `--draft-model` in `user_args`/`args` nimmt den Zweig
  `q4_lite_draft_mode`, und der fällt auf Nicht-Cuda still auf MTP zurück (`NOT_THIS_CARD`).
* Die Engine meldet bei MTP **„Drafting: MTP (DFlash2 is for Qwen3.8-Flash-Next only)"** —
  die Zeile ist seit 0.2.33 falsch. Nachweis ist das Control-Log („drafting: DFlash2 alone")
  und die argv (`--draft dflash2`, kein `--mtp`).

## Durchsatz-Hebel: was nichts bringt (gemessen 2026-10-11)

Ausgangswert, mit `tests/perf.py … 49152 400` direkt vor den Änderungen gemessen:
**Prefill 1192 Tokens/s** (49231 Tokens in 41,3 s), **Decode 51,1 Tokens/s** (400 Tokens in 7,8 s),
Experten-Cache im Idle **7168 Slots / 13918 MiB**, `vram_free_mib` 2962.

| Variante | Experten-Slots | Prefill | Decode |
|---|---|---|---|
| Ausgangszustand | 7168 | 1192 | 51,1 |
| `--kv-grow` bei 131072 | 7168 | 1177 | 51,1 |
| `--kv-grow` bei 262144 | **6152** (= wie ohne Flag) | — | — |
| `--expert-profile` = gelerntes Profil | 7168 | 1178 | 50,8 |

**`--kv-grow` ist damit widerlegt.** Der Flag soll dem Experten-Cache VRAM zurückgeben, solange
der KV-Cache ihn nicht braucht. Gemessen ändert er die Cache-Größe nicht: `--expert-cache auto`
bemisst an `--max-context`, unabhängig davon, wie viele Kontextzellen die Anfragen erreichen.
Der in [Kontextmaximum](#kontextmaximum-262144-läuft-gemessen) dokumentierte Nachteil von 262144
(7168 → 6152 Experten, halber Prefill bei ~96k) bleibt also auch mit dem Flag bestehen.

**Das gelernte Experten-Profil ist neutral.** Die Engine lernt während des Betriebs, welche
Experten in der VRAM-Stufe gebraucht werden (`profile-learned.bin`, 196 KB, alle 10 Minuten
geschrieben). Mit diesem Profil zu starten bringt auf dieser Kiste nichts: der Cache hält 7168
von rund 12000 Experten, die Trefferquote liegt bei 86 % — die Rangfolge ist nicht der Engpass.
Auf fremdem Traffic (Benchmark-Dateien) war die Trefferquote mit gelerntem Profil sogar
niedriger: **62 % gegen 79 %**, weil das Profil sich auf das eigene Arbeitsmuster spezialisiert.
Upstreams Messung des 2,5–3,1-fachen gilt für 16-GB-Karten bei 256K, wo der Cache anteilig viel
kleiner ist. `--expert-profile-save` bleibt gesetzt (kostet nichts), das ausgelieferte Profil
bleibt der Startpunkt.

**Nicht gemessen, weil es RAM oder VRAM kostet:** `--conversation-cache-mib` (Strata will dafür
~24 GiB freien RAM, `AGENT_CACHE_FREE_GB = 24` in `setup.py:4550`; verfügbar sind 8,6 GiB),
`--batch` (VRAM pro Slot, die Karte liegt bei 24,4/25,75 GiB), `--vram-elastic` (NVIDIA-only).

**Offen und ungetestet:** `--kv-resident N` (gibt VRAM an den Experten-Cache zurück, kostet aber
gepinnten RAM) und `--lookup-chain K`. Der früher hier offene Punkt `--calibrate` ist gemessen —
siehe [Kalibrierung](#kalibrierung-calibrate-auf-dieser-kiste-gemessen-2026-10-11).

---

## Kalibrierung: `--calibrate` auf dieser Kiste (gemessen 2026-10-11)

Ausgelöste über `CALIBRATE=1` in `.env` (läuft beim Container-Start vor dem Server, danach
`CALIBRATE=0`). Messdauer 7½ Minuten, der Dienst ist in der Zeit nicht erreichbar. Die Engine
misst jeweils 3 Runden pro Wert und übernimmt nur, was mehr als 3 % bringt.

**Was die Messrunde ergeben hat** (tok/s, Median aus 3 Runden, kurzer Prompt):

| Wert | Kandidaten | Übernahme |
|---|---|---|
| `--pcie-frac` | 0: 65,3 · 0,2: 68,2 · **0,35: 71,4** · 0,55: 64,2 · 0,75: 56,5 · 0,9: 54,3 · 1: 50,3 | **0,35** (vorher Default 0,55) |
| `--spec-min-p` | 0,3: 70,3 · 0,5: 72,1 · **0,7: 73,8** | **0,70** (vorher 0,5) |
| `--pool-workers` | **7: 73,1** · 5: 69,5 · 4: 65,4 · 2: 51,2 | 7, bereits Default |
| Experten-Stufe anpassen | Default: 75,4 · **`--adapt-every 1 --adapt-swaps 80`: 81,7** · every 1/swaps 160: 81,3 | **`--adapt-every 1 --adapt-swaps 80 --adapt-decay 0.97`** |

**Vorher/Nachher im normalen Benchmark** (`tests/bench-context.py`, 3 Runden, Median):

| Kontext | Prefill vorher → nachher | Decode vorher → nachher |
|---|---|---|
| ~1.000 | 497 → **505** | 63,9 → **68,2** (+6,7 %) |
| ~49.000 | 1.154 → **1185** | 61,1 → **63,4** (+3,8 %) |
| ~92.000 | 2.270 → **2346** | 58,2 → **60,3** (+3,6 %) |
| ~116.000 | 3.403 → **3547** | 59,6 → **60,6** (+1,7 %) |

Der Gewinn liegt also im Decode und ist über den ganzen Kontext positiv, beim Prefill nur im
Rahmen von 1–4 %. Erklärbar über die Leistungsgrenze: Decode läuft bei 296–320 W von 327 W, die
Karte ist **power-limitiert**. Ein höheres `--spec-min-p` verwirft unsichere Draft-Kandidaten
früher — jedes verworfene Token kostet sonst einen Vorwärtsschritt auf der begrenzten Karte.
Das engere Cache-Adaptieren (`--adapt-every 1`) hält die VRAM-Stufe näher am tatsächlichen
Traffic. Beides passt zur Beobachtung, dass die *Rangfolge* der Experten (`--expert-profile`)
nichts bringt: bei 7168 von rund 12000 Experten und 86 % Treffern ist die Auswahl nicht der
Engpass, die Rechenarbeit schon.

**Betriebsbefund zur Kalibrierung selbst:** die gemessenen Werte landen an zwei Orten.
`settings.json` schreibt ins Volume (das Image setzt `XDG_CONFIG_HOME=/data/.config`), die
`args` der Config aber mit Temp-Datei + Rename — dabei wird der Config-Symlink durch eine Datei
im Image-Layer ersetzt, und ein Recreate wirft sie weg. Im ersten Lauf sind genau so
`--pcie-frac 0,35`, `--spec-min-p 0,70` und die `--adapt-*`-Flags verloren gegangen.
`entrypoint.sh` holt die Config jetzt direkt nach der Messung ins Volume zurück; zusätzlich
stehen die Werte in `ENGINE_ARGS` und werden bei jedem Start gesetzt.

---

## Reproduzieren

```bash
cd ~/podman/strata
export API_KEY=$(grep '^API_KEY=' .env | cut -d= -f2)

# Prefill und Decode getrennt, kurzer und langer Kontext
python3 tests/perf.py http://127.0.0.1:8090 strata 65536 400

# Kontext-Skalierung, 3 Runden je Stufe (Median), ROUNDS überschreibbar
python3 tests/bench-context.py http://127.0.0.1:8090 strata 500 1024 49152 96475 120000

# A/B von Engine-Env-Schaltern (Recreate je Arm, .env wird per Trap zurueckgesetzt).
# Vorsicht: der Recreate wirft die eigene OpenCode-Session - nur starten, wenn
# danach eine Weile nichts am Modell getippt wird. Ergebnis in /tmp/opencode/strata-ab/.
# STAGES="1024 49152" ROUNDS=2 ./tests/ab-env.sh
```