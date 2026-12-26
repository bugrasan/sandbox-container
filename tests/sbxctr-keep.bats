#!/usr/bin/env bats
# Tests of sbxctr.sh keep; rule IDs (KP) come from docs/spec-cli.md, test IDs
# (T) and error cases (E) from docs/handover-keep.md; a fake podman whose
# container file systems are folders below $TMP/rootfs, no containers
# shellcheck disable=SC2030,SC2031,SC2016,SC2154,SC2088

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  export STUB_ROOTFS=$TMP/rootfs
  AGENT=$STUB_ROOTFS/demo.agent
  AHOME=$AGENT/home/vscode
  mkdir -p "$AHOME/.copilot/sub" "$AHOME/.config/foo" "$AHOME/.config/gh" \
    "$AHOME/.local/share/foo" "$AHOME/.local/bin" "$AHOME/.cache" \
    "$AGENT/etc" "$AGENT/opt/tool" "$STUB_ROOTFS/demo.proxy/tmp" \
    "$STUB_ROOTFS/demo.broker/tmp/broker"
  echo session >"$AHOME/.copilot/session"
  echo deep >"$AHOME/.copilot/sub/deep"
  echo foo >"$AHOME/.config/foo/conf"
  echo share >"$AHOME/.local/share/foo/data"
  echo note >"$AHOME/note.txt"
  echo tool >"$AGENT/opt/tool/conf"
  echo log >"$STUB_ROOTFS/demo.proxy/tmp/log"
  echo token >"$STUB_ROOTFS/demo.broker/tmp/broker/token"
  KEEP=$DEMO/sbx-keep
}

teardown() {
  cleanup_held
  [ -z "${TMP-}" ] || chmod -R u+rwx "$TMP" 2>/dev/null || true
  teardown_fixture
}

# --- helpers ---

# Makes `date +%Y%m%d-%H%M%S` print a fixed time, so that folder names are known
fix_time() {
  local orig=$TMP/stubs/date-orig
  mv "$TMP/stubs/date" "$orig"
  printf '#!/usr/bin/env bash\n[ "$*" != +%%Y%%m%%d-%%H%%M%%S ] || { echo 20261226-143000; exit; }\nexec %q "$@"\n' \
    "$orig" >"$TMP/stubs/date"
  chmod +x "$TMP/stubs/date"
}

# Runs keep with the arguments $@ and fails unless it succeeds; sets COPY to
# the one new folder in sbx-keep/
keep_ok() {
  local before
  before=$(entries "$KEEP" 2>/dev/null) || before=''
  sbx keep "$@"
  [ "$status" -eq 0 ] || { echo "status $status: $output$stderr" >&2; return 1; }
  COPY=$(comm -13 <(tr ' ' '\n' <<<"$before" | LC_ALL=C sort -u) \
    <(entries "$KEEP" | tr ' ' '\n' | LC_ALL=C sort -u))
  [[ $COPY =~ ^(agent|proxy|broker)\.[0-9]{8}-[0-9]{6}(-[0-9]+)?$ ]] ||
    { echo "new folders: '$COPY'" >&2; return 1; }
}

# Fails unless no copy, no staging folder, and no lock is left
nothing_left() {
  [ ! -e "$KEEP" ] || [ -z "$(entries "$KEEP")" ] ||
    { echo "left in sbx-keep: $(entries "$KEEP")" >&2; return 1; }
  no_lock
}

no_lock() {
  [ ! -e "$LOCAL/.lifecycle.lock" ] || { echo "the lock is left" >&2; return 1; }
}

no_cp() {
  log_lacks 'podman cp'
}

# The next steps block of $output, without its title
next_steps() {
  sed -n '/^Next steps:$/,$p' <<<"$output" | tail -n +2
}

# --- syntax and help (KP-01) ---

@test "KP-01 T18 keep without a path prints its help and exits 0, also outside a project" {
  sbx help keep
  [ "$status" -eq 0 ]
  local want=$output words
  mkdir "$TMP/plain"
  cd "$TMP/plain"
  for words in keep "keep --force" "keep --service proxy" "keep --" "keep -h" "keep x --help"; do
    # shellcheck disable=SC2086
    sbx $words
    [ "$status" -eq 0 ] || { echo "$words: $stderr" >&2; return 1; }
    [ "$output" = "$want" ] || { echo "$words: $output" >&2; return 1; }
    [ -z "$stderr" ]
  done
  [ ! -s "$STUB_LOG" ]
}

