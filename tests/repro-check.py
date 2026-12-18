#!/usr/bin/env python3
"""Reproduzierbarkeits-Test: schreibt dieselbe greedy-Anfrage N mal hintereinander.

Wozu: Auf dieser Maschine zweigt Greedy-Text (temperature 0) von Lauf zu Lauf ab
(AGENTS.md, Falle 20). 0.2.34 liefert dafuer eine Upstream-Erklarung und einen
Schalter: ein Experte, der nicht auf der Karte liegt, laeuft je nach freiem RAM
auf CPU oder GPU, "so the words can change from run to run". Mit
STRATA_REPEATABLE=1 soll ein Ein-Chat-Lauf auf jedem Start gleiche Tokens geben.

Der Test vergleicht deshalb NICHT ueber Tempo, sondern ueber die Antwort-Bits:
  - SHA-256 jeder Antwort (Hashes vergleichen sich sicher, deutscher Text nicht)
  - die Position, an der zwei Antworten zum ersten Mal auseinandergehen
  - Output-Tokens und Wandzeit pro Lauf (nebenbei: was der Schalter kostet)

Aufruf:  python3 tests/repro-check.py [base-url] [modell] [laeufe] [output-tokens] [prompt-tokens]
Beispiel: python3 tests/repro-check.py http://127.0.0.1:8090 strata 3 220 4096

Der Prompt ist bewusst mit denkendem Modell gemessen: die Antworten stecken bei
Strata in `message.content`, der Denkblock in `message.reasoning_content`. Beides
wird verglichen - der Denkblock ist der strengere Massstab, und eine leere `content`
heisst meist nur, dass max_tokens komplett im Denkblock draufgegangen ist
(finish_reason=length). Dann Output-Tokens erhoehen, nicht den Test fuer fehlerhaft
halten.

Der API-Key kommt aus STRATA_API_KEY oder API_KEY in der Umgebung.
"""
import hashlib
import json
import os
import sys
import time
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8090"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "strata"
RUNS = int(sys.argv[3]) if len(sys.argv) > 3 else 3
OUTPUT_TOKENS = int(sys.argv[4]) if len(sys.argv) > 4 else 700
PROMPT_TOKENS = int(sys.argv[5]) if len(sys.argv) > 5 else 4096
KEY = os.environ.get("STRATA_API_KEY") or os.environ.get("API_KEY") or ""

# Fester Prompt aus echten Dateien (gleitender Grund, warum die Banken echte Dateien
# lesen: AGENTS.md, Falle 5). Der Prompt muss identisch sein, sonst vergleicht man
# Prompt-Varianten statt Sampling-Pfade.
SRC = os.path.expanduser("~/podman/llamacpp")
SUFFIXES = (".md", ".py", ".ini", ".sh", ".yaml", ".yml", ".txt")
MAX_FILE = 400_000


def prompt_text(target_tokens: int) -> str:
    """Die ersten Dateien aus SRC, bis etwa target_tokens zusammen sind (2,8 Token/Wort)."""
    want_words = int(target_tokens / 2.8)
    chunks, words = [], 0
    for root, dirs, files in os.walk(SRC):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("models", "node_modules")]
        for name in sorted(files):
            path = os.path.join(root, name)
            if not name.endswith(SUFFIXES) or os.path.getsize(path) > MAX_FILE:
                continue
            try:
                with open(path, encoding="utf-8", errors="ignore") as f:
                    text = f.read()
            except OSError:
                continue
            chunks.append(text)
            words += len(text.split())
            if words >= want_words:
                return "\n".join(chunks)
    return "\n".join(chunks)


def ask(prompt: str) -> dict:
    body = {
        "model": MODEL,
        "messages": [{"role": "user", "content": prompt +
                     "\n\nFasse in genau sechs Saetzen zusammen, welche Dateien hier vorkommen."}],
        "temperature": 0,
        "max_tokens": OUTPUT_TOKENS,
        "stream": False,
    }
    req = urllib.request.Request(
        f"{BASE}/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json",
                 **({"Authorization": f"Bearer {KEY}"} if KEY else {})},
    )
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=900) as r:
        out = json.load(r)
    dur = time.time() - t0
    ch = out["choices"][0]
    msg = ch.get("message") or {}
    return {
        "content": msg.get("content") or "",
        "reasoning": msg.get("reasoning_content") or "",
        "finish": ch.get("finish_reason") or "",
        "used": int((out.get("usage") or {}).get("completion_tokens") or 0),
        "dur": dur,
    }


def first_diff(a: str, b: str) -> int:
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            return i
    return min(len(a), len(b)) if len(a) != len(b) else -1


def main() -> int:
    prompt = prompt_text(PROMPT_TOKENS)
    print(f"Prompt ~{PROMPT_TOKENS} Tokens ({len(prompt.split())} Woerter), "
          f"{RUNS} Laeufe, max_tokens={OUTPUT_TOKENS}, temperature=0")
    runs = []
    for i in range(RUNS):
        r = ask(prompt)
        runs.append(r)
        sc = hashlib.sha256(r["content"].encode()).hexdigest()[:16]
        sr = hashlib.sha256(r["reasoning"].encode()).hexdigest()[:16]
        rate = r["used"] / r["dur"] if r["dur"] else 0.0
        note = "   ACHTUNG: content leer - Denkblock hat das Budget aufgebraucht" \
            if not r["content"] else ""
        print(f"  Lauf {i+1}: sha_answer={sc}  sha_thinking={sr}  tokens={r['used']:4d}  "
              f"{r['dur']:6.1f} s  ({rate:5.1f} tok/s)  finish={r['finish']}{note}")

    def same_part(name: str) -> bool:
        return all(r[name] == runs[0][name] for r in runs)

    same = same_part("content") and same_part("reasoning")
    print(f"\nErgebnis: {'IDENTISCH' if same else 'UNTERSCHEIDLICH'} "
          f"(answer {'gleich' if same_part('content') else 'UNTERSCHIEDEN'}, "
          f"thinking {'gleich' if same_part('reasoning') else 'UNTERSCHIEDEN'})")
    for i in range(1, RUNS):
        for name in ("content", "reasoning"):
            d = first_diff(runs[0][name], runs[i][name])
            if d < 0:
                print(f"  Lauf 1 vs {i+1}: {name} identisch")
            else:
                print(f"  Lauf 1 vs {i+1}: {name} erste Abweichung bei Zeichen {d} "
                      f"(Laenge {len(runs[0][name])} / {len(runs[i][name])})")
    return 0 if same else 1


if __name__ == "__main__":
    sys.exit(main())
