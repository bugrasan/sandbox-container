#!/usr/bin/env bats
# Tests of sbxctr.sh exec and update; rule IDs in the test names come from
# docs/spec-cli.md (EX, UP, OP, ER, H, V7) and docs/spec-layout-v2.md (CM-05, UQ);
# a fake podman on PATH, no containers, no network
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
  # CM-11 (ps) finds no containers; the image check (RD) uses the shared stub
  mv "$TMP/stubs/podman" "$TMP/stubs/podman-orig"
  cat >"$TMP/stubs/podman" <<'STUB'
#!/usr/bin/env bash
{ printf 'podman'; printf '|%s' "$@"; printf '\n'; } >>"$STUB_LOG"
case ${1-} in
  exec) [[ $* == *" git --version" ]] || exit "${PODMAN_RC:-0}" ;;
esac
exec "${0%/*}/podman-orig" "$@"
STUB
  chmod +x "$TMP/stubs/podman"
  lock_images
}

teardown() {
  cleanup_held
  teardown_fixture
}

# --- helpers ---

# Creates project folder $1 with only sbxctr.toml and the
# project name $2 (default: proj)
make_project() {
  mkdir -p "$1"
  printf '# test marker\n' | with_name "${2-proj}" >"$1/sbxctr.toml"
}

# The IMAGES.lock record (LF-01) of image $1 with the tag $2 (default: 2), for the
# digest the stub reports with the salt $3
lock_line() {
  local repo=ghcr.io/bugrasan/sbx-$1 ver=${2:-2}
  printf 'SBX_%s_IMAGE\t%s\t%s@%s\n' "${1^^}" "$repo:$ver" "$repo" \
    "$(stub_digest "$repo:$ver" "${3-}")"
}