@test "KP-01 T14 the help of keep, word for word" {
  sbx help keep
  assert_file_is <(printf '%s\n' "$output") <<'WANT'
Usage: sbxctr.sh keep [--service agent|proxy|broker] [--force] <path>...

Copy files and folders of a container to a new folder in sbx-keep/.
A path is absolute, or relative to the home folder of the agent.
A copy can hold credentials.

Options:
  --service <name>          service: agent (default), proxy, or broker
  --force                   allow folders that also hold files of the image
  --console <form>          output form: auto, tty, or plain
  -h, --help                show this help

Exit codes: 0 ok, 1 error, 2 usage
WANT
}

@test "KP-01 keep exists at top level only" {
  sbx pm keep x
  assert_usage_error "unknown command 'keep'" pm || assert_usage_error "pm: unknown command 'keep'" pm
}

@test "KP-01 options can follow the paths, and -- ends them" {
  mkdir "$AHOME/--force"
  keep_ok .copilot --service agent
  keep_ok -- --force
  [ -d "$KEEP/$COPY/home/vscode/--force" ]
}

# --- services and runtime (KP-02, KP-03) ---

@test "KP-02 an unknown service is the usage error of exec" {
  sbx keep --service socket /tmp/x
  assert_usage_error "keep: unknown service 'socket'" '' '' 'use agent, proxy, or broker'
  sbx keep --service= /tmp/x
  assert_usage_error "keep: unknown service ''" '' '' 'use agent, proxy, or broker'
}

@test "KP-02 T20 --service proxy uses its own container and folder name" {
  export STUB_CTR_RUNNING=true
  keep_ok --service proxy /tmp/log
  [[ $COPY == proxy.* ]]
  [ "$(cat "$KEEP/$COPY/tmp/log")" = log ]
  [ "$(grep -c warning <<<"$stderr")" -eq 1 ]
  output_has_line "/tmp/log Copied sbx-keep/$COPY/tmp/log"
}

@test "KP-02 KP-12 T20 --service broker uses its own container and always warns" {
  broker_fixture
  STUB_CTR_RUNNING=true keep_ok --service=broker /tmp/broker
  [[ $COPY == broker.* ]]
  [ "$(cat "$KEEP/$COPY/tmp/broker/token")" = token ]
  warned 'the copy can hold a live GitHub token' 'delete it when you no longer need it'
  # also without the warning of a running container
  mkdir -p "$STUB_ROOTFS/demo.broker/opt/x"
  keep_ok --service broker /opt/x
  warned 'the copy can hold a live GitHub token' 'delete it when you no longer need it'
  [ "$(grep -c warning <<<"$stderr")" -eq 1 ]
}

@test "KP-02 E12 broker with the broker off fails as in exec" {
  sbx exec --service broker true
  local want=$stderr
  sbx keep --service broker /tmp/broker
  [ "$status" -eq 1 ]
  [ "$stderr" = "$want" ]
  no_cp
  nothing_left
}

@test "KP-03 T13 runtime docker ends with the message of dk" {
  set_key project runtime docker
  sbx keep .copilot
  assert_error_hint 'dk (Docker) is not implemented yet; see INSTRUCTIONS.md' \
    "use '$RUN_HINT pm <command>' with podman; dk is not implemented"
  [ ! -s "$STUB_LOG" ]
  nothing_left
}

@test "KP-03 keep calls no docker-compose and needs no sbx-base/" {
  base_unlock
  rm -rf "$BASE"
  keep_ok .copilot
  no_compose_call
}

@test "KP-01 keep outside a project dies with the project hint" {
  mkdir "$TMP/plain"
  cd "$TMP/plain"
  sbx keep .copilot
  assert_runtime_error "no project root found: no sbxctr.toml in $TMP/plain or above"
}

# --- paths (KP-04, KP-05) ---

@test "KP-04 T1 every path form of the agent gives the same copy" {
  local p first=''
  for p in '~/.copilot' .copilot "$HOME/.copilot" /home/vscode/.copilot \
    ./.copilot '~//.copilot/' "$HOME/./.copilot/." //home//vscode/.copilot/ ././.copilot//; do
    keep_ok "$p"
    [ "$(sed -n 1p <<<"$output")" = ".copilot Copied sbx-keep/$COPY/home/vscode/.copilot" ] ||
      { echo "$p: $output" >&2; return 1; }
    [ -n "$first" ] || first=$(tree_sum "$KEEP/$COPY")
    [ "$(tree_sum "$KEEP/$COPY")" = "$first" ] || { echo "$p differs" >&2; return 1; }
  done
}

