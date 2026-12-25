#!/usr/bin/env bats
# Tests of sbxctr.sh exec and update; rule IDs in the test names come from
# docs/spec-cli.md (EX, UP, OP, ER, H, V7) and docs/spec-layout-v2.md (CM-05);
# fake podman and docker-compose on PATH, the local base repo of the fixture
# as base_repo, no containers, no network. The fetch itself is tested in
# tests/sbxctr-layout.bats
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  PLAIN=$TMP/plain
  mkdir -p "$PLAIN"
  # podman records its argv as one line: podman|<arg>|<arg>...; the lookup of
  # CM-11 (ps) finds no containers
  cat >"$TMP/stubs/podman" <<'STUB'
#!/usr/bin/env bash
{ printf 'podman'; printf '|%s' "$@"; printf '\n'; } >>"$STUB_LOG"
[ "${1-}" != ps ] || exit 0
exit "${PODMAN_RC:-0}"
STUB
  chmod +x "$TMP/stubs/podman"
}

teardown() {
  cleanup_held
  teardown_fixture
}

# --- helpers ---

# Creates project folder $1 with only sbxctr.toml (no sbx-base/) and the
# project name $2 (default: proj)
make_project() {
  mkdir -p "$1"
  printf '# test marker\n' | with_name "${2-proj}" >"$1/sbxctr.toml"
}

# Fails unless the stub log holds exactly one podman call, equal to $1, not
# counting the container lookup of CM-11
assert_podman_call() {
  local calls
  calls=$(grep '^podman|' "$STUB_LOG" | grep -v '^podman|ps|' || true)
  [ "$calls" = "$1" ] || { echo "podman calls: $calls" >&2; return 1; }
}

no_podman_call() {
  ! grep -q '^podman|' "$STUB_LOG"
}

# Fails unless $output is exactly the two lines of a usage error (ER-01);
# exec and update tests run without --separate-stderr
assert_usage_output() {
  local want
  want=$(printf 'sbxctr.sh: error: %s\nsee '"'"'sbxctr.sh help %s'"'"'' "$1" "$2")
  [ "$output" = "$want" ] || { echo "got: $output" >&2; return 1; }
}



# Option help line as H-08 lays it out: description starts in column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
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

WARNING='warning: rebuilding removes the containers and volumes; uncommitted work in them can be lost
hint: to keep the containers, run '\''sbxctr.sh update'\'' without --rebuild'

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

@test "EX-05 exec works from any folder in the project and needs no sbx-base/" {
  make_project "$TMP/p/_proj"
  mkdir -p "$TMP/p/_proj/mnt-workspaces/worktrees/deep/er"
  cd "$TMP/p/_proj/mnt-workspaces/worktrees/deep/er"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
  [ ! -e "$TMP/p/_proj/sbx-base" ]
}

@test "EX-05 WS-07 the name is [project] name, not the folder name" {
  make_project "$TMP/p/_proj" plain_1
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|plain_1.agent|bash'
}

@test "EX-05 exec works inside the fixture project (sbx-base/ present)" {
  cd "$WS/demo"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|demo.agent|bash'
}

@test "EX-05 ER-07 V7-20 exec outside a project dies with the project hint" {
  cd "$PLAIN"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: error: no project root found: no sbxctr.toml in $PLAIN or above
hint: run 'sbxctr.sh init --here' in the project folder, or create a project with 'init'" ]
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

@test "EX-05 WS-07 a missing or invalid project name dies" {
  make_project "$TMP/p/_proj" Bad
  cd "$TMP/p/_proj"
  run --separate-stderr "$SCRIPT" exec </dev/null
  assert_runtime_error "[project] name 'Bad' is invalid: use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31"
  : >sbxctr.toml
  run --separate-stderr "$SCRIPT" exec </dev/null
  assert_error_hint "[project] name is not set in $TMP/p/_proj/sbxctr.toml" \
    'add name = "proj" under [project]'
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
  [ "${lines[0]}" = "sbxctr.sh: error: podman not found" ]
  [[ ${lines[1]} == "hint: "* ]]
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
  printf '[project]\nruntime = "docker"\n' | with_name proj >sbxctr.toml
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
  assert_usage_output "exec: --service must be agent, proxy, or broker, got 'bogus'" exec
  no_podman_call
}

@test "EX-02 --service broker selects <name>.broker" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  printf '[broker]\nenabled = "on"\n' | with_name proj >sbxctr.toml
  run "$SCRIPT" exec --service broker </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.broker|bash'
}