# Writes an IMAGES.lock that is up to date, or one with the lines $@
lock_images() {
  (($#)) || set -- "$(lock_line agent)" "$(lock_line proxy)"
  printf '%s\n' '# sbxctr image lock' "$@" >"$LOCAL/IMAGES.lock"
}

# What update can write: IMAGES.lock; no temp folder or project lock is left
project_sum() {
  cat "$LOCAL/IMAGES.lock" 2>/dev/null || echo 'no lock'
  find "$DEMO" -name '.sbx-*' -o -name .lifecycle.lock
}

# Runs update with the words $1 on a terminal and, when its question is there,
# the shell code $2, whose stdout is typed. The input ends after update, as a
# terminal stays open, too; with $2 = : it ends at the question. Sets output
# and status. python3 sets SIGINT to its default, as a background shell, such
# as that of bats --jobs, ignores it (see spawn_session)
at_question() {
  local out=$TMP/tty.out pid=$TMP/tty.pid i
  local dfl='import os,signal,sys; open(sys.argv.pop(1), "w").write(str(os.getpid())); signal.signal(signal.SIGINT, signal.SIG_DFL); os.execv(sys.argv[1], sys.argv[1:])'
  : >"$out"
  {
    for ((i = 0; i < 400; i++)); do
      ! grep -qF 'Apply? [y/N]' "$out" || break
      command -p sleep 0.05
    done
    eval "$2"
    [ "$2" != : ] || exit 0
    for ((i = 0; i < 400; i++)); do
      kill -0 "$(<"$pid")" 2>/dev/null || break
      command -p sleep 0.05
    done
  } | run_in_tty "python3 -c '$dfl' '$pid' '$SCRIPT' update $1" >"$out" && status=0 || status=$?
  output=$(<"$out")
  grep -qF 'Apply? [y/N]' "$out" || { echo "no question: $output" >&2; return 1; }
}

# The digest of default image $1 with version $2 and salt $3, as the report
# shows it (UQ-11)
short() {
  local d
  d=$(stub_digest "ghcr.io/bugrasan/sbx-$1:$2" "${3-}")
  d=${d#sha256:}
  echo "${d:0:7}"
}

# Fails unless the stub log holds exactly one podman call, equal to $1, not
# counting the container lookup of CM-11 and that of the runtime (IS-11)
assert_podman_call() {
  local calls
  calls=$(grep '^podman|' "$STUB_LOG" | grep -v '^podman|ps|\|{{\.OCIRuntime}}' || true)
  [ "$calls" = "$1" ] || { echo "podman calls: $calls" >&2; return 1; }
}

no_podman_call() {
  ! grep -q '^podman|' "$STUB_LOG"
}

# Fails unless $output is exactly the two lines of a usage error (ER-01);
# exec and update tests run without --separate-stderr
assert_usage_output() {
  local want
  want="sbxctr.sh: error: $1"$'\n'"hint: ${3:-see 'sbxctr.sh help $2'}"
  [ "$output" = "$want" ] || { echo "got: $output" >&2; return 1; }
}



# Option help line as H-08 lays it out: description starts in column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
}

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

@test "EX-07 exec passes words that are not valid UTF-8 unchanged" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service proxy -- rm -- $'caf\xe9' x </dev/null
  [ "$status" -eq 0 ]
  LC_ALL=C grep -aqxF $'podman|exec|-i|proj.proxy|rm|--|caf\xe9|x' "$STUB_LOG"
}

@test "OP-13 an argument that is not valid UTF-8 is a usage error outside the words of exec" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run --separate-stderr "$SCRIPT" keep $'caf\xe9'
  [ "$status" -eq 2 ]
  [[ $stderr == *"is not valid UTF-8"* ]]
  run --separate-stderr "$SCRIPT" exec --service $'\xe9' ls
  [ "$status" -eq 2 ]
  [ ! -s "$STUB_LOG" ]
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

@test "EX-05 exec works from any folder in the project" {
  make_project "$TMP/p/_proj"
  mkdir -p "$TMP/p/_proj/mnt-workspaces/worktrees/deep/er"
  cd "$TMP/p/_proj/mnt-workspaces/worktrees/deep/er"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|proj.agent|bash'
}

@test "EX-05 WS-07 the name is [project] name, not the folder name" {
  make_project "$TMP/p/_proj" plain_1
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec </dev/null
  [ "$status" -eq 0 ]
  assert_podman_call 'podman|exec|-i|plain_1.agent|bash'
}

@test "EX-05 exec works inside the fixture project" {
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
  assert_error_hint "[project] name 'Bad' is invalid" \
    "use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31; set name = \"bad\" under [project]"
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

@test "EX-02 ER-02 a service other than agent or proxy exits 2" {
  make_project "$TMP/p/_proj"
  cd "$TMP/p/_proj"
  run "$SCRIPT" exec --service bogus </dev/null
  [ "$status" -eq 2 ]
  assert_usage_output "exec: unknown service 'bogus'" exec 'use agent or proxy'
  no_podman_call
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
  want="Usage: sbxctr.sh exec [--service agent|proxy] [--] [<command>...]

Run a command in a running container of this project (default: bash).

Options:
$(opt_line '--service <name>' 'service: agent (default) or proxy')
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
    output_has_status "agent Up to date 2"
  done
}

@test "H-08 V7-06 update -h prints the command help" {
  cd "$PLAIN"
  run --separate-stderr "$SCRIPT" update -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  local want
  want="Usage: sbxctr.sh update [--dry-run] [--yes]

Show newer images, then ask and apply.

Options:
$(opt_line '--dry-run' 'update: change nothing; gen: print to stdout')
$(opt_line '-y, --yes' 'apply the changes without the question')
$(opt_line '--console <form>' 'output form: auto, tty, or plain')
$(opt_line '-h, --help' 'show this help')

Exit codes: 0 ok, 1 error, 2 usage"
  [ "$output" = "$want" ]
}

@test "OUT-03 OUT-10 update: the check is a slow step; no line shows a time, so two runs print the same" {
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  [ "$output" = "images Checking the registry for newer images
agent Up to date 2
proxy Up to date 2" ] || { echo "$output" >&2; return 1; }
}

@test "OUT-01 OUT-04 update --console tty: the done glyph, and the working line erased" {
  run --separate-stderr "$SCRIPT" update --console tty
  [ "$status" -eq 0 ]
  local re=" … images +Checking +the registry for newer images *"$'\r\e'"\\[2K ✔ agent +Up to date +2"$'\n'
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
  no_color_codes
}

@test "OUT-04 update: an invalid --console is a usage error; an invalid env warns" {
  run "$SCRIPT" update --console maybe
  [ "$status" -eq 2 ]
  assert_usage_output "update: --console 'maybe' is invalid" update 'use auto, tty, or plain'
  export SBXCTR_CONSOLE=maybe
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ]
  stderr_has_line "sbxctr.sh: warning: SBXCTR_CONSOLE is 'maybe'; using auto"
  output_has_status "agent Up to date 2"
}

@test "OP-06 UP-11 update --help wins over unknown options and a missing project" {
  cd "$PLAIN"
  run "$SCRIPT" update --bogus --help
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
  output_has_status "agent Up to date 2"
  no_prog_prefix
  [ -z "$stderr" ]
}

@test "CM-05 update --dry-run of an up-to-date project says so and writes nothing" {
  local before
  before=$(tree_sum "$DEMO")
  run --separate-stderr "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ]
  output_has_status "DRY-RUN MODE - agent Up to date 2"
  no_prog_prefix
  [ "$(tree_sum "$DEMO")" = "$before" ]
}

@test "CM-05 update changes only IMAGES.lock" {
  printf '# mine\n' >>"$LOCAL/other.conf"
  : >"$DEMO/mnt-home/data"
  local before
  lock_images "$(lock_line proxy)"
  before=$(tree_sum "$DEMO" | grep -v IMAGES.lock)
  run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 0 ]
  output_has_status 'IMAGES.lock Written'
  [ "$(tree_sum "$DEMO" | grep -v IMAGES.lock)" = "$before" ]
}

@test "CM-05 CMD-33 update fails while another lifecycle command holds the lock" {
  local lock pid before
  lock_images "$(lock_line agent)" "$(lock_line proxy '' old)"
  start_held create pm up
  lock=$(held_lock_dir)
  pid=$(<"$lock/pid")
  before=$(cat "$LOCAL/IMAGES.lock")
  run --separate-stderr "$SCRIPT" update --yes
  assert_error_hint "another lifecycle command is running (PID $pid)" \
    'wait until it ends, then run the command again'
  [ "$(cat "$LOCAL/IMAGES.lock")" = "$before" ]
  [ -d "$lock" ]
  # --dry-run writes nothing and needs no lock
  run --separate-stderr "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output == *"DRY-RUN MODE - proxy Outdated "* ]]
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ]
  [ ! -e "$lock" ]
}

