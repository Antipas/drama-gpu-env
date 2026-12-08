#!/bin/bash
# Public ComfyUI tree for H3 and Wan 2.2. No pi-H3, no Spark-H3, no weights, no tokens.
set -euo pipefail

export GIT_TERMINAL_PROMPT=0

ROOT=/opt/drama-gpu
COMFY="$ROOT/ComfyUI"
NODES="$COMFY/custom_nodes"

COMFY_SHA=a2103ae69d98d8ef94c150f5a472b89775eed929
WAN_SHA=a7439db30bed0c5b5fa437d77ae8a7bb220dfd00
VHS_SHA=775ae691ecbab6a6d09a2c186f95d130cf8a10d3

clone_sha() {
  local url=$1 dest=$2 sha=$3 got
  rm -rf "$dest"
  git init -q "$dest"
  git -C "$dest" remote add origin "$url"
  if ! git -C "$dest" fetch --depth 1 origin "$sha"; then
    echo "shallow fetch failed for $sha; fetching the commit without depth" >&2
    git -C "$dest" fetch --filter=blob:none origin "$sha"
  fi
  git -C "$dest" -c advice.detachedHead=false checkout --detach FETCH_HEAD
  got=$(git -C "$dest" rev-parse HEAD)
  if [ "$got" != "$sha" ]; then
    echo "checkout $dest is $got, expected $sha" >&2
    exit 1
  fi
  printf '%s\n' "$got" > "$dest/.pinned-sha"
  rm -rf "$dest/.git"
}

clone_sha https://github.com/Comfy-Org/ComfyUI.git "$COMFY" "$COMFY_SHA"
mkdir -p "$NODES"
clone_sha https://github.com/kijai/ComfyUI-WanVideoWrapper.git "$NODES/ComfyUI-WanVideoWrapper" "$WAN_SHA"
clone_sha https://github.com/Kosinkadink/ComfyUI-VideoHelperSuite.git "$NODES/ComfyUI-VideoHelperSuite" "$VHS_SHA"

cp /tmp/gpu-worker/extra_model_paths.yaml "$COMFY/extra_model_paths.yaml"
mkdir -p "$COMFY/models" "$COMFY/input" "$COMFY/output" "$COMFY/temp" "$COMFY/user"

# Drop weight files a node repo shipped (WanVideoWrapper's silence tensor and face ONNX).
find "$COMFY" -type f \( \
  -iname '*.safetensors' -o -iname '*.ckpt' -o -iname '*.pt' -o -iname '*.pth' \
  -o -iname '*.bin' -o -iname '*.gguf' -o -iname '*.onnx' \
  \) -print -delete

if find "$COMFY" -type f \( -name '.env' -o -name 'id_rsa' -o -name '*.pem' -o -name '*.key' \) | grep -q .; then
  echo "refusing to bake a secret-like file into the image" >&2
  find "$COMFY" -type f \( -name '.env' -o -name 'id_rsa' -o -name '*.pem' -o -name '*.key' \)
  exit 1
fi
if [ -d "$NODES/ComfyUI-piFlow" ] || [ -d "$NODES/ComfyUI-Spark-H3" ]; then
  echo "pi-H3 nodes must not be installed in this image" >&2
  exit 1
fi

lock=/tmp/gpu-worker/requirements.lock
pkg_ver() {
  local name=$1 line
  line=$(grep -E "^${name}==" "$lock" | head -1)
  printf '%s\n' "${line#"${name}=="}"
}
py_ver=$("$ROOT/venv/bin/python" -c 'import sys; print(".".join(map(str, sys.version_info[:3])))')
uv_ver=$(uv --version | awk '{print $2}')
cat > "$ROOT/READY" <<EOF
comfy=${COMFY_SHA}
python=${py_ver}
torch=$(pkg_ver torch)
nccl=nvidia-nccl-cu13==$(pkg_ver nvidia-nccl-cu13)
wan_wrapper=${WAN_SHA}
vhs=${VHS_SHA}
uv=${uv_ver}
pi_h3=not_included
EOF
echo "nodes_installed"
cat "$ROOT/READY"
