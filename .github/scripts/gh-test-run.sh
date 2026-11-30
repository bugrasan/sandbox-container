#!/usr/bin/env bash
# Runs the tests of one gh-test cell and writes its result folder.
# Usage: gh-test-run.sh <cell> <runtime> <src> <out>
# Env: GH_TEST_INSTALL_FAILED=true when the install step failed
set -euo pipefail

if [[ $# -ne 4 ]]; then
  echo "usage: gh-test-run.sh <cell> <runtime> <src> <out>" >&2
  exit 2
fi
cell=$1
runtime=$2
src=$(cd "$3" && pwd)
out=$4
runner=${GH_TEST_RUNNER:-${RUNNER_NAME:-unknown}}
tmp=${RUNNER_TEMP:-/tmp}
install_failed=${GH_TEST_INSTALL_FAILED:-false}
mkdir -p "$out"
out=$(cd "$out" && pwd)

bats_status=error
e2e_status=skipped
tests=0
failed=0
skipped=0

# Writes the meta file from the current state; also runs on early exit
write_meta() {
  local status line
  if [[ $install_failed == true || $bats_status == error ]]; then
    status=error
  elif [[ $bats_status == fail || $e2e_status == fail ||
    $e2e_status == error ]]; then
    status=fail
  elif [[ $e2e_status == not-implemented ]]; then
    status=not-implemented
  else
    status=pass
  fi
  {
    echo "cell=$cell"
    echo "runner=$runner"
    echo "status=$status"
    echo "bats=$bats_status"
    echo "e2e=$e2e_status"
    echo "tests=$tests"
    echo "failed=$failed"
    echo "skipped=$skipped"
    if [[ -f $tmp/gh-test-versions.txt ]]; then
      while IFS= read -r line; do
        [[ $line == *": "* ]] || continue
        echo "version.${line%%: *}=${line#*: }"
      done <"$tmp/gh-test-versions.txt"
    fi
  } >"$out/meta"
  [[ $status == pass || $status == not-implemented ]]
}

# Step 1: bats in the PR checkout; the exit code is kept, TAP is the proof
run_bats() {
  local rc=0
  (cd "$src" && bats --formatter tap tests) >"$out/bats.tap" 2>&1 || rc=$?
  if ! grep -Eq '^1\.\.[0-9]+' "$out/bats.tap"; then
    bats_status=error
    return 0
  fi
  tests=$(grep -Ec '^(not )?ok ' "$out/bats.tap" || true)
  failed=$(grep -Ec '^not ok ' "$out/bats.tap" || true)
  skipped=$(grep -Eic '^ok .*# skip' "$out/bats.tap" || true)
  if [[ $rc -eq 0 ]]; then bats_status=pass; else bats_status=fail; fi
}

# Runs one sbxctr group command; sets e2e_status on failure
# Returns 0 on success, 1 on failure (status already set)
e2e_step() {
  local log=$out/e2e.log res rc=0 last
  echo "+ $*" >>"$log"
  res=$("$@" 2>&1) || rc=$?
  printf '%s\n' "$res" >>"$log"
  if [[ $rc -eq 0 ]]; then return 0; fi
  # Only the stub message of build or up counts; never a test log
  last=$(printf '%s\n' "$res" | awk 'NF { l = $0 } END { print l }')
  if [[ $rc -eq 1 && ( ${3:-} == build || ${3:-} == up ) &&
    ( $last == *"not implemented yet; see INSTRUCTIONS.md" ||
      $last == *"is not implemented" ) ]]; then
    e2e_status=not-implemented
  else
    e2e_status=fail
  fi
  return 1
}

# Step 2: end-to-end test in a throwaway project with the PR as sandbox
run_e2e() {
  local group e2e=$tmp/e2e repo sb
  case $runtime in
    podman) group=pm ;;
    docker) group=dk ;;
    *) return 0 ;;
  esac
  : >"$out/e2e.log"
  if [[ $install_failed == true ]]; then
    echo "install failed; e2e not run" >>"$out/e2e.log"
    e2e_status=error
    return 0
  fi
  repo=$e2e/repo
  sb=$e2e/code/_demo/sandbox
  e2e_status=error
  {
    rm -rf "$e2e"
    mkdir -p "$repo"
    git init -q "$repo"
    git -C "$repo" -c user.name=gh-test -c user.email=gh-test@example.com \
      commit -q --allow-empty -m "init"
    git -C "$src" checkout -q -B gh-test
  } >>"$out/e2e.log" 2>&1 || return 0
  e2e_step "$src/sbxctr.sh" init --name demo --repo "$repo" \
    --code-dir "$e2e/code" --sandbox-url "$src" || {
    [[ $e2e_status == not-implemented ]] || e2e_status=error
    return 0
  }
  e2e_status=pass
  if ! cd "$sb"; then
    echo "sandbox folder $sb missing" >>"$out/e2e.log"
    e2e_status=error
    return 0
  fi
  if e2e_step ./sbxctr.sh "$group" build &&
    e2e_step ./sbxctr.sh "$group" up; then
    e2e_step ./sbxctr.sh "$group" test || true
  fi
  # The sandbox is always taken down, whatever the outcome
  ./sbxctr.sh "$group" down >>"$out/e2e.log" 2>&1 || true
  cd "$src"
}

# meta is written on every exit path, including unexpected errors
trap 'write_meta || exit 1' EXIT

run_bats
run_e2e
trap - EXIT
write_meta