@test "KP-04 relative paths are relative to the agent's home, not to the current folder" {
  mkdir -p "$WS/demo/.copilot"
  cd "$WS/demo"
  keep_ok .copilot
  [ -f "$KEEP/$COPY/home/vscode/.copilot/session" ]
}

@test "KP-04 \$HOME counts on a component boundary only; empty or / replaces nothing" {
  mkdir -p "$AGENT${HOME}x" "$AGENT/etc/x"
  keep_ok "${HOME}x"
  output_has_line "${HOME}x Copied sbx-keep/$COPY${HOME}x"
  local h
  for h in / // ''; do
    HOME=$h keep_ok /etc/x
    output_has_line "/etc/x Copied sbx-keep/$COPY/etc/x" || { echo "HOME=$h: $output" >&2; return 1; }
  done
  # a trailing slash in HOME changes nothing
  h=$HOME/.copilot
  HOME=$HOME/ keep_ok "$h"
  output_has_line ".copilot Copied sbx-keep/$COPY/home/vscode/.copilot"
}

@test "KP-04 /home/vscode is tested before \$HOME" {
  mkdir -p "$AHOME/home/vscode"
  HOME=/home keep_ok /home/vscode/.copilot
  output_has_line ".copilot Copied sbx-keep/$COPY/home/vscode/.copilot"
  HOME=/home/vscode keep_ok /home/vscode/.copilot
  output_has_line ".copilot Copied sbx-keep/$COPY/home/vscode/.copilot"
}

@test "KP-04 E2 proxy and broker take only absolute paths, and \$HOME stays as it is" {
  local p
  for p in log '~/log' ./tmp ''; do
    sbx keep --service proxy "$p"
    assert_usage_error "keep: path '$p' is not absolute" '' '' \
      'name the full path in the container, for example /tmp/<file>'
  done
  mkdir -p "$STUB_ROOTFS/demo.proxy$HOME/x"
  # HOME of the tests can lie in /tmp, which needs a running proxy
  STUB_CTR_RUNNING=true keep_ok --service proxy "$HOME/x"
  output_has_line "$HOME/x Copied sbx-keep/$COPY$HOME/x"
}

@test "KP-04 E2 a '..' component is a usage error, other dots are not" {
  local p
  for p in .. ../x .copilot/.. /tmp/../etc '~/a/../b'; do
    sbx keep "$p"
    assert_usage_error "keep: path '$p' contains '..'" '' '' 'name an absolute path in the container'
  done
  nothing_left
  mkdir "$AHOME/..a" "$AHOME/b.."
  keep_ok ..a b..
}

@test "KP-05 E2 /, /proc, /sys, /dev, and what is below are refused, also with --force" {
  local p f want
  for p in / // /. /proc /proc/1/root /sys /sys/x /dev /dev/shm/; do
    for f in '' --force; do
      # shellcheck disable=SC2086
      sbx keep $f "$p"
      want=${p%/.} want=${want%/} want=${want%/}
      assert_runtime_error "cannot copy ${want:-/}" || { echo "path $p" >&2; return 1; }
    done
  done
  sbx keep --service proxy --force /proc
  assert_runtime_error 'cannot copy /proc'
  no_cp
  nothing_left
  mkdir "$AGENT/devel"
  keep_ok /devel
}

@test "KP-05 E3 a path with a control character is refused and shown quoted" {
  local p
  for p in $'a\nb' $'/tmp/\e[2J' $'x\t'; do
    sbx keep "$p"
    [ "$status" -eq 1 ]
    no_escape "$stderr"
    assert_runtime_error "path $(printf '%q' "$p") contains a control character" '' 'rename it in the container'
  done
  no_cp
  nothing_left
}

@test "KP-05 E4 equal and nested paths are refused" {
  local a b
  while read -r a b; do
    sbx keep "$a" /opt/tool "$b"
    [ "$status" -eq 1 ] || { echo "$a $b: $output" >&2; return 1; }
    [[ $stderr == "sbxctr.sh: error: paths '/home/vscode/.copilot"*"' and '/home/vscode/.copilot"*"' overlap"* ]]
    [[ $stderr == *$'\nhint: name only the outer one' ]]
  done <<'PAIRS'
.copilot ~/.copilot/
.copilot /home/vscode/.copilot/sub
.copilot/sub .copilot
PAIRS
  no_cp
  nothing_left
  mkdir "$AHOME/.copilot2"
  keep_ok .copilot .copilot2
}