@test "OP-07 ER-02 --service without a value exits 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service </dev/null
  [ "$status" -eq 2 ]
  assert_usage_output 'exec: --service needs a value' exec
  no_podman_call
}

@test "OP-08 ER-02 --service given twice exits 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service agent --service proxy </dev/null
  [ "$status" -eq 2 ]
  assert_usage_output 'exec: --service given twice' exec
  no_podman_call
}

@test "OP-02 OP-04 ER-02 unknown and abbreviated options before the command exit 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --bogus </dev/null
  [ "$status" -eq 2 ]
  assert_usage_output "exec: unknown option '--bogus'" exec
  run "$SCRIPT" exec -x </dev/null
  [ "$status" -eq 2 ]
  assert_usage_output "exec: unknown option '-x'" exec
  run "$SCRIPT" exec --serv proxy </dev/null
  [ "$status" -eq 2 ]
  assert_usage_output "exec: unknown option '--serv'" exec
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

@test "WS-07 update works without a valid project name" {
  local toml
  for toml in '# none' '[project]\nname = "Bad Name"'; do
    printf "$toml\n" >"$PROJFILE"
    run --separate-stderr "$SCRIPT" update
    [ "$status" -eq 0 ] || { echo "$toml: $stderr" >&2; return 1; }
    output_has_status "sbx-base/ Up to date v8"
  done
}

@test "WS-07 CM-05 update --rebuild without a project name stops before any change" {
  : >"$PROJFILE"
  local before
  before=$(tree_sum "$DEMO")
  run --separate-stderr "$SCRIPT" update --rebuild
  assert_error_hint "[project] name is not set in $PROJFILE" 'add name = "demo" under [project]'
  [ "$(tree_sum "$DEMO")" = "$before" ]
  no_compose_call
}

@test "H-08 V7-06 update -h prints the command help without --rebuild" {
  cd "$PLAIN"
  run --separate-stderr "$SCRIPT" update -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  local want
  want="Usage: sbxctr.sh update [--dry-run]

Fetch the base snapshot again and list the shadows that became stale.

Options:
$(opt_line '--dry-run' 'update: change nothing; gen: print to stdout')
$(opt_line '--console <form>' 'output form: auto, tty, or plain')
$(opt_line '-h, --help' 'show this help')

Exit codes: 0 ok, 1 error, 2 usage"
  [ "$output" = "$want" ]
  [[ "$output" != *--rebuild* ]]
}

