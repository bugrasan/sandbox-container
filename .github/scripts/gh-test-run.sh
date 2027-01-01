#!/usr/bin/env bash
# Runs the tests of one gh-test cell and writes its result folder.
# Usage: gh-test-run.sh <cell> <runtime> <src> <out>
# Env: GH_TEST_INSTALL_FAILED=true when the install step failed
#      GH_TEST_RUN_MINUTES or GH_TEST_RUN_SECONDS override the run budget
#      GH_TEST_BATS_JOBS overrides the number of parallel bats jobs
#      GH_TEST_TESTS: all (default), or the chosen tests (gh-test-select.sh)
#      GH_TEST_LEFT_OUT: files of tests/ that do not run with all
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
read -r -a chosen <<<"${GH_TEST_TESTS:-all}"
left_out=" ${GH_TEST_LEFT_OUT:-} "
# A unit cell (no runtime) runs tests/, an e2e cell tests/live/
if [[ $runtime == none ]]; then kind=unit; else kind=e2e; fi
mkdir -p "$out"
out=$(cd "$out" && pwd)
# The program that the workflow built from the PR head (G7), with test-hooks
sbxctr=$src/target/bats/sbxctr

bats_status=error
e2e_status=skipped
tests=0
failed=0
skipped=0
bats_seconds=0
e2e_seconds=0
timed_out=""

# Run budget: recent average of the cell plus 20 %, in full minutes
case $cell:$runtime in
  macos*) budget_minutes=10 ;;
  *:podman) budget_minutes=10 ;;
  *:docker) budget_minutes=1 ;;
  *) budget_minutes=9 ;;
esac
budget=${GH_TEST_RUN_SECONDS:-$((${GH_TEST_RUN_MINUTES:-$budget_minutes} * 60))}
deadline=$((SECONDS + budget))

# One test may take 60 s; the slowest test took 24 s
export BATS_TEST_TIMEOUT=${BATS_TEST_TIMEOUT:-60}

# Parallel bats jobs (GNU parallel): one per CPU
bats_jobs=${GH_TEST_BATS_JOBS:-$(nproc 2>/dev/null ||
  getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)}

# Seconds left of the run budget
remaining() {
  echo $((deadline - SECONDS))
}

# True when exit code $1 comes from timeout (124 TERM, 137 KILL after -k)
is_timeout() {
  [[ $1 -eq 124 || $1 -eq 137 ]]
}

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
    echo "kind=$kind"
    echo "runner=$runner"
    echo "status=$status"
    echo "bats=$bats_status"
    echo "e2e=$e2e_status"
    echo "tests=$tests"
    echo "failed=$failed"
    echo "skipped=$skipped"
    echo "bats_seconds=$bats_seconds"
    echo "e2e_seconds=$e2e_seconds"
    echo "bats_jobs=$bats_jobs"
    echo "timeout=$timed_out"
    if [[ -f $tmp/gh-test-versions.txt ]]; then
      while IFS= read -r line; do
        [[ $line == *": "* ]] || continue
        echo "version.${line%%: *}=${line#*: }"
      done <"$tmp/gh-test-versions.txt"
    fi
  } >"$out/meta"
  [[ $status == pass || $status == not-implemented ]]
}

