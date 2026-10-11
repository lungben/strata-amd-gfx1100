# Vergleich: Strata Qwen3.8-Flash-Next IQ3_S vs. llama.cpp Qwen3.8-27B

Beide Modelle am **2026-10-11 auf derselben Maschine** gemessen
(RX 7900 XTX, 7800X3D, 64 GB, Linux Mint).

| | Flash-Next (Strata) | 27B (llama.cpp) |
|---|---|---|
| Setup | Strata 0.1.42, HIP/gfx1100 | Unsloth-Fork-Prebuilt, Vulkan |
| Datei | GSQ-RCO **IQ3_S** (3,5-bit, 84 GB) | UD-**Q4_K_XL** Dynamic 3.0 (~4-bit, 17,6 GB) |
| Kontext | 131.072 (optional 262.144) | 165.120 |
| KV-Cache | int8, in VRAM | q8_0, 5,2 GB vorallokiert |
| Speculative | MTP `--spec 4` | MTP draft-5 |
| Vision | CPU-Encoder | mmproj im RAM |

---

## Messwerte

**Wichtig zur Messmethode beim 27B:** Die Werte gelten bei **frisch geladenem Modell**.
Innerhalb einer gefüllten Session fällt der 27B auf ~13 tok/s (KV/GTT-Kollaps bei
129 MiB VRAM-Headroom) — dieselbe Load-Lotterie, die `llamacpp/performance.md` für
35B und gemma4_31B beschreibt. Deshalb stand vor jeder Kontextstufe ein
`podman restart llama-server`. Ohne das kommt man auf ~13 tok/s und misst die
falsche Sache.

| Kontext (gefüllt) | 27B Gen | 27B Prefill | Flash-Next Gen | Flash-Next Prefill |
|---|---|---|---|---|
| ~1.000 | **71,0** | 470 | 62–67 | 497 |
| ~30.883 | **58,9** | 580 | ~61 | ~1.100 |
| ~61.715 | 46,7 | 235 | **58,2** | 2.270 |
| ~92.629 | **11,0 (Kollaps)** | 332 | **58,2** | ~2.300 |
| ~117.599 | — | — | **59,6** | 3.403 |
| ~245.946 | — | — | **44,6** | 3.374 |

### Plausibilitätsprüfung gegen die bestehende Doku

Die dokumentierten 27B-Werte (`llamacpp/performance.md`, 2026-08-20 / 2026-09-07):
~72 @1k, ~72 @30k, ~47 @59k, ~41 @89k.

| Kontext | dokumentiert | heute gemessen | Abweichung |
|---|---|---|---|
| ~1k | ~72 | 71,0 | −1 % |
| ~30k | ~72 | 58,9 | −18 % |
| ~59k | ~47 | 46,7 | −1 % |
| ~89k | ~41 | **11,0** | **−73 %** |

Bis ~60k reproduziert die Messung die Doku nahezu exakt. **Bei ~93k bricht der 27B
ein** — einmal `vk::Queue::submit: ErrorDeviceLost`, einmal reproduzierbar 11,0 tok/s.
Der Flash-Next läuft dort stabil weiter (58,2 tok/s, gemessen bis 245.946 Tokens).

### Weitere Beobachtungen aus der Messung

- **Das Vulkan-Backend ist nicht die Ursache:** `gemma4_31B` liefert 87,3 tok/s
  (dokumentiert ~90), `qwen3.6_35B` 189,2 (dokumentiert 219). Nur die 27B ist betroffen.
- **GPU-Boost ist in Ordnung:** 3.000–3.123 MHz, 99–100 % busy, ~200 W, 44 °C.
- **MTP ist im aktuellen Zustand ein Minus:** In der gefüllten Session 12,9 tok/s mit
  draft-5 gegen 35,4 tok/s ohne MTP; Draft-Acceptance fiel auf 0,558 (dokumentiert
  ~0,75–0,80). Mit frischem Load ist MTP wieder neutral bis positiv — der Effekt
  gehört zur KV-Session, nicht grundsätzlich zur Konfiguration.