@test "CM-05 CMD-33 update releases its lock, also after a failed check" {
  local lock=$LOCAL/.lifecycle.lock
  lock_images "$(lock_line agent)"
  run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ ! -e "$lock" ]
  STUB_RESOLVE_ERR=x run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 1 ]
  [ ! -e "$lock" ]
}

# --- the question, the images, and the lock (UQ, IL, LF, EP) ---

# The text of UQ-05 for services $1 and for the agent
UP_IMAGES="The next 'sbxctr.sh up' downloads missing images and recreates: "
UP_AGENT="With the next 'sbxctr.sh up', the agent may be recreated; its files outside the mounts are lost"

# The registry has a newer proxy image
proxy_change() {
  lock_images "$(lock_line agent)" "$(lock_line proxy '' old)"
}

@test "UQ-01 UQ-05 update reports the images, asks, and y applies the changes" {
  command -v script >/dev/null || skip "script not installed"
  proxy_change
  at_question '' 'echo y'
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local t v
  v=2
  t=$(tty_lines)
  grep -Eq "^ ! proxy +Outdated +$v \($(short proxy "$v" old)\) -> $v \($(short proxy "$v")\)\$" <<<"$t" || { echo "$t" >&2; return 1; }
  grep -Eq '^ ✔ agent +Up to date +[0-9.]+$' <<<"$t"
  # nothing in the change touches the agent
  grep -qxF "${UP_IMAGES}proxy" <<<"$t"
  [[ $t != *"may be recreated"* ]]
  # the report once, then a line per written thing
  [ "$(grep -c Outdated <<<"$t")" -eq 1 ]
  sed '1,/^Apply/d' <<<"$t" | grep -Eq '^ ✔ IMAGES\.lock +Written$'
  grep -qxF "$(lock_line proxy)" "$LOCAL/IMAGES.lock"
  no_change
}

@test "UQ-01 n, an empty answer, and the end of input change nothing and exit 0" {
  command -v script >/dev/null || skip "script not installed"
  local answer before
  proxy_change
  before=$(project_sum)
  for answer in 'echo n' echo 'echo yo' :; do
    at_question '' "$answer"
    [ "$status" -eq 0 ] || { echo "$answer: $status $output" >&2; return 1; }
    diff <(echo "$before") <(project_sum) >&2
    [[ $output != *Written* ]]
  done
}

@test "UQ-01 Ctrl+C at the question changes nothing, cleans up, and exits 130" {
  command -v script >/dev/null || skip "script not installed"
  local before
  proxy_change
  before=$(project_sum)
  at_question '' 'printf "\003"; command -p sleep 0.5'
  [ "$status" -eq 130 ] || { echo "$status $output" >&2; return 1; }
  diff <(echo "$before") <(project_sum) >&2
}

