# syntax=docker/dockerfile:1
#
# Strata: Qwen3.8-Flash-Next auf AMD (HIP/gfx1100, RX 7900 XTX) fuer Podman.
# Anders als das offizielle Dockerfile (das CUDA-only ist, FROM nvidia/cuda) installiert
# dieses Image ROCm NICHT selbst: Stratas setup.py zieht die AMD-TheRock-Wheels in die
# eigene .venv (kein sudo) und uebernimmt damit genau den geprueften Versions-Pin.
# Genau wie im offiziellen Dockerfile wird die Engine hier zur Build-Zeit fuer die
# Zielarchitektur kompiliert -> erster Container-Start laedt nur noch das Modell.
#
# Build:  podman compose build
# Run:    podman compose up -d
FROM ubuntu:24.04

# STRATA_EXECV=1: setup.py ersetzt sich selbst durch den Server (serve/server.py), damit
# der Server PID 1 ist und `podman stop` sein SIGTERM an den richtigen Prozess schickt.
ENV DEBIAN_FRONTEND=noninteractive PYTHONUNBUFFERED=1 LANG=C.UTF-8 \
    PIP_NO_CACHE_DIR=1 \
    STRATA_EXECV=1 STRATA_DATA=/data XDG_CONFIG_HOME=/data/.config

# Gepinnt, weil das Repo sich schnell bewegt (MIN_ENGINE im Release-Zweig).
# Update = Tag aendern + `podman compose build`.
ARG STRATA_REF=v0.2.28
ARG GFX_ARCH=gfx1100

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential ca-certificates curl git libatomic1 libgomp1 \
        python3 python3-pip python3-venv unzip pciutils procps \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/strata

# .git bleibt drin: setup.py liest daraus die Engine-Version (source_version faellt sonst auf "0").
# docker-entrypoint.sh liegt ab 0.2 unter docker/entrypoint.sh, und setup.sh fehlt in
# manchen Tags (ab v0.2.16 ist es wieder da, dann fuehrt es nur nach terminal/): beide
# nutzt das Image ohnehin nicht, wir haben einen eigenen entrypoint.sh - deshalb nur
# chmod, wenn die Datei da ist. Ein hartes `chmod +x setup.sh` liesse den Build abbrechen.
RUN git clone --depth 1 --branch "$STRATA_REF" https://github.com/Niko1221/Strata.git . \
    && if [ -e setup.sh ]; then chmod +x setup.sh; fi \
    && if [ -e docker-entrypoint.sh ]; then chmod +x docker-entrypoint.sh; fi

# Layout ab v0.2.16: setup.py, requirements.txt, die Engine (terminal/engine/) und die
# Config liegen in terminal/, die Engine-QUELLEN auf gleicher Ebene in engine/.
# Die .venv laesst der Build absichtlich im Repo-Root (/opt/strata/.venv): setup.py
# nutzt den Interpreter, der es ausfuehrt, und so bleiben die lib_dirs einer Config aus
# einem alten Image gueltig. entrypoint.sh setzt nur Engine-, Profil- und
# Tabellen-Pfade auf das aktuelle Layout (siehe dort).
RUN python3 -m venv .venv \
    && .venv/bin/pip install --no-cache-dir --upgrade pip \
    && .venv/bin/pip install --no-cache-dir -r terminal/requirements.txt

# ROCm (TheRock-Wheel, ~10 GB, kein sudo) + HIP-Engine fuer gfx1100 + CPU-Bildencoder.
# Ruft dieselben setup.py-Funktionen auf, die der Host-Setup-Pfad nutzt
# (build_engine_hip -> rocm_root -> pip install rocm[libraries,devel] + cmake --build).
# STRATA_ROOT zeigt auf terminal/: das ist das ROOT, in dem setup.py engine/ anlegt.
# Als Datei statt RUN <<HEREDOC, weil podman 4.9.3 keine Heredocs im Containerfile kann.
COPY build-engine.py /tmp/build-engine.py
RUN STRATA_ROOT=/opt/strata/terminal .venv/bin/python /tmp/build-engine.py && rm -f /tmp/build-engine.py

# Nur der Build-Baum ist Ballast; engine/ + .venv (ROCm-Laufzeitbibliotheken) bleiben.
RUN rm -rf terminal/build-hip terminal/build-vision* /root/.cache

# ROCm-Testmaterial wegwerfen: das devel-Wheel bringt 4,8 GB Test-/Benchmark-Kram mit
# (401 Dateien: rocblas_gtest.data 847 MB, hipblaslt_gtest.data 357 MB, rocblas-test,
# hipblas-test, hipcub-Tests, dazu clients/matrices 1,4 GB Testmatrizen). Zur Laufzeit
# braucht nur die Engine lib/ (die Config-lib_dirs zeigen auf _rocm_sdk_devel/lib), und
# setup.py ruft von dem Zeug nichts auf (geprueft: 0 Fundstellen).
# Bewusst SENKRECHT geschnitten: hipcc/hipconfig, include/ und lib/llvm bleiben, sonst
# ist ein Engine-Neubau im laufenden Container (REINSTALL-Pfad) nicht mehr moeglich.
# Vorher/Nachher im Build-Log:
#   du -sh .../_rocm_sdk_devel   ->  8,2 GB vor dem Schnitt, rund 3,4 GB danach
RUN SP=/opt/strata/.venv/lib/python3.12/site-packages/_rocm_sdk_devel \
    && du -sh "$SP" \
    && rm -rf "$SP/clients/matrices" \
    && rm -f "$SP"/bin/*test* "$SP"/bin/*bench* "$SP"/bin/*.data \
    && du -sh "$SP"

COPY entrypoint.sh /opt/strata/entrypoint.sh
RUN chmod +x /opt/strata/entrypoint.sh

VOLUME ["/data"]
EXPOSE 8090
ENTRYPOINT ["/opt/strata/entrypoint.sh"]