@test "KP-05 E11 T19 folders with files of the image need --force" {
  local p
  while read -r p; do
    sbx keep "$p"
    [ "$status" -eq 1 ] || { echo "$p: $output" >&2; return 1; }
    [[ $stderr == "sbxctr.sh: error: /home"*" also holds files of the image"$'\nhint: name a deeper path, or use --force' ]] ||
      { echo "$p: $stderr" >&2; return 1; }
  done <<'PATHS'
~
/home
/home/vscode/
.config
.local
.local/bin
.cache
PATHS
  no_cp
  nothing_left
  for p in '~' /home .config .local .local/bin .cache; do
    keep_ok --force "$p"
    [ -z "$(next_steps)" ] || { echo "$p: $output" >&2; return 1; }
  done
  keep_ok .local/share
}

@test "KP-05 the image folders of the agent are no limit for the proxy" {
  mkdir -p "$STUB_ROOTFS/demo.proxy/home"
  keep_ok --service proxy /home
}

# --- lock, container, and mounts (KP-06 to KP-08) ---

@test "KP-06 keep holds the project lock during the copy" {
  local lock
  start_held cp keep .copilot
  lock=$(held_lock_dir)
  [ "$lock" = "$LOCAL/.lifecycle.lock" ]
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ] || { cat "$HELD_OUT" >&2; return 1; }
  no_lock
}

@test "KP-06 keep stops while another command holds the lock" {
  mkdir "$LOCAL/.lifecycle.lock"
  echo "$$" >"$LOCAL/.lifecycle.lock/pid"
  sbx keep .copilot
  assert_runtime_error "another lifecycle command is running (PID $$)"
  [ -d "$LOCAL/.lifecycle.lock" ]
  no_cp
}

@test "KP-06 keep refuses the containers of another project folder" {
  mkdir -p "$TMP/other/sbx-base"
  export STUB_PS_DIRS=$TMP/other/sbx-base
  sbx keep .copilot
  assert_runtime_error "the name 'demo' is in use by $TMP/other"
  no_cp
  nothing_left
}

@test "KP-07 E5 a missing container is an error" {
  rm -rf "$AGENT"
  sbx keep .copilot
  assert_error_hint 'container demo.agent does not exist' \
    "run '$RUN_HINT up'; files of a removed container are gone"
  nothing_left
}

@test "KP-07 a failing inspect of an existing container has another message" {
  STUB_INSPECT_RC=125 sbx keep .copilot
  assert_runtime_error 'cannot read the state of container demo.agent'
  nothing_left
}

@test "KP-08 E6 T19 a path that is mounted, lies in a mount, or contains one is refused" {
  local p f
  export STUB_CTR_MOUNTS=$'/home/vscode/.copilot/sub\n/workspaces\n/home/vscode/.copilot/x\n/run/egress'
  for f in '' --force; do
    while IFS='|' read -r p want; do
      # shellcheck disable=SC2086
      sbx keep $f "$p"
      assert_error_hint "$want" \
        'files of a mounted host folder are on the host already; name paths outside the mounts' ||
        { echo "path $p $f" >&2; return 1; }
    done <<'CASES'
.copilot|/home/vscode/.copilot overlaps the mounts of demo.agent: /home/vscode/.copilot/sub, /home/vscode/.copilot/x
.copilot/sub|/home/vscode/.copilot/sub overlaps the mounts of demo.agent: /home/vscode/.copilot/sub
/workspaces/demo|/workspaces/demo overlaps the mounts of demo.agent: /workspaces
CASES
  done
  sbx keep --force '~'
  assert_runtime_error '/home/vscode overlaps the mounts of demo.agent: /home/vscode/.copilot/sub, /home/vscode/.copilot/x'
  no_cp
  nothing_left
  mkdir "$AGENT/workspaces2"
  keep_ok .copilot/session /workspaces2
}

# --- the folder of the copies (KP-09) ---

@test "KP-09 T15 all paths of one run share one folder, each with its full path" {
  fix_time
  keep_ok .copilot .config/foo /opt/tool note.txt
  [ "$COPY" = agent.20261226-143000 ]
  [ "$(cat "$KEEP/$COPY/home/vscode/.copilot/sub/deep")" = deep ]
  [ "$(cat "$KEEP/$COPY/home/vscode/.config/foo/conf")" = foo ]
  [ "$(cat "$KEEP/$COPY/opt/tool/conf")" = tool ]
  [ "$(cat "$KEEP/$COPY/home/vscode/note.txt")" = note ]
  [ "$(entries "$KEEP")" = "$COPY " ]
}