@test "UQ-07 the project lock is held during the question" {
  command -v script >/dev/null || skip "script not installed"
  proxy_change
  at_question '' '"$SCRIPT" up >"$TMP/up.out" 2>&1; echo n'
  [ "$status" -eq 0 ]
  grep -q 'another lifecycle command is running' "$TMP/up.out" || { cat "$TMP/up.out" >&2; return 1; }
}

@test "UQ-01 OUT-04 the question comes with --console plain on a terminal and goes to stderr" {
  command -v script >/dev/null || skip "script not installed"
  proxy_change
  at_question "--console plain >'$TMP/stdout'" 'echo YES'
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  file_lacks "$TMP/stdout" 'Apply?'
  file_has_line "$TMP/stdout" 'IMAGES.lock Written'
}

@test "UQ-02 without changes update asks nothing, writes nothing, and exits 0" {
  local before
  before=$(project_sum)
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$stderr" ]
  [[ $output != *up* && $output != *Written* ]] || { echo "$output" >&2; return 1; }
  diff <(echo "$before") <(project_sum) >&2
}

@test "UQ-03 with changes and without a terminal update reports, changes nothing, and names --yes" {
  local before
  proxy_change
  before=$(project_sum)
  run --separate-stderr "$SCRIPT" update </dev/null
  assert_error_hint 'no terminal for the question; nothing was changed' \
    "run '$RUN_HINT update --yes' to apply the changes"
  output_has_status "proxy Outdated 2 ($(short proxy 2 old)) -> 2 ($(short proxy 2))"
  diff <(echo "$before") <(project_sum) >&2
}

@test "UQ-04 --yes and --dry-run exclude each other; -y is --yes" {
  run "$SCRIPT" update --yes --dry-run
  [ "$status" -eq 2 ]
  assert_usage_output 'update: --yes and --dry-run exclude each other' update
  run "$SCRIPT" update --dry-run -y
  [ "$status" -eq 2 ]
  assert_usage_output 'update: --dry-run and --yes exclude each other' update
  run "$SCRIPT" update -y --yes
  [ "$status" -eq 2 ]
  assert_usage_output 'update: --yes given twice' update
  run "$SCRIPT" update -yy
  [ "$status" -eq 2 ]
  assert_usage_output "update: unknown option '-yy'" update
  proxy_change
  run --separate-stderr "$SCRIPT" update -y
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'IMAGES.lock Written'
}

@test "UQ-05 a new agent image adds the loss of files in the agent, a new proxy image does not" {
  proxy_change
  run --separate-stderr "$SCRIPT" update --dry-run
  [[ $output == *Outdated* && $output != *"may be recreated"* ]] || { echo "$output" >&2; return 1; }
  lock_images "$(lock_line agent '' old)" "$(lock_line proxy)"
  run --separate-stderr "$SCRIPT" update --dry-run
  output_has_line "DRY-RUN MODE - ${UP_IMAGES}agent"
  output_has_line "DRY-RUN MODE - $UP_AGENT"
}

@test "UQ-08 a failed image check changes nothing and exits 1" {
  local before
  proxy_change
  before=$(project_sum)
  export STUB_RESOLVE_ERR='failed to resolve digest: manifest unknown'
  run --separate-stderr "$SCRIPT" update --yes
  assert_error_hint "cannot check the images: failed to resolve digest: manifest unknown; nothing was changed" \
    "check the network and the login of the registry, then run '$RUN_HINT update' again"
  diff <(echo "$before") <(project_sum) >&2
}

@test "PV-02 UQ-08 an old Podman changes nothing; the hint names the version" {
  local before
  proxy_change
  before=$(project_sum)
  STUB_PODMAN_SERVER=5.7.0 run --separate-stderr "$SCRIPT" update --yes
  assert_error_hint "podman 5.7.0 cannot look up image digests; 6.2 or later is needed" \
    "install podman 6.2 or later with the package manager of your system"
  diff <(echo "$before") <(project_sum) >&2
}

@test "UQ-11 RD-02 the report shows build dates, a digest without a date, and digests for equal dates" {
  local v o n
  v=2
  o=$(lock_line proxy '' old | cut -f3) n=$(lock_line proxy | cut -f3)
  lock_images "$(lock_line agent)" "$(lock_line proxy '' old)"
  STUB_CREATED="${o#*@}=2026-12-23T01:02:03Z ${n#*@}=2026-12-25T00:00:00Z" run --separate-stderr "$SCRIPT" update --dry-run
  output_has_status "DRY-RUN MODE - proxy Outdated $v (2026-12-23) -> $v (2026-12-25)"
  STUB_CREATED="${n#*@}=2026-12-25T00:00:00Z" run --separate-stderr "$SCRIPT" update --dry-run
  output_has_status "DRY-RUN MODE - proxy Outdated $v ($(short proxy "$v" old)) -> $v (2026-12-25)"
  STUB_CREATED="${o#*@}=2026-12-25T01:02:03Z ${n#*@}=2026-12-25T00:00:00Z" run --separate-stderr "$SCRIPT" update --dry-run
  output_has_status "DRY-RUN MODE - proxy Outdated $v ($(short proxy "$v" old)) -> $v ($(short proxy "$v"))"
}

