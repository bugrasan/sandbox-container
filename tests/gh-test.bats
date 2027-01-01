#!/usr/bin/env bats
# Tests of gh-test-cells.sh (spec G3), gh-test-report.sh (spec G6),
# gh-test-collect.sh, gh-test-deps.sh, use_public_dns of gh-test-install.sh, and the run budget and e2e steps of gh-test-run.sh

CELLS="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-cells.sh"
REPORT="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-report.sh"
DEPS="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-deps.sh"
RUN="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-run.sh"
COLLECT="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-collect.sh"

L4="linux-amd64:podman linux-amd64:docker linux-arm64:podman linux-arm64:docker"
L5="linux-amd64:unit $L4"
DEF="linux-amd64:unit linux-amd64:podman linux-arm64:podman"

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

@test "cells: empty selection gives the default cells" {
  run bash "$CELLS" ""
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$DEF" ]
}

@test "cells: default gives Linux unit and the podman cells, no docker" {
  run bash "$CELLS" default
  [ "$status" -eq 0 ]
  [ "$(out_val run)" = "true" ]
  [ "$(out_val cells)" = "$DEF" ]
}

@test "cells: all gives six cells" {
  run bash "$CELLS" all
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L5 macos" ]
}

@test "cells: unit gives the Linux unit cell and macos" {
  run bash "$CELLS" unit
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "linux-amd64:unit macos" ]
}

@test "cells: a cell id selects that cell" {
  run bash "$CELLS" linux-arm64:docker
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "linux-arm64:docker" ]
}

@test "cells: a platform selects its cells" {
  run bash "$CELLS" linux-amd64
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "linux-amd64:unit linux-amd64:podman linux-amd64:docker" ]
}

@test "cells: a runtime selects its cells" {
  run bash "$CELLS" docker
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "linux-amd64:docker linux-arm64:docker" ]
}

@test "cells: linux gives the five Linux cells" {
  run bash "$CELLS" linux
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L5" ]
}

@test "cells: union keeps table order without duplicates" {
  run bash "$CELLS" "macos podman linux-amd64:podman docker unit"
  [ "$status" -eq 0 ]
  [ "$(out_val cells)" = "$L5 macos" ]
}

@test "cells: unknown word exits 2 with the exact message" {
  run bash "$CELLS" bogus
  [ "$status" -eq 2 ]
  msg="gh-test-cells.sh: unknown cell 'bogus'; use default, all, linux, "
  msg+="unit, linux-amd64, linux-arm64, macos, podman, docker, or a cell id"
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
  [ "$(out_val cells)" = "$L5" ]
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
  [ "$(jq -r '.include | length' <<<"$m")" = "6" ]
  [ "$(jq -c '.include[0]' <<<"$m")" = \
    '{"cell":"linux-amd64:unit","slug":"linux-amd64-unit","platform":"linux-amd64","runtime":"none","runner":"ubuntu-26.04"}' ]
  [ "$(jq -c '.include[1]' <<<"$m")" = \
    '{"cell":"linux-amd64:podman","slug":"linux-amd64-podman","platform":"linux-amd64","runtime":"podman","runner":"ubuntu-26.04"}' ]
  [ "$(jq -c '.include[3]' <<<"$m")" = \
    '{"cell":"linux-arm64:podman","slug":"linux-arm64-podman","platform":"linux-arm64","runtime":"podman","runner":"ubuntu-26.04-arm"}' ]
  [ "$(jq -c '.include[5]' <<<"$m")" = \
    '{"cell":"macos","slug":"macos","platform":"macos","runtime":"none","runner":"macos-26"}' ]
  # compact: a single line without spaces after separators
  [[ "$m" != *": "* ]]
}

# --- gh-test-report.sh -----------------------------------------------

# collect <cells>: runs gh-test-collect.sh on $BATS_TEST_TMPDIR/art
collect() {
  run bash "$COLLECT" "$BATS_TEST_TMPDIR/art" "$BATS_TEST_TMPDIR/res" "$1"
}

