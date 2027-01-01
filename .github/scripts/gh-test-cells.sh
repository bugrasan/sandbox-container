#!/usr/bin/env bash
# Turn a cell selection into the gh-test matrix (spec G3).
# Prints run, cells, and matrix as key=value lines for $GITHUB_OUTPUT.
set -euo pipefail

# Cell table: id|platform|runtime|runner, in table order. Runtime none is a
# unit cell (bats only); podman and docker are e2e cells (no bats). bats is
# runtime-independent, so it runs once per OS; linux-arm64 has no unit cell.
# The two macOS cells share out the test files, as macOS is the slowest
CELLS=(
  "linux-amd64:unit|linux-amd64|none|ubuntu-26.04"
  "linux-amd64:podman|linux-amd64|podman|ubuntu-26.04"
  "linux-amd64:docker|linux-amd64|docker|ubuntu-26.04"
  "linux-arm64:podman|linux-arm64|podman|ubuntu-26.04-arm"
  "linux-arm64:docker|linux-arm64|docker|ubuntu-26.04-arm"
  "macos:1|macos|none|macos-26"
  "macos:2|macos|none|macos-26"
)

die() {
  echo "gh-test-cells.sh: $*" >&2
  exit 2
}

usage() {
  die "usage: gh-test-cells.sh [--comment] [--tests <tests>] <text>"
}

comment=false tests=all
if [[ "${1:-}" == "--comment" ]]; then
  comment=true
  shift
fi
if [[ "${1:-}" == "--tests" && $# -ge 2 ]]; then
  tests=$2
  shift 2
fi
[[ $# -eq 1 ]] || usage
text=$1

# Never glob-expand untrusted words
set -f

# The kinds of cells that the tests of gh-test-select.sh need
unit=false live=false e2e=false
for word in $tests; do
  case "$word" in
    all) unit=true live=true e2e=true ;;
    e2e) e2e=true ;;
    live/*) live=true ;;
    *) unit=true ;;
  esac
done

# True when a cell with runtime $1 runs one of the tests
has_tests() {
  case "$1" in
    none) $unit ;;
    podman) $live || $e2e ;;
    *) $e2e ;;
  esac
}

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

# A macOS cell has only a part of all tests, so a full run has both. Chosen tests
# are few, so one of the two runs them all
macos=false
for ((i = 0; i < ${#CELLS[@]}; i++)); do
  [[ ${selected[i]} -eq 1 && "${CELLS[i]}" == macos:* ]] || continue
  [[ "$tests" == all ]] || ! $macos || selected[i]=0
  macos=true
done
if $macos && [[ "$tests" == all ]]; then
  for ((i = 0; i < ${#CELLS[@]}; i++)); do
    [[ "${CELLS[i]}" != macos:* ]] || selected[i]=1
  done
fi

ids=()
json=""
for ((i = 0; i < ${#CELLS[@]}; i++)); do
  [[ ${selected[i]} -eq 1 ]] || continue
  IFS='|' read -r id platform runtime runner <<<"${CELLS[i]}"
  has_tests "$runtime" || continue
  slug=${id//:/-}
  ids+=("$id")
  json+="${json:+,}{\"cell\":\"$id\",\"slug\":\"$slug\",\"platform\":\"$platform\",\"runtime\":\"$runtime\",\"runner\":\"$runner\"}"
done

[[ ${#ids[@]} -gt 0 ]] || die "no selected cell runs the tests '$tests'"

echo "run=true"
echo "cells=${ids[*]}"
echo "matrix={\"include\":[$json]}"
