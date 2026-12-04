#!/usr/bin/env bats
# Tests of sbxctr.sh exec and update; rule IDs in the test names come from
# docs/spec-cli.md (EX, UP, OP, ER, H); fake podman and docker-compose on PATH,
# local bare git repos as the sandbox upstream, no containers, no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  rm -f "$DEMO/sbxctr.conf"
  printf '# test marker\n' >"$DEMO/sbxctr.toml"
  PLAIN=$TMP/plain
  mkdir -p "$PLAIN"
  # podman records its argv as one line: podman|<arg>|<arg>...
  cat >"$TMP/stubs/podman" <<'STUB'
#!/usr/bin/env bash
{ printf 'podman'; printf '|%s' "$@"; printf '\n'; } >>"$STUB_LOG"
exit "${PODMAN_RC:-0}"
STUB
  chmod +x "$TMP/stubs/podman"
}

# --- helpers ---

# Creates project folder $1 with only the sbxctr.toml marker (no sandbox/)
make_project() {
  mkdir -p "$1"
  printf '# test marker\n' >"$1/sbxctr.toml"
}

# Fails unless the stub log holds exactly one podman call, equal to $1
assert_podman_call() {
  local calls
  calls=$(grep '^podman|' "$STUB_LOG" || true)
  [ "$calls" = "$1" ] || { echo "podman calls: $calls" >&2; return 1; }
}

no_podman_call() {
  ! grep -q '^podman|' "$STUB_LOG"
}

# Fails unless $output is exactly the two lines of a usage error (ER-01)
assert_usage_error() {
  local want
  want=$(printf 'sbxctr.sh: %s\nsee '"'"'sbxctr.sh help %s'"'"'' "$1" "$2")
  [ "$output" = "$want" ] || { echo "got: $output" >&2; return 1; }
}

# Option help line as H-08 lays it out: description starts in column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
}

# Number of the first line of $output equal to $1; fails when absent
line_no() {
  local n
  n=$(grep -nFx -- "$1" <<<"$output" | head -n 1 | cut -d: -f1)
  [ -n "$n" ] || { echo "no line: $1 in: $output" >&2; return 1; }
  echo "$n"
}

# Sandbox as a real clone of a local upstream: $SBX is a clone of
# $UP_BARE, $UP_WORK is a work tree that pushes to it
setup_update() {
  init_fixture
  UP_BARE=$TMP/repos/sandbox.git
  UP_WORK=$TMP/repos/sandbox.git.work
  cd "$TMP" || return 1
  rm -rf "$SBX"
  git clone -q "$UP_BARE" "$SBX"
  git -C "$SBX" config user.name t
  git -C "$SBX" config user.email t@t
  seed_local
  cd "$SBX" || return 1
}

# Commits to the upstream: appends line $2 to file $1 (created when missing)
# and pushes
push_change() {
  mkdir -p "$(dirname "$UP_WORK/$1")"
  printf '%s\n' "$2" >>"$UP_WORK/$1"
  git -C "$UP_WORK" add -A
  git -C "$UP_WORK" -c user.name=t -c user.email=t@t commit -q -m "change $1"
  git -C "$UP_WORK" push -q "$UP_BARE" main
}

short() {
  git -C "$1" rev-parse --short=7 "$2"
}

# docker-compose that fails for `down`; the log format of the helper stub
stub_failing_down() {
  cat >"$TMP/stubs/docker-compose" <<'STUB'
#!/usr/bin/env bash
echo "docker-compose $* | COMPOSE_FILE=${COMPOSE_FILE-}" >>"$STUB_LOG"
[ "${1-}" != down ] || exit 1
[ "${1-}" != exec ] || { echo "git version 2.53.0"; exit 0; }
STUB
  chmod +x "$TMP/stubs/docker-compose"
}

WARNING='warning: rebuilding removes the containers and volumes; uncommitted work in them can be lost'

# ===== exec =====

@test "EX-04 EX-06 EX-07 exec runs bash in <name>.agent" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
}

@test "EX-02 EX-06 --service proxy selects <name>.proxy" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service proxy </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.proxy|bash'
}

@test "OP-03 EX-02 --service=proxy works as well" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service=proxy ls </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.proxy|ls'
}

