#!/bin/bash
# Import check and a CPU ComfyUI boot. No GPU and no weights required.
# This runtime is H3 + Wan 2.2. pi-H3 nodes must be absent.
set -euo pipefail
PY="${DP_PYTHON:-/opt/drama-gpu/venv/bin/python}"
ROOT="${COMFY_ROOT:-/opt/drama-gpu/ComfyUI}"

"$PY" - <<'PY'
import cv2
import fastapi
import torch
import transformers
import uvicorn
from transformers import AutoProcessor, Qwen2_5_VLForConditionalGeneration
print("torch", torch.__version__, "cuda", torch.version.cuda, "available", torch.cuda.is_available())
print("transformers", transformers.__version__, "cv2", cv2.__version__, "fastapi", fastapi.__version__, "uvicorn", uvicorn.__version__)
assert torch.version.cuda and torch.version.cuda.split(".")[0] == "13", torch.version.cuda
assert "+cu130" in torch.__version__, torch.__version__
assert AutoProcessor and Qwen2_5_VLForConditionalGeneration
print("imports_ok")
PY

"$PY" - <<PY
from pathlib import Path
root = Path("${ROOT}") / "custom_nodes"
for name in ("ComfyUI-WanVideoWrapper", "ComfyUI-VideoHelperSuite"):
    assert (root / name / "__init__.py").is_file(), name
for name in ("ComfyUI-piFlow", "ComfyUI-Spark-H3"):
    assert not (root / name).exists(), name
print("nodes_present")
PY

mkdir -p /tmp/comfy-smoke
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
cd "$ROOT"
"$PY" main.py --cpu --listen 127.0.0.1 --port 8188 --disable-auto-launch > /tmp/comfy-smoke/comfy.log 2>&1 &
pid=$!
ok=0
for _ in $(seq 1 150); do
  if curl -sf http://127.0.0.1:8188/system_stats >/dev/null; then
    ok=1
    break
  fi
  if ! kill -0 "$pid" 2>/dev/null; then
    break
  fi
  sleep 2
done
if [ "$ok" != 1 ]; then
  echo "ComfyUI did not open port 8188" >&2
  tail -n 200 /tmp/comfy-smoke/comfy.log >&2 || true
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  exit 1
fi
curl -sf http://127.0.0.1:8188/object_info > /tmp/comfy-smoke/object_info.json
"$PY" - <<'PY'
import json
info = json.load(open("/tmp/comfy-smoke/object_info.json"))
need = [
    "UNETLoader",
    "MiniMaxH3ImageToVideo",
    "MiniMaxH3ReferenceToVideo",
    "MiniMaxH3ImageConditioning",
    "Wan22ImageToVideoLatent",
    "VHS_LoadVideo",
]
missing = [name for name in need if name not in info]
banned = [
    "MiniMaxH3SparkAttentionSM120",
    "MiniMaxH3SparkAttentionSM89",
    "MiniMaxH3SparkAttentionSM86",
    "Load LakonLab Adapter",
    "pi-Flow Scheduler",
    "DWD Decode",
]
present = [name for name in banned if name in info]
wan_wrapper = [name for name in info if name.startswith("WanVideo")]
print("object_info_classes", len(info), "wan_wrapper", len(wan_wrapper))
if missing:
    raise SystemExit("missing node classes: " + ", ".join(missing))
if present:
    raise SystemExit("pi-H3 nodes must not be installed: " + ", ".join(present))
if not wan_wrapper:
    raise SystemExit("WanVideoWrapper nodes did not register")
print("comfy_cpu_ok")
PY
kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true

# Public-image scan. The workspace prefix is assembled so this file does not contain it.
# AKIA-shaped fragments inside third-party base64 (Pillow, three.js) are ignored.
"$PY" - <<PY
import re
from pathlib import Path
ws = "/age" + "nt/repos"
common = [
    re.compile(re.escape(ws)),
    re.compile(r"/home/ubuntu"),
    re.compile(r"ghp_[A-Za-z0-9]{8,}"),
    re.compile(r"github_pat_[A-Za-z0-9_]+"),
    re.compile(r"BEGIN (?:OPENSSH|RSA|EC) PRIVATE KEY"),
]
akia = re.compile(r"(?<![A-Za-z0-9])AKIA[0-9A-Z]{16}(?![A-Za-z0-9])")
skip_suffix = {".so", ".pyc", ".whl", ".zip", ".png", ".jpg", ".jpeg", ".webp", ".gif", ".woff", ".woff2", ".ttf", ".ico", ".map"}
hits = []

def scan(path, patterns):
    try:
        data = path.read_bytes()
    except OSError:
        return
    if b"\0" in data[:4096]:
        return
    text = data.decode("utf-8", "ignore")
    for pat in patterns:
        found = pat.search(text)
        if found:
            hits.append(f"{path}: {found.group(0)[:80]}")
            return

def walk(root, patterns):
    root = Path(root)
    if root.is_file():
        scan(root, patterns)
        return
    for path in root.rglob("*"):
        if not path.is_file() or path.suffix in skip_suffix:
            continue
        scan(path, patterns)
        if len(hits) >= 20:
            return

walk("${ROOT}", common + [akia])
walk("/opt/drama-gpu/READY", common + [akia])
walk("/opt/drama-gpu/venv/lib", common)
if hits:
    print("public image scan found a forbidden string")
    print("\n".join(hits))
    raise SystemExit(1)
print("public_scan_ok")
PY
rm -rf /tmp/comfy-smoke "$ROOT/user"
mkdir -p "$ROOT/user"
echo "SMOKE_OK"
