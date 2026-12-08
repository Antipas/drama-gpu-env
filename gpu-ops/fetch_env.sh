#!/bin/bash
# Vast on-start for nvidia/cuda:13.0.3-runtime-ubuntu24.04, SSH launch mode.
# Paste this whole file into the template on-start field.
#
# Downloads a public GitHub Release of the runtime. No token is used.
#   DP_ENV_REPO  owner/name
#   DP_ENV_TAG   release tag, for example env-v1
#
# When /opt/drama-gpu is already unpacked for that repo and tag, the script
# prints ENV_SKIP and does not run apt or download. Otherwise it installs
# small system packages, resumes each part, checks SHA256SUMS, concatenates
# the tarball, extracts into a temp directory, then moves the tree into place
# and links /opt/drama-gpu. Success prints ENV_READY.
#
# Parts are fetched from:
#   https://github.com/<owner>/<name>/releases/download/<tag>/
#
# Log: /workspace/gpu-ops/logs/fetch_env.log
# Tests may override DRAMA_ROOT, DRAMA_STORE, DRAMA_LOG, and WORKSPACE.
set -euo pipefail

DRAMA_ROOT=${DRAMA_ROOT:-/opt/drama-gpu}
DRAMA_STORE=${DRAMA_STORE:-/workspace/.drama-gpu}
DRAMA_LOG=${DRAMA_LOG:-/workspace/gpu-ops/logs/fetch_env.log}
WORKSPACE=${WORKSPACE:-/workspace}
TARBALL_NAME=drama-gpu-env.tar.zst

discard_partial() {
  local tmp=$1
  local stage=${2:-}
  rm -f "$tmp"
  if [ -n "$stage" ]; then
    rm -rf "$stage"
  fi
}

check_sha() {
  local file=$1 expect=$2 got
  got=$(sha256sum "$file" | awk '{print $1}')
  if [ "$got" != "$expect" ]; then
    discard_partial "$file"
    echo "sha256 mismatch; removed the download" >&2
    return 1
  fi
}

extract_tree() {
  local tmp=$1 store=$2 stage
  stage=$(mktemp -d "$store/extract.XXXXXX")
  if ! tar -C "$stage" -I zstd -xf "$tmp"; then
    echo "extract failed" >&2
    discard_partial "$tmp" "$stage"
    return 1
  fi
  # venv/bin/python is an absolute symlink into /opt/drama-gpu/python, which
  # does not resolve until link_runtime runs. Accept the symlink here; the
  # resolved interpreter is checked after linking.
  local py="$stage/drama-gpu/venv/bin/python"
  if { [ ! -L "$py" ] && [ ! -x "$py" ]; } || [ ! -f "$stage/drama-gpu/ComfyUI/main.py" ]; then
    echo "tarball is missing drama-gpu runtime" >&2
    discard_partial "$tmp" "$stage"
    return 1
  fi
  rm -rf "$store/drama-gpu.prev"
  if [ -e "$store/drama-gpu" ]; then
    mv "$store/drama-gpu" "$store/drama-gpu.prev"
  fi
  if ! mv "$stage/drama-gpu" "$store/drama-gpu"; then
    echo "move into place failed" >&2
    rm -rf "$stage"
    if [ -e "$store/drama-gpu.prev" ]; then
      mv "$store/drama-gpu.prev" "$store/drama-gpu"
    fi
    discard_partial "$tmp"
    return 1
  fi
  rm -rf "$stage" "$store/drama-gpu.prev"
  rm -f "$tmp"
}

install_packages() {
  export DEBIAN_FRONTEND=noninteractive
  # A mirror blip should not skip the install. The function fails only when
  # the packages themselves cannot be installed.
  apt-get update -qq || echo "apt-get update failed; trying to install anyway" >&2
  apt-get install -y -qq --no-install-recommends \
    ca-certificates curl zstd \
    gcc libc6-dev \
    libgl1 libglib2.0-0 libgomp1 \
    ffmpeg aria2 git openssh-client
}

validate_ref() {
  if ! printf '%s\n' "$DP_ENV_REPO" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'; then
    echo "DP_ENV_REPO must be owner/name" >&2
    return 1
  fi
  if ! printf '%s\n' "$DP_ENV_TAG" | grep -Eq '^[A-Za-z0-9._-]+$'; then
    echo "DP_ENV_TAG must be a release tag" >&2
    return 1
  fi
}

