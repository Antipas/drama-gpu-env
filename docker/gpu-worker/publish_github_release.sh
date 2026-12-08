#!/bin/bash
# Split the runtime tarball into GitHub Release assets and upload them.
#
# GitHub allows 2 GiB per asset. Parts are at most floor(1.9 GiB).
# SHA256SUMS records each part and the reassembled tarball.
#
#   GH_TOKEN   required for upload. Read from the environment only. Never printed.
#   GH_REPO    owner/name of the public GitHub repo that will host the release.
#
#   bash docker/gpu-worker/publish_github_release.sh dist/drama-gpu-env.tar.zst env-v1
#   bash docker/gpu-worker/publish_github_release.sh --split-only dist/drama-gpu-env.tar.zst env-v1
#
# --split-only writes dist/release/<tag>/ and does not call gh.
set -euo pipefail

TARBALL_NAME=drama-gpu-env.tar.zst
# floor(1.9 GiB). GitHub's hard limit is 2 GiB per asset.
MAX_PART_BYTES=$(( (19 * 1024 * 1024 * 1024) / 10 ))

usage() {
  echo "usage: GH_TOKEN=... GH_REPO=owner/name $0 [--split-only] TARBALL [TAG]" >&2
}

refuse_trace() {
  case $- in
    *x*)
      echo "refusing to run with shell tracing" >&2
      exit 1
      ;;
  esac
}

split_release() {
  local tarball=$1 outdir=$2
  local max=${PART_BYTES:-$MAX_PART_BYTES}
  local digest count size f
  if [ "$max" -lt 1 ] || [ "$max" -gt "$MAX_PART_BYTES" ]; then
    echo "PART_BYTES must be between 1 and $MAX_PART_BYTES" >&2
    return 1
  fi
  mkdir -p "$outdir"
  rm -f "$outdir"/drama-gpu-env.tar.zst.part[0-9][0-9][0-9] "$outdir"/SHA256SUMS
  split -b "$max" -d -a 3 "$tarball" "$outdir/drama-gpu-env.tar.zst.part"
  count=0
  for f in "$outdir"/drama-gpu-env.tar.zst.part[0-9][0-9][0-9]; do
    [ -f "$f" ] || continue
    size=$(stat -c %s "$f")
    if [ "$size" -lt 1 ] || [ "$size" -gt "$MAX_PART_BYTES" ]; then
      echo "part is outside the GitHub asset limit: $f ($size bytes)" >&2
      return 1
    fi
    count=$((count + 1))
  done
  if [ "$count" -lt 1 ]; then
    echo "split produced no parts" >&2
    return 1
  fi
  digest=$(sha256sum "$tarball" | awk '{print $1}')
  (
    cd "$outdir"
    sha256sum drama-gpu-env.tar.zst.part[0-9][0-9][0-9]
    printf '%s  %s\n' "$digest" "$TARBALL_NAME"
  ) > "$outdir/SHA256SUMS"
  echo "dir=$outdir"
  echo "parts=$count"
  echo "tarball_sha256=$digest"
}

require_upload_env() {
  refuse_trace
  if [ -z "${GH_TOKEN:-}" ]; then
    echo "missing environment variable GH_TOKEN" >&2
    return 1
  fi
  if [ -z "${GH_REPO:-}" ]; then
    echo "missing environment variable GH_REPO" >&2
    return 1
  fi
  if ! printf '%s\n' "$GH_REPO" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'; then
    echo "GH_REPO must be owner/name" >&2
    return 1
  fi
  if ! command -v gh >/dev/null 2>&1; then
    echo "gh is required to upload" >&2
    return 1
  fi
  # gh reads GH_TOKEN from the environment. Do not put it on the command line.
  export GH_TOKEN
  export GH_PROMPT_DISABLED=1
}

upload_release() {
  local tag=$1 dir=$2
  local -a files=()
  local f
  require_upload_env
  for f in "$dir"/drama-gpu-env.tar.zst.part[0-9][0-9][0-9]; do
    files+=("$f")
  done
  files+=("$dir/SHA256SUMS")
  if gh release view "$tag" --repo "$GH_REPO" >/dev/null 2>&1; then
    gh release upload "$tag" --repo "$GH_REPO" --clobber "${files[@]}"
  else
    gh release create "$tag" --repo "$GH_REPO" \
      --title "drama-gpu-env $tag" \
      --notes "H3 + Wan 2.2 GPU runtime. Download SHA256SUMS and every drama-gpu-env.tar.zst.partNNN asset. Concatenate the parts in order and check them with SHA256SUMS." \
      "${files[@]}"
  fi
  echo "release=$GH_REPO@$tag"
}

main() {
  local split_only=0
  local -a args=()
  local tarball tag repo_root outdir
  while [ $# -gt 0 ]; do
    case "$1" in
      --split-only) split_only=1; shift ;;
      -h|--help) usage; exit 0 ;;
      --) shift; args+=("$@"); break ;;
      -*) echo "unknown flag: $1" >&2; usage; exit 1 ;;
      *) args+=("$1"); shift ;;
    esac
  done
  if [ "${#args[@]}" -lt 1 ] || [ "${#args[@]}" -gt 2 ]; then
    usage
    exit 1
  fi
  tarball=${args[0]}
  tag=${args[1]:-env-v1}
  if [ ! -f "$tarball" ]; then
    echo "not a file: $tarball" >&2
    exit 1
  fi
  if ! printf '%s\n' "$tag" | grep -Eq '^[A-Za-z0-9._-]+$'; then
    echo "tag must match [A-Za-z0-9._-]+" >&2
    exit 1
  fi
  if [ "$split_only" -ne 1 ]; then
    require_upload_env
  fi
  repo_root=$(cd "$(dirname "$0")/../.." && pwd)
  outdir=${RELEASE_DIR:-"$repo_root/dist/release/$tag"}
  split_release "$tarball" "$outdir"
  if [ "$split_only" -eq 1 ]; then
    echo "split_only=1"
    return 0
  fi
  upload_release "$tag" "$outdir"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