# Prints the chosen files of tests/$1*.bats, relative to <src>, one per line
chosen_files() {
  local dir=$1 word f
  for word in "${chosen[@]}"; do
    if [[ $word == all ]]; then
      for f in "$src/tests/$dir"*.bats; do
        f=${f#"$src/"}
        [[ ! -f $src/$f || $left_out == *" $(basename "$f" .bats) "* ]] || echo "$f"
      done
    elif [[ ${word%"${word##*/}"} == "$dir" ]]; then
      echo "tests/$word.bats"
    fi
  done
}

# Prints part $1 of 2 of the files on stdin, with about the same number of tests
# in both; the same files always give the same parts
part_of() {
  local part=$1 n f a=0 b=0
  while read -r f; do
    echo "$(grep -c '^@test' "$src/$f" || true) $f"
  done | LC_ALL=C sort -k1,1nr -k2 | while read -r n f; do
    if [[ $a -le $b ]]; then
      a=$((a + n))
      [[ $part -ne 1 ]] || echo "$f"
    else
      b=$((b + n))
      [[ $part -ne 2 ]] || echo "$f"
    fi
  done
}

# Step 1: bats in the PR checkout; the exit code is kept, TAP is the proof
run_bats() {
  local rc=0 left start=$SECONDS list
  local -a files
  list=$(chosen_files "")
  if [[ ${chosen[0]} == all && $cell == macos:[12] ]]; then
    list=$(part_of "${cell#macos:}" <<<"$list")
  fi
  mapfile -t files <<<"$list"
  if [[ -z $list ]]; then
    echo "gh-test: no test file for this cell" >"$out/bats.tap"
    return 0
  fi
  left=$(remaining)
  if [[ $left -le 0 ]]; then
    echo "gh-test: bats not started, run budget of ${budget}s used up" \
      >"$out/bats.tap"
    timed_out=bats
    bats_status=fail
    return 0
  fi
  (cd "$src" && timeout -k 30s "${left}s" \
    bats --jobs "$bats_jobs" --timing --formatter tap "${files[@]}") >"$out/bats.tap" 2>&1 ||
    rc=$?
  bats_seconds=$((SECONDS - start))
  if is_timeout "$rc"; then
    echo "gh-test: bats timed out after ${bats_seconds}s" >>"$out/bats.tap"
    timed_out=bats
  fi
  tests=$(grep -Ec '^(not )?ok ' "$out/bats.tap" || true)
  failed=$(grep -Ec '^not ok ' "$out/bats.tap" || true)
  skipped=$(grep -Eic '^ok .*# skip' "$out/bats.tap" || true)
  # A timeout is a failure, even when bats wrote no plan line yet
  if [[ $timed_out == bats ]]; then
    bats_status=fail
    return 0
  fi
  if ! grep -Eq '^1\.\.[0-9]+' "$out/bats.tap"; then
    bats_status=error
    return 0
  fi
  if [[ $rc -eq 0 ]]; then bats_status=pass; else bats_status=fail; fi
}

# Runs one command of the e2e phase within the run budget; sets e2e_status on
# failure. Returns 0 on success, 1 on failure (status already set)
e2e_step() {
  local log=$out/e2e.log res rc=0 last left
  echo "+ $*" >>"$log"
  left=$(remaining)
  if [[ $left -le 0 ]]; then
    echo "gh-test: e2e step not started, run budget of ${budget}s used up" \
      >>"$log"
    timed_out=${timed_out:-e2e}
    e2e_status=fail
    return 1
  fi
  res=$(timeout -k 30s "${left}s" "$@" 2>&1) || rc=$?
  printf '%s\n' "$res" >>"$log"
  if [[ $rc -eq 0 ]]; then return 0; fi
  if is_timeout "$rc"; then
    echo "gh-test: e2e step timed out after ${left}s" >>"$log"
    timed_out=${timed_out:-e2e}
    e2e_status=fail
    return 1
  fi
  # Only the stub message of dk counts; never a test log
  last=$(printf '%s\n' "$res" | awk 'NF { l = $0 } END { print l }')
  if [[ $rc -eq 1 && ${2:-} == dk && $last == *"is not implemented" ]]; then
    e2e_status=not-implemented
  else
    e2e_status=fail
  fi
  return 1
}

# Builds the images that the live tests $@ build, so that these find all layers in
# the cache: sbxctr builds none, and those of a PR are not published yet. Podman also
# copies the agent image once for its user, which takes longer than a test may
build_images() {
  local image
  for image in proxy agent; do
    grep -qsF "images/$image/Dockerfile" "$@" || continue
    e2e_step podman build -q -t "localhost/gh-test-$image" \
      -f "$src/images/$image/Dockerfile" "$src" || return 1
    [[ $image != agent ]] || e2e_step podman run --rm --network none \
      --userns keep-id:uid=1000,gid=1000 "localhost/gh-test-$image" true || return 1
  done
}

# Step 2: the chosen live tests, each with containers of its own; they need podman.
# For docker there is only the message that it is not implemented
run_e2e() {
  local list
  local -a files
  : >"$out/e2e.log"
  e2e_status=error
  if [[ $install_failed == true ]]; then
    echo "install failed; e2e not run" >>"$out/e2e.log"
    return 0
  fi
  if [[ ! -x $sbxctr ]]; then
    echo "no program $sbxctr; its build failed" >>"$out/e2e.log"
    return 0
  fi
  e2e_status=pass
  if [[ $runtime != podman ]]; then
    e2e_step "$sbxctr" dk up || true
    return 0
  fi
  list=$(chosen_files live/)
  if [[ -z $list ]]; then
    echo "gh-test: no live test for this cell" >>"$out/e2e.log"
    e2e_status=error
    return 0
  fi
  mapfile -t files <<<"$list"
  files=("${files[@]/#/$src/}")
  build_images "${files[@]}" || return 0
  e2e_step env SBXCTR_BIN="$sbxctr" \
    bats --jobs "$bats_jobs" --timing "${files[@]}" || true
}

# Step 2 with its wall time
run_e2e_timed() {
  local start=$SECONDS
  run_e2e
  e2e_seconds=$((SECONDS - start))
}

# meta is written on every exit path, including unexpected errors
trap 'write_meta || exit 1' EXIT

if [[ $kind == unit ]]; then
  run_bats
else
  bats_status=skipped
  run_e2e_timed
fi
trap - EXIT
write_meta
