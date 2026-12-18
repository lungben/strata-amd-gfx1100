#!/usr/bin/env bash
# DFlash2-Pack fuer Qwen4-35B-A3B in das q4-Volume holen (LAEUFT OHNE GPU, Produktion kann
# stehen bleiben). Warum das kein Blindegaenger ist: 0.2.34 verschiebt den Drafter-Download
# zur Installation, aber der q4-Weg holt ihn nur, wenn die Route DFlash2 gewaehlt hat - und
# die ist bei uns auf MTP festgenagelt (DRAFTING=mtp in .env.q4). Also hier explizit.
#
# Quelle: RadixArk/Qwen4-35B-A3B-Dflash2, Revision e2d573467f83 (gepinnt im Control), 0,79 GB
# Download -> 222,7 MB Pack im selq4-Format (die 0.1.84er q4-Engine liest selq4, gemessen).
# VRAM-Bedarf laut Control-Plan: 0,41 GB, weniger als der MTP-Layer.
#
# Ziel: <q4-Datenverzeichnis>/dflash2/qwen4-35b-a3b-dflash2.q4_0-selq4.pack (+ draft_vocab.bin)
set -uo pipefail
cd /home/benjamin/podman/strata
Q4DATA="$(grep '^Q4_DATA_DIR=' .env.q4 | cut -d= -f2-)"
Q4DATA="${Q4DATA:-/var/lib/strata-data/q4}"
IMG="$(grep -m1 'image:' compose.q4.yaml | sed 's/.*image: //')"
echo "Volume: $Q4DATA   Bild: $IMG"
timeout 1800 podman run --rm --entrypoint bash \
  -v "$Q4DATA":/data:Z \
  -e XDG_CONFIG_HOME=/data/.config -e XDG_DATA_HOME=/data/.local \
  -e STRATA_COMPONENTS_DIR=/data/components "$IMG" -lc '
ENGINE_DIR="$(ls -1d /data/components/shapes/*/engine/*/ 2>/dev/null | sort -V | tail -1)"
[ -n "$ENGINE_DIR" ] || { echo "keine q4-Engine im Volume (/data/components/shapes)"; exit 1; }
echo "Engine im Volume: $ENGINE_DIR"
cd /opt/strata/terminal && ENGINE_DIR="$ENGINE_DIR" /opt/strata/.venv/bin/python - <<PY
import os
from strata_control import drafting_fetch as f, drafting as d
eng = os.environ["ENGINE_DIR"] + "strata"
print("selq4 gelesen:", d.qwen4_engine_reads_selq4(eng))
p = f.plan("/data", eng, model_name="qwen4-35b-a3b-ud-q4_k_xl")
print("Plan:", p["file"], "|", p["text"])
print("ensure:", f.ensure_qwen4("/data"))
print("ready:", d.qwen4_pack_ready("/data", eng))
PY'
ls -la "$Q4DATA/dflash2/" 2>/dev/null