@test "OUT-03 OUT-10 update: the fetch is a slow step; no line shows a time, so two runs print the same" {
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  [ "$output" = "sbx-base/ Fetching $BASE_REPO at v8
sbx-base/ Up to date v8" ]
}

@test "OUT-01 OUT-04 update --console tty: the done glyph, and the working line erased" {
  run --separate-stderr "$SCRIPT" update --console tty
  [ "$status" -eq 0 ]
  local re=" … sbx-base/ +Fetching +$(ere "$BASE_REPO") at v8 *"$'\r\e'"\\[2K ✔ sbx-base/ +Up to date +v8\$"
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
  no_color_codes
}

@test "OUT-10 CM-05 update: the Updated line, then one Changed line per changed base file" {
  release_v9_squid
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "sbx-base/ Updated v8 -> v9"
  assert_status_order "sbx-base/ Fetching $BASE_REPO at v9" "sbx-base/ Updated v8 -> v9" "squid.conf Changed"
  no_prog_prefix
  [[ $output != *"changed:"* ]]
}

@test "OUT-04 update: an invalid --console is a usage error; an invalid env warns" {
  run "$SCRIPT" update --console maybe
  [ "$status" -eq 2 ]
  assert_usage_output 'update: --console takes auto, tty, or plain' update
  export SBXCTR_CONSOLE=maybe
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  stderr_has_line "sbxctr.sh: warning: SBXCTR_CONSOLE is 'maybe'; using auto"
  output_has_status "sbx-base/ Up to date v8"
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

@test "ER-07 V7-20 update outside a project dies with the project hint" {
  cd "$PLAIN"
  run "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ "$output" = "sbxctr.sh: error: no project root found: no sbxctr.toml in $PLAIN or above
hint: run 'sbxctr.sh init --here' in the project folder, or create a project with 'init'" ]
  log_lacks curl
}

@test "OP-10 UP-01 update takes no operand" {
  run "$SCRIPT" update extra
  [ "$status" -eq 2 ]
  assert_usage_output "update: unexpected argument 'extra'" update
  log_lacks curl
}

@test "OP-02 OP-04 ER-02 update rejects unknown and abbreviated options" {
  run "$SCRIPT" update --bogus
  [ "$status" -eq 2 ]
  assert_usage_output "update: unknown option '--bogus'" update
  run "$SCRIPT" update --dry
  [ "$status" -eq 2 ]
  assert_usage_output "update: unknown option '--dry'" update
  run "$SCRIPT" update -n
  [ "$status" -eq 2 ]
  assert_usage_output "update: unknown option '-n'" update
}

@test "OP-08 update --dry-run given twice exits 2" {
  run "$SCRIPT" update --dry-run --dry-run
  [ "$status" -eq 2 ]
  assert_usage_output 'update: --dry-run given twice' update
}

@test "CM-01 CM-05 update works from any folder in the project" {
  cd "$WS/demo"
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  output_has_status "sbx-base/ Up to date v8"
  no_prog_prefix
  [ -z "$stderr" ]
}

@test "CM-05 update --dry-run of an up-to-date base says so and writes nothing" {
  local before
  before=$(tree_sum "$DEMO")
  run --separate-stderr "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ]
  output_has_status "DRY-RUN MODE - sbx-base/ Up to date v8"
  no_prog_prefix
  [ "$(tree_sum "$DEMO")" = "$before" ]
}

@test "CM-05 update never touches sbx-local/, mnt-home/, or mnt-workspaces/" {
  make_shadow squid.conf
  printf '# mine\n' >>"$LOCAL/squid.conf"
  : >"$DEMO/mnt-home/data"
  local before
  before=$( (tree_sum "$LOCAL"; tree_sum "$DEMO/mnt-home"; tree_sum "$WS") )
  release_v9_squid
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  output_has_status "sbx-base/ Updated v8 -> v9"
  [ "$( (tree_sum "$LOCAL"; tree_sum "$DEMO/mnt-home"; tree_sum "$WS") )" = "$before" ]
}

@test "CM-05 update warns about edited, missing, and extra base files" {
  edit_base squid.conf '# mine'
  remove_base compose.podman.yaml
  base_unlock
  printf 'x\n' >"$BASE/extra.txt"
  base_lock
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "sbx-base/squid.conf was edited; update replaces it" \
    "to keep the edits, copy the file away, run '$RUN_HINT update', then '$RUN_HINT shadow squid.conf', and reapply them"
  warned "sbx-base/compose.podman.yaml is missing; update restores it" \
    "to change a base file, run '$RUN_HINT shadow <file>' instead of removing it"
  warned "sbx-base/extra.txt is not in MANIFEST; update removes it" \
    "to keep such files, copy them away before the update; '$RUN_HINT update --dry-run' lists them"
  # one line per file, in name order
  [ "$(grep warning <<<"$stderr" | cut -d/ -f2 | cut -d' ' -f1)" = "$(printf '%s\n' compose.podman.yaml extra.txt squid.conf)" ]
  # the update still replaces sbx-base/
  [ "$(sha_of "$BASE/squid.conf")" = "$(awk -F '\t' '$1 == "file" && $3 == "squid.conf" { print $2 }' "$BASE/MANIFEST")" ]
  [ -f "$BASE/compose.podman.yaml" ]
  [ ! -e "$BASE/extra.txt" ]
}

@test "CM-05 a base file that cannot be read counts as edited: the warning only" {
  base_unlock
  chmod 0000 "$BASE/squid.conf"
  chmod 0555 "$BASE"
  [ ! -r "$BASE/squid.conf" ] || skip "running as root: every file is readable"
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "sbx-base/squid.conf was edited; update replaces it" \
    "to keep the edits, copy the file away, run '$RUN_HINT update', then '$RUN_HINT shadow squid.conf', and reapply them"
  [[ $stderr != *error* ]]
}

@test "CM-05 MF-01 update warns about an edited file below sbx-base/images/" {
  edit_base images/agent/Dockerfile '# mine'
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^sbxctr\.sh: warning: sbx-base/images/agent/Dockerfile was edited; update replaces it' <<<"$stderr"
}

@test "CM-05 CMD-33 update fails while another lifecycle command holds the lock" {
  local lock pid before
  release_v9_squid
  start_held up pm up
  lock=$(held_lock_dir)
  pid=$(<"$lock/pid")
  before=$(tree_sum "$BASE")
  run --separate-stderr "$SCRIPT" update
  assert_runtime_error "another lifecycle command is running (PID $pid); wait until it ends"
  [ "$(tree_sum "$BASE")" = "$before" ]
  [ -d "$lock" ]
  # --dry-run writes nothing and needs no lock
  run --separate-stderr "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "DRY-RUN MODE - sbx-base/ Updated v8 -> v9"
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ]
  [ ! -e "$lock" ]
}

@test "CM-05 CMD-33 update releases its lock, also after a failed fetch" {
  local lock=$LOCAL/.lifecycle.lock
  release_v9_squid
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ ! -e "$lock" ]
  export SBXCTR_BASE_REF=v99
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 1 ]
  [ ! -e "$lock" ]
}