@test "collect: several artifacts, one folder each, become one folder per slug" {
  local art=$BATS_TEST_TMPDIR/art res=$BATS_TEST_TMPDIR/res
  mkdir -p "$art/gh-test-macos" "$art/gh-test-linux-amd64-unit"
  echo cell=macos >"$art/gh-test-macos/meta"
  echo cell=linux-amd64:unit >"$art/gh-test-linux-amd64-unit/meta"
  collect 'linux-amd64:unit macos'
  [ "$status" -eq 0 ]
  [ "$(cat "$res/macos/meta")" = cell=macos ]
  [ "$(cat "$res/linux-amd64-unit/meta")" = cell=linux-amd64:unit ]
}

@test "collect: a single artifact without a folder of its own gets its slug (BUG-02)" {
  make_cell macos pass
  mv "$BATS_TEST_TMPDIR/res/macos" "$BATS_TEST_TMPDIR/art"
  collect macos
  [ "$status" -eq 0 ]
  run_report macos
  [ "$(state)" = success ]
  [[ "$output" == *'| macos | pass |'* ]]
}

@test "collect: a single artifact goes to its own cell when others gave none" {
  mkdir -p "$BATS_TEST_TMPDIR/art"
  echo cell=linux-arm64:podman >"$BATS_TEST_TMPDIR/art/meta"
  collect 'linux-amd64:unit linux-arm64:podman'
  [ "$status" -eq 0 ]
  [ "$(ls "$BATS_TEST_TMPDIR/res")" = linux-arm64-podman ]
}

@test "collect: a single artifact of an unknown cell, or without meta, is left out" {
  mkdir -p "$BATS_TEST_TMPDIR/art"
  echo cell=../../x >"$BATS_TEST_TMPDIR/art/meta"
  collect macos
  [ "$status" -eq 0 ]
  [ -z "$(ls "$BATS_TEST_TMPDIR/res")" ]
  rm "$BATS_TEST_TMPDIR/art/meta"
  collect macos
  [ "$status" -eq 0 ]
  [ -z "$(ls "$BATS_TEST_TMPDIR/res")" ]
}

@test "collect: a folder inside a single artifact is not another cell" {
  local art=$BATS_TEST_TMPDIR/art
  mkdir -p "$art/gh-test-linux-amd64-podman"
  echo cell=linux-amd64:unit >"$art/meta"
  echo cell=linux-amd64:podman >"$art/gh-test-linux-amd64-podman/meta"
  collect 'linux-amd64:unit linux-amd64:podman'
  [ "$status" -eq 0 ]
  [ "$(ls "$BATS_TEST_TMPDIR/res")" = linux-amd64-unit ]
}

@test "collect: no artifact at all gives an empty result folder" {
  collect macos
  [ "$status" -eq 0 ]
  [ -z "$(ls "$BATS_TEST_TMPDIR/res")" ]
}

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

