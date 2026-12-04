#!/usr/bin/env bash
# Prints the apt or brew package names of a gh-test dependency manifest,
# one per line. The manifest comes from the PR checkout: it is parsed as
# data and never sourced or run.
# Usage: gh-test-deps.sh <file> <apt|brew>
# Format: name<TAB>apt<TAB>brew per line; '-' means no package on that
# platform; blank lines and lines starting with '#' are ignored
set -euo pipefail

if [[ $# -ne 2 || ( $2 != apt && $2 != brew ) ]]; then
  echo "usage: gh-test-deps.sh <file> <apt|brew>" >&2
  exit 2
fi
file=$1
column=$2
max_entries=100
name_re='^[a-z0-9]([a-z0-9+.@-]{0,62}[a-z0-9+])?$'

# No manifest: no extra packages (branches from before the manifest)
[[ -f $file ]] || exit 0

lineno=0
entries=0
rc=0
names=()
while IFS= read -r line || [[ -n $line ]]; do
  lineno=$((lineno + 1))
  [[ $line =~ ^[[:space:]]*$ || $line == '#'* ]] && continue
  entries=$((entries + 1))
  tabs=${line//[!$'\t']/}
  if [[ ${#tabs} -ne 2 ]]; then
    echo "$file:$lineno: expected 3 tab-separated fields" >&2
    rc=1
    continue
  fi
  name=${line%%$'\t'*}
  rest=${line#*$'\t'}
  apt=${rest%%$'\t'*}
  brew=${rest#*$'\t'}
  # The name must be a package-like word; apt and brew may also be '-'
  bad=""
  [[ $name =~ $name_re ]] || bad="name"
  [[ $apt == - || $apt =~ $name_re ]] || bad="${bad:+$bad, }apt"
  [[ $brew == - || $brew =~ $name_re ]] || bad="${bad:+$bad, }brew"
  if [[ -n $bad ]]; then
    echo "$file:$lineno: invalid $bad field (allowed: $name_re or -)" >&2
    rc=1
    continue
  fi
  if [[ $column == apt ]]; then pkg=$apt; else pkg=$brew; fi
  [[ $pkg == - ]] || names+=("$pkg")
done <"$file"

if [[ $entries -gt $max_entries ]]; then
  echo "$file: $entries entries, at most $max_entries allowed" >&2
  rc=1
fi
# Nothing is printed unless the whole manifest is valid
[[ $rc -eq 0 ]] || exit 1
if [[ ${#names[@]} -gt 0 ]]; then printf '%s\n' "${names[@]}"; fi
