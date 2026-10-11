#!/usr/bin/env python3
"""Durchsatz-Test fuer den Strata-Server (IQ3_S, 131072 Kontext).

Strata optimiert zwei verschiedene Dinge, deshalb zwei getrennte Messungen:

  1. Prefill  - wie schnell liest die Engine einen langen Kontext?
                (max_tokens=1 -> die gemessene Zeit ist die Lesezeit)
  2. Decode   - wie schnell kommen Tokens heraus? (kurzer Prompt, viele Output-Tokens)

WICHTIG zum Kontext-Fuellmaterial: Der Test fuellt aus ECHTEN Dateien (Code +
Prosa), nicht aus einem wiederholten Satz. Stratas N-Gramm/PLE-Tabelle liefert
Zeilen fuer bekannte N-Gramme aus - bei kuenstlichem Text (derselbe Satz
tausendfach) trifft sie praktisch jeden Token und der Prefill sieht absurd schnell
aus (gemessen: 202.000 Tokens/s). Echte Dateien sind die ehrliche Zahl.

Aufruf:  python3 tests/perf.py [base-url] [modell] [prompt-tokens] [output-tokens] [quellverzeichnis]
Beispiel: python3 tests/perf.py http://127.0.0.1:8090 strata 65536 400 ~/podman/llamacpp

Der API-Key kommt aus STRATA_API_KEY oder API_KEY in der Umgebung.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8090"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "strata"
PROMPT_TOKENS = int(sys.argv[3]) if len(sys.argv) > 3 else 65536
OUTPUT_TOKENS = int(sys.argv[4]) if len(sys.argv) > 4 else 400
SRC = sys.argv[5] if len(sys.argv) > 5 else os.path.expanduser("~/podman/llamacpp")
KEY = os.environ.get("STRATA_API_KEY") or os.environ.get("API_KEY") or ""

# Gemessen auf diesem Text: 1.667 Tokens pro Wort (deutsch, ohne Umlaute).
TOKENS_PER_WORD = 2.8


SUFFIXES = (".md", ".py", ".ini", ".sh", ".yaml", ".yml", ".toml", ".txt",
            ".js", ".ts", ".c", ".h", ".cpp", ".rs", ".go", ".java")
MAX_FILE = 400_000          # Bytes; groessere Dateien ueberspringen


def corpus_text(target_tokens):
    """Echte Dateien aus SRC, bis mindestens target_tokens Woerter zusammen sind."""
    want_words = int(target_tokens / TOKENS_PER_WORD)
    chunks, words = [], 0
    for root, dirs, files in os.walk(SRC):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("models", "node_modules")]
        for name in sorted(files):
            path = os.path.join(root, name)
            # Nur Text: Binaries als UTF-8 zu lesen ergibt Tokens ohne Wortgrenzen
            # und damit voellig unbrauchbare Tokens-pro-Wort-Verhaeltnisse.
            if not name.endswith(SUFFIXES) or os.path.getsize(path) > MAX_FILE:
                continue
            try:
                with open(path, encoding="utf-8", errors="ignore") as f:
                    text = f.read()
            except OSError:
                continue
            if not text.strip():
                continue
            chunks.append(f"--- {os.path.relpath(path, SRC)} ---\n{text}\n")
            words += len(text.split())
            if words >= want_words:
                break
        if words >= want_words:
            break
    text = "\n".join(chunks)
    # Falls der Ordner zu klein ist: hinten anhaengen, bis die Menge reicht.
    while len(text.split()) < want_words:
        text += "\n" + text[: 200_000]
    # Auf die Zielmenge kuerzen: eine einzelne grosse Datei darf den Kontext
    # sonst weit ueber das Limit heben (Strata weist das mit HTTP 400 ab).
    return " ".join(text.split()[:want_words])


def ask(messages, max_tokens):
    """Eine Anfrage, gemessen. Gibt (sekunden, usage, text) zurueck."""
    payload = json.dumps({"model": MODEL, "messages": messages,
                          "max_tokens": max_tokens,
                          "reasoning_effort": "none"}).encode()
    req = urllib.request.Request(
        BASE + "/v1/chat/completions", data=payload,
        headers={"Content-Type": "application/json",
                 **({"Authorization": f"Bearer {KEY}"} if KEY else {})})
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=3600) as r:
            data = json.load(r)
    except urllib.error.HTTPError as exc:
        sys.exit(f"HTTP {exc.code}: {exc.read().decode()[:400]}")
    return time.time() - t0, data.get("usage", {}), \
        data["choices"][0]["message"]["content"]


print(f"=== {BASE} | {MODEL} | Ziel {PROMPT_TOKENS} Prompt- / {OUTPUT_TOKENS} Output-Tokens")
print(f"    Fuellmaterial: echte Dateien aus {SRC}")

# --- 1. Prefill: liest den Kontext, erzeugt nur 1 Token ---------------------------
prompt = corpus_text(PROMPT_TOKENS)
sec, usage, _ = ask([{"role": "user", "content":
                      prompt + "\n\nAntworte mit einem Wort."}], 1)
n = usage.get("prompt_tokens", 0)
print(f"\n[1] Prefill : {n} Tokens gelesen in {sec:.1f} s  ->  {n / sec if sec else 0:.0f} Tokens/s")

# --- 2. Decode: kurzer Prompt, viele Output-Tokens --------------------------------
sec2, usage2, _ = ask(
    [{"role": "user", "content":
      "Schreibe einen ausfuehrlichen, technischen Fliesstext ueber die Architektur "
      "moderner GPUs und ihrer Speicherhierarchie. Keine Aufzaehlung, keine Stichpunkte."}],
    OUTPUT_TOKENS)
out = usage2.get("completion_tokens", 0)
print(f"[2] Decode  : {out} Tokens erzeugt in {sec2:.1f} s  ->  {out / sec2 if sec2 else 0:.1f} Tokens/s")
print(f"    (Prompt {usage2.get('prompt_tokens')} Tokens, ohne Prefill-Einfluss)")

try:
    with urllib.request.urlopen(BASE + "/health", timeout=10) as r:
        print(f"\nKontextlimit laut /health: {json.load(r).get('max_context')}")
except Exception as exc:  # noqa: BLE001
    print(f"\n/health nicht erreichbar: {exc}")