# --- hidden --rebuild (UP-09, UP-10, V7-16) ---

# Line number of the first stub log line that starts with $1
first_line() {
  grep -n "^$1" "$STUB_LOG" | head -n 1 | cut -d: -f1
}

@test "UP-09 OP-11 --rebuild and --dry-run exclude each other in command-line order" {
  run "$SCRIPT" update --rebuild --dry-run
  [ "$status" -eq 2 ]
  assert_usage_output 'update: --rebuild and --dry-run exclude each other' update
  run "$SCRIPT" update --dry-run --rebuild
  [ "$status" -eq 2 ]
  assert_usage_output 'update: --dry-run and --rebuild exclude each other' update
  no_compose_call
}

@test "UP-09 V7-16 --rebuild runs pm down, pulls the published images, then pm up" {
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # pm up prints its own lines after the update message
  output_has_status "sbx-base/ Up to date v8"
  [ "$stderr" = "$WARNING" ]
  local d p u
  d=$(first_line 'docker-compose down -v ')
  p=$(first_line 'docker-compose pull socket agent proxy ')
  u=$(first_line 'docker-compose up -d ')
  [ -n "$d" ] && [ -n "$p" ] && [ -n "$u" ] && [ "$d" -lt "$p" ] && [ "$p" -lt "$u" ] ||
    { cat "$STUB_LOG" >&2; return 1; }
  run ! grep -q '^podman|build' "$STUB_LOG"
  run ! grep -q '^docker-compose up .*--build' "$STUB_LOG"
}

@test "UP-09 OUT-04 --rebuild passes an explicit --console on to pm down and pm up" {
  # each run of the script warns about the env value; an explicit form does not
  export SBXCTR_CONSOLE=loud
  run --separate-stderr "$SCRIPT" update --rebuild --console plain
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$stderr" = "$WARNING" ]
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ]
  [ "$(grep -c "SBXCTR_CONSOLE is 'loud'" <<<"$stderr")" -eq 3 ]
}

@test "UP-09 V7-16 CM-05 --rebuild builds the services with a build key and pulls the others" {
  mkdir -p "$LOCAL/images/agent"
  printf 'FROM scratch\n' >"$LOCAL/images/agent/Dockerfile"
  set_key agent build sbx-local/images/agent
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local d b p u
  d=$(first_line 'docker-compose down -v ')
  b=$(first_line 'docker-compose build agent ')
  p=$(first_line 'docker-compose pull socket proxy ')
  u=$(first_line 'docker-compose up -d ')
  [ -n "$d" ] && [ -n "$b" ] && [ -n "$p" ] && [ -n "$u" ] &&
    [ "$d" -lt "$b" ] && [ "$b" -lt "$p" ] && [ "$p" -lt "$u" ] ||
    { cat "$STUB_LOG" >&2; return 1; }
  run ! grep -q '^podman|build' "$STUB_LOG"
}

@test "CM-05 IM-04 --rebuild does not pull a localhost image set in the environment" {
  export SBX_AGENT_IMAGE=localhost/my-agent:dev
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^docker-compose pull socket proxy ' "$STUB_LOG" ||
    { cat "$STUB_LOG" >&2; return 1; }
  run ! grep -q '^docker-compose pull [^|]*agent' "$STUB_LOG"
  run ! grep -q '^podman|build' "$STUB_LOG"
}

