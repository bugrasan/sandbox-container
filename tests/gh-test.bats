#!/usr/bin/env bats
# Tests of gh-test-cells.sh (spec G3) and gh-test-report.sh (spec G6)

CELLS="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-cells.sh"
REPORT="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-report.sh"

L4="linux-amd64:podman linux-amd64:docker linux-arm64:podman linux-arm64:docker"

# Needs jq; skips the test when it is missing
need_jq() {
  command -v jq >/dev/null || skip "jq missing"
}

# Prints the value of one key=value line from $output
out_val() {
  printf '%s\n' "$output" | sed -n "s/^$1=//p"
}

# make_cell <slug> <status> [tap-body]: builds a result folder
make_cell() {
  local slug=$1 status=$2 tap=${3:-}
  local d="$BATS_TEST_TMPDIR/res/$slug"
  mkdir -p "$d"
  {
    echo "cell=$slug"
    echo "runner=ubuntu-26.04"
    echo "status=$status"
    echo "bats=pass"
    echo "e2e=pass"
    echo "tests=10"
    echo "failed=0"
    echo "skipped=0"
    echo "version.bash=5.2"
  } >"$d/meta"
  if [ -n "$tap" ]; then
    printf '%s\n' "$tap" >"$d/bats.tap"
  fi
}

# run_report <cells> [extra args]: runs the report script
run_report() {
  local cells=$1
  shift
  run bash "$REPORT" --results "$BATS_TEST_TMPDIR/res" --cells "$cells" \
    --pr 42 --sha 0123456789abcdef --trigger "comment by x" \
    --run-url "https://example.test/run/1" \
    --state "$BATS_TEST_TMPDIR/state" "$@"
}

state() {
  cat "$BATS_TEST_TMPDIR/state"
}

# --- gh-test-cells.sh ------------------------------------------------

@test "cells: empty selection gives the four Linux cells" {
  run bash "$CELLS" ""
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L4" ]
}

@test "cells: default gives the four Linux cells in table order" {
  run bash "$CELLS" default
  [ "$status" -eq 0 ]
  [ "$(out_val run)" = "true" ]
  [ "$(out_val cells)" = "$L4" ]
}

@test "cells: all gives five cells" {
  run bash "$CELLS" all
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L4 macos" ]
}

@test "cells: a cell id selects that cell" {
  run bash "$CELLS" linux-arm64:docker
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "linux-arm64:docker" ]
}

@test "cells: a platform selects its cells" {
  run bash "$CELLS" linux-amd64
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "linux-amd64:podman linux-amd64:docker" ]
}

@test "cells: a runtime selects its cells" {
  run bash "$CELLS" docker
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "linux-amd64:docker linux-arm64:docker" ]
}

@test "cells: linux gives the four Linux cells" {
  run bash "$CELLS" linux
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L4" ]
}

@test "cells: union keeps table order without duplicates" {
  run bash "$CELLS" "macos podman linux-amd64:podman docker"
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L4 macos" ]
}

@test "cells: unknown word exits 2 with the exact message" {
  run bash "$CELLS" bogus
  [ "$status" -eq 2 ]
  msg="gh-test-cells.sh: unknown cell 'bogus'; use default, all, linux, "
  msg+="linux-amd64, linux-arm64, macos, podman, docker, or a cell id"
  [[ "$output" == *"$msg"* ]]
}

@test "cells: word with bad characters is unknown" {
  run bash "$CELLS" 'a;b'
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown cell"* ]]
  run bash "$CELLS" '$(x)'
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown cell"* ]]
}

@test "cells: none is an unknown word" {
  run bash "$CELLS" none
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown cell 'none'"* ]]
}

@test "cells: the error echoes only [a-z0-9:-]" {
  run bash "$CELLS" 'Bo_g.us'
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown cell 'ogus'"* ]]
}

@test "cells: more than 10 words is an error" {
  run bash "$CELLS" "linux linux linux linux linux linux linux linux linux linux linux"
  [ "$status" -eq 2 ]
  [[ "$output" == *"too many words"* ]]
}

