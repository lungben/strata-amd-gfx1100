#!/usr/bin/env python3
"""Kontext-Skalierung fuer den Strata-Server - Vergleichsmessung zu llama.cpp.

Pro Kontextgroesse zwei Anfragen:

  1. Prefill-Anfrage (max_tokens=1): die Zeit ist die reine Lesezeit des Kontexts.
  2. Decode-Anfrage (max_tokens=400) mit DEMSELBEN Prefix: der Prefix liegt dann im
     Prompt-Cache der Engine ("N reused + M read"), die Zeit ist also fast reine
     Decode-Zeit bei diesem Kontext. Genau die Zahl, die llama.cpp-Pages als
     "Gen tok/s bei Kontext X" fuehren.

Aufruf: python3 tests/bench-context.py [base-url] [modell] [output-tokens] [kontexte...]
Beispiel: python3 tests/bench-context.py http://127.0.0.1:8090 strata 400 1024 32768 65536 131072
"""
import json
import os
import sys
import time
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8090"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "strata"
OUT = int(sys.argv[3]) if len(sys.argv) > 3 else 400
SIZES = [int(x) for x in sys.argv[4:]] or [1024, 32768, 65536, 131072]
ROUNDS = int(os.environ.get("ROUNDS", "3"))
KEY = os.environ.get("STRATA_API_KEY") or os.environ.get("API_KEY") or ""
SRC = os.path.expanduser("~/podman/llamacpp")
# Gemessen auf diesem Korpus (Markdown/INI/Python aus dem llama.cpp-Repo):
# ~2,8 Tokens pro Wort. Prosa liegt bei ~1,6 - Code und INI tokenisieren dichter,
# und eine zu optimistische Schatzung laeuft sonst in HTTP 400 (Kontext zu gross).
TOKENS_PER_WORD = 2.8
SUFFIXES = (".md", ".py", ".ini", ".sh", ".yaml", ".yml", ".toml", ".txt",
            ".js", ".ts", ".c", ".h", ".cpp", ".rs", ".go", ".java")
MAX_FILE = 400_000


def corpus(target_words):
    """Echte Dateien (Code + Prosa), auf Woerterzahl gekuerzt."""
    chunks, words = [], 0
    for root, dirs, files in os.walk(SRC):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("models", "node_modules")]
        for name in sorted(files):
            p = os.path.join(root, name)
            if not name.endswith(SUFFIXES) or os.path.getsize(p) > MAX_FILE:
                continue
            try:
                with open(p, encoding="utf-8", errors="ignore") as f:
                    t = f.read()
            except OSError:
                continue
            if t.strip():
                chunks.append(t)
                words += len(t.split())
                if words >= target_words:
                    break
        if words >= target_words:
            break
    text = "\n".join(chunks)
    while len(text.split()) < target_words:
        text += "\n" + text[:200_000]
    return " ".join(text.split()[:target_words])


def ask(content, max_tokens):
    payload = json.dumps({"model": MODEL,
                          "messages": [{"role": "user", "content": content}],
                          "max_tokens": max_tokens,
                          "reasoning_effort": "none"}).encode()
    req = urllib.request.Request(
        BASE + "/v1/chat/completions", data=payload,
        headers={"Content-Type": "application/json",
                 **({"Authorization": f"Bearer {KEY}"} if KEY else {})})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=3600) as r:
        data = json.load(r)
    return time.time() - t0, data.get("usage", {})


print(f"{'Kontext':>10} | {'gelesen':>9} | {'Prefill':>9} | "
      f"{'Decode Runden (t/s)':>34} | {'Median':>7}")
print("-" * 78)
for size in SIZES:
    words = int(size / TOKENS_PER_WORD)
    body = corpus(words)
    tail = "\n\nSchreibe einen ausfuehrlichen, technischen Fliesstext ueber die Architektur moderner GPUs und ihrer Speicherhierarchie. Keine Aufzaehlung, keine Stichpunkte."

    t1, u1 = ask(body + "\n\nAntworte mit einem Wort.", 1)      # Prefill
    n = u1.get("prompt_tokens", 0)
    pp = n / t1 if t1 else 0

    # Decode mehrfach: der Prefix liegt im Prompt-Cache, die Zeit ist Dekodierzeit.
    # Der Median filtert Ausreisser (VRAM-Druck, Expert-Cache-Umbau).
    rates = []
    for _ in range(ROUNDS):
        t2, u2 = ask(body + tail, OUT)
        out = u2.get("completion_tokens", 0)
        if out:
            rates.append(out / t2)
    rates.sort()
    med = rates[len(rates) // 2] if rates else 0.0
    runs = " / ".join(f"{r:.1f}" for r in rates)

    print(f"{n:>10} | {t1:>8.1f}s | {pp:>8.0f}/s | {runs:>34} | {med:>6.1f}")
print("\nHinweis: Die Decode-Spalte misst mit warmem Prompt-Cache - der Kontext ist")
print("gefüllt, aber das Wiederlesen entfaellt. Die Prefill-Spalte ist der einmalige")
print("Lesevorgang des Kontexts (das, was OpenCode bei jedem neuen Turn bezahlt).")