---

## Was daraus folgt

- **Kurzer Kontext (<20k):** 27B ist ~9 % schneller (71 vs. 64 tok/s). Das ist der
  einzige Bereich, in dem er gewinnt — und der einzige, in dem der Flash-Next langsamer ist.
- **Ab ~30k:** Flash-Next zieht an, ab ~60k deutlich (58,2 vs. 46,7).
- **Ab ~90k:** 27B kollabiert, Flash-Next nicht.
- **Prefill:** Flash-Next liest den Kontext 5–10× schneller. Bei 60k: 42 s gegen 265 s.
- **Kontext-Obergrenze:** 27B 165.120 mit q8-KV; Flash-Next 131.072 (optional 262.144).

## Qualität — was die Messungen *nicht* sagen

Keine der obigen Zahlen sagt etwas über Antwortqualität. Die Benchmark-Daten, die es gibt,
stammen von Qwen selbst für die **unquantisierten** Modelle und fallen gerade bei
agentischen Aufgaben zugunsten des Flash-Next aus:

| Benchmark (Qwen, unquantisiert) | Flash-Next | 27B | Delta |
|---|---|---|---|
| DeepSWE 1.1 | 58,7 | 42,2 | +16,5 |
| SWE Multilingual | 81,0 | 73,8 | +7,2 |
| NL2Repo | 48,1 | 42,3 | +5,8 |
| CoWorkBench | 73,9 | 70,7 | +3,2 |
| JobBench | 55,7 | 33,4 | +22,3 |
| SWE-bench Pro | 62,5 | 61,7 | +0,8 |

Unsere Dateien sind aber unterschiedlich quantisiert (3,5-bit GSQ-RCO vs. ~4-bit Unsloth
Dynamic), und hier ist ausschließlich Geschwindigkeit gemessen. Die Qualitätsaussage ist
also ein Plausibilitätsargument, **kein Messwert**. Ein belastbarer Vergleich bräuchte
dieselben Aufgaben auf beiden laufenden Instanzen.

---

## Empfehlung

**Für tägliche Aufgaben beide behalten, aber nach Einsatzarea aufteilen:**

| Einsatz | Modell | Grund |
|---|---|---|
| OpenCode, große Codebasen, lange Kontexte, Debugging über viele Dateien | **Flash-Next (Strata)** | ab 60k +25 % Decode, ab 90k +430 %, 5–10× schnellerer Prefill, 245k statt 165k stabil |
| Kurze Fragen, Erklärungen, schnelle Iterationen, Chat | **27B** | ~9 % schneller, kleiner und sparsamer (17,6 GB statt 51 GiB RAM) |
| Router mit mehreren Modellen / Embedding parallel | **llama.cpp** | Strata belegt die ganze VRAM und ~51 GiB festen RAM |

Wer sich für eines entscheidet: **Flash-Next**, wenn die Arbeit agentisch oder
kontextreich ist (das ist bei OpenCode der Normalfall). **27B**, wenn es kurze
Interaktionen sind und Snappiness zählt.

---

## Reproduzieren

```bash
# 27B: je Kontextstufe frischer Load, sonst misst man den KV-Kollaps
cd ~/podman/llamacpp
for t in 1024 32768 65536 98304; do
  podman restart llama-server >/dev/null && sleep 12
  python3 tests/perf_ctx.py http://localhost:8080 qwen3.8_27B $t
done

# Flash-Next (Strata muss laufen, Port 8090)
cd ~/podman/strata
export API_KEY=$(grep '^API_KEY=' .env | cut -d= -f2)
python3 tests/bench-context.py http://127.0.0.1:8090 strata 500 1024 49152 96475 120000
```

Die beiden Setups teilen sich die GPU — für einen Vergleich immer nur eines laufen lassen.