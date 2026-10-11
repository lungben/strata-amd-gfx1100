#!/usr/bin/env python3
"""Dokumenten-Scan als Worst Case fuer Bild-Token.

Ein vollstaendiger Textblock in kleiner Schrift (wie ein gescanntes PDF) ist
der Fall, in dem sich eine hoehere Bildaufloesung auszahlen sollte - wenn
sie sich ueberhaupt auszahlt. Vergleicht 300 gegen 500 Bild-Token.

Aufruf: python3 tests/vision_doc_test.py [base-url] [modell]
"""
import base64
import io
import json
import os
import sys
import time
import urllib.request

from PIL import Image, ImageDraw

HOST = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8090"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "strata"
KEY = os.environ.get("STRATA_API_KEY") or os.environ.get("API_KEY") or ""

LOREM = [
    "Die Inference auf Consumer-Grafiken erfordert eine sorgfaeltige Abstimmung",
    "von Speicherhierarchie und Scheduler. Der Expert-Cache haelt jene Gewichte",
    "bereit, die ein Token am haeufigsten benoetigt. Nicht beachtete Experten",
    "liegen im Arbeitsspeicher und werden parallel auf der CPU berechnet, waehrend",
    "die GPU bereits das naechste Token vorbereitet. Diese Ueberlappung ist der",
    "Kern der Methode und schlaegt eine reine Layer-Auslagerung deutlich.",
]


def b64(img):
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode()


def document():
    """A4-Seitenverhaeltnis, 7 px Schrift, zwei Spalten, Fusszeile."""
    img = Image.new("RGB", (900, 1270), (252, 252, 248))
    d = ImageDraw.Draw(img)
    d.text((40, 30), "TECHNISCHER BERICHT", fill="black")
    for col, x in ((0, 40), (1, 470)):
        for i, line in enumerate(LOREM):
            d.text((x, 80 + i * 18), line, fill=(20, 20, 20))
    for i in range(6):
        d.text((40, 560 + i * 16), LOREM[i][:52] + f" ({i + 1})", fill="black")
    d.text((40, 1230), "Seite 7 von 12 - Abteilung 42", fill="black")
    return img, "Welche Seitenzahl steht in der Fusszeile und welche Abteilung?", ("7", "42")


def small_numbers():
    """Sechs zweistellige Zahlen in kleiner Schrift, falsch ablenkende Auswahl."""
    img = Image.new("RGB", (640, 360), "white")
    d = ImageDraw.Draw(img)
    nums = [11, 24, 35, 47, 58, 69]
    for i, n in enumerate(nums):
        x = 40 + (i % 3) * 200
        y = 60 + (i // 3) * 140
        d.rectangle([x, y, x + 60, y + 60], outline="black")
        d.text((x + 18, y + 22), str(n), fill="black")
    return img, "Welche Zahl steht im Kasten in der untersten rechten Position?", ("69",)


def ask(image_b64, question):
    body = json.dumps({
        "model": MODEL,
        "messages": [{"role": "user", "content": [
            {"type": "text", "text": question},
            {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{image_b64}"}}]}],
        "temperature": 0, "max_tokens": 250, "reasoning_effort": "none",
    }).encode()
    req = urllib.request.Request(
        f"{HOST}/v1/chat/completions", data=body,
        headers={"Content-Type": "application/json",
                 **({"Authorization": f"Bearer {KEY}"} if KEY else {})})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=900) as r:
        data = json.loads(r.read())
    msg = data["choices"][0]["message"]
    text = ((msg.get("content") or "") + " " + (msg.get("reasoning_content") or "")).strip()
    return time.time() - t0, data.get("usage", {}), text


def main():
    print(f"=== Dokumenten-Worst-Case gegen {HOST} ({MODEL}) ===")
    for name, builder in (("A4-Dokument, 7px", document), ("Sechs Zahlenfelder", small_numbers)):
        img, question, expected = builder()
        secs, usage, text = ask(b64(img), question)
        low = text.lower()
        missing = [w for w in expected if w.lower() not in low]
        print(f"[{'OK  ' if not missing else 'FEHL'}] {name:20s} {secs:5.1f}s  "
              f"Prompt {usage.get('prompt_tokens', 0):4d}  {img.size[0]}x{img.size[1]}")
        print(f"        {text[:150]!r}")
        if missing:
            print(f"        fehlt: {missing}")


if __name__ == "__main__":
    main()