@test "cells: exactly 10 words are accepted" {
  run bash "$CELLS" "linux linux linux linux linux linux linux linux linux linux"
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L4" ]
}

@test "cells: --comment selects from the first line" {
  run bash "$CELLS" --comment $'/gh-test linux-arm64\nsecond line'
  [ "$status" -eq 0 ]
  [ "$(out_val run)" = "true" ]
  [ "$(out_val cells)" = "linux-arm64:podman linux-arm64:docker" ]
}

@test "cells: --comment /gh-testing prints run=false" {
  run bash "$CELLS" --comment "/gh-testing"
  [ "$status" -eq 0 ]
  [ "$output" = "run=false" ]
}

@test "cells: --comment with text before /gh-test prints run=false" {
  run bash "$CELLS" --comment "please /gh-test all"
  [ "$status" -eq 0 ]
  [ "$output" = "run=false" ]
}

@test "cells: --comment with /gh-test only on line 2 prints run=false" {
  run bash "$CELLS" --comment $'hello\n/gh-test all'
  [ "$status" -eq 0 ]
  [ "$output" = "run=false" ]
}

@test "cells: output has exactly the three key=value lines" {
  run bash "$CELLS" default
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
  [[ "${lines[0]}" == run=* ]]
  [[ "${lines[1]}" == cells=* ]]
  [[ "${lines[2]}" == matrix=* ]]
}

@test "cells: matrix JSON has the fields of the table" {
  need_jq
  run bash "$CELLS" all
  [ "$status" -eq 0 ]
  m=$(out_val matrix)
  [ "$(jq -r '.include | length' <<<"$m")" = "5" ]
  [ "$(jq -c '.include[0]' <<<"$m")" = \
    '{"cell":"linux-amd64:podman","slug":"linux-amd64-podman","platform":"linux-amd64","runtime":"podman","runner":"ubuntu-26.04"}' ]
  [ "$(jq -c '.include[2]' <<<"$m")" = \
    '{"cell":"linux-arm64:podman","slug":"linux-arm64-podman","platform":"linux-arm64","runtime":"podman","runner":"ubuntu-26.04-arm"}' ]
  [ "$(jq -c '.include[4]' <<<"$m")" = \
    '{"cell":"macos","slug":"macos","platform":"macos","runtime":"none","runner":"macos-26"}' ]
  # compact: a single line without spaces after separators
  [[ "$m" != *": "* ]]
}

# --- gh-test-report.sh -----------------------------------------------

@test "report: first line is the marker" {
  make_cell linux-amd64-podman pass
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "<!-- gh-test-report -->" ]
}

@test "report: table row per cell in --cells order" {
  make_cell linux-amd64-podman pass
  make_cell macos pass
  run_report "macos linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"| cell | status | tests | failed | skipped | e2e |"* ]]
  m=$(grep -n '^| macos ' <<<"$output" | cut -d: -f1)
  p=$(grep -n '^| linux-amd64:podman ' <<<"$output" | cut -d: -f1)
  [ -n "$m" ] && [ -n "$p" ]
  [ "$m" -lt "$p" ]
}

@test "report: missing meta shows no result and state failure" {
  make_cell linux-amd64-podman pass
  run_report "linux-amd64:podman linux-arm64:podman"
  [ "$status" -eq 0 ]
  grep -q '^| linux-arm64:podman .*no result' <<<"$output"
  [ "$(state)" = "failure" ]
}

@test "report: all pass gives state success" {
  make_cell linux-amd64-podman pass
  make_cell linux-amd64-docker pass
  run_report "linux-amd64:podman linux-amd64:docker"
  [ "$status" -eq 0 ]
  [ "$(state)" = "success" ]
  grep -q '^| linux-amd64:podman .*pass' <<<"$output"
}

@test "report: pass plus not-implemented gives state success" {
  make_cell linux-amd64-podman pass
  make_cell linux-amd64-docker not-implemented
  run_report "linux-amd64:podman linux-amd64:docker"
  [ "$status" -eq 0 ]
  [ "$(state)" = "success" ]
  grep -q '^| linux-amd64:docker .*not implemented' <<<"$output"
}

