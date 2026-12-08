#!/bin/bash
# Runs inside nvidia/cuda:13.0.3-runtime-ubuntu24.04. The host script mounts
# the tarball at /bundle and this repo's smoke.sh at /check/smoke.sh.
set -euo pipefail
: "${EXPECT_SHA:?set EXPECT_SHA to the tarball sha256 hex}"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  ca-certificates curl zstd libgl1 libglib2.0-0 libgomp1
echo "${EXPECT_SHA}  /bundle/drama-gpu-env.tar.zst" | sha256sum -c -
mkdir -p /opt
rm -rf /opt/drama-gpu
tar -C /opt -I zstd -xf /bundle/drama-gpu-env.tar.zst
test -x /opt/drama-gpu/venv/bin/python
test -f /opt/drama-gpu/ComfyUI/main.py
test -f /opt/drama-gpu/ComfyUI/extra_model_paths.yaml
test ! -d /opt/drama-gpu/ComfyUI/custom_nodes/ComfyUI-piFlow
test ! -d /opt/drama-gpu/ComfyUI/custom_nodes/ComfyUI-Spark-H3
grep -q '^pi_h3=not_included$' /opt/drama-gpu/READY
bash /check/smoke.sh
