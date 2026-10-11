#!/usr/bin/env python3
"""Harte Vision-Faelle: kleine Schrift, feine Details, viele Zeilen.

Der einfache Test (tests/vision_tokens_bench.py) ist bei 300 Bild-Token gesättigt
(4/4). Dieser Test soll die Grenze finden, an der die Bildaufloesung
entscheidet - dort zeigt sich, ob mehr Bild-Token etwas kaufen.

Aufruf: python3 tests/vision_tokens_hard.py [base-url] [modell]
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


def b64(img):
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode()


def t_fine_print():
    """Sehr kleine Schrift (6 px), 14 Zeilen - klassischer OCR-Extremfall."""
    img = Image.new("RGB", (820, 300), "white")
    d = ImageDraw.Draw(img)
    lines = [f"Zeile {i:02d}: Wert {(i * 37) % 97:02d}, Status {'ok' if i % 3 else 'x'}"
             for i in range(14)]
    for i, line in enumerate(lines):
        d.text((8, 8 + i * 20), line, fill="black")
    return img, "Nenne den Status von Zeile 07.", ("ok",)


def t_tiny_number():
    """Vierstellige Zahl in 10 px Schrift, sonst leeres Bild."""
    img = Image.new("RGB", (420, 260), "white")
    d = ImageDraw.Draw(img)
    d.text((12, 12), "CODE:", fill="black")
    d.rectangle([10, 90, 170, 130], outline="black")
    d.text((26, 100), "8472", fill="black")
    return img, "Welche vierstellige Zahl steht im Kasten?", ("8472",)


def t_many_rows():
    """25 Zeilen Tabelle mit einer Nadel am Ende."""
    img = Image.new("RGB", (900, 640), "white")
    d = ImageDraw.Draw(img)
    d.text((10, 8), "ID      VALUE", fill="black")
    for i in range(25):
        d.text((10, 30 + i * 24), f"{i:03d}     {(i * 13) % 89:02d}", fill="black")
    return img, "Welchen Wert hat die Zeile mit ID 017?", ("43",)


def t_multicolor_key():
    """Legende mit fuenf kleinen Farbfeldern und kurzen Texten."""
    img = Image.new("RGB", (700, 400), "white")
    d = ImageDraw.Draw(img)
    rows = [("rot", (220, 40, 40)), ("gruen", (40, 170, 60)),
            ("blau", (40, 80, 220)), ("gelb", (240, 200, 40)),
            ("grau", (130, 130, 130))]
    for i, (name, color) in enumerate(rows):
        y = 20 + i * 72
        d.rectangle([20, y, 70, y + 50], fill=color)
        d.text((90, y + 18), name, fill="black")
    return img, "Wie viele Farbfelder hat die Legende und welches ist das dritte?", ("5", "blau")


def t_diagram_grid():
    """12 Staebchen, kleine Achsenbeschriftung, Nadel links."""
    img = Image.new("RGB", (1000, 520), "white")
    d = ImageDraw.Draw(img)
    for i in range(12):
        h = 40 + ((i * 53) % 200)
        x = 60 + i * 78
        d.rectangle([x, 420 - h, x + 56, 420], fill=(60, 120, 200))
        d.text((x + 12, 428), f"n{i + 1}", fill="black")
    d.line([40, 420, 980, 420], fill="black", width=2)
    return img, "Wie viele Staebchen hat das Diagramm?", ("12",)


TESTS = [
    ("Feinschrift 6px, 14 Zeilen", t_fine_print),
    ("Zahl in 10px im Kasten", t_tiny_number),
    ("25-Zeilen-Tabelle", t_many_rows),
    ("Legende 5 Farbfelder", t_multicolor_key),
    ("Diagramm 12 Staebchen", t_diagram_grid),
]


def ask(image_b64, question):
    body = json.dumps({
        "model": MODEL,
        "messages": [{"role": "user", "content": [
            {"type": "text", "text": question},
            {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{image_b64}"}}]}],
        "temperature": 0, "max_tokens": 300, "reasoning_effort": "none",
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
    print(f"=== Harte Vision-Faelle gegen {HOST} ({MODEL}) ===")
    ok = 0
    times, toks = [], []
    for name, builder in TESTS:
        img, question, expected = builder()
        secs, usage, text = ask(b64(img), question)
        low = text.lower()
        missing = [w for w in expected if w.lower() not in low]
        ok += not missing
        times.append(secs)
        toks.append(usage.get("prompt_tokens", 0))
        print(f"[{'OK  ' if not missing else 'FEHL'}] {name:26s} {secs:5.1f}s  "
              f"Prompt {usage.get('prompt_tokens', 0):4d}  {img.size[0]}x{img.size[1]}")
        print(f"        {text[:140]!r}")
        if missing:
            print(f"        fehlt: {missing}")
    print(f"\nMittel: {sum(times) / len(times):.1f}s/Bild | "
          f"Prompt im Mittel {sum(toks) // len(toks)} | {ok}/{len(TESTS)} bestanden")


if __name__ == "__main__":
    main()