@test "KP-09 the folder has the local time of the host" {
  local a b
  export TZ=Asia/Tokyo
  a=$(date +%Y%m%d-%H%M%S)
  keep_ok .copilot
  b=$(date +%Y%m%d-%H%M%S)
  [[ ! ${COPY#agent.} < $a && ! ${COPY#agent.} > $b ]]
}

@test "KP-09 T16 runs in the same second give -1 and -2, and the first copy stays" {
  fix_time
  keep_ok .copilot
  local sum
  sum=$(tree_sum "$KEEP/agent.20261226-143000")
  echo changed >"$AHOME/.copilot/session"
  keep_ok .copilot
  [ "$COPY" = agent.20261226-143000-1 ]
  [ "$(cat "$KEEP/$COPY/home/vscode/.copilot/session")" = changed ]
  ln -s nowhere "$KEEP/agent.20261226-143000-2"
  keep_ok .copilot
  [ "$COPY" = agent.20261226-143000-3 ]
  [ "$(tree_sum "$KEEP/agent.20261226-143000")" = "$sum" ]
}

@test "KP-09 E9 sbx-keep that is a symlink or no folder is an error" {
  mkdir "$TMP/elsewhere"
  chmod 0755 "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$KEEP"
  sbx keep .copilot
  assert_error_hint "$KEEP is a symlink" 'move it away'
  [ "$(stat -c %a "$TMP/elsewhere")" = 755 ]
  rm "$KEEP"
  ln -s nowhere "$KEEP"
  sbx keep .copilot
  assert_error_hint "$KEEP is a symlink" 'move it away'
  rm "$KEEP"
  echo x >"$KEEP"
  sbx keep .copilot
  assert_error_hint "$KEEP is not a folder" 'move it away'
  [ "$(cat "$KEEP")" = x ]
  [ -z "$(entries "$TMP/elsewhere")" ]
  no_cp
  no_lock
}

@test "KP-09 T22 sbx-keep gets mode 0700, also when it had another one" {
  (umask 0; "$SCRIPT" keep .copilot >/dev/null 2>&1)
  [ "$(stat -c %a "$KEEP")" = 700 ]
  chmod 0755 "$KEEP"
  keep_ok .copilot
  [ "$(stat -c %a "$KEEP")" = 700 ]
}

# --- the copy (KP-10, KP-11) ---

@test "KP-10 the target of podman cp is absolute and in the staging folder" {
  mkdir "$AHOME/a b:c"
  keep_ok 'a b:c'
  log_has "podman cp demo.agent:/home/vscode/a b:c $KEEP/\.partial\.[A-Za-z0-9]*/home/vscode/a b:c\$"
  [ -d "$KEEP/$COPY/home/vscode/a b:c" ]
}

@test "KP-10 a symlink as the path gives its content, one in a folder stays a symlink" {
  ln -s .copilot "$AHOME/link"
  ln -s /etc/shadow "$AHOME/.copilot/abs"
  keep_ok link
  [ ! -L "$KEEP/$COPY/home/vscode/link" ]
  [ "$(cat "$KEEP/$COPY/home/vscode/link/session")" = session ]
  [ "$(readlink "$KEEP/$COPY/home/vscode/link/abs")" = /etc/shadow ]
}

CP_HINT='check the path, also the target of a symlink; files in /tmp of a stopped container are gone'

@test "KP-10 names with glob characters are copied, and only the named one" {
  local n
  for n in '[id]' i 'q?z' qaz 'b\s' 'sp [1]'; do
    mkdir -p "$AHOME/$n"
    echo "$n" >"$AHOME/$n/f"
  done
  keep_ok '[id]' 'q?z' 'b\s' 'sp [1]'
  for n in '[id]' 'q?z' 'b\s' 'sp [1]'; do
    [ "$(cat "$KEEP/$COPY/home/vscode/$n/f")" = "$n" ]
  done
  [ ! -e "$KEEP/$COPY/home/vscode/i" ]
  [ ! -e "$KEEP/$COPY/home/vscode/qaz" ]
}

@test "KP-05 a path with '*' is refused, as podman cannot copy it" {
  sbx keep 'a*b'
  assert_error_hint "podman cannot copy a path with '*': /home/vscode/a*b" 'name the folder above it'
  nothing_left
}

@test "KP-10 /tmp of a stopped proxy or broker is refused, as its files are gone" {
  broker_fixture
  local s
  for s in proxy broker; do
    mkdir -p "$STUB_ROOTFS/demo.$s/tmp/x"
    STUB_CTR_RUNNING=false sbx keep --service "$s" /tmp
    assert_error_hint "demo.$s is not running, so its files in /tmp are gone" 'start it, and copy the files while it runs'
    STUB_CTR_RUNNING=false sbx keep --service "$s" /tmp/x
    assert_error_hint "demo.$s is not running, so its files in /tmp are gone" 'start it, and copy the files while it runs'
    nothing_left
  done
  mkdir -p "$STUB_ROOTFS/demo.agent/tmp/x"
  keep_ok /tmp/x
}

@test "KP-10 E10 T21 a copy that is missing, a symlink, or no file or folder is an error" {
  STUB_CP_EMPTY=1 sbx keep .copilot
  assert_error_hint 'cannot copy /home/vscode/.copilot from demo.agent' "$CP_HINT"
  nothing_left
  STUB_CP_LINK=/etc sbx keep .copilot
  assert_error_hint 'cannot copy /home/vscode/.copilot from demo.agent' "$CP_HINT"
  nothing_left
  mkfifo "$AHOME/pipe"
  sbx keep pipe
  assert_error_hint 'cannot copy /home/vscode/pipe from demo.agent' "$CP_HINT"
  nothing_left
}

@test "KP-10 E10 a missing path is an error, with the message of podman above it" {
  sbx keep .nope
  [ "$status" -eq 1 ]
  hint_after 'cannot copy /home/vscode/.nope from demo.agent' "$CP_HINT"
  [ -z "$output" ]
  nothing_left
}

@test "KP-11 T6 a copy that fails halfway leaves nothing, also on the second path" {
  local n
  for n in 1 2; do
    rm -f "$STUB_LOG.ctr/cp.n"
    STUB_CP_FAIL=$n sbx keep .copilot .config/foo
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    nothing_left
  done
}

@test "KP-11 T7 the cleanup removes folders of the modes 0000, 0500, and 0600" {
  local m
  for m in 0000 0500 0600; do
    rm -f "$STUB_LOG.ctr/cp.n"
    STUB_CP_MODE=$m STUB_CP_FAIL=2 sbx keep .copilot .config/foo
    [ "$status" -eq 1 ]
    nothing_left || { echo "mode $m" >&2; return 1; }
    lacks_line_re warning "$stderr"
  done
}

@test "KP-11 T9 INT or TERM during the copy leaves no staging folder and no lock" {
  local sig
  for sig in INT TERM; do
    start_held cp keep .copilot .config/foo
    [[ $(entries "$KEEP") == .partial.* ]]
    signal_held "$sig"
    wait_held
    case $sig in INT) [ "$HELD_STATUS" -eq 130 ] ;; TERM) [ "$HELD_STATUS" -eq 143 ] ;; esac ||
      { echo "$sig: status $HELD_STATUS: $(cat "$HELD_OUT")" >&2; return 1; }
    nothing_left
  done
}

@test "KP-11 T9 a second signal does not stop the cleanup" {
  local sig i real
  real=$(command -v chmod)
  # chmod of the staging folder is slow, so the second signal hits the cleanup
  printf '#!/usr/bin/env bash\ncase "$*" in *.partial.*) : >%q; command -p sleep 1 ;; esac\nexec %q "$@"\n' \
    "$TMP/cleaning" "$real" >"$TMP/stubs/chmod"
  "$real" +x "$TMP/stubs/chmod"
  for sig in INT TERM; do
    rm -f "$TMP/cleaning"
    start_held cp keep .copilot
    signal_held INT
    for ((i = 0; i < 200; i++)); do
      [ ! -e "$TMP/cleaning" ] || break
      command -p sleep 0.05
    done
    [ -e "$TMP/cleaning" ]
    signal_held "$sig"
    wait_held
    [ "$HELD_STATUS" -eq 130 ] || { echo "$sig: $HELD_STATUS" >&2; return 1; }
    nothing_left
  done
}

@test "KP-11 a cleanup that fails warns with the leftover path and releases the lock" {
  local real d
  real=$(command -v rm)
  printf '#!/usr/bin/env bash\ncase "$*" in *.partial.*) exit 1 ;; esac\nexec %q "$@"\n' "$real" >"$TMP/stubs/rm"
  chmod +x "$TMP/stubs/rm"
  STUB_CP_FAIL=1 sbx keep .copilot
  [ "$status" -eq 1 ]
  d=$(entries "$KEEP")
  [[ $d == .partial.* ]]
  warned "cannot remove $KEEP/${d% }" 'remove it by hand; the next keep also tries it'
  no_lock
}

@test "KP-11 T24 a leftover staging folder is removed by the next keep" {
  mkdir -p "$KEEP/.partial.abc/home" "$TMP/outside"
  chmod 0500 "$TMP/outside"
  ln -s "$TMP/outside" "$KEEP/.partial.link"
  keep_ok .copilot
  [ "$(entries "$KEEP")" = "$COPY " ]
  [ "$(stat -c %a "$TMP/outside")" = 500 ]
}

# --- output (KP-12) ---

@test "KP-12 one status line per path in the given order" {
  fix_time
  keep_ok /opt/tool .local/share/foo .copilot
  [ "$(grep Copied <<<"$output")" = "/opt/tool Copied sbx-keep/$COPY/opt/tool
.local/share/foo Copied sbx-keep/$COPY/home/vscode/.local/share/foo
.copilot Copied sbx-keep/$COPY/home/vscode/.copilot" ]
  [ -z "$stderr" ]
}

@test "KP-12 the tty form lines up and tells about cut cells once" {
  keep_ok --console tty /opt/tool .copilot
  assert_tty_columns
  max_columns 120
}

@test "KP-12 T10 a running container warns, a stopped one does not" {
  keep_ok .copilot
  [ -z "$stderr" ]
  export STUB_CTR_RUNNING=true
  keep_ok .copilot
  warned 'demo.agent is running; files that changed during the copy can be inconsistent' \
    "for a consistent copy, run '$RUN_HINT stop', then the same command again"
  keep_ok --service proxy /tmp/log
  warned 'demo.proxy is running; files that changed during the copy can be inconsistent' \
    'do not stop the container for a copy of /tmp; stopping deletes its files'
  lacks_line_re "$RUN_HINT stop" "$stderr"
  broker_fixture
  keep_ok --service broker /tmp/broker
  warned 'demo.broker is running; files that changed during the copy can be inconsistent' \
    'do not stop the container for a copy of /tmp; stopping deletes its files'
  warned 'the copy can hold a live GitHub token' 'delete it when you no longer need it'
}

# --- next steps (KP-13) ---

@test "KP-13 the next steps, word for word" {
  fix_time
  keep_ok .copilot .config/foo /opt/tool
  local c=sbx-keep/agent.20261226-143000/home/vscode
  assert_file_is <(printf '%s\n' "$output") <<WANT
.copilot Copied $c/.copilot
.config/foo Copied $c/.config/foo
/opt/tool Copied sbx-keep/agent.20261226-143000/opt/tool

Next steps:
  # to mount the copies, copy them to mnt-home/:
  cp -a $c/.copilot mnt-home/.copilot
  mkdir -p mnt-home/.config
  cp -a $c/.config/foo mnt-home/.config/foo
  sbxctr.sh shadow compose.mounts.yaml
  # add these lines to sbx-local/compose.mounts.yaml:
  #   - "../mnt-home/.config/foo:/home/vscode/.config/foo"
  sbxctr.sh config mounts
  sbxctr.sh up
WANT
}

@test "KP-13 a cd line comes first outside the project root" {
  cd "$WS/demo"
  keep_ok .copilot
  [ "$(next_steps | head -n 1)" = "  cd $DEMO" ]
}

@test "KP-13 T23 no next steps outside the agent's home, and none for other services" {
  keep_ok /opt/tool
  lacks_line_re 'Next steps'
  STUB_CTR_RUNNING=true keep_ok --service proxy /tmp/log
  lacks_line_re 'Next steps'
  mkdir -p "$STUB_ROOTFS/demo.proxy/home/vscode/x"
  keep_ok --service proxy /home/vscode/x
  lacks_line_re 'Next steps'
}

@test "KP-13 a forced path gets no steps, others of the same run do" {
  keep_ok --force .config .copilot
  lacks_line_re 'mnt-home/\.config' "$(next_steps)"
  next_steps | grep -q 'cp -a .* mnt-home/\.copilot$'
}

@test "KP-13 one mkdir per missing parent, none for one that exists" {
  mkdir -p "$DEMO/mnt-home/.config" "$AHOME/.local/share/bar"
  keep_ok .config/foo .local/share/foo .local/share/bar
  [ "$(next_steps | grep mkdir)" = '  mkdir -p mnt-home/.local/share' ]
}

@test "KP-13 shadow comes only when the mounts file is missing, config mounts only for one component" {
  keep_ok .copilot
  lacks_line_re 'shadow|add these lines' "$(next_steps)"
  next_steps | grep -qx '  sbxctr.sh config mounts'
  keep_ok .config/foo
  next_steps | grep -qx '  sbxctr.sh shadow compose.mounts.yaml'
  lacks_line_re 'config mounts' "$(next_steps)"
  [ "$(next_steps | tail -n 1)" = '  sbxctr.sh up' ]
  write_mounts_file .claude
  keep_ok .config/foo
  lacks_line_re shadow "$(next_steps)"
}

@test "KP-13 T23 no cp for an entry that exists or has a symlink above it in mnt-home/" {
  mkdir "$DEMO/mnt-home/.copilot"
  ln -s "$TMP/victim" "$DEMO/mnt-home/note.txt"
  ln -s "$TMP" "$DEMO/mnt-home/.config"
  mkdir "$DEMO/mnt-home/.local"
  echo x >"$DEMO/mnt-home/.local/share"
  keep_ok .copilot note.txt .config/foo .local/share/foo
  lacks_line_re '^ *(#.*)?(cp|mkdir) ' "$(next_steps)"
  local p
  for p in .copilot note.txt .config .local/share; do
    next_steps | grep -q "^  # mnt-home/$(ere "$p") [a-z ]*; move it away first" ||
      { echo "$p: $output" >&2; return 1; }
  done
}

@test "KP-13 a symlinked mnt-home itself gets no cp" {
  rmdir "$DEMO/mnt-home"
  mkdir "$TMP/home2"
  ln -s "$TMP/home2" "$DEMO/mnt-home"
  keep_ok .copilot
  lacks_line_re ' cp ' "$(next_steps)"
  next_steps | grep -q '^  # mnt-home is a symlink; move it away first'
}

@test "KP-13 a name that a mount line cannot hold gets a comment instead" {
  local n
  for n in 'a:b' 'a"b' 'a\b' 'a$b' '.config/a:b'; do
    mkdir -p "$AHOME/$n"
    keep_ok "$n"
    next_steps | grep -q "^  # .* a mount line cannot hold" || { echo "$n: $output" >&2; return 1; }
    lacks_line_re '^  [^#]' "$(next_steps)" || { echo "name $n" >&2; return 1; }
  done
}

@test "KP-13 names are quoted, so that the lines can be pasted" {
  mkdir "$AHOME/a b; touch x"
  keep_ok 'a b; touch x'
  eval "$(next_steps | grep 'cp -a')"
  [ -d "$DEMO/mnt-home/a b; touch x" ]
  [ ! -e "$DEMO/x" ]
}

@test "KP-13 T23 running the steps gives the right mounts" {
  local steps
  keep_ok .copilot .config/foo .local/share/foo
  steps=$(next_steps)
  # the comments with mount lines are what the user adds by hand
  {
    grep -E '^  (mkdir|cp) ' <<<"$steps"
    grep -E '^  sbxctr\.sh shadow ' <<<"$steps"
    echo 'echo "$LINES_BY_HAND" >>sbx-local/compose.mounts.yaml'
    grep -E '^  sbxctr\.sh config mounts$' <<<"$steps"
  } >"$TMP/steps.sh"
  LINES_BY_HAND=$(sed -n 's/^  #   - /      - /p' <<<"$steps") PATH=$TMP/bin:$PATH \
    bash -e "$TMP/steps.sh"
  [ "$(grep -v '^ *#' "$MOUNTS_FILE" | grep mnt-home | LC_ALL=C sort)" = \
    "$(for p in .config/foo .copilot .local/share/foo; do entry "$p"; done | LC_ALL=C sort)" ] ||
    { cat "$MOUNTS_FILE" >&2; return 1; }
  [ "$(cat mnt-home/.local/share/foo/data)" = share ]
  sbx config validate
  lacks_line_re 'mnt-home.* Error'
}

# --- no other effect (KP-14) ---

@test "KP-14 T11 the engine gets only ps, inspect, and cp" {
  STUB_CTR_RUNNING=true keep_ok .copilot .config/foo
  no_compose_call
  [ "$(grep '^podman ' "$STUB_LOG" | cut -d' ' -f2 | sort -u | tr '\n' ' ')" = 'cp inspect ps ' ]
}

@test "KP-14 T17 mnt-home/ and the mounts file stay byte for byte the same" {
  mkdir "$DEMO/mnt-home/.copilot"
  echo mine >"$DEMO/mnt-home/.copilot/session"
  write_mounts_file .copilot
  local before
  before=$(tree_sum "$DEMO")
  keep_ok .copilot .config/foo
  chmod -R u+rwx "$KEEP"
  rm -rf "$KEEP"
  [ "$(tree_sum "$DEMO")" = "$before" ]
}