@test "CM-05 IM-04 --rebuild neither builds nor pulls a service set to a localhost image in the environment" {
  set_key agent build sbx-base/images/agent
  export SBX_AGENT_IMAGE=localhost/my-agent:dev
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  run ! grep -q '^docker-compose build ' "$STUB_LOG"
  run ! grep -q '^docker-compose pull [^|]*agent' "$STUB_LOG"
}

@test "CM-05 IM-05 --rebuild pulls a locked service without a build key" {
  printf 'SBX_AGENT_IMAGE\tghcr.io/bugrasan/sbx-agent:1\tghcr.io/bugrasan/sbx-agent@sha256:%064d\n' 0 >"$LOCAL/IMAGES.lock"
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^docker-compose pull socket agent proxy ' "$STUB_LOG" ||
    { cat "$STUB_LOG" >&2; return 1; }
  run ! grep -q '^docker-compose build ' "$STUB_LOG"
}

@test "UP-09 V7-16 --rebuild runs after an update that changes the base" {
  release_v9_squid
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ]
  output_has_status "sbx-base/ Updated v8 -> v9"
  [[ "$stderr" == *"$WARNING"* ]]
  grep -q '^docker-compose down -v ' "$STUB_LOG"
  grep -q '^docker-compose up -d ' "$STUB_LOG"
}

@test "UP-09 --rebuild does nothing when the update fails" {
  export SBXCTR_BASE_REF=v99
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  [[ "$stderr" == "sbxctr.sh: error: ref 'v99' not found in "* ]]
  [[ "$stderr" != *rebuilding* ]]
  no_compose_call
}

@test "UP-09 a failing pm down stops the rebuild with exit 1" {
  stub_failing_down
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  grep -q '^docker-compose down ' "$STUB_LOG"
  run ! grep -q '^docker-compose up ' "$STUB_LOG"
  run ! grep -q '^docker-compose pull ' "$STUB_LOG"
}

@test "CM-05 OUT-01 a failing pm down of --rebuild prints no Updated line and keeps the old base" {
  release_v9_squid
  stub_failing_down
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  grep -q '^docker-compose down ' "$STUB_LOG"
  # the output claims no update that did not happen
  lacks_line_re '^sbx-base/ (Updated|Fetched|Up to date)( |$)'
  lacks_line_re ' Changed( |$)'
  [ "$(manifest_value version)" = v8 ]
  # the working line of the fetch is a line of its own (plain form)
  output_has_line "sbx-base/ Fetching $BASE_REPO at v9"
}

@test "CM-05 OUT-03 --rebuild --console tty: the warning never lands in the working line" {
  release_v9_squid
  # stdout and stderr in one stream, as on a terminal
  run "$SCRIPT" update --rebuild --console tty
  [ "$status" -eq 0 ] || { printf '%q\n' "$output" >&2; return 1; }
  # the working line ends with a newline, then the warning; the Updated line
  # comes after pm down and the swap
  local re=" … sbx-base/ +Fetching +$(ere "$BASE_REPO") at v9 *"$'\n'"$WARNING"$'\n'
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
  grep -Eq "^ ✔ sbx-base/ +Updated +v8 -> v9\$" <<<"$(tty_lines)" ||
    { printf '%q\n' "$output" >&2; return 1; }
}

# Wraps the docker-compose stub: a down call also logs the base version it
# sees, "down sees <version>"
stub_down_version() {
  mv "$TMP/stubs/docker-compose" "$TMP/stubs/dc-orig"
  cat >"$TMP/stubs/docker-compose" <<'STUB'
#!/usr/bin/env bash
if [ "${1-}" = down ]; then
  echo "down sees $(awk -F '\t' '$1 == "version" { print $2 }' sbx-base/MANIFEST)" >>"$STUB_LOG"
fi
exec "${0%/*}/dc-orig" "$@"
STUB
  chmod +x "$TMP/stubs/docker-compose"
}

@test "CM-05 --rebuild runs pm down with the old compose files" {
  release_v9_squid
  stub_down_version
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -qx 'down sees v8' "$STUB_LOG" || { cat "$STUB_LOG" >&2; return 1; }
  [ "$(manifest_value version)" = v9 ]
  grep -q '^docker-compose up -d ' "$STUB_LOG"
}