@test "IL-02 an own image shows its digest and date, without a version" {
  local ref=docker.io/library/debian:trixie d v
  d=$(stub_digest "$ref")
  v=2
  set_key agent image "$ref"
  STUB_CREATED="$d=2026-12-25T00:00:00Z" run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  d=${d#sha256:}
  output_has_status "agent Outdated $(short agent "$v") -> ${d:0:7} (2026-12-25)"
  run --separate-stderr "$SCRIPT" update
  output_has_status "agent Up to date ${d:0:7}"
}

@test "EP-01 EP-02 a project without a lock shows Not locked, asks, and --yes locks all images" {
  local v
  v=2
  rm "$LOCAL/IMAGES.lock"
  run --separate-stderr "$SCRIPT" update </dev/null
  [ "$status" -eq 1 ]
  output_has_status "agent Not locked $v ($(short agent "$v"))"
  output_has_line "${UP_IMAGES}agent, proxy"
  output_has_line "$UP_AGENT"
  [ ! -e "$LOCAL/IMAGES.lock" ]
  run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'IMAGES.lock Written'
  { echo '# sbxctr image lock'; lock_line agent; lock_line proxy; } >"$TMP/want"
  assert_file_is "$TMP/want" <"$LOCAL/IMAGES.lock"
}

@test "IL-03 a skipped image needs no lock; an unused record is removed, but a variable keeps it" {
  rm "$LOCAL/IMAGES.lock"
  set_key agent image localhost/a:1
  set_key proxy image localhost/p:1
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'agent Skipped local image'
  output_has_status 'proxy Skipped local image'
  [ ! -e "$LOCAL/IMAGES.lock" ]
  # up warns about the record of proxy and names this command
  lock_images "$(lock_line agent)" "$(lock_line proxy)"
  SBX_AGENT_IMAGE=localhost/a:1 run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'agent Skipped set by SBX_AGENT_IMAGE'
  output_has_status 'proxy Skipped local image; its lock is removed'
  [ "$(grep -v '^#' "$LOCAL/IMAGES.lock")" = "$(lock_line agent)" ]
}

@test "UQ-05 removing the lock of the agent warns about its files" {
  set_key agent pull_policy daily
  run --separate-stderr "$SCRIPT" update --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output == *"recreates: agent"$'\n'* ]]
  [[ $output == *'its files outside the mounts are lost'* ]]
}

@test "IL-03 update removes the record of an image whose pull_policy asks for a moving tag" {
  set_key proxy pull_policy daily
  run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'proxy Skipped pull_policy is daily; its lock is removed'
  # another image name recreates the service
  [[ $output == *"recreates: proxy"* ]]
  [ "$(grep -v '^#' "$LOCAL/IMAGES.lock")" = "$(lock_line agent)" ]
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'proxy Skipped pull_policy is daily'
}

@test "IM-05 a malformed lock record is a change that update repairs" {
  lock_images "$(lock_line agent)" "$(lock_line proxy)" 'SBX_PROXY_IMAGE x'
  run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'IMAGES.lock Malformed its unusable lines are dropped'
  file_lacks "$LOCAL/IMAGES.lock" 'SBX_PROXY_IMAGE x'
}

@test "LF-03 a failed write leaves the old lock" {
  proxy_change
  cp "$LOCAL/IMAGES.lock" "$TMP/lock"
  mkdir "$LOCAL/IMAGES.lock.new"
  run --separate-stderr "$SCRIPT" update --yes
  [ "$status" -eq 1 ]
  hint_after 'cannot write sbx-local/IMAGES.lock' 'check that you can write to sbx-local/'
  cmp "$TMP/lock" "$LOCAL/IMAGES.lock"
  [ ! -e "$LOCAL/.lifecycle.lock" ]
}

@test "OUT-01 UQ-05 the tty form lines up the images" {
  proxy_change
  run --separate-stderr "$SCRIPT" update --yes --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_tty_columns
}