@test "EX-03 EX-07 exec passes the command words unchanged" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec ls -l </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|ls|-l'
  : >"$STUB_LOG"
  run "$SCRIPT" exec sh -c 'echo a b' </dev/null
  assert_podman_call 'podman|exec|-i|proj.agent|sh|-c|echo a b'
}

@test "EX-03 OP-05 -- ends the options" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec -- ls -l </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|ls|-l'
  : >"$STUB_LOG"
  run "$SCRIPT" exec --service proxy -- --service -h </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.proxy|--service|-h'
}

@test "EX-04 -- without a command runs bash" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec -- </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
}

@test "EX-03 --service and -h after the command belong to the command" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec ls --service proxy -h </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|ls|--service|proxy|-h'
}

@test "EX-05 exec works from any folder in the project and needs no sandbox/" {
  make_project "$TMP/p/_proj"
  mkdir -p "$TMP/p/_proj/worktrees/deep/er"
  cd "$TMP/p/_proj/worktrees/deep/er"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
  [ ! -e "$TMP/p/_proj/sandbox" ]
}

@test "EX-05 the name is the folder name without a leading underscore, if any" {
  make_project "$TMP/p/plainproj"
  cd "$TMP/p/plainproj"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|plainproj.agent|bash'
}

@test "EX-05 exec works inside the fixture project (sandbox/ present)" {
  cd "$DEMO/demo"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|demo.agent|bash'
}

@test "EX-05 ER-07 exec outside a project dies with the project hint" {
  cd "$PLAIN"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: no project root found: no sbxctr.toml in $PLAIN or above; run './sbxctr.sh init --here' in the project folder, or create a project with 'init'" ]
  no_podman_call
}

@test "EX-05 a leftover sbxctr.conf or .sbxctr is not a project marker" {
  mkdir -p "$TMP/p/_old"
  printf '# x\n' >"$TMP/p/_old/sbxctr.conf"
  printf '# x\n' >"$TMP/p/_old/.sbxctr"
  cd "$TMP/p/_old"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"no project root found: no sbxctr.toml in $TMP/p/_old or above"* ]]
  no_podman_call
}

@test "EX-05 an invalid project name dies with the load_context message" {
  make_project "$TMP/p/_Bad"
  cd "$TMP/p/_Bad"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == "sbxctr.sh: invalid project name 'Bad' from $TMP/p/_Bad: "* ]]
  no_podman_call
}

@test "EX-05 a reserved project name dies" {
  make_project "$TMP/p/_mounts"
  cd "$TMP/p/_mounts"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: 'mounts' is reserved" ]
  no_podman_call
}

@test "EX-07 EX-08 the exit status is the one of podman exec, without extra message" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  PODMAN_RC=7 run "$SCRIPT" exec false </dev/null
  [ "$status" -eq 7 ]
  [ -z "$output" ]
  PODMAN_RC=125 run "$SCRIPT" exec </dev/null
  [ "$status" -eq 125 ]
  [ -z "$output" ]
}

@test "EX-07 exec dies when podman is missing" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  hide_command podman
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: podman not found" ]
}

@test "EX-09 exec always uses podman, whatever the runtime key says" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  SBXCTR_RUNTIME=docker run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
  : >"$STUB_LOG"
  SBXCTR_RUNTIME=bogus run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
  : >"$STUB_LOG"
  printf '[general]\nruntime = "docker"\n' >"$TMP/p/_proj/sbxctr.toml"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
}

@test "EX-07 -t is added when stdin and stdout are both terminals" {
  command -v script >/dev/null || skip "script not installed"
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run run_in_tty "'$SCRIPT' exec"
  [ "$status" -eq 0 ]
  grep -Eq '^podman\|exec\|(-it|-i\|-t)\|proj\.agent\|bash$' "$STUB_LOG"
}

@test "EX-07 no -t when stdout is not a terminal" {
  command -v script >/dev/null || skip "script not installed"
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run run_in_tty "'$SCRIPT' exec | cat"
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
}

@test "EX-07 no -t when stdin is not a terminal" {
  command -v script >/dev/null || skip "script not installed"
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run run_in_tty "'$SCRIPT' exec </dev/null"
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
}

