"""Baut zur Image-Build-Zeit die Strata-HIP-Engine fuer genau eine GPU-Architektur.

Ruft dieselben setup.py-Funktionen auf, die der Setup-Pfad auf dem Host geht
(build_engine_hip -> rocm_root -> pip install rocm[libraries,devel] aus AMDs
TheRock-Index, dann cmake --build).  Ergebnis: engine/ + engine/BUILD.json,
sodass der erste Container-Start nur noch das Modell laden muss.

STRATA_ROOT ist das ROOT, in dem setup.py seine Engine anlegt (ROOT = Ort von
setup.py).  Ab v0.2.16 liegt setup.py in terminal/, die Engine-Quellen eine Ebene
hoeher in engine/ - setup.py loest das ueber engine_src() selbst auf, wir muessen
also nur terminal/ als ROOT setzen.  Vor 0.2.16 ist ROOT der Repo-Root.

Warum als Datei und nicht als RUN <<HEREDOC: podman 4.9.3 kann Heredocs im
Containerfile nicht (das offizielle Strata-Dockerfile braucht Docker-BuildKit dafuer).
"""
import os
import sys

# Das Skript liegt in /tmp, setup.py im Strata-Checkout darunter -> Pfad ergaenzen,
# sonst findet `import setup` nichts (Python setzt nur das Skript-Verzeichnis).
STRATA_ROOT = os.environ.get("STRATA_ROOT", "/opt/strata/terminal")
sys.path.insert(0, STRATA_ROOT)
os.chdir(STRATA_ROOT)          # ROOT in setup.py ist relativ zum Skriptort

import setup  # noqa: E402  (erst nach dem sys.path-Eintrag importierbar)

ARCH = os.environ.get("GFX_ARCH", "gfx1100")
VISION = os.environ.get("GFX_VISION", "cpu")

llama = setup.get_llama_cpp()
setup.build_engine_hip({"arch": ARCH}, llama, vision=VISION)