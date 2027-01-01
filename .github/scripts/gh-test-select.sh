#!/usr/bin/env bash
# Turn the input `tests` of gh-test into the tests to run (spec G3).
# usage: gh-test-select.sh "<words>" <files> <changed>
#   <files>: file with the paths of the PR head, one per line
#   <changed>: file with the paths that the PR changes; missing when unknown
# Prints tests and left_out as key=value lines for $GITHUB_OUTPUT.
set -euo pipefail

die() {
  echo "gh-test-select.sh: $*" >&2
  exit 2
}

[[ $# -eq 3 ]] || die 'usage: gh-test-select.sh "<words>" <files> <changed>'
files=$2 changed=$3
# Never glob-expand untrusted words
set -f
read -r -a words <<<"$1"
[[ ${#words[@]} -le 20 ]] || die "too many words; at most 20 are accepted"
[[ ${#words[@]} -gt 0 ]] || words=(all)

tests=""
for word in "${words[@]}"; do
  if [[ $word == all ]]; then
    tests=all
    break
  fi
  if [[ $word != e2e ]] && { [[ ! $word =~ ^(live/)?[a-z0-9-]{1,64}$ ]] ||
    ! grep -qxF -- "tests/$word.bats" "$files"; }; then
    # Echo a sanitized, shortened word so logs stay safe
    shown=$(printf '%s' "$word" | tr -cd 'a-z0-9/-' | cut -c1-64)
    die "unknown tests '$shown'; use all, e2e, or files of tests/ without .bats, such as sbxctr-init or live/keep"
  fi
  [[ " $tests " == *" $word "* ]] || tests+=${tests:+ }$word
done

# Test files that only check what these paths hold, or need the tools that they
# install; all other files always run
RULES=(
  'broker|^(images/broker/|\.github/scripts/gh-test-(deps|install|run)\.sh$|tests/(broker\.bats|deps\.tsv|mock-github-api\.py)$)'
  'ci-scripts|^(\.github/|images/|sbx-base/|src/config\.rs$|tests/ci-scripts\.bats$)'
  'gh-test|^(\.github/|images/|tests/(gh-test\.bats|deps\.tsv)$)'
)
left_out=""
if [[ $tests == all && -f $changed ]]; then
  for rule in "${RULES[@]}"; do
    grep -qE -- "${rule#*|}" "$changed" || left_out+=${left_out:+ }${rule%%|*}
  done
fi

echo "tests=$tests"
echo "left_out=$left_out"