@test "EX-02 ER-02 a service other than agent, proxy, or broker exits 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service bogus </dev/null
  [ "$status" -eq 2 ]
  assert_usage_error "exec: --service must be agent, proxy, or broker, got 'bogus'" exec
  no_podman_call
}

@test "EX-02 --service broker selects <name>.broker" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  printf '[general]\nbroker = "on"\n' >sbxctr.toml
  run "$SCRIPT" exec --service broker </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.broker|bash'
}

@test "OP-07 ER-02 --service without a value exits 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service </dev/null
  [ "$status" -eq 2 ]
  assert_usage_error 'exec: --service needs a value' exec
  no_podman_call
}

@test "OP-08 ER-02 --service given twice exits 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service agent --service proxy </dev/null
  [ "$status" -eq 2 ]
  assert_usage_error 'exec: --service given twice' exec
  no_podman_call
}

@test "OP-02 OP-04 ER-02 unknown and abbreviated options before the command exit 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --bogus </dev/null
  [ "$status" -eq 2 ]
  assert_usage_error "exec: unknown option '--bogus'" exec
  run "$SCRIPT" exec -x </dev/null
  [ "$status" -eq 2 ]
  assert_usage_error "exec: unknown option '-x'" exec
  run "$SCRIPT" exec --serv proxy </dev/null
  [ "$status" -eq 2 ]
  assert_usage_error "exec: unknown option '--serv'" exec
  no_podman_call
}

@test "H-08 exec -h prints the command help and needs no project or podman" {
  cd "$PLAIN"
  hide_command podman
  run --separate-stderr "$SCRIPT" exec -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  local want
  want="Usage: sbxctr.sh exec [--service agent|proxy|broker] [--] [<command>...]

Run a command in a running container of this project (default: bash).

Options:
$(opt_line '--service <name>' 'service: agent (default), proxy, or broker')
$(opt_line '--' 'end of options; the rest is the command')
$(opt_line '-h, --help' 'show this help')

Exit codes: 0 ok, 1 error, 2 usage"
  [ "$output" = "$want" ]
}

@test "OP-06 EX-03 --help wins over other errors before the command, not after it" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --bogus --service --help </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh exec "* ]]
  no_podman_call
  run "$SCRIPT" exec ls --help </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|ls|--help'
}

# ===== update =====

@test "H-08 update -h prints the command help without --rebuild" {
  cd "$PLAIN"
  run --separate-stderr "$SCRIPT" update -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  local want
  want="Usage: sbxctr.sh update [--dry-run]

Pull the sandbox repo and compare changed templates with local/.

Options:
$(opt_line '--dry-run' 'update: change nothing; gen: print to stdout')
$(opt_line '-h, --help' 'show this help')

Exit codes: 0 ok, 1 error, 2 usage"
  [ "$output" = "$want" ]
  [[ "$output" != *--rebuild* ]]
}

@test "OP-06 UP-11 update --help wins over unknown options and a missing project" {
  cd "$PLAIN"
  run "$SCRIPT" update --bogus --help
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh update "* ]]
  run "$SCRIPT" update --rebuild --dry-run -h
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh update "* ]]
}

@test "ER-07 UP-02 update outside a project dies with the project hint" {
  cd "$PLAIN"
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: no project root found: no sbxctr.toml in $PLAIN or above; run './sbxctr.sh init --here' in the project folder, or create a project with 'init'" ]
}

@test "UP-02 update needs sandbox/ in the project" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [[ "$output" == "sbxctr.sh: $TMP/p/_proj/sandbox missing"* ]]
}

@test "UP-02 sandbox/ must be a git work tree" {
  cd "$SBX"
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: $DEMO/sandbox is not a git repository" ]
}

@test "OP-10 UP-01 update takes no operand" {
  setup_update
  run "$SCRIPT" update extra
  [ "$status" -eq 2 ]
  assert_usage_error "update: unexpected argument 'extra'" update
}

