#!/usr/bin/env bash
# Checks the image versions between two commits (RL-05, RL-07, RL-09 of
# docs/spec-layout-v2.md) and the repo folder sbx-base/ at the head commit
# (RL-02); prints one 'error:' line per problem, exit 1.
# With --list-changed it only prints the images whose files changed, one
# per line, so the build job and the checks share one file list (RL-05).
# Usage: image-checks.sh [--list-changed] <base sha> <head sha>
set -euo pipefail

list_changed=false
if [[ ${1:-} == --list-changed ]]; then
  list_changed=true
  shift
fi
if [[ $# -ne 2 ]]; then
  echo "usage: image-checks.sh [--list-changed] <base sha> <head sha>" >&2
  exit 2
fi
images=(agent proxy broker)
version_re='^([0-9]+)\.([0-9]+)\.([0-9]+)$'

for ref in "$1" "$2"; do
  git rev-parse --verify -q "$ref^{commit}" >/dev/null || {
    echo "error: commit '$ref' not found; fetch enough history" >&2
    exit 1
  }
done
base=$(git rev-parse "$1^{commit}")
head=$(git rev-parse "$2^{commit}")

# The files of an image (RL-05): its folder; the agent also bundles the
# broker's gh-token-client (RL-09)
image_paths() {
  echo "images/$1/"
  [[ $1 != agent ]] || echo images/broker/gh-token-client
}

# True when a file of image $1 differs between base and head
image_changed() {
  local -a paths
  mapfile -t paths < <(image_paths "$1")
  ! git diff --quiet "$base" "$head" -- "${paths[@]}"
}

# First line of images/$1/VERSION at commit $2, without CR; empty if missing
version_at() {
  local v
  v=$(git show "$2:images/$1/VERSION" 2>/dev/null | head -n 1) || true
  printf '%s' "${v%$'\r'}"
}

# Exit 0 when version $1 is higher than $2 (both X.Y.Z), compared as numbers
version_gt() {
  local -a a b
  local i
  IFS=. read -ra a <<<"$1"
  IFS=. read -ra b <<<"$2"
  for i in 0 1 2; do
    ((10#${a[i]} > 10#${b[i]})) && return 0
    ((10#${a[i]} < 10#${b[i]})) && return 1
  done
  return 1
}

# The major that the compose file at head references for image $1 (IM-02),
# from the default of ${SBX_<IMAGE>_IMAGE:-<repo>/sbx-<image>:<major>}
compose_major() {
  local f=sbx-base/compose.yaml
  [[ $1 != broker ]] || f=sbx-base/compose.broker.yaml
  git show "$head:$f" 2>/dev/null |
    sed -n "s|.*/sbx-$1:\\([0-9][0-9]*\\)}.*|\\1|p" | head -n 1
}

if [[ $list_changed == true ]]; then
  for img in "${images[@]}"; do
    if image_changed "$img"; then echo "$img"; fi
  done
  exit 0
fi

errors=0
error() {
  echo "error: $*"
  errors=$((errors + 1))
}

for img in "${images[@]}"; do
  new=$(version_at "$img" "$head")
  old=$(version_at "$img" "$base")
  cf=sbx-base/compose.yaml
  [[ $img != broker ]] || cf=sbx-base/compose.broker.yaml
  if [[ -z $new ]]; then
    error "$img: images/$img/VERSION is missing or empty"
    continue
  fi
  if [[ ! $new =~ $version_re ]]; then
    error "$img: VERSION '$new' is not X.Y.Z (digits only)"
    continue
  fi
  if image_changed "$img"; then
    if [[ $new == "$old" ]]; then
      error "$img: image files changed, but VERSION is still $new; bump it"
    elif [[ $old =~ $version_re ]] && ! version_gt "$new" "$old"; then
      error "$img: VERSION $new is not higher than $old"
    else
      echo "$img: VERSION ${old:-none} -> $new"
    fi
  fi
  # AC8: the compose default must name the major of the VERSION at head
  major=$(compose_major "$img")
  if [[ -z $major ]]; then
    error "$img: $cf has no reference sbx-$img:<major>}"
  elif [[ $major != "${new%%.*}" ]]; then
    error "$img: VERSION $new has major ${new%%.*}," \
      "but $cf references sbx-$img:$major"
  fi
done

# RL-02: sbx-base/ at head holds base files only: no reserved name of LY-04
# (RESERVED_NAMES in sbxctr.sh) and no folder, as a fetch skips both
reserved=' MANIFEST SHADOWS IMAGES.lock .ancestor images '
while IFS= read -r -d '' entry; do
  read -r _ type _ <<<"${entry%%$'\t'*}"
  name=${entry#*$'\t'}
  name=${name#sbx-base/}
  if [[ $reserved == *" $name "* ]]; then
    error "sbx-base/$name: reserved name; sbx-base/ never holds it (LY-04)"
  elif [[ $type == tree ]]; then
    error "sbx-base/$name: folder; sbx-base/ holds files only"
  fi
done < <(git ls-tree -z "$head" -- sbx-base/)

if [[ $errors -gt 0 ]]; then
  exit 1
fi
echo "image checks passed"
