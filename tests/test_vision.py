#!/usr/bin/env python3
"""Vision-Test fuer den Strata-Server (Qwen3.8-Flash-Next IQ3_S).

Strata laedt Bilder ueber den CPU-Encoder (strata-vision) - auf AMD gibt es
keinen GPU-Encoder. Der Test misst deshalb nicht nur richtig/falsch, sondern auch,
was das Bild kostet: Kodierzeit (CPU) und Bild-Token im Prompt.

Gestufte Aufgaben:
  1. Form + Farbe (wie der llama.cpp-Test: rotes Quadrat auf weiss)
  2. Zaehlen (drei farbige Kreise)
  3. Lesen (Text im Bild)
  4. Grosse Aufloesung (1024x1024) - kostet dasselbe Bild-Token-Limit?

Aufruf:
  python3 tests/test_vision.py [base-url] [modell]
  python3 tests/test_vision.py http://127.0.0.1:8090 strata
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


def png_b64(img: Image.Image, fmt: str = "PNG") -> str:
    buf = io.BytesIO()
    img.save(buf, format=fmt)
    return base64.b64encode(buf.getvalue()).decode()


def img_red_square():
    """Weisser Grund, rotes Quadrat - der Standardfall."""
    img = Image.new("RGB", (512, 512), "white")
    ImageDraw.Draw(img).rectangle([96, 96, 416, 416], fill=(220, 30, 30))
    return img


def img_three_circles():
    """Drei farbige Kreise: zaehlen und benennen."""
    img = Image.new("RGB", (512, 512), "white")
    d = ImageDraw.Draw(img)
    d.ellipse([40, 40, 180, 180], fill=(30, 90, 220))     # blau
    d.ellipse([200, 40, 340, 180], fill=(40, 170, 60))    # gruen
    d.ellipse([40, 200, 180, 340], fill=(230, 180, 30))   # gelb
    return img


def img_text():
    """Schwarzer Text auf weissem Grund - Leseaufgabe."""
    img = Image.new("RGB", (640, 200), "white")
    d = ImageDraw.Draw(img)
    d.text((40, 70), "STATUS: 42 OK", fill="black")
    return img


def img_big():
    """Dasselbe rote Quadrat, aber 1024x1024 - testet die Bild-Token-Grenze."""
    img = Image.new("RGB", (1024, 1024), "white")
    ImageDraw.Draw(img).rectangle([192, 192, 832, 832], fill=(220, 30, 30))
    return img


TESTS = [
    ("Form + Farbe", img_red_square,
     "Beschreibe das Bild in einem kurzen Satz: welche Form und welche Farbe "
     "ist auf dem weissen Hintergrund gezeichnet?", ("rot", "quadrat")),
    ("Zaehlen + Farben", img_three_circles,
     "Wie viele farbige Kreise siehst du, und welche Farben haben sie?",
     ("3", "blau", "grün", "gelb")),
    ("Text lesen", img_text,
     "Welchen Text steht in dem Bild? Antworte mit dem exakten Wortlaut.",
     ("42",)),
    ("Grosse Aufloesung", img_big,
     "Welche Form und Farbe ist gezeichnet?", ("rot", "quadrat")),
]


def ask(img_b64: str, question: str, fmt: str = "PNG", timeout: int = 900):
    """Ein Bild-Frage-Anfrage. Gibt (dauer, usage, text, roh) zurueck."""
    body = json.dumps({
        "model": MODEL,
        "messages": [{"role": "user", "content": [
            {"type": "text", "text": question},
            {"type": "image_url",
             "image_url": {"url": f"data:image/{fmt.lower()};base64,{img_b64}"}},
        ]}],
        "temperature": 0,
        "max_tokens": 400,
        "reasoning_effort": "none",
        "stream": False,
    }).encode()
    req = urllib.request.Request(
        f"{HOST}/v1/chat/completions", data=body,
        headers={"Content-Type": "application/json",
                 **({"Authorization": f"Bearer {KEY}"} if KEY else {})})
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            data = json.loads(r.read())
    except urllib.error.HTTPError as e:
        return time.time() - t0, {}, f"HTTP {e.code}: {e.read().decode()[:300]}", {}
    except Exception as e:  # noqa: BLE001
        return time.time() - t0, {}, f"ERROR: {e}", {}
    msg = data["choices"][0]["message"]
    text = ((msg.get("content") or "") + " " + (msg.get("reasoning_content") or "")).strip()
    return time.time() - t0, data.get("usage", {}), text, data


def main():
    print(f"=== Vision-Test: {MODEL} gegen {HOST} ===")
    print(f"Key: {'gesetzt' if KEY else 'nicht gesetzt'}\n")
    results = []
    for name, builder, question, expected in TESTS:
        img = builder()
        b64 = png_b64(img)
        secs, usage, text, _ = ask(b64, question)
        low = text.lower()
        missing = [w for w in expected if w not in low]
        status = "ok" if not missing else "fail"
        results.append((name, status))
        pt = usage.get("prompt_tokens", 0)
        ct = usage.get("completion_tokens", 0)
        print(f"[{status.upper()}] {name}  ({img.size[0]}x{img.size[1]}, "
              f"{len(b64) * 3 // 4 // 1024} KiB PNG)")
        print(f"  Dauer: {secs:.1f}s | Prompt-Token: {pt} (Bild + Text) | "
              f"Output: {ct}")
        print(f"  Antwort: {text[:220]!r}")
        if missing:
            print(f"  Fehlend in der Antwort: {missing}")
        print()

    # Warmhaeufigkeit: derselbe Aufruf erneut - der Encoder ist der teure Teil.
    print("=== Wiederholung (Encoder warm?) ===")
    b64 = png_b64(img_red_square())
    q = TESTS[0][2]
    for i in (1, 2):
        secs, usage, text, _ = ask(b64, q)
        print(f"  Lauf {i}: {secs:.1f}s | Prompt-Token: {usage.get('prompt_tokens')}")

    # Format-Robustheit: WebP muss der Server selbst nach PNG wandeln.
    print("\n=== WebP (muss der Server nach PNG konvertieren) ===")
    secs, usage, text, _ = ask(png_b64(img_red_square(), fmt="WEBP"),
                               TESTS[0][2], fmt="WEBP")
    print(f"  Dauer: {secs:.1f}s | Prompt-Token: {usage.get('prompt_tokens')}")
    print(f"  Antwort: {text[:160]!r}")

    ok = sum(1 for _, s in results if s == "ok")
    print(f"\nErgebnis: {ok}/{len(results)} bestanden")
    sys.exit(0 if ok == len(results) else 1)


if __name__ == "__main__":
    main()