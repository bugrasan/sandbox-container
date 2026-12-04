#!/usr/bin/env bash
# Turn a cell selection into the gh-test matrix (spec G3).
# Prints run, cells, and matrix as key=value lines for $GITHUB_OUTPUT.
set -euo pipefail

# Cell table: id|platform|runtime|runner, in table order. Runtime none is a
# unit cell (bats only); podman and docker are e2e cells (no bats). bats is
# runtime-independent, so it runs once per OS; linux-arm64 has no unit cell
CELLS=(
  "linux-amd64:unit|linux-amd64|none|ubuntu-26.04"
  "linux-amd64:podman|linux-amd64|podman|ubuntu-26.04"
  "linux-amd64:docker|linux-amd64|docker|ubuntu-26.04"
  "linux-arm64:podman|linux-arm64|podman|ubuntu-26.04-arm"
  "linux-arm64:docker|linux-arm64|docker|ubuntu-26.04-arm"
  "macos|macos|none|macos-26"
)

die() {
  echo "gh-test-cells.sh: $*" >&2
  exit 2
}

usage() {
  die "usage: gh-test-cells.sh [--comment] <text>"
}

comment=false
if [[ "${1:-}" == "--comment" ]]; then
  comment=true
  shift
fi
[[ $# -eq 1 ]] || usage
text=$1

# Never glob-expand untrusted words
set -f

if $comment; then
  # Only the first line counts; drop a trailing CR
  first=${text%%$'\n'*}
  first=${first%$'\r'}
  read -r -a words <<<"$first"
  if [[ ${#words[@]} -eq 0 || "${words[0]}" != "/gh-test" ]]; then
    echo "run=false"
    exit 0
  fi
  words=("${words[@]:1}")
else
  read -r -a words <<<"$text"
fi

[[ ${#words[@]} -le 10 ]] || die "too many words; at most 10 are accepted"
[[ ${#words[@]} -gt 0 ]] || words=(default)

selected=()
for ((i = 0; i < ${#CELLS[@]}; i++)); do selected[i]=0; done

for word in "${words[@]}"; do
  matched=0
  raw=$word
  [[ "$word" =~ ^[a-z0-9:-]{1,32}$ ]] || word=""
  for ((i = 0; i < ${#CELLS[@]}; i++)); do
    IFS='|' read -r id platform runtime _ <<<"${CELLS[i]}"
    case "$word" in
      "") ;;
      # docker cells only on request while dk is not implemented
      default) matched=1
        [[ "$platform" == linux-* && "$runtime" != docker ]] && selected[i]=1 ;;
      linux) [[ "$platform" == linux-* ]] && matched=1 && selected[i]=1 ;;
      unit) [[ "$runtime" == none ]] && matched=1 && selected[i]=1 ;;
      all) matched=1 selected[i]=1 ;;
      "$id" | "$platform") matched=1 selected[i]=1 ;;
      podman | docker) [[ "$word" == "$runtime" ]] && matched=1 && selected[i]=1 ;;
    esac
  done
  if [[ $matched -eq 0 ]]; then
    # Echo a sanitized, shortened word so logs stay safe
    shown=$(printf '%s' "$raw" | tr -cd 'a-z0-9:-' | cut -c1-32)
    die "unknown cell '$shown'; use default, all, linux, unit, linux-amd64, linux-arm64, macos, podman, docker, or a cell id"
  fi
done

ids=()
json=""
for ((i = 0; i < ${#CELLS[@]}; i++)); do
  [[ ${selected[i]} -eq 1 ]] || continue
  IFS='|' read -r id platform runtime runner <<<"${CELLS[i]}"
  slug=${id//:/-}
  ids+=("$id")
  json+="${json:+,}{\"cell\":\"$id\",\"slug\":\"$slug\",\"platform\":\"$platform\",\"runtime\":\"$runtime\",\"runner\":\"$runner\"}"
done

echo "run=true"
echo "cells=${ids[*]}"
echo "matrix={\"include\":[$json]}"