@test "CM-05 --rebuild checks working_dir, [broker] enabled, the image keys, and stale_shadow before pm down" {
  local kv want
  for kv in "AGENT_WORKING_DIR=Bad=[agent] working_dir 'Bad' is invalid" \
    "BROKER_ENABLED=maybe='maybe'" \
    "AGENT_PULL_POLICY=bogus=[agent] pull_policy 'bogus' is invalid" \
    "STALE_SHADOW=never=stale_shadow 'never' is invalid"; do
    want=${kv#*=*=}
    kv=${kv%="$want"}
    : >"$STUB_LOG"
    run --separate-stderr env "SBXCTR_$kv" "$SCRIPT" update --rebuild
    [ "$status" -eq 1 ] || { echo "$kv: status $status" >&2; return 1; }
    [[ $stderr == *"$want"* ]] || { echo "$kv: $stderr" >&2; return 1; }
    no_compose_call
  done
}

@test "CM-05 ST-03 --rebuild with a stale shadow updates, then stops before pm down" {
  make_shadow squid.conf
  release_v9_squid
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  output_has_status "sbx-base/ Updated v8 -> v9"
  stderr_has_line "sbxctr.sh: error: stale shadow: squid.conf (base changed since the shadow)"
  [ "$(manifest_value version)" = v9 ]
  no_compose_call
  [ ! -e "$LOCAL/.lifecycle.lock" ]
}

@test "CM-05 --rebuild builds every service with a build key, the broker only when on" {
  set_key agent build sbx-base/images/agent
  set_key proxy build sbx-base/images/proxy
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^docker-compose build agent proxy ' "$STUB_LOG" ||
    { cat "$STUB_LOG" >&2; return 1; }
  grep -q '^docker-compose pull socket ' "$STUB_LOG"
  run ! grep -q '^docker-compose pull [^|]*\(agent\|proxy\)' "$STUB_LOG"
}

@test "CM-05 --rebuild accepts a build folder below sbx-base/ that only the new base provides" {
  base_change main 'mkdir -p images/extra && printf "FROM scratch\n" >images/extra/Dockerfile'
  base_tag v9
  export SBXCTR_BASE_REF=v9
  set_key agent build sbx-base/images/extra
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -f "$BASE/images/extra/Dockerfile" ]
  grep -q '^docker-compose build agent ' "$STUB_LOG" ||
    { cat "$STUB_LOG" >&2; return 1; }
}

@test "CM-05 --rebuild still refuses a missing build folder outside sbx-base/ before pm down" {
  set_key agent build sbx-local/images/nope
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  [[ $stderr == *"sbx-local/images/nope/Dockerfile missing"* ]] || { echo "$stderr" >&2; return 1; }
  hint_after "sbx-local/images/nope/Dockerfile missing" 'add it, or change build in [agent]'
  no_compose_call
}

@test "CM-05 --rebuild checks a build folder below sbx-base/ in the fetched base before pm down" {
  release_v9_squid
  set_key agent build sbx-base/images/nope
  tree_sum "$BASE" >"$TMP/before"
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 1 ]
  [[ $stderr == *"sbx-base/images/nope/Dockerfile missing"* ]] || { echo "$stderr" >&2; return 1; }
  # O99: the same step as in config validate
  hint_after "sbx-base/images/nope/Dockerfile missing" 'add it, or change build in [agent]'
  [[ $stderr != *rebuilding* ]] || { echo "$stderr" >&2; return 1; }
  no_compose_call
  # no change: sbx-base/ as it was, no temp folder of the fetch, no lock
  tree_sum "$BASE" | diff "$TMP/before" -
  [ -z "$(find "$DEMO" -maxdepth 1 -name '.sbx-*')" ] || { ls -a "$DEMO" >&2; return 1; }
  [ ! -e "$LOCAL/.lifecycle.lock" ]
}

# Fails unless the last run of update --rebuild changed nothing: status 1,
# stderr with $1, no compose call, sbx-base/ still v8, and no lock left;
# explicit returns, as set -e is off in a function called before ||
rebuild_no_change() {
  [ "$status" -eq 1 ] || { echo "status $status: $stderr" >&2; return 1; }
  [[ $stderr == *"$1"* ]] || { echo "stderr: $stderr" >&2; return 1; }
  no_compose_call || return 1
  [ "$(manifest_value version)" = v8 ] || { echo "base swapped" >&2; return 1; }
  [ ! -e "$LOCAL/.lifecycle.lock" ] || { echo "lock left" >&2; return 1; }
}