@test "OP-02 OP-04 ER-02 update rejects unknown and abbreviated options" {
  setup_update
  run "$SCRIPT" update --bogus
  [ "$status" -eq 2 ]
  assert_usage_error "update: unknown option '--bogus'" update
  run "$SCRIPT" update --dry
  [ "$status" -eq 2 ]
  assert_usage_error "update: unknown option '--dry'" update
  run "$SCRIPT" update -n
  [ "$status" -eq 2 ]
  assert_usage_error "update: unknown option '-n'" update
}

@test "OP-08 update --dry-run given twice exits 2" {
  setup_update
  run "$SCRIPT" update --dry-run --dry-run
  [ "$status" -eq 2 ]
  assert_usage_error 'update: --dry-run given twice' update
}

@test "UP-03 uncommitted changes in sandbox/ are refused" {
  setup_update
  push_change templates/squid.conf '# upstream'
  local head
  head=$(git -C "$SBX" rev-parse HEAD)
  printf '# mine\n' >>"$SBX/templates/squid.conf"
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: $SBX has uncommitted changes; commit or stash them first" ]
  [ "$(git -C "$SBX" rev-parse HEAD)" = "$head" ]
  [ "$(tail -n 1 "$SBX/templates/squid.conf")" = '# mine' ]
}

@test "UP-03 an untracked file counts as uncommitted" {
  setup_update
  printf 'x\n' >"$SBX/stray.txt"
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: $SBX has uncommitted changes; commit or stash them first" ]
}

@test "UP-03 changes in the ignored local/ never count" {
  setup_update
  push_change templates/squid.conf '# upstream'
  printf '# my change\n' >>"$LOCAL/squid.conf"
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  [[ "$output" == *"pulled "* ]]
}

@test "UP-04 a failing fetch dies" {
  setup_update
  git -C "$SBX" remote set-url origin "$TMP/repos/nope.git"
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"sbxctr.sh: git fetch failed in $SBX"* ]]
}

@test "UP-04 a failing fetch shows git's own error on stderr" {
  setup_update
  git -C "$SBX" remote set-url origin "$TMP/repos/nope.git"
  run --separate-stderr "$SCRIPT" update
  [[ "$stderr" == *"nope.git"* ]]
}

@test "UP-08 update lists a template whose name has special characters" {
  setup_update
  push_change 'templates/café x.conf' one
  run "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ]
  output_has_line '  templates/café x.conf   [no local copy]'
}

@test "UP-08 update leaves no temp file behind" {
  setup_update
  push_change templates/squid.conf extra
  mkdir -p "$TMP/tmpd"
  TMPDIR=$TMP/tmpd run "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$TMP/tmpd")" ]
  TMPDIR=$TMP/tmpd run "$SCRIPT" update
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$TMP/tmpd")" ]
}

@test "UP-05 a branch without upstream dies" {
  setup_update
  git -C "$SBX" branch --unset-upstream
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: $SBX has no upstream branch; set one with git branch --set-upstream-to" ]
}

@test "UP-06 a diverged sandbox cannot fast-forward and stays unchanged" {
  setup_update
  printf 'mine\n' >"$SBX/NOTES.txt"
  git -C "$SBX" add NOTES.txt
  git -C "$SBX" commit -q -m mine
  push_change templates/squid.conf '# upstream'
  local head
  head=$(git -C "$SBX" rev-parse HEAD)
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: $SBX cannot fast-forward; merge or rebase it by hand" ]
  [ "$(git -C "$SBX" rev-parse HEAD)" = "$head" ]
  [ -f "$SBX/NOTES.txt" ]
}

@test "UP-07 an up-to-date sandbox prints one line and exits 0" {
  setup_update
  local before
  before=$(checksum "$LOCAL/squid.conf")
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: sandbox is up to date" ]
  [ -z "$stderr" ]
  [ "$(checksum "$LOCAL/squid.conf")" = "$before" ]
}