release_base_url() {
  printf 'https://github.com/%s/releases/download/%s' "$DP_ENV_REPO" "$DP_ENV_TAG"
}

release_is_current() {
  local marker=$1 ready=$2 python=$3 repo tag
  [ -f "$marker" ] && [ -f "$ready" ] && [ -x "$python" ] || return 1
  repo=$(awk -F= '$1=="repo" {print $2}' "$marker")
  tag=$(awk -F= '$1=="tag" {print $2}' "$marker")
  [ "$repo" = "$DP_ENV_REPO" ] && [ "$tag" = "$DP_ENV_TAG" ]
}

sum_for() {
  local sums=$1 name=$2 found
  found=$(awk -v name="$name" '$2 == name { print $1; exit }' "$sums")
  if [ -z "$found" ]; then
    return 1
  fi
  printf '%s\n' "$found"
}

list_parts() {
  local sums=$1
  awk '$2 ~ /^drama-gpu-env\.tar\.zst\.part[0-9][0-9][0-9]$/ { print $2 }' "$sums" | sort
}

validate_sums() {
  local sums=$1 line name hash
  if [ ! -s "$sums" ]; then
    echo "SHA256SUMS is empty" >&2
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    hash=$(printf '%s\n' "$line" | awk '{print $1}')
    name=$(printf '%s\n' "$line" | awk '{print $2}')
    case "$name" in
      drama-gpu-env.tar.zst) ;;
      drama-gpu-env.tar.zst.part[0-9][0-9][0-9]) ;;
      *)
        echo "unexpected name in SHA256SUMS: $name" >&2
        return 1
        ;;
    esac
    if ! printf '%s\n' "$hash" | grep -Eq '^[0-9a-f]{64}$'; then
      echo "bad sha256 in SHA256SUMS for $name" >&2
      return 1
    fi
  done < "$sums"
  sum_for "$sums" "$TARBALL_NAME" >/dev/null || {
    echo "SHA256SUMS has no tarball line" >&2
    return 1
  }
}

verify_parts_and_join() {
  local sums=$1 parts_dir=$2 dest=$3
  local name sha i=0 expect
  local -a names=()
  validate_sums "$sums"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    names+=("$name")
  done < <(list_parts "$sums")
  if [ "${#names[@]}" -eq 0 ]; then
    echo "SHA256SUMS lists no parts" >&2
    return 1
  fi
  for name in "${names[@]}"; do
    expect=$(printf 'drama-gpu-env.tar.zst.part%03d' "$i")
    if [ "$name" != "$expect" ]; then
      echo "SHA256SUMS parts are not contiguous: $name" >&2
      return 1
    fi
    sha=$(sum_for "$sums" "$name") || return 1
    if ! check_sha "$parts_dir/$name" "$sha"; then
      rm -f "$dest"
      return 1
    fi
    i=$((i + 1))
  done
  sha=$(sum_for "$sums" "$TARBALL_NAME") || return 1
  : > "$dest"
  for name in "${names[@]}"; do
    cat "$parts_dir/$name" >> "$dest"
  done
  if ! check_sha "$dest" "$sha"; then
    return 1
  fi
}

