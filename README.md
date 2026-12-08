# drama-gpu-env

Prebuilt GPU worker runtime for a freshly rented [Vast.ai](https://vast.ai) RTX PRO 6000 (Blackwell sm_120, CUDA 13, host driver 580 or newer). The instance boots the public image `nvidia/cuda:13.0.3-runtime-ubuntu24.04` and unpacks a zstd tarball from a public GitHub Release, so it does not install PyTorch or ComfyUI on first boot.

The runtime is **H3 + Wan 2.2 only**:

| Piece | Pin |
|---|---|
| Python | 3.12.16 (uv 0.13.13) |
| PyTorch | `torch==2.14.1+cu130`, `torchvision==0.29.1+cu130`, `torchaudio==2.11.0+cu130` |
| NCCL | `nvidia-nccl-cu13==2.30.7` |
| ComfyUI | `a2103ae69d98d8ef94c150f5a472b89775eed929` |
| ComfyUI-WanVideoWrapper | `a7439db30bed0c5b5fa437d77ae8a7bb220dfd00` |
| ComfyUI-VideoHelperSuite | `775ae691ecbab6a6d09a2c186f95d130cf8a10d3` |

H3 nodes ship inside that ComfyUI commit. Wan 2.2's built-in nodes (`Wan22ImageToVideoLatent` and the rest) ship there too; the kijai wrapper is an extra checkout. The tarball does **not** contain pi-H3, Spark-H3, ComfyUI-piFlow, model weights, secrets, or the drama-pipeline source.

`/opt/drama-gpu/READY` records the pins and the line `pi_h3=not_included`.

## Build

Needs Docker and `zstd`. The build image is Ubuntu 24.04. Vast does not run that image; it only unpacks the tarball. Without permission to talk to the Docker socket, set `DOCKER="sudo docker"`.

```bash
bash docker/gpu-worker/build_env.sh
```

That writes:

- `dist/drama-gpu-env.tar.zst`
- `dist/drama-gpu-env.tar.zst.sha256`

Do not commit either file. The tarball is public once it is on a GitHub Release, so it must not contain tokens, keys, `.env` files, or personal paths.

Smoke the tarball in a clean container of the Vast base image (sha256, `torch` `+cu130`, `Qwen2_5_VLForConditionalGeneration` import, ComfyUI `--cpu` registers H3 and Wan 2.2, pi-H3 nodes absent):

```bash
bash docker/gpu-worker/smoke_bundle.sh dist/drama-gpu-env.tar.zst
```

## Publish a public GitHub Release

GitHub allows 2 GiB per release asset. The publish script splits the tarball into parts of at most 1.9 GiB, writes `SHA256SUMS` (one line per part, plus the sha256 of the reassembled tarball), and uploads those files with `gh release create` or `gh release upload`.

The token is read only from `GH_TOKEN`. Do not pass it as a flag, and do not commit it. The script does not print it. `GH_REPO` is the public `owner/name` that will host the assets. Vast downloads them with no credentials, so the repo and the release must be public.

```bash
export GH_TOKEN=...
export GH_REPO=owner/name
bash docker/gpu-worker/publish_github_release.sh dist/drama-gpu-env.tar.zst env-v1
```

Split without uploading:

```bash
bash docker/gpu-worker/publish_github_release.sh --split-only dist/drama-gpu-env.tar.zst env-v1
```

That writes `dist/release/env-v1/`. A new runtime is a new tag. Re-running the same tag overwrites the assets (`gh release upload --clobber`).

| Variable | Where | Required |
|---|---|---|
| `GH_TOKEN` | publish machine | yes, for upload |
| `GH_REPO` | publish machine | yes, for upload (`owner/name`) |
| `DP_ENV_REPO` | Vast instance | yes (`owner/name` of the public repo) |
| `DP_ENV_TAG` | Vast instance | yes (for example `env-v1`) |
| `DP_PYTHON` | written on the instance | `/opt/drama-gpu/venv/bin/python` |
| `DP_PREBUILT` | written on the instance | `1` |
| `DP_COMFY_URL` | written on the instance | `http://127.0.0.1:8188` |

The instance does not receive `GH_TOKEN`. Nothing in the on-start script sends an `Authorization` header.

## Vast template

| Field | Value |
|---|---|
| Image | `nvidia/cuda:13.0.3-runtime-ubuntu24.04` |
| Launch mode | **SSH**. This mode replaces the image entrypoint, so the on-start script has to do the unpack. |
| Docker registry | empty. The base image is the public Docker Hub image. |
| Env | `DP_ENV_REPO=owner/name` and `DP_ENV_TAG=env-v1` |
| Disk | **400 GB**. H3 weights stay on `/workspace`; the unpacked runtime lives beside them. |
| Ports | SSH mode publishes 22. ComfyUI stays on `127.0.0.1:8188`. |
| On-start | Paste `gpu-ops/fetch_env.sh` in full, including the shebang. |
| Host driver | **580** or newer when searching for an instance. CUDA 13 needs that driver. |
| GPU | RTX PRO 6000 (Blackwell sm_120). |

## On-start behavior

Log file: `/workspace/gpu-ops/logs/fetch_env.log`. The same lines are on the Vast instance log.

1. If `/opt/drama-gpu/READY`, `/opt/drama-gpu/venv/bin/python`, and `/workspace/.drama-gpu/release` all name the same `DP_ENV_REPO` and `DP_ENV_TAG`, print `ENV_SKIP` and stop. This check runs **before** `apt-get` and before any download.
2. Otherwise install `ca-certificates`, `curl`, `zstd`, `gcc`, `libc6-dev`, `libgl1`, `libglib2.0-0`, `libgomp1`, `ffmpeg`, `aria2`, `git`, and `openssh-client`. `apt` failure is non-fatal when `/opt/drama-gpu` is already present, and fatal when it is not. These packages are not inside the tarball. `gcc` is there so Triton can compile kernels later. `aria2` is there for the part download and for the consumer's weight downloads.
3. Download `SHA256SUMS` and every `drama-gpu-env.tar.zst.partNNN` from `https://github.com/<owner>/<name>/releases/download/<tag>/`. Use `aria2c -c` when `aria2c` is installed, otherwise `curl -C -`. Both retry, and both use a 30s connect timeout and a stall timeout. A transport failure keeps the partial. A sha mismatch or a failed extract deletes the bad partial and the temp directory.
4. Check each part against `SHA256SUMS`, concatenate them, and check the reassembled tarball against the `drama-gpu-env.tar.zst` line. Extract into a temp directory, then move `drama-gpu/` to `/workspace/.drama-gpu/drama-gpu` and symlink `/opt/drama-gpu` at it. The Python prefix inside the venv is `/opt/drama-gpu`, so the symlink has to stay.
5. Run `/opt/drama-gpu/onstart.sh`, which creates the workspace directories, makes `/workspace/venv` a symlink to `/opt/drama-gpu/venv`, and writes `DP_PYTHON` to that same interpreter in `/etc/environment` and `/etc/profile.d/drama-gpu.sh`. A real directory at `/workspace/venv` is moved to `/workspace/venv.not-prebuilt` first.
6. Print `ENV_READY`.

A reboot with the same repo and tag prints `ENV_SKIP`, runs on-start again, then prints `ENV_READY`, and does not download. Replacing the assets of an existing tag is not picked up until `/workspace/.drama-gpu/release` is removed. Publish a new tag for a new build.

Wait for `ENV_READY` before copying drama-pipeline onto the box or starting ComfyUI.

## How drama-pipeline uses `/opt/drama-gpu`

The controlling host copies the consumer repo onto the instance with `scp` after `ENV_READY`. This runtime does not clone drama-pipeline and does not read a Git token. Nothing in the tarball is application code.

```bash
export DP_PYTHON=/opt/drama-gpu/venv/bin/python
# /workspace/venv/bin/python is the same file: on-start linked the venv.
cd /opt/drama-gpu/ComfyUI
"$DP_PYTHON" main.py \
  --listen 127.0.0.1 \
  --port 8188 \
  --input-directory /workspace/ComfyUI/input \
  --output-directory /workspace/ComfyUI/output
```

`/opt/drama-gpu/ComfyUI/extra_model_paths.yaml` sets `base_path: /workspace/ComfyUI/` and `is_default: true`. Checkpoints, diffusion models, VAEs, text encoders, LoRAs, and the other weight folders resolve under `/workspace/ComfyUI/models`. Download weights onto that disk after the runtime is ready. They are not in the tarball.

`DP_PYTHON` is also what a resident worker should use. ComfyUI and the worker keep listening on localhost; reach them through an SSH tunnel from the controlling host.

## Tests

```bash
python3 -m pip install pytest
pytest -q
```

The tests cover the skip path (no apt, no download), sha mismatch deleting the partial, extract failure deleting the partial and the temp directory, on-start's venv symlink and `DP_PYTHON`, and splitting a tarball into parts that reassemble to the same bytes. They do not call GitHub.