@test "UP-08 update pulls, lists the changed templates, and diffs them against local/" {
  setup_update
  local old new want
  old=$(short "$SBX" HEAD)
  push_change templates/squid.conf '# new upstream rule'
  new=$(short "$UP_WORK" HEAD)
  local local_sum
  local_sum=$(checksum "$LOCAL/squid.conf")
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  [ "$(git -C "$SBX" rev-parse HEAD)" = "$(git -C "$UP_WORK" rev-parse HEAD)" ]
  want=$(diff -u --label a/local/squid.conf --label b/templates/squid.conf \
    "$LOCAL/squid.conf" "$TEMPLATES/squid.conf" || true)
  [ -n "$want" ]
  [ "$(line_no "sbxctr.sh: pulled $old..$new (1 commits)")" -eq 1 ]
  local n_chg n_list n_diff n_end
  n_chg=$(line_no 'changed templates:')
  n_list=$(line_no '  templates/squid.conf')
  n_diff=$(line_no '--- a/local/squid.conf')
  n_end=$(line_no 'sbxctr.sh: update never edits local/; merge the changes by hand')
  [ "$n_chg" -lt "$n_list" ] && [ "$n_list" -lt "$n_diff" ] && [ "$n_diff" -lt "$n_end" ]
  [[ "$output" == *"$want"* ]]
  [ "$(checksum "$LOCAL/squid.conf")" = "$local_sum" ]
}

@test "UP-08 the commit count covers every pulled commit" {
  setup_update
  local old new
  old=$(short "$SBX" HEAD)
  push_change templates/squid.conf '# one'
  push_change templates/squid.conf '# two'
  new=$(short "$UP_WORK" HEAD)
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: pulled $old..$new (2 commits)"
}

@test "UP-08 without template changes it says so and prints no diff" {
  setup_update
  push_change NOTES.txt 'hello'
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  output_has_line 'sbxctr.sh: no template changes'
  [[ "$output" != *'changed templates:'* ]]
  [[ "$output" != *'update never edits local/'* ]]
  [[ "$output" != *'--- a/local/'* ]]
}

@test "UP-08 a changed template without a local copy is marked and not diffed" {
  setup_update
  push_change templates/extra.conf '# new template'
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  output_has_line 'changed templates:'
  output_has_line '  templates/extra.conf   [no local copy]'
  [[ "$output" != *'--- a/local/'* ]]
  [[ "$output" != *'update never edits local/'* ]]
  [ ! -e "$LOCAL/extra.conf" ]
}

@test "UP-08 changed templates are listed in path order, one diff per local copy" {
  setup_update
  push_change templates/squid.conf '# s'
  push_change templates/extra.conf '# e'
  push_change templates/compose.mounts.yaml '# m'
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  local a b c
  a=$(line_no '  templates/compose.mounts.yaml')
  b=$(line_no '  templates/extra.conf   [no local copy]')
  c=$(line_no '  templates/squid.conf')
  [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ]
  [[ "$output" == *'--- a/local/compose.mounts.yaml'* ]]
  [[ "$output" == *'--- a/local/squid.conf'* ]]
  [[ "$output" != *'--- a/local/extra.conf'* ]]
  [ "$(grep -c '^sbxctr.sh: update never edits local/' <<<"$output")" -eq 1 ]
}

@test "UP-08 update never merges: local/ keeps every byte" {
  setup_update
  printf '# my own rule\n' >>"$LOCAL/squid.conf"
  local before
  before=$(tree_sum "$LOCAL")
  push_change templates/squid.conf '# upstream rule'
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "UP-08 update works from any folder in the project" {
  setup_update
  push_change templates/squid.conf '# upstream rule'
  cd "$DEMO/demo"
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  [[ "$output" == *"pulled "* ]]
}

@test "UP-04 UP-08 --dry-run fetches but pulls nothing" {
  setup_update
  local old new head
  old=$(short "$SBX" HEAD)
  head=$(git -C "$SBX" rev-parse HEAD)
  push_change templates/squid.conf '# new upstream rule'
  new=$(short "$UP_WORK" HEAD)
  run --separate-stderr "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: would pull $old..$new (1 commits)"
  [[ "$output" != *"sbxctr.sh: pulled "* ]]
  [ "$(git -C "$SBX" rev-parse HEAD)" = "$head" ]
  [ "$(short "$SBX" origin/main)" = "$new" ]
  file_lacks "$TEMPLATES/squid.conf" '# new upstream rule'
}

@test "UP-08 --dry-run diffs local/ against the template of the new commit" {
  setup_update
  push_change templates/squid.conf '# new upstream rule'
  git -C "$UP_WORK" show HEAD:templates/squid.conf >"$TMP/new-squid.conf"
  local want
  want=$(diff -u --label a/local/squid.conf --label b/templates/squid.conf \
    "$LOCAL/squid.conf" "$TMP/new-squid.conf" || true)
  [ -n "$want" ]
  run "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ]
  output_has_line 'changed templates:'
  output_has_line '  templates/squid.conf'
  [[ "$output" == *"$want"* ]]
  output_has_line 'sbxctr.sh: update never edits local/; merge the changes by hand'
}

@test "UP-07 --dry-run on an up-to-date sandbox says so" {
  setup_update
  run "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: sandbox is up to date" ]
}

