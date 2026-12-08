#!/bin/bash
# Build the H3 + Wan 2.2 runtime and pack /opt/drama-gpu into a zstd tarball.
# The tarball is not committed. Publish it with publish_github_release.sh.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
OUT=${1:-"$REPO/dist"}
IMAGE=${DP_ENV_IMAGE:-drama-gpu-worker:local}
DOCKER=${DOCKER:-docker}
mkdir -p "$OUT"
command -v zstd >/dev/null || { echo "zstd is required" >&2; exit 1; }
build_args=(--platform linux/amd64 -t "$IMAGE" -f "$HERE/Dockerfile" "$HERE")
# BuildKit accepts --progress. The legacy builder does not.
if $DOCKER build --help 2>/dev/null | grep -q -- '--progress'; then
  build_args=(--progress=plain "${build_args[@]}")
fi
$DOCKER build "${build_args[@]}"
cid=$($DOCKER create "$IMAGE")
stage=$(mktemp -d)
cleanup() {
  $DOCKER rm "$cid" >/dev/null 2>&1 || true
  rm -rf "$stage"
}
trap cleanup EXIT
$DOCKER cp "$cid:/opt/drama-gpu" "$stage/drama-gpu"
if [ ! -w "$stage/drama-gpu" ]; then
  sudo chown -R "$(id -u):$(id -g)" "$stage"
fi
find "$stage/drama-gpu" -type d -name __pycache__ -print0 | xargs -0 -r rm -rf
if [ -d "$stage/drama-gpu/ComfyUI/custom_nodes/ComfyUI-piFlow" ] \
  || [ -d "$stage/drama-gpu/ComfyUI/custom_nodes/ComfyUI-Spark-H3" ]; then
  echo "refusing to pack pi-H3 nodes" >&2
  exit 1
fi
if [ ! -f "$stage/drama-gpu/READY" ] || ! grep -q '^pi_h3=not_included$' "$stage/drama-gpu/READY"; then
  echo "READY must record pi_h3=not_included" >&2
  exit 1
fi
# ComfyUI only. The venv also has sentencepiece normalization tables (*.bin)
# and distutils *.pth path files; those are not model weights.
if find "$stage/drama-gpu/ComfyUI" -type f \( \
  -iname '*.safetensors' -o -iname '*.ckpt' -o -iname '*.pt' -o -iname '*.pth' \
  -o -iname '*.bin' -o -iname '*.gguf' -o -iname '*.onnx' \
  \) | grep -q .; then
  echo "refusing to pack weight files" >&2
  find "$stage/drama-gpu/ComfyUI" -type f \( -iname '*.safetensors' -o -iname '*.onnx' -o -iname '*.ckpt' \)
  exit 1
fi
# certifi/cacert.pem is the public CA bundle shipped with Python, not a secret.
secrets=$(find "$stage/drama-gpu" -type f \( \
  -name '.env' -o -name 'id_rsa' -o -name '*.pem' -o -name '*.key' \
  \) ! -path '*/certifi/cacert.pem')
if [ -n "$secrets" ]; then
  echo "refusing to pack a secret-like filename" >&2
  printf '%s\n' "$secrets" >&2
  exit 1
fi
needle=$(printf '%s%s%s' /age nt /repos)
if grep -R -I -l -F -e "$needle" "$stage/drama-gpu" >/dev/null 2>&1; then
  echo "refusing to pack a workspace path" >&2
  exit 1
fi
out="$OUT/drama-gpu-env.tar.zst"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -I "zstd -3 -T0" -cf "$out" drama-gpu
sha=$(sha256sum "$out" | awk '{print $1}')
printf '%s\n' "$sha" > "$OUT/drama-gpu-env.tar.zst.sha256"
echo "tarball=$out"
echo "bytes=$(stat -c %s "$out")"
echo "sha256=$sha"
