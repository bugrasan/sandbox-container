#!/usr/bin/env bash
# Writes <dir>/MANIFEST for a release asset (RL-02, MF-01, MF-04 of
# docs/spec-layout-v2.md): the records format, version, commit, and one
# file record per base file; no source record (init and update add it).
# Usage: base-manifest.sh <dir> <version> <commit>
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: base-manifest.sh <dir> <version> <commit>" >&2
  exit 2
fi
dir=$1
version=$2
commit=$3

die() {
  echo "base-manifest.sh: $*" >&2
  exit 1
}

[[ -d $dir ]] || die "$dir is not a folder"
[[ $version =~ ^[A-Za-z0-9][A-Za-z0-9.+_-]*$ ]] ||
  die "version '$version' is invalid"
[[ $commit =~ ^[0-9a-f]{40}$ ]] ||
  die "commit '$commit' is not 40 lowercase hex digits"

# Base files: regular files directly in <dir>, MANIFEST excluded, C order
# The reserved names of LY-04 are never base files, as in sbxctr.sh;
# MANIFEST is this script's output, so a rerun replaces it
names=()
while IFS= read -r f; do
  [[ $f == MANIFEST ]] && continue
  case $f in
    SHADOWS | IMAGES.lock | .ancestor | images) die "$f is a reserved name (LY-04)" ;;
  esac
  [[ $f == *$'\t'* ]] && die "file name with a tab: '$f'"
  names+=("$f")
done < <(find "$dir" -mindepth 1 -maxdepth 1 -type f -printf '%f\n' |
  LC_ALL=C sort)
[[ ${#names[@]} -gt 0 ]] || die "$dir holds no base file"

# Written to a temp file first, so a failed run never leaves half a MANIFEST
tmp=$(mktemp "$dir/.MANIFEST.XXXXXX")
trap 'rm -f "$tmp"' EXIT
{
  echo '# sbxctr base manifest'
  printf 'format\t1\n'
  printf 'version\t%s\n' "$version"
  printf 'commit\t%s\n' "$commit"
  for f in "${names[@]}"; do
    sum=$(sha256sum <"$dir/$f")
    printf 'file\t%s\t%s\n' "${sum%% *}" "$f"
  done
} >"$tmp"
chmod 0644 "$tmp"
mv -f "$tmp" "$dir/MANIFEST"
trap - EXIT
