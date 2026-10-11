#!/usr/bin/env python3
"""Messen, was mehr Bild-Token (vision.max_tokens) wirklich bringen.

Der CPU-Encoder ist auf 300 Bild-Token begrenzt (setup.py: VISION["cpu"]). Die
Frage ist, ob 500 (oder 1024) die Bildqualitaet genug hebt, um den Aufwand zu
rechtfertigen. Der Test benutzt genau die Faelle, in denen die Aufloesung
entscheidet: kleine Schrift, dichte Tabellen, Beschriftung im Bild.

Aufruf:
  python3 tests/vision_tokens_bench.py [base-url] [modell]
  VISION_TOKENS im Log/Config ablesen: /health oder die Config auf /data.

Jedes Bild wird nur einmal geschickt (der Server cacht Bild-Embeddings), die
Zeit ist also Kodieren + Prefill + Decode des einen Durchlaufs.
"""
import base64
import io
import json
import os
import sys
import time
import urllib.error
import urllib.request

from PIL import Image, ImageDraw

HOST = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8090"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "strata"
KEY = os.environ.get("STRATA_API_KEY") or os.environ.get("API_KEY") or ""


def b64(img: Image.Image) -> str:
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode()


def img_dense_table():
    """Acht Zeilen Tabellentext in kleiner Schrift - der Kernfall."""
    img = Image.new("RGB", (760, 420), "white")
    d = ImageDraw.Draw(img)
    d.text((20, 14), "KONTO  SALDO  STATUS", fill="black")
    rows = [("alpha", "1204", "aktiv"), ("beta", "0887", "aktiv"),
            ("gamma", "9931", "gesperrt"), ("delta", "0456", "aktiv"),
            ("epsilon", "7712", "aktiv"), ("zeta", "3390", "gesperrt"),
            ("eta", "6641", "aktiv"), ("theta", "2205", "aktiv")]
    for i, (name, saldo, status) in enumerate(rows):
        d.text((20, 46 + i * 46), f"{name:10s} {saldo:>6s}   {status}", fill="black")
    return img, "Wie viele Konten sind gesperrt und welchen Saldo hat gamma?", ("2", "9931")


def img_small_caption():
    """Kleine Beschriftung unten rechts auf einem farbigen Verlauf."""
    img = Image.new("RGB", (640, 480))
    px = img.load()
    for y in range(480):
        for x in range(0, 640, 2):
            c = (30 + x * 180 // 640, 90 + y * 120 // 480, 200 - x * 150 // 640)
            px[x, y] = c
            px[x + 1, y] = c
    ImageDraw.Draw(img).text((360, 448), "Aufnahme 17.03.2024", fill="white")
    return img, "Welches Datum steht als kleine Beschriftung im Bild?", ("17.03.2024",)


def img_screenshot():
    """Fenster-Titel + zwei Textzeilen, wie ein Screenshot."""
    img = Image.new("RGB", (720, 300), (245, 245, 248))
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, 720, 44], fill=(60, 70, 90))
    d.text((18, 16), "build-report.log", fill="white")
    d.text((24, 90), "ERROR: 3 tests failed in module auth", fill=(180, 30, 30))
    d.text((24, 130), "duration: 42.7 seconds", fill="black")
    d.text((24, 170), "branch: release-7.2", fill="black")
    return img, "Nenne Dauer und Branch aus dem Log.", ("42.7", "release-7.2")


def img_diagram_labels():
    """Diagramm mit sehr kleinen Achsenbeschriftungen."""
    img = Image.new("RGB", (680, 420), "white")
    d = ImageDraw.Draw(img)
    for i, h in enumerate([80, 150, 60, 200]):
        x = 80 + i * 140
        d.rectangle([x, 340 - h, x + 90, 340], fill=(70, 120, 210))
        d.text((x + 20, 350), f"Q{i + 1}", fill="black")
        d.text((x + 30, 326 - h), str(h), fill="black")
    d.line([40, 340, 640, 340], fill="black", width=2)
    return img, "Welcher Quartals-Balken ist der höchste und wie hoch ist er?", ("Q4", "200")


TESTS = [
    ("Dichte Tabelle (8 Zeilen)", img_dense_table),
    ("Kleine Beschriftung", img_small_caption),
    ("Screenshot-Log", img_screenshot),
    ("Diagramm-Labels", img_diagram_labels),
]


def ask(image_b64: str, question: str):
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
    try:
        with urllib.request.urlopen(req, timeout=900) as r:
            data = json.loads(r.read())
    except urllib.error.HTTPError as e:
        return time.time() - t0, {}, f"HTTP {e.code}: {e.read().decode()[:200]}"
    msg = data["choices"][0]["message"]
    text = ((msg.get("content") or "") + " " + (msg.get("reasoning_content") or "")).strip()
    return time.time() - t0, data.get("usage", {}), text


def main():
    print(f"=== Bild-Token-Benchmark gegen {HOST} ({MODEL}) ===")
    ok = 0
    times, tokens = [], []
    for name, builder in TESTS:
        img, question, expected = builder()
        secs, usage, text = ask(b64(img), question)
        low = text.lower()
        missing = [w for w in expected if w.lower() not in low]
        status = "OK  " if not missing else "FEHL"
        ok += not missing
        pt = usage.get("prompt_tokens", 0)
        times.append(secs)
        tokens.append(pt)
        print(f"[{status}] {name:26s} {secs:5.1f}s  Prompt {pt:4d}  "
              f"{img.size[0]}x{img.size[1]}")
        print(f"        {text[:150]!r}")
        if missing:
            print(f"        fehlt: {missing}")
    if times:
        print(f"\nMittel: {sum(times) / len(times):.1f}s/Bild | "
              f"Prompt im Mittel {sum(tokens) // len(tokens)} Token | "
              f"{ok}/{len(TESTS)} bestanden")


if __name__ == "__main__":
    main()