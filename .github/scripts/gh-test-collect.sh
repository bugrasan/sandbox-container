#!/usr/bin/env bash
# Sort the downloaded artifacts into one result folder per cell slug (spec G7).
# usage: gh-test-collect.sh <artifacts dir> <results dir> "<cell ids>"
set -euo pipefail

[[ $# -eq 3 ]] || {
  echo 'usage: gh-test-collect.sh <artifacts dir> <results dir> "<cell ids>"' >&2
  exit 2
}
artifacts=$1 results=$2
read -r -a ids <<<"$3"

mkdir -p "$results"
found=false
for d in "$artifacts"/gh-test-*; do
  [[ -d $d ]] || continue
  found=true
  mv "$d" "$results/${d#"$artifacts"/gh-test-}"
done

# actions/download-artifact extracts a single artifact without a folder of its
# own; its meta names the cell, which must be one of this run (untrusted text)
if ! $found && [[ -f $artifacts/meta ]]; then
  for id in "${ids[@]}"; do
    if grep -qxF -- "cell=$id" "$artifacts/meta"; then
      mv "$artifacts" "$results/${id//:/-}"
      break
    fi
  done
fi
