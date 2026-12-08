# Build environment for the H3 + Wan 2.2 runtime tree at /opt/drama-gpu.
# Vast does not run this image. It runs nvidia/cuda:13.0.3-runtime-ubuntu24.04
# and unpacks the tarball produced by build_env.sh.
# No pi-H3, no Spark kernels, no model weights, no secrets, no application source.

FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    GIT_TERMINAL_PROMPT=0 \
    UV_LINK_MODE=copy \
    UV_PYTHON_INSTALL_DIR=/opt/drama-gpu/python \
    UV_CACHE_DIR=/tmp/uv-cache \
    PATH="/opt/drama-gpu/venv/bin:/usr/local/bin:${PATH}" \
    DP_PREBUILT=1 \
    DP_PYTHON=/opt/drama-gpu/venv/bin/python \
    COMFY_ROOT=/opt/drama-gpu/ComfyUI \
    PIP_DISABLE_PIP_VERSION_CHECK=1

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        libgl1 \
        libglib2.0-0 \
        libgomp1 \
        unzip \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*

# uv 0.13.13 and CPython 3.12.16.
RUN curl -LsSf https://astral.sh/uv/0.13.13/install.sh | env UV_INSTALL_DIR=/usr/local/bin sh \
    && uv python install 3.12.16 \
    && uv venv --python 3.12.16 /opt/drama-gpu/venv

COPY requirements.lock /tmp/gpu-worker/requirements.lock
RUN uv pip install --python /opt/drama-gpu/venv/bin/python \
        --extra-index-url https://download.pytorch.org/whl/cu130 \
        --index-strategy unsafe-best-match \
        -r /tmp/gpu-worker/requirements.lock \
    && uv pip install --python /opt/drama-gpu/venv/bin/python --no-deps \
        'nvidia-nccl-cu13==2.30.7' \
    && rm -rf /tmp/uv-cache /root/.cache

COPY install_nodes.sh extra_model_paths.yaml smoke.sh /tmp/gpu-worker/
RUN bash /tmp/gpu-worker/install_nodes.sh \
    && bash /tmp/gpu-worker/smoke.sh \
    && rm -rf /tmp/gpu-worker /tmp/comfy-smoke /tmp/uv-cache /root/.cache

COPY onstart.sh /opt/drama-gpu/onstart.sh
RUN chmod 755 /opt/drama-gpu/onstart.sh

WORKDIR /opt/drama-gpu
