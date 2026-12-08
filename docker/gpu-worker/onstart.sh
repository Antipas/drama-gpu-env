#!/bin/bash
# Runs after the runtime tree is linked at /opt/drama-gpu.
# Creates workspace dirs, points /workspace/venv at the prebuilt venv, and writes
# DP_PYTHON to the same interpreter. Does not download models or start ComfyUI.
# Tests may override DRAMA_ROOT, WORKSPACE, DP_ENV_FILE, and DP_PROFILE_SNIPPET.
set -euo pipefail

ROOT=${DRAMA_ROOT:-/opt/drama-gpu}
WS=${WORKSPACE:-/workspace}
ENV_FILE=${DP_ENV_FILE:-/etc/environment}
PROFILE=${DP_PROFILE_SNIPPET:-/etc/profile.d/drama-gpu.sh}
PY="$ROOT/venv/bin/python"

if [ ! -x "$PY" ]; then
  echo "missing $PY" >&2
  exit 1
fi

mkdir -p \
  "$WS/ComfyUI/models" \
  "$WS/ComfyUI/input" \
  "$WS/ComfyUI/output" \
  "$WS/ComfyUI/temp" \
  "$WS/ComfyUI/custom_nodes" \
  "$WS/models/vlm" \
  "$WS/gpu-ops/logs" \
  "$WS/gpu-ops/state/dp" \
  "$WS/gpu-ops/ops" \
  "$WS/wheels"

if [ -e "$WS/venv" ] && [ ! -L "$WS/venv" ]; then
  bak="$WS/venv.not-prebuilt"
  echo "moving $WS/venv to $bak so it can be a symlink to $ROOT/venv"
  rm -rf "$bak"
  mv "$WS/venv" "$bak"
fi
ln -sfn "$ROOT/venv" "$WS/venv"
if [ "$(readlink -f "$PY")" != "$(readlink -f "$WS/venv/bin/python")" ]; then
  echo "DP_PYTHON and $WS/venv/bin/python resolve to different files" >&2
  exit 1
fi

write_kv() {
  local file=$1 key=$2 val=$3 tmp
  tmp=$(mktemp)
  if [ -f "$file" ]; then
    grep -v "^${key}=" "$file" > "$tmp" || true
  fi
  printf '%s=%s\n' "$key" "$val" >> "$tmp"
  mkdir -p "$(dirname "$file")"
  cat "$tmp" > "$file"
  rm -f "$tmp"
}

write_kv "$ENV_FILE" DP_PREBUILT 1
write_kv "$ENV_FILE" DP_PYTHON "$PY"
write_kv "$ENV_FILE" DP_COMFY_URL "http://127.0.0.1:8188"

mkdir -p "$(dirname "$PROFILE")"
printf 'export DP_PREBUILT=1\nexport DP_PYTHON=%q\nexport DP_COMFY_URL=%q\n' \
  "$PY" "http://127.0.0.1:8188" > "$PROFILE"

echo "PREBUILT: $WS/venv -> $ROOT/venv"
echo "DP_PYTHON=$PY"
echo "PREBUILT_READY"
if [ -f "$ROOT/READY" ]; then
  cat "$ROOT/READY"
fi