# --- hidden --rebuild ---

@test "UP-09 OP-11 --rebuild and --dry-run exclude each other in command-line order" {
  setup_update
  run "$SCRIPT" update --rebuild --dry-run
  [ "$status" -eq 2 ]
  assert_usage_error 'update: --rebuild and --dry-run exclude each other' update
  run "$SCRIPT" update --dry-run --rebuild
  [ "$status" -eq 2 ]
  assert_usage_error 'update: --dry-run and --rebuild exclude each other' update
  no_compose_call
}

@test "UP-09 --rebuild runs pm down, then pm up --build, after an up-to-date update" {
  setup_update
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ]
  # pm up prints its own lines after the update message
  [ "$(head -n 1 <<<"$output")" = "sbxctr.sh: sandbox is up to date" ]
  [ "$stderr" = "$WARNING" ]
  local d u
  d=$(grep -n '^docker-compose down -v ' "$STUB_LOG" | head -n 1 | cut -d: -f1)
  u=$(grep -n '^docker-compose up -d --build ' "$STUB_LOG" | head -n 1 | cut -d: -f1)
  [ -n "$d" ] && [ -n "$u" ] && [ "$d" -lt "$u" ]
}

@test "UP-09 --rebuild runs after a successful pull" {
  setup_update
  push_change templates/squid.conf '# upstream rule'
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ]
  [[ "$output" == *"sbxctr.sh: pulled "* ]]
  [[ "$stderr" == *"$WARNING"* ]]
  grep -q '^docker-compose down -v ' "$STUB_LOG"
  grep -q '^docker-compose up -d --build ' "$STUB_LOG"
}

@test "UP-09 --rebuild does nothing when the update is refused" {
  setup_update
  printf 'x\n' >"$SBX/stray.txt"
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  [[ "$stderr" != *rebuilding* ]]
  no_compose_call
}

@test "UP-09 a failing pm down stops the rebuild with exit 1" {
  setup_update
  stub_failing_down
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  grep -q '^docker-compose down ' "$STUB_LOG"
  ! grep -q '^docker-compose up ' "$STUB_LOG"
}

@test "UP-09 --rebuild asks no question" {
  setup_update
  run --separate-stderr bash -c '"$1" update --rebuild </dev/null' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$stderr$output" != *"[y/N]"* ]]
}

@test "UP-10 the warning has no prefix and no escapes without a terminal" {
  setup_update
  unset NO_COLOR
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ]
  [ "$stderr" = "$WARNING" ]
  [[ "$stderr" != *$'\e'* ]]
}

@test "UP-10 the warning is orange on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script not installed"
  setup_update
  unset NO_COLOR
  run run_in_tty "'$SCRIPT' update --rebuild </dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\e[38;5;208m'"$WARNING"$'\e[0m'* ]]
}

@test "UP-10 NO_COLOR keeps the warning plain on a terminal" {
  command -v script >/dev/null || skip "script not installed"
  setup_update
  export NO_COLOR=1
  run run_in_tty "'$SCRIPT' update --rebuild </dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$WARNING"* ]]
  [[ "$output" != *$'\e['* ]]
}

@test "UP-09 --rebuild is in no help text or completion script" {
  cd "$PLAIN"
  run "$SCRIPT" update -h
  [[ "$output" != *--rebuild* ]]
  run "$SCRIPT" help update
  [[ "$output" != *--rebuild* ]]
  run "$SCRIPT" help
  [[ "$output" != *--rebuild* ]]
  run "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$output" != *--rebuild* ]]
  run "$SCRIPT" completion zsh
  [ "$status" -eq 0 ]
  [[ "$output" != *--rebuild* ]]
}