@test "report: a failing cell gives state failure" {
  make_cell linux-amd64-podman pass
  make_cell linux-amd64-docker fail
  run_report "linux-amd64:podman linux-amd64:docker"
  [ "$status" -eq 0 ]
  [ "$(state)" = "failure" ]
  grep -q '^| linux-amd64:docker .*fail' <<<"$output"
}

@test "report: an error cell gives state failure" {
  make_cell linux-amd64-podman error
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [ "$(state)" = "failure" ]
  grep -q '^| linux-amd64:podman .*error' <<<"$output"
}

@test "report: failing names come from TAP" {
  make_cell linux-amd64-podman fail $'1..3\nok 1 good\nnot ok 2 first bad\nnot ok 3 second bad'
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"<details>"* ]]
  [[ "$output" == *"first bad"* ]]
  [[ "$output" == *"second bad"* ]]
  ! grep -q 'ok 1\|good' <<<"$output"
}

@test "report: untrusted names and versions are code spans" {
  make_cell linux-amd64-podman fail $'1..1\nnot ok 1 [x](http://e.test) @bob `t`'
  echo 'version.git=[y](http://e.test) @amy `v`' >>"$BATS_TEST_TMPDIR/res/linux-amd64-podman/meta"
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- \`[x](http://e.test) @bob 't'\`"* ]]
  [[ "$output" == *": \`[y](http://e.test) @amy 'v'\`"* ]]
}

@test "report: an error cell with TAP failures lists the names" {
  make_cell linux-amd64-podman error $'1..2\nok 1 good\nnot ok 2 broken one'
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"<details>"* ]]
  [[ "$output" == *"broken one"* ]]
}

@test "report: at most 20 names, then 'and <k> more'" {
  tap="1..25"
  for i in $(seq 1 25); do
    tap+=$'\n'"not ok $i failcase$i"
  done
  make_cell linux-amd64-podman fail "$tap"
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"failcase20"* ]]
  [[ "$output" != *"failcase21"* ]]
  [[ "$output" == *"and 5 more"* ]]
}

@test "report: exactly 20 failures give no 'more' line" {
  tap="1..20"
  for i in $(seq 1 20); do
    tap+=$'\n'"not ok $i failcase$i"
  done
  make_cell linux-amd64-podman fail "$tap"
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"failcase20"* ]]
  [[ "$output" != *" more"* ]]
}

@test "report: pipe in a name is escaped" {
  make_cell linux-amd64-podman fail $'1..1\nnot ok 1 a|b'
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *'a\|b'* ]]
}

@test "report: names are cut to 200 characters" {
  long=$(printf 'a%.0s' $(seq 1 250))
  make_cell linux-amd64-podman fail $'1..1\nnot ok 1 '"$long"
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$(printf 'a%.0s' $(seq 1 200))"* ]]
  [[ "$output" != *"$(printf 'a%.0s' $(seq 1 201))"* ]]
}

@test "report: --running has marker, cells, pending, and no table" {
  run bash "$REPORT" --cells "linux-amd64:podman macos" --pr 42 \
    --sha 0123456789abcdef --trigger "dispatch" \
    --run-url "https://example.test/run/1" \
    --state "$BATS_TEST_TMPDIR/state" --running
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "<!-- gh-test-report -->" ]
  [[ "$output" == *"linux-amd64:podman"* ]]
  [[ "$output" == *"macos"* ]]
  [[ "$output" == *"https://example.test/run/1"* ]]
  [[ "$output" == *"0123456"* ]]
  [[ "$output" != *"| cell |"* ]]
  [ "$(state)" = "pending" ]
}

@test "report: short SHA is 7 characters" {
  make_cell linux-amd64-podman pass
  run_report "linux-amd64:podman"
  [ "$status" -eq 0 ]
  [[ "$output" == *"0123456"* ]]
  [[ "$output" != *"01234567"* ]]
}