curl_file_is_complete() {
  local url=$1 dest=$2 headers remote local
  headers=$(curl -sS -D - -o /dev/null --connect-timeout 30 --max-time 60 \
    -H "Range: bytes=0-0" "$url" || true)
  remote=$(printf '%s\n' "$headers" | awk 'tolower($1)=="content-range:" {print $2}')
  remote=${remote##*/}
  remote=$(printf '%s' "$remote" | tr -d '\r')
  local=$(stat -c %s "$dest")
  [ -n "$remote" ] && [ "$remote" != "*" ] && [ "$local" -eq "$remote" ]
}

download_with_curl() {
  local url=$1 dest=$2 rc=0
  mkdir -p "$(dirname "$dest")"
  curl -fL --retry 5 --retry-delay 2 \
    --connect-timeout 30 \
    --retry-connrefused \
    --speed-limit 10000 --speed-time 60 \
    -C - -o "$dest" "$url" || rc=$?
  if [ "$rc" -eq 0 ]; then
    return 0
  fi
  # curl -C - against a finished file returns HTTP 416 (exit 22).
  if [ "$rc" -eq 22 ] && [ -s "$dest" ] && curl_file_is_complete "$url" "$dest"; then
    echo "download already complete on disk" >&2
    return 0
  fi
  echo "download failed (curl exit $rc); partial kept for resume" >&2
  return "$rc"
}

download_with_aria2c() {
  local url=$1 dest=$2 rc=0
  mkdir -p "$(dirname "$dest")"
  aria2c -c -x 8 -s 8 -k 4M \
    --max-tries=5 --retry-wait=2 \
    --timeout=60 --connect-timeout=30 \
    --lowest-speed-limit=10K \
    --allow-overwrite=false \
    --auto-file-renaming=false \
    --console-log-level=warn \
    --summary-interval=0 \
    -d "$(dirname "$dest")" -o "$(basename "$dest")" \
    "$url" || rc=$?
  if [ "$rc" -eq 0 ]; then
    return 0
  fi
  echo "download failed (aria2c exit $rc); partial kept for resume" >&2
  return "$rc"
}

download_file() {
  local url=$1 dest=$2
  if command -v aria2c >/dev/null 2>&1; then
    download_with_aria2c "$url" "$dest"
  else
    download_with_curl "$url" "$dest"
  fi
}

link_runtime() {
  local target=$1 link=$2
  if [ -e "$link" ] && [ ! -L "$link" ]; then
    echo "refusing to replace non-symlink $link" >&2
    return 1
  fi
  mkdir -p "$(dirname "$link")"
  ln -sfn "$target" "$link"
}

write_release_marker() {
  local sha=$1
  cat > "$DRAMA_STORE/release" <<EOF
repo=$DP_ENV_REPO
tag=$DP_ENV_TAG
sha256=$sha
EOF
}

fetch_env_body() {
  : "${DP_ENV_REPO:?set DP_ENV_REPO to owner/name}"
  : "${DP_ENV_TAG:?set DP_ENV_TAG to the release tag}"
  validate_ref

  if release_is_current "$DRAMA_STORE/release" "$DRAMA_ROOT/READY" "$DRAMA_ROOT/venv/bin/python"; then
    echo "ENV_SKIP repo and tag match; not downloading"
    if [ -x "$DRAMA_ROOT/onstart.sh" ]; then
      bash "$DRAMA_ROOT/onstart.sh"
    fi
    echo "ENV_READY"
    return 0
  fi

  if ! install_packages; then
    if [ -f "$DRAMA_ROOT/READY" ] && [ -x "$DRAMA_ROOT/venv/bin/python" ]; then
      echo "apt failed; continuing because the runtime is already present" >&2
    else
      echo "apt failed and the runtime is not present" >&2
      return 1
    fi
  fi

  mkdir -p "$DRAMA_STORE/parts" "$(dirname "$DRAMA_ROOT")" "$WORKSPACE"
  local base sums name sha tmp
  base=$(release_base_url)
  sums="$DRAMA_STORE/SHA256SUMS"
  if ! download_file "$base/SHA256SUMS" "$sums"; then
    return 1
  fi
  if ! validate_sums "$sums"; then
    rm -f "$sums"
    return 1
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if ! download_file "$base/$name" "$DRAMA_STORE/parts/$name"; then
      return 1
    fi
  done < <(list_parts "$sums")

  tmp="$DRAMA_STORE/env.tar.zst.partial"
  if ! verify_parts_and_join "$sums" "$DRAMA_STORE/parts" "$tmp"; then
    return 1
  fi
  sha=$(sum_for "$sums" "$TARBALL_NAME")
  if ! extract_tree "$tmp" "$DRAMA_STORE"; then
    return 1
  fi
  rm -rf "$DRAMA_STORE/parts"
  write_release_marker "$sha"
  link_runtime "$DRAMA_STORE/drama-gpu" "$DRAMA_ROOT"
  if [ ! -x "$DRAMA_ROOT/venv/bin/python" ]; then
    echo "runtime python is missing after extract" >&2
    return 1
  fi
  if [ ! -f "$DRAMA_ROOT/onstart.sh" ]; then
    echo "runtime is missing onstart.sh" >&2
    return 1
  fi
  bash "$DRAMA_ROOT/onstart.sh"
  echo "ENV_READY"
}

fetch_env_main() {
  mkdir -p "$(dirname "$DRAMA_LOG")"
  touch "$DRAMA_LOG"
  set +e
  fetch_env_body 2>&1 | tee -a "$DRAMA_LOG"
  local status=${PIPESTATUS[0]}
  set -e
  exit "$status"
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  fetch_env_main "$@"
fi