# --- diff direction and color (UP-12, CF-08, CF-09) ---

# Sandbox with one pending upstream change that differs from a local edit:
# the update diff has one '-' line (local) and one '+' line (template)
setup_color_diff() {
  setup_update
  printf '# my own rule\n' >>"$LOCAL/squid.conf"
  push_change templates/squid.conf '# upstream rule'
}

# $output of a run_in_tty call without the carriage returns of the pty
tty_output() {
  output=${output//$'\r'/}
}

@test "UP-12 CF-08 the update diff goes from local/ to the template" {
  setup_color_diff
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  output_has_line '--- a/local/squid.conf'
  output_has_line '+++ b/templates/squid.conf'
  output_has_line '-# my own rule'
  output_has_line '+# upstream rule'
}

@test "UP-12 CF-09 a captured run prints no escape code even without NO_COLOR" {
  setup_color_diff
  unset NO_COLOR
  run "$SCRIPT" update
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\e'* ]]
  local want
  want=$(diff -u --label a/local/squid.conf --label b/templates/squid.conf \
    "$LOCAL/squid.conf" "$TEMPLATES/squid.conf" || true)
  [[ "$output" == *"$want"* ]]
}

@test "UP-12 CF-09 on a terminal without NO_COLOR the diff is colored" {
  command -v script >/dev/null || skip "script not installed"
  setup_color_diff
  unset NO_COLOR
  run run_in_tty "'$SCRIPT' update </dev/null"
  tty_output
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\e[1m--- a/local/squid.conf\e[0m'* ]]
  [[ "$output" == *$'\e[1m+++ b/templates/squid.conf\e[0m'* ]]
  [[ "$output" == *$'\e[36m@@ '* ]]
  [[ "$output" == *$'\e[31m-# my own rule\e[0m'* ]]
  [[ "$output" == *$'\e[32m+# upstream rule\e[0m'* ]]
}

@test "UP-12 CF-09 --dry-run on a terminal colors the diff too" {
  command -v script >/dev/null || skip "script not installed"
  setup_color_diff
  unset NO_COLOR
  run run_in_tty "'$SCRIPT' update --dry-run </dev/null"
  tty_output
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\e[31m-# my own rule\e[0m'* ]]
  [[ "$output" == *$'\e[32m+# upstream rule\e[0m'* ]]
}

@test "UP-12 CF-09 only diff lines get color" {
  command -v script >/dev/null || skip "script not installed"
  setup_color_diff
  unset NO_COLOR
  run run_in_tty "'$SCRIPT' update </dev/null"
  tty_output
  [ "$status" -eq 0 ]
  local line
  while IFS= read -r line; do
    case $line in
      'sbxctr.sh: '* | 'changed templates:' | '  templates/'*)
        [[ "$line" != *$'\e'* ]] || { echo "colored: $line" >&2; return 1; }
        ;;
    esac
  done <<<"$output"
  output_has_line 'sbxctr.sh: update never edits local/; merge the changes by hand'
}

@test "UP-12 CF-09 NO_COLOR set or empty keeps the terminal diff plain" {
  command -v script >/dev/null || skip "script not installed"
  setup_color_diff
  export NO_COLOR=1
  run run_in_tty "'$SCRIPT' update --dry-run </dev/null"
  tty_output
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\e'* ]]
  output_has_line '-# my own rule'
  export NO_COLOR=
  run run_in_tty "'$SCRIPT' update --dry-run </dev/null"
  tty_output
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\e'* ]]
  output_has_line '+# upstream rule'
}

@test "UP-12 CF-09 a pipe to cat on a terminal is not colored" {
  command -v script >/dev/null || skip "script not installed"
  setup_color_diff
  unset NO_COLOR
  run run_in_tty "'$SCRIPT' update --dry-run </dev/null | cat"
  tty_output
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\e'* ]]
  output_has_line '-# my own rule'
}

@test "UP-12 CF-09 a colored diff keeps the exit status 0 of update" {
  command -v script >/dev/null || skip "script not installed"
  setup_color_diff
  unset NO_COLOR
  run run_in_tty "'$SCRIPT' update --dry-run </dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\e[31m'* ]]
}
