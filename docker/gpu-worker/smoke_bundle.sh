#!/bin/bash
# Smoke a packed tarball inside a clean copy of the Vast base image.
# Checks the sha256, torch+cu130, the Qwen2.5-VL class import, H3 + Wan 2.2
# node registration under ComfyUI --cpu, and the absence of pi-H3 nodes.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TARBALL=${1:?path to drama-gpu-env.tar.zst}
SHA_FILE=${2:-${TARBALL}.sha256}
BASE=${DP_SMOKE_IMAGE:-nvidia/cuda:13.0.3-runtime-ubuntu24.04}
DOCKER=${DOCKER:-docker}

if [ ! -f "$TARBALL" ]; then
  echo "not a file: $TARBALL" >&2
  exit 1
fi
if [ ! -f "$SHA_FILE" ]; then
  echo "missing sha256 file: $SHA_FILE" >&2
  exit 1
fi
sha=$(tr -d '[:space:]' < "$SHA_FILE")
tarball_abs=$(readlink -f "$TARBALL")

$DOCKER run --rm --platform linux/amd64 \
  -v "$tarball_abs":/bundle/drama-gpu-env.tar.zst:ro \
  -v "$HERE/smoke.sh":/check/smoke.sh:ro \
  -v "$HERE/smoke_clean.sh":/check/smoke_clean.sh:ro \
  -e EXPECT_SHA="$sha" \
  "$BASE" \
  bash /check/smoke_clean.sh