@test "report: unit cells show – for e2e, e2e cells – for the test counts" {
  make_cell linux-amd64-unit pass
  echo "kind=unit" >>"$BATS_TEST_TMPDIR/res/linux-amd64-unit/meta"
  make_cell linux-amd64-podman pass
  echo "kind=e2e" >>"$BATS_TEST_TMPDIR/res/linux-amd64-podman/meta"
  run_report "linux-amd64:unit linux-amd64:podman"
  [ "$status" -eq 0 ]
  grep -qx '| linux-amd64:unit | pass | 10 | 0 | 0 | – |' <<<"$output"
  grep -qx '| linux-amd64:podman | pass | – | – | – | pass |' <<<"$output"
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

# --- gh-test-deps.sh -------------------------------------------------

# write_deps <line>...: writes the lines to the manifest; \t is a tab
write_deps() {
  printf '%b\n' "$@" >"$BATS_TEST_TMPDIR/deps.tsv"
}

@test "deps: prints the apt or brew column, skips comments, blanks, and -" {
  write_deps '# comment' '' 'jq\tjq\tjq' 'ssl\tlibssl-dev\topenssl@3' \
    'ykman\t-\tykman'
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" apt
  [ "$status" -eq 0 ]
  [ "$output" = $'jq\nlibssl-dev' ]
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" brew
  [ "$status" -eq 0 ]
  [ "$output" = $'jq\nopenssl@3\nykman' ]
}

@test "deps: the shipped manifest is valid" {
  run bash "$DEPS" "$BATS_TEST_DIRNAME/deps.tsv" apt
  [ "$status" -eq 0 ]
}

@test "deps: a missing manifest gives no packages" {
  run bash "$DEPS" "$BATS_TEST_TMPDIR/none.tsv" apt
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "deps: a wrong field count fails with file and line" {
  write_deps 'jq\tjq\tjq' 'jq\tjq'
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" apt
  [ "$status" -eq 1 ]
  [[ "$output" == *"deps.tsv:2: expected 3 tab-separated fields"* ]]
  [[ "$output" != *$'\njq'* ]]
}

@test "deps: invalid names fail and nothing is printed" {
  local bad
  # shellcheck disable=SC2016 # a literal $(id) must be rejected
  for bad in 'jq;rm' '-rf' 'JQ' 'a b' 'x$(id)' '-'; do
    write_deps 'ok\tok\tok' "$bad\\tjq\\tjq"
    run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" apt
    [ "$status" -eq 1 ] || { echo "accepted: $bad" >&2; return 1; }
    [[ "$output" == *"deps.tsv:2: invalid name field"* ]]
    [[ "$output" != ok* ]]
  done
  write_deps 'jq\tjq;id\t-rf'
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" brew
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid apt, brew field"* ]]
  # apt reads a trailing - as remove; reject it in every column
  write_deps 'ok\tdocker-ce-\tbash-'
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" apt
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid apt, brew field"* ]]
  write_deps 'g++\tg++\tlib1.2+'
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" apt
  [ "$status" -eq 0 ]
  [ "$output" = 'g++' ]
}

@test "deps: more than 100 entries fail, 100 pass" {
  local i
  for i in $(seq 100); do printf 'p%s\tp%s\tp%s\n' "$i" "$i" "$i"; done \
    >"$BATS_TEST_TMPDIR/deps.tsv"
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" apt
  [ "$status" -eq 0 ]
  printf 'p101\tp101\tp101\n' >>"$BATS_TEST_TMPDIR/deps.tsv"
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" apt
  [ "$status" -eq 1 ]
  [[ "$output" == *"101 entries, at most 100 allowed"* ]]
}

@test "deps: a wrong column argument exits 2" {
  run bash "$DEPS" "$BATS_TEST_TMPDIR/deps.tsv" yum
  [ "$status" -eq 2 ]
}

# --- gh-test-install.sh ----------------------------------------------

# run_dns <first answer> <second answer>: runs use_public_dns; sudo is logged
run_dns() {
  local install="$BATS_TEST_DIRNAME/../.github/scripts/gh-test-install.sh"
  run bash -c '
    set -euo pipefail
    eval "$(sed -n "/^use_public_dns() {/,/^}/p" "$1")"
    answer=$2 later=$3
    getent() { [[ -n $answer ]] || return 2; printf "%s STREAM api.github.com\n" "$answer"; }
    sudo() { echo "sudo $*"; answer=$later; }
    use_public_dns' - "$install" "$1" "$2"
}

@test "install: a public address of api.github.com changes nothing (#107)" {
  run_dns 140.82.121.6 unused
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "install: a loopback address of api.github.com takes the resolver of systemd (#107)" {
  run_dns 127.0.0.2 140.82.121.6
  [ "$status" -eq 0 ]
  [[ $output == *"sudo ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf" ]]
}

@test "install: a loopback address that stays, or no address, fails the install (#107)" {
  local later
  for later in 127.0.0.2 ''; do
    run_dns 127.0.0.2 "$later"
    [ "$status" -eq 1 ]
    [[ $output == *"still has no address that a container can reach"* ]]
  done
}

# --- gh-test-run.sh run budget ---------------------------------------

# run_cell <runtime> <bats-stub-body>: runs gh-test-run.sh with a stub
# bats and a git checkout as src; the result folder is $BATS_TEST_TMPDIR/out
run_cell() {
  local runtime=$1 body=$2 src=$BATS_TEST_TMPDIR/src
  mkdir -p "$BATS_TEST_TMPDIR/bin" "$src/tests"
  printf '#!/usr/bin/env bash\necho "$*" >"%s/bats.args"\n%s\n' \
    "$BATS_TEST_TMPDIR" "$body" >"$BATS_TEST_TMPDIR/bin/bats"
  chmod +x "$BATS_TEST_TMPDIR/bin/bats"
  git init -q "$src"
  git -C "$src" -c user.name=t -c user.email=t@example.test \
    commit -q --allow-empty -m init
  PATH=$BATS_TEST_TMPDIR/bin:$PATH RUNNER_TEMP=$BATS_TEST_TMPDIR \
    run bash "$RUN" "linux-amd64:$runtime" "$runtime" "$src" \
    "$BATS_TEST_TMPDIR/out"
}

meta_val() {
  sed -n "s/^$1=//p" "$BATS_TEST_TMPDIR/out/meta"
}

@test "run: meta has phase seconds, jobs, and no timeout; bats gets --jobs" {
  GH_TEST_BATS_JOBS=3 run_cell none 'printf "1..1\nok 1 a\n"'
  [ "$status" -eq 0 ]
  [ "$(meta_val status)" = pass ]
  [ "$(meta_val bats_jobs)" = 3 ]
  [ "$(meta_val timeout)" = "" ]
  [[ "$(meta_val bats_seconds)" =~ ^[0-9]+$ ]]
  [[ "$(meta_val e2e_seconds)" =~ ^[0-9]+$ ]]
  [[ "$(cat "$BATS_TEST_TMPDIR/bats.args")" == "--jobs 3 --formatter tap tests" ]]
}

@test "run: bats over the run budget is killed and the cell fails" {
  GH_TEST_RUN_SECONDS=2 run_cell none 'echo "1..2"; echo "ok 1 a"; exec sleep 60'
  [ "$status" -eq 1 ]
  [ "$(meta_val status)" = fail ]
  [ "$(meta_val bats)" = fail ]
  [ "$(meta_val timeout)" = bats ]
  [ "$(meta_val tests)" = 1 ]
  [ "$(meta_val bats_seconds)" -lt 10 ]
  grep -q '^gh-test: bats timed out after ' "$BATS_TEST_TMPDIR/out/bats.tap"
}

@test "run: an e2e step over the run budget is killed and the cell fails" {
  local src=$BATS_TEST_TMPDIR/src
  mkdir -p "$src"
  printf '#!/usr/bin/env bash\nexec sleep 60\n' >"$src/sbxctr.sh"
  chmod +x "$src/sbxctr.sh"
  GH_TEST_RUN_SECONDS=3 run_cell podman 'printf "1..1\nok 1 a\n"'
  [ "$status" -eq 1 ]
  [ "$(meta_val status)" = fail ]
  [ "$(meta_val bats)" = skipped ]
  [ "$(meta_val e2e)" = fail ]
  [ "$(meta_val timeout)" = e2e ]
  [ "$(meta_val e2e_seconds)" -lt 15 ]
  grep -q '^gh-test: e2e step timed out' "$BATS_TEST_TMPDIR/out/e2e.log"
}

@test "run: a unit cell runs bats only and has kind unit" {
  run_cell none 'printf "1..1\nok 1 a\n"'
  [ "$status" -eq 0 ]
  [ "$(meta_val kind)" = unit ]
  [ "$(meta_val bats)" = pass ]
  [ "$(meta_val e2e)" = skipped ]
  [ ! -e "$BATS_TEST_TMPDIR/out/e2e.log" ]
}

@test "run: an e2e cell runs only the live tests of bats and has kind e2e" {
  local src=$BATS_TEST_TMPDIR/src
  mkdir -p "$src"
  printf '#!/usr/bin/env bash\necho "sbxctr $*"\n' >"$src/sbxctr.sh"
  chmod +x "$src/sbxctr.sh"
  run_cell podman 'exit 0'
  [ "$(meta_val kind)" = e2e ]
  [ "$(meta_val bats)" = skipped ]
  [ "$(meta_val tests)" = 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/bats.args" ]
  [ ! -e "$BATS_TEST_TMPDIR/out/bats.tap" ]
  grep -q '^+ .*sbxctr.sh init ' "$BATS_TEST_TMPDIR/out/e2e.log"
}

@test "run: with a Cargo.toml an e2e cell runs the built binary, and a missing one is an error" {
  local src=$BATS_TEST_TMPDIR/src
  mkdir -p "$src/target/release"
  : >"$src/Cargo.toml"
  run_cell podman 'exit 0'
  [ "$status" -eq 1 ]
  [ "$(meta_val e2e)" = error ]
  grep -q "^no program $src/target/release/sbxctr; its build failed$" "$BATS_TEST_TMPDIR/out/e2e.log"
  printf '#!/usr/bin/env bash\necho "sbxctr $*"\n' >"$src/target/release/sbxctr"
  chmod +x "$src/target/release/sbxctr"
  run_cell podman 'exit 0'
  grep -q '^+ .*/target/release/sbxctr init ' "$BATS_TEST_TMPDIR/out/e2e.log"
}

@test "run: budgets per kind and runtime" {
  local f=$BATS_TEST_TMPDIR/budget
  # print the budget instead of running; the case sits before any step
  sed -n '/^case \$cell:\$runtime in/,/^esac/p' "$RUN" >"$f"
  b() { cell=$1 runtime=$2; source "$f"; echo "$budget_minutes"; }
  [ "$(b linux-amd64:unit none)" = 9 ]
  [ "$(b macos none)" = 16 ]
  [ "$(b linux-amd64:podman podman)" = 10 ]
  [ "$(b linux-arm64:podman podman)" = 10 ]
  [ "$(b linux-amd64:docker docker)" = 1 ]
}

# --- gh-test-run.sh e2e steps (spec G5) --------------------------------

# e2e_stub <toml> [case arms]: writes a stub $src/sbxctr.sh that logs
# "<cwd>|<args>" per call to $BATS_TEST_TMPDIR/calls; init creates the
# project <code-dir>/demo with sbxctr.toml holding <toml>, and keep makes a
# copy with the content $STUB_KEPT (default: kept)
e2e_stub() {
  local src=$BATS_TEST_TMPDIR/src
  mkdir -p "$src"
  printf '%s' "$1" >"$BATS_TEST_TMPDIR/toml"
  cat >"$src/sbxctr.sh" <<STUB
#!/usr/bin/env bash
printf '%s|%s\\n' "\$PWD" "\$*" >>"$BATS_TEST_TMPDIR/calls"
case "\$1 \${2:-}" in
  "init "*)
    while [ \$# -gt 0 ]; do [ "\$1" = --code-dir ] && code=\$2; shift; done
    mkdir -p "\$code/demo"
    cp "$BATS_TEST_TMPDIR/toml" "\$code/demo/sbxctr.toml"
    ;;
  "keep "*)
    mkdir -p sbx-keep/agent.1/home/vscode
    echo "\${STUB_KEPT-kept}" >"sbx-keep/agent.1/home/vscode/\$2"
    ;;
  ${2:-}
esac
exit 0
STUB
  chmod +x "$src/sbxctr.sh"
}

# A project file as init writes it (S13.5), with a build line to replace
TOML_SECTIONS='[project]
#base_ref = "v8"

[agent]
# folder with a Dockerfile; set, the service is built (Compose build)
#build = ""
build = "elsewhere"

[proxy]
#build = ""

[broker]
'

@test "run: SY-02 e2e inits with --base-repo <src> at its HEAD and runs from the project root" {
  e2e_stub "$TOML_SECTIONS"
  run_cell podman 'exit 0'
  [ "$status" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/out/e2e.log"; return 1; }
  [ "$(meta_val e2e)" = pass ]
  [ "$(meta_val status)" = pass ]
  local t=$BATS_TEST_TMPDIR root=$BATS_TEST_TMPDIR/e2e/code/demo
  # init may run from any folder; the other steps from the project root
  printf '%s\n' \
    "|init --name demo --repo $t/e2e/repo --code-dir $t/e2e/code --base-repo $t/src --base-ref $(git -C "$t/src" rev-parse HEAD)" \
    "$root|pm build" "$root|pm up" "$root|pm test" \
    "$root|exec sh -c echo kept >/home/vscode/.gh-test-keep" \
    "$root|keep .gh-test-keep" "$root|pm down" |
    diff -u - <(sed '1s/^[^|]*|/|/' "$t/calls")
  [ ! -e "$root/sandbox" ]
}

@test "run: BI-01 e2e sets build once in [agent] and [proxy] to the fetched build trees" {
  e2e_stub "$TOML_SECTIONS"
  run_cell podman 'exit 0'
  [ "$status" -eq 0 ]
  local f=$BATS_TEST_TMPDIR/e2e/code/demo/sbxctr.toml
  [ "$(sed -n '/^\[agent\]$/,/^\[proxy\]$/p' "$f" | grep -c '^[[:space:]]*build[[:space:]]*=')" -eq 1 ]
  sed -n '/^\[agent\]$/,/^\[proxy\]$/p' "$f" | grep -qx 'build = "sbx-base/images/agent"'
  sed -n '/^\[proxy\]$/,/^\[broker\]$/p' "$f" | grep -qx 'build = "sbx-base/images/proxy"'
  [ "$(grep -c '^[[:space:]]*build[[:space:]]*=' "$f")" -eq 2 ]
  grep -qx '#build = ""' "$f"
  ! grep -q '^[[:space:]]*images[[:space:]]*=' "$f"
}

@test "run: BI-01 e2e adds [agent] and [proxy] with build when they are missing" {
  e2e_stub $'[project]\nfoo = "x"\n'
  run_cell podman 'exit 0'
  [ "$status" -eq 0 ]
  local f=$BATS_TEST_TMPDIR/e2e/code/demo/sbxctr.toml
  [ "$(sed -n '/^\[agent\]$/{n;p}' "$f")" = 'build = "sbx-base/images/agent"' ]
  # the shared proxy cannot be built
  [ "$(sed -n '/^\[proxy\]$/{n;p;n;p;n;p}' "$f")" = $'mode = "dedicated"\nallowed_hosts = ["api.github.com"]\nbuild = "sbx-base/images/proxy"' ]
  [ "$(head -n 2 "$f")" = $'[project]\nfoo = "x"' ]
}

@test "run: e2e on docker uses the dk group" {
  e2e_stub "$TOML_SECTIONS"
  run_cell docker 'exit 1'
  [ "$status" -eq 0 ]
  grep -q '|dk build$' "$BATS_TEST_TMPDIR/calls"
  grep -q '|dk down$' "$BATS_TEST_TMPDIR/calls"
  # keep is not implemented for docker (KP-03 of docs/spec-cli.md)
  run grep -c '|keep ' "$BATS_TEST_TMPDIR/calls"
  [ "$output" = 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/bats.args" ]
}

@test "run: KP-09 a keep without the right copy fails the cell, and down runs" {
  e2e_stub "$TOML_SECTIONS"
  STUB_KEPT=other run_cell podman 'exit 0'
  [ "$status" -eq 1 ]
  [ "$(meta_val e2e)" = fail ]
  grep -q '^gh-test: keep made no correct copy' "$BATS_TEST_TMPDIR/out/e2e.log"
  grep -q '|pm down$' "$BATS_TEST_TMPDIR/calls"
}

@test "run: KP-09 keep is checked after a failing test, which still fails the cell" {
  e2e_stub "$TOML_SECTIONS" '"pm test") exit 1 ;;'
  run_cell podman 'exit 0'
  [ "$status" -eq 1 ]
  [ "$(meta_val e2e)" = fail ]
  grep -q '|keep .gh-test-keep$' "$BATS_TEST_TMPDIR/calls"
}

@test "run: a podman cell runs the live tests, and a failure fails the cell" {
  e2e_stub "$TOML_SECTIONS"
  GH_TEST_BATS_JOBS=3 run_cell podman 'echo "not ok 1 live"; exit 1'
  [ "$status" -eq 1 ]
  [ "$(meta_val e2e)" = fail ]
  [ "$(cat "$BATS_TEST_TMPDIR/bats.args")" = "--jobs 3 $BATS_TEST_TMPDIR/src/tests/live" ]
  grep -qx 'not ok 1 live' "$BATS_TEST_TMPDIR/out/e2e.log"
  grep -q '|pm down$' "$BATS_TEST_TMPDIR/calls"
}

@test "run: a failing up skips test, still runs down, and fails the cell" {
  e2e_stub "$TOML_SECTIONS" '"pm up") echo boom; exit 1 ;;'
  run_cell podman 'exit 0'
  [ "$status" -eq 1 ]
  [ "$(meta_val e2e)" = fail ]
  [ "$(meta_val status)" = fail ]
  run grep -c '|pm test$' "$BATS_TEST_TMPDIR/calls"
  [ "$output" = 0 ]
  grep -q '|pm down$' "$BATS_TEST_TMPDIR/calls"
}

@test "run: a not-implemented build is not-implemented, and down runs" {
  e2e_stub "$TOML_SECTIONS" \
    '"pm build") echo "sbxctr: pm build is not implemented"; exit 1 ;;'
  run_cell podman 'exit 0'
  [ "$status" -eq 0 ]
  [ "$(meta_val e2e)" = not-implemented ]
  [ "$(meta_val status)" = not-implemented ]
  grep -q '|pm down$' "$BATS_TEST_TMPDIR/calls"
}

@test "run: only an unpublished agent or proxy version lets the cell go on after a failed init" {
  e2e_stub "$TOML_SECTIONS"
  mkdir -p "$BATS_TEST_TMPDIR/src/images/proxy" "$BATS_TEST_TMPDIR/src/images/broker"
  echo 2.0.0 | tee "$BATS_TEST_TMPDIR/src/images/proxy/VERSION" >"$BATS_TEST_TMPDIR/src/images/broker/VERSION"
  # init does its work, prints $STUB_INIT, and fails
  sed -i.bak -e 's/^case /cmd=$1; case /' \
    -e 's/^exit 0$/[ "$cmd" != init ] || { echo "$STUB_INIT"; exit 1; }/' \
    "$BATS_TEST_TMPDIR/src/sbxctr.sh"
  local e lock=$'sbx-local/IMAGES.lock Error \t* ghcr.io/bugrasan/sbx-'
  local unknown=': reading manifest 2.0.0: manifest unknown'
  STUB_INIT=${lock}proxy:2.0.0$unknown run_cell podman 'exit 0'
  [ "$status" -eq 0 ] || { cat "$BATS_TEST_TMPDIR/out/e2e.log"; return 1; }
  [ "$(meta_val e2e)" = pass ]
  grep -q '|pm test$' "$BATS_TEST_TMPDIR/calls"
  grep -q '^gh-test: sbx-proxy:2.0.0 is not published yet' "$BATS_TEST_TMPDIR/out/e2e.log"
  : >"$BATS_TEST_TMPDIR/calls"
  # another cause, another version, an image the cell does not build, another
  # step, and a second error
  for e in "${lock}proxy:2.0.0: connection refused" "${lock}proxy:1.9.0$unknown" \
    "${lock}broker:2.0.0$unknown" 'sbx-base/ Error manifest unknown' \
    "mnt-workspaces/repo/ Error clone failed"$'\n'"${lock}proxy:2.0.0$unknown"; do
    STUB_INIT=$e run_cell podman 'exit 0'
    [ "$status" -eq 1 ]
    [ "$(meta_val e2e)" = error ]
    ! grep -q '|pm ' "$BATS_TEST_TMPDIR/calls" || { echo "went on after: $e" >&2; return 1; }
  done
}

@test "run: a missing project folder after init is an e2e error" {
  local src=$BATS_TEST_TMPDIR/src
  mkdir -p "$src"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$src/sbxctr.sh"
  chmod +x "$src/sbxctr.sh"
  run_cell podman 'exit 0'
  [ "$status" -eq 1 ]
  [ "$(meta_val e2e)" = error ]
  grep -q '^project folder .*/e2e/code/demo missing$' \
    "$BATS_TEST_TMPDIR/out/e2e.log"
}