@test "CM-05 WS-04 --rebuild checks relative_worktrees, the working_dir folder, and the settings of up before pm down" {
  local kv want
  release_v9_squid
  for kv in "RELATIVE_WORKTREES=false=[project] relative_worktrees is 'false'" \
    "AGENT_WORKING_DIR=/workspaces/nope=mnt-workspaces/nope missing" \
    "PROXY_TIMEOUT=5=proxy_timeout '5' is invalid" \
    "BROKER_ENABLED=on=gh_apps_client_id is not set"; do
    want=${kv#*=*=}
    kv=${kv%="$want"}
    : >"$STUB_LOG"
    run --separate-stderr env "SBXCTR_$kv" "$SCRIPT" update --rebuild
    rebuild_no_change "$want" || { echo "case $kv" >&2; return 1; }
  done
}

@test "CM-05 CFG-21 --rebuild with the broker on checks the key file before pm down" {
  broker_fixture
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  release_v9_squid
  run --separate-stderr "$SCRIPT" update --rebuild
  rebuild_no_change "gh-app.pem.age is not a readable file"
}

@test "CM-05 BI-03 --rebuild without jq fails before pm down" {
  release_v9_squid
  hide_command jq
  run --separate-stderr "$SCRIPT" update --rebuild
  rebuild_no_change "jq not found"
}

@test "CM-05 BI-03 --rebuild without a temp folder for the override fails before pm down" {
  release_v9_squid
  export TMPDIR=$TMP/no-such-dir
  run --separate-stderr "$SCRIPT" update --rebuild
  rebuild_no_change "cannot create a temp folder for the compose override"
}

@test "CM-05 BI-01 --rebuild checks a build folder equal to sbx-base/ in the fetched base before pm down" {
  local b
  base_unlock
  printf 'FROM scratch\n' >"$BASE/Dockerfile"
  base_lock
  # v9 has no sbx-base/Dockerfile
  release_v9_squid
  tree_sum "$BASE" >"$TMP/before"
  for b in sbx-base ./sbx-base sbx-base/ "$BASE"; do
    : >"$STUB_LOG"
    set_key agent build "$b"
    run --separate-stderr "$SCRIPT" update --rebuild
    rebuild_no_change "${b%/}/Dockerfile missing" || { echo "build $b" >&2; return 1; }
    tree_sum "$BASE" | diff "$TMP/before" -
  done
}

@test "CM-05 BI-01 --rebuild accepts build = sbx-base when only the new base has the Dockerfile" {
  base_change main 'printf "FROM scratch\n" >sbx-base/Dockerfile'
  base_tag v9
  export SBXCTR_BASE_REF=v9
  set_key agent build sbx-base
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -f "$BASE/Dockerfile" ]
  grep -q '^docker-compose build agent ' "$STUB_LOG" ||
    { cat "$STUB_LOG" >&2; return 1; }
  # BI-01: sbx-base/ is the build folder, not below sbx-base/images/
  [ "$(ovr .services.agent.build.context build)" = "$DEMO/sbx-base" ]
  [ "$(ovr .services.agent.build.dockerfile build)" = "$DEMO/sbx-base/Dockerfile" ]
}

@test "UP-09 --rebuild asks no question" {
  run --separate-stderr bash -c '"$1" update --rebuild </dev/null' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$stderr$output" != *"[y/N]"* ]]
}

@test "UP-10 the warning has no prefix and no escapes without a terminal" {
  unset NO_COLOR
  run --separate-stderr "$SCRIPT" update --rebuild
  [ "$status" -eq 0 ]
  [ "$stderr" = "$WARNING" ]
  [[ "$stderr" != *$'\e'* ]]
}

@test "UP-10 the warning is orange on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  run run_in_tty "'$SCRIPT' update --rebuild </dev/null"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'\e[38;5;208m'"${WARNING%%$'\n'*}"$'\e[0m'* ]]
  [[ "$output" == *$'\e[36m'"${WARNING#*$'\n'}"$'\e[0m'* ]]
}

@test "UP-10 NO_COLOR keeps the warning plain on a terminal" {
  command -v script >/dev/null || skip "script not installed"
  export NO_COLOR=1
  run run_in_tty "'$SCRIPT' update --rebuild </dev/null"
  [ "$status" -eq 0 ]
  [[ $(tty_lines) == *"$WARNING"* ]]
  # NO_COLOR drops colors only; the tty erase code of OUT-03 may stay
  no_color_codes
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
