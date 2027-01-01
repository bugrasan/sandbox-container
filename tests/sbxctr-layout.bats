#!/usr/bin/env bats
# Tests of sbxctr.sh: init, workspaces, mounts, config validate, doctor, help,
# completion, and hints. Rule IDs come from docs/spec-layout-v2.md (LY, WS,
# CM, HN), docs/spec-cli.md (V7), and docs/spec-toml-config.md (S13); no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2153,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
}

teardown() {
  teardown_fixture
}

# Fails unless folder $1 holds the LY-01 layout of a fresh project; $2 is
# the name of a repo folder that must exist in mnt-workspaces/ (optional)
assert_layout() {
  local d=$1
  [ "$(entries "$d")" = ".hidden mnt-home mnt-workspaces sbx-local sbxctr.toml " ] ||
    { echo "entries: $(entries "$d")" >&2; return 1; }
  [ "$(cat "$d/.hidden")" = $'mnt-home\nsbx-keep\nsbx-local' ]
  [ -d "$d/mnt-home" ]
  [ -d "$d/mnt-workspaces/worktrees" ]
  [ -z "${2-}" ] || [ -d "$d/mnt-workspaces/$2/.git" ]
  [ -d "$d/sbx-local" ]
}

# Stub $1 that prints $2 for --version and logs any other call
stub_tool() {
  printf '#!/usr/bin/env bash\nif [ "${1-}" = --version ]; then echo %q; exit 0; fi\necho "%s $*" >>"$STUB_LOG"\n' "$2" "$1" >"$TMP/stubs/$1"
  chmod +x "$TMP/stubs/$1"
}

# Option help line as H-08 lays it out: description starts in column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
}

# A copy of the script named sbxctr, so help text compares verbatim
script_as_sbxctr() {
  cp "$SCRIPT" "$TMP/bin/sbxctr"
  SBXCTR=$TMP/bin/sbxctr
}

# Writes the bash completion code of the script to $TMP/comp.bash
gen_completion() {
  "$SCRIPT" completion bash >"$TMP/comp.bash"
}

# Prints the sorted COMPREPLY of _sbxctr for the words $@ (the command name
# first, the word being completed last), run from $DEMO without PATH
bash_complete() {
  (cd "$DEMO" && bash --norc --noprofile -c '
    source "$1" || exit 99
    shift
    COMP_WORDS=("$@")
    COMP_CWORD=$(($# - 1))
    COMP_LINE="$*"
    COMP_POINT=${#COMP_LINE}
    PATH=/nonexistent
    _sbxctr || echo "_sbxctr returned $?"
    ((${#COMPREPLY[@]} == 0)) || printf "%s\n" "${COMPREPLY[@]}"
  ' _ "$TMP/comp.bash" "$@" 2>&1) | LC_ALL=C sort | tr '\n' ' '
}

# Sorted words, on one line as bash_complete prints them
words() {
  printf '%s\n' "$@" | LC_ALL=C sort | tr '\n' ' '
}

# True when the host Git is $1 or later
git_at_least() {
  local v
  v=$(git --version | grep -Eo '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
  [ "$(printf '%s\n%s\n' "$1" "$v" | sort -V | head -n 1)" = "$1" ]
}

# --- init (V7-14, AC1) ---

@test "V7-14 AC1 LY-01 init --here creates the layout" {
  init_fixture
  mkdir -p "$TMP/w/proj"
  cd "$TMP/w/proj"
  run --separate-stderr "$SCRIPT" init --here --repo "$REPO" </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_layout "$TMP/w/proj" project
}

@test "AC1 IM-02 IN-A1 a new project starts with the locked published images" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local img repo
  for img in agent proxy; do
    repo=ghcr.io/bugrasan/sbx-$img
    [ "$(created_image $img)" = "$repo@$(stub_digest "$repo:2")" ] ||
      { echo "$img: $(created_image $img)" >&2; return 1; }
  done
}

@test "V7-14 AD-69 O71 init --repo clones into mnt-workspaces/<repo> and sets no relative worktrees" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/mnt-workspaces/project/README" ]
  run git -C "$PROJ/mnt-workspaces/project" config --bool worktree.useRelativePaths
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ ! -e "$PROJ/mnt-workspaces/demo" ]
}

@test "V7-14 WS-04 init --no-relative-worktrees writes relative_worktrees = off under [project]" {
  init_fixture
  run_init --name demo --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sed -n '/^\[project\]$/,/^\[agent\]$/p' "$PROJ/sbxctr.toml" >"$TMP/project"
  file_has_line "$TMP/project" 'relative_worktrees = "off"'
  run git -C "$PROJ/mnt-workspaces/project" config --bool worktree.useRelativePaths
  [ -z "$output" ]
}

@test "V7-14 AD-77 init --here: label lines, status lines, and one block of next steps" {
  local d=$TMP/w/proj n
  mkdir -p "$d"
  cd "$d"
  # a current Git, so no Outdated line comes between labels and steps
  fake_git_version 2.56.1
  run --separate-stderr "$SCRIPT" init --here </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "Project folder: $d" ]
  [ "${lines[1]}" = "Project name:   proj" ]
  [[ $output != *"relative worktrees:"* ]]
  [[ $output != *useRelativePaths* ]]
  [[ $output != *"Clone the repo later"* ]]
  [[ $output != *"Result:"* ]]
  [[ $output != *"Git on this machine"* ]]
  # one status line per step, in step order (V7-14)
  assert_status_order "mnt-home/ Created" "mnt-workspaces/worktrees/ Created" \
    "sbx-local/ Created" ".hidden Created" \
    "mnt-workspaces/ Skipped no --repo" "sbxctr.toml Created" \
    "sbx-local/IMAGES.lock Created"
  [ "${lines[2]}" = "mnt-home/ Created" ]
  file_has_line "$d/sbxctr.toml" '#working_dir = "/workspaces/<repo>"'
  output_has_line "Next steps:"
  # OUT-06: the current folder is the project folder, so no cd line
  n=${#lines[@]}
  [ "${lines[n - 3]}" = "  # put home mount sources in mnt-home/, then:" ]
  [ "${lines[n - 2]}" = "  $RUN_HINT config mounts" ]
  [ "${lines[n - 1]}" = "  $RUN_HINT up" ]
  lacks_line_re '^  cd '
  assert_layout "$d"
}

@test "V7-14 AD-77 the status lines keep the step order and are plain without a terminal" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output != *$'\e'* ]]
  assert_status_order "mnt-home/ Created" "mnt-workspaces/worktrees/ Created" \
    "sbx-local/ Created" ".hidden Created" \
    "mnt-workspaces/project/ Cloning $REPO" "mnt-workspaces/project/ Cloned $REPO" \
    "sbxctr.toml Created" "sbx-local/IMAGES.lock Created"
  lacks_line_re '^ ?(✔|✘|!|-|…) '
}

@test "V7-14 OUT-01 the done glyph is green and the error glyph red on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script not installed"
  init_fixture
  local cmd
  printf -v cmd 'cd %q && env -u NO_COLOR STUB_RESOLVE_ERR=nope %q init --name demo --repo %q </dev/null 2>/dev/null' \
    "$TMP" "$SCRIPT" "$REPO"
  run run_in_tty "$cmd"
  [ "$status" -eq 1 ]
  [[ $output =~ $'\e'\[32m\ ?✔ ]] || { echo "$output" >&2; return 1; }
  [[ $output =~ $'\e'\[31m\ ?✘ ]]
  [[ $output != *"[ok]"* && $output != *"[fail]"* ]]
}

@test "V7-14 init without --here names the repo in its working lines" {
  init_fixture
  fake_git_version 2.56.1
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Project folder: $PROJ" ]
  [ "${lines[1]}" = "Project name:   demo" ]
  [ "${lines[2]}" = "mnt-home/ Created" ]
  output_has_line "mnt-workspaces/project/ Cloning $REPO"
  output_has_status "mnt-workspaces/project/ Cloned $REPO"
}

@test "V7-14 init --here: an item that is not a folder dies before any change" {
  local d=$TMP/w/bad item
  for item in mnt-home mnt-workspaces/worktrees sbx-local; do
    rm -rf "$d"
    mkdir -p "$d/mnt-workspaces"
    : >"$d/$item"
    cd "$d"
    run --separate-stderr "$SCRIPT" init --here </dev/null
    assert_runtime_error "$d/$item exists and is not a folder" ||
      { echo "item: $item" >&2; return 1; }
    [ ! -e "$d/sbxctr.toml" ]
    [ ! -e "$d/.hidden" ]
  done
}

# --- containers of another folder (CM-11) ---

# Every command that acts on containers; ps only lists them
readonly CONTAINER_CMDS=(up start stop down proxy-restart
  'exec true')

# The lookup of CM-11 for the project demo; the format string is the one that
# podman accepts ('{{index .Labels ...}}' fails)
readonly PS_CALL='podman ps -a --filter=label=sbxctr.project=demo --format={{.Label "sbxctr.root"}}'

# Fails if the log shows a call that acts on containers
no_container_action() {
  no_change || return 1
  if grep '^podman ' "$STUB_LOG" | grep -Fvx -- "$PS_CALL" >&2; then return 1; fi
}

@test "CM-11 every command stops when another existing folder started the containers" {
  local c
  mkdir -p "$TMP/other"
  export STUB_PS_DIRS=$TMP/other
  for c in "${CONTAINER_CMDS[@]}"; do
    : >"$STUB_LOG"
    # shellcheck disable=SC2086 # words of a command
    sbx $c
    assert_error_hint "the name 'demo' is in use by $TMP/other" \
      "set another [project] name in $DEMO/sbxctr.toml" || { echo "command: $c" >&2; return 1; }
    no_container_action || { echo "command: $c" >&2; return 1; }
    [ "$(grep -Fxc -- "$PS_CALL" "$STUB_LOG")" -eq 1 ] || { echo "command: $c" >&2; return 1; }
  done
  [ ! -e "$LOCAL/.lifecycle.lock" ]
}

@test "CM-11 a failing lookup stops every command" {
  local c
  export STUB_FAIL=ps
  for c in "${CONTAINER_CMDS[@]}"; do
    : >"$STUB_LOG"
    # shellcheck disable=SC2086 # words of a command
    sbx $c
    assert_runtime_error "cannot list the containers of 'demo': stub: ps failed" ||
      { echo "command: $c" >&2; return 1; }
    no_container_action || { echo "command: $c" >&2; return 1; }
  done
}

@test "CM-11 containers of this folder or of a folder that is gone let up continue" {
  local d
  ln -s "$DEMO" "$TMP/link"
  for d in "$DEMO" "$TMP/gone" "$TMP/link" "$TMP/gone"$'\n\n'"$DEMO"; do
    sbx down
    : >"$STUB_LOG"
    STUB_PS_DIRS=$d sbx up
    [ "$status" -eq 0 ] || { printf '%s\n' "$d" "$stderr" >&2; return 1; }
    log_has 'podman create' || return 1
  done
}

@test "CM-11 one container of another existing folder is enough to stop" {
  mkdir -p "$TMP/other"
  export STUB_PS_DIRS=$DEMO$'\n'$TMP/gone$'\n'$TMP/other
  sbx down
  assert_error_hint "the name 'demo' is in use by $TMP/other" \
    "set another [project] name in $DEMO/sbxctr.toml"
  no_container_action
}

@test "CM-11 ps, update, and config validate do not check the containers" {
  mkdir -p "$TMP/other"
  export STUB_PS_DIRS=$TMP/other
  local c
  for c in ps "update --yes" 'config validate'; do
    # shellcheck disable=SC2086 # words of a command
    sbx $c
    [ "$status" -eq 0 ] || { printf '%s\n' "$c" "$stderr" >&2; return 1; }
  done
  log_lacks 'podman ps .*sbxctr.root'
}

@test "CM-11 MAC-06 on macOS a stopped podman machine is named before the lookup" {
  export STUB_UNAME=Darwin STUB_MACHINE_STATE=stopped STUB_PS_RC=125
  sbx down
  [ "$status" -eq 1 ]
  [[ $stderr == "sbxctr.sh: error: podman machine is not running"* ]] || { echo "$stderr" >&2; return 1; }
}

# --- update (CM-05) ---

# --- resolution (RS) ---

# --- workspaces (WS) ---

@test "RS-07 WS-02 without working_dir up sets none, and no repo folder is needed" {
  rm -rf "$WS/demo"
  local c
  for c in up start ps; do
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
    [ -z "$(created_opt agent workdir)" ] || return 1
  done
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "WS-02 the key [agent] working_dir sets the folder of the agent" {
  mkdir -p "$WS/other/src"
  set_key agent working_dir /workspaces/other/src
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent workdir)" = /workspaces/other/src ]
}

@test "WS-02 a worktree folder is a valid working_dir" {
  mkdir -p "$WS/worktrees/demo/feat"
  set_key agent working_dir /workspaces/worktrees/demo/feat
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent workdir)" = /workspaces/worktrees/demo/feat ]
}

@test "S13 WS-02 env SBXCTR_AGENT_WORKING_DIR beats the project file" {
  mkdir -p "$WS/other"
  set_key agent working_dir /workspaces/nope
  SBXCTR_AGENT_WORKING_DIR=/workspaces/other sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent workdir)" = /workspaces/other ]
}

@test "WS-02 an invalid working_dir dies before any change" {
  local v
  for v in workspaces/demo /workspaces /workspaces/ /workspaces/demo/ /home/vscode \
    /workspaces/demo/../x /workspaces/./demo /workspaces//demo /workspacesx/demo; do
    set_key agent working_dir "$v"
    sbx up
    assert_error_hint "[agent] working_dir '$v' is invalid" 'use /workspaces/<repo>[/<path>]' ||
      { echo "value: $v" >&2; return 1; }
  done
  no_change
}

@test "WS-02 down, stop, and ps ignore working_dir, also an invalid one" {
  local c
  set_key agent working_dir Bad
  for c in down stop ps; do
    : >"$STUB_LOG"
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
  done
}

@test "WS-02 an invalid working_dir still stops start and up" {
  local c
  set_key agent working_dir Bad
  for c in start up; do
    sbx "$c"
    assert_error_hint "[agent] working_dir 'Bad' is invalid" 'use /workspaces/<repo>[/<path>]' ||
      { echo "command: $c" >&2; return 1; }
  done
  no_change
}

@test "WS-02 up needs the host folder of working_dir" {
  rm -rf "$WS/demo"
  set_key agent working_dir /workspaces/demo
  sbx up
  assert_error_hint "mnt-workspaces/demo missing" \
    "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  no_change
}

@test "WS-02 start needs the host folder of working_dir" {
  set_key agent working_dir /workspaces/other/sub
  sbx start
  assert_error_hint "mnt-workspaces/other/sub missing" \
    "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  log_lacks 'podman start'
}

@test "WS-02 CM-09 config validate reports a missing working_dir folder" {
  rm -rf "$WS/demo"
  set_key agent working_dir /workspaces/demo
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "mnt-workspaces/demo missing" \
    "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  no_hint
}

@test "WS-02 S13 working_dir in config.toml warns as a project setting and is skipped" {
  write_conf '[agent]' 'working_dir = "/workspaces/nope"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$CONF:2: 'working_dir' is a project setting" \
    "put it in the sbxctr.toml of the project"
  [ -z "$(created_opt agent workdir)" ]
}

# --- WS-08: the git identity of the agent (AD-79) ---

# The agent git config calls of WS-08 in the stub log, without the prefix
# "podman exec demo.agent git config --global "
identity_calls() {
  stub_log | sed -n 's/^podman exec demo.agent git config --global //p'
}

# The global git identity of the host (HOME is the test's): $1 and $2
host_identity() {
  git config --global user.name "$1"
  git config --global user.email "$2"
}

# Fails unless the identity calls of the last run are the lines $@
assert_identity_calls() {
  diff -u <(printf '%s' "${@/%/$'\n'}") <(identity_calls) >&2
}

NO_HOST_NAME="git user.name is not set in your global Git config; the agent gets none"
NO_HOST_EMAIL="git user.email is not set in your global Git config; the agent gets none"
HOST_NAME_FIX="run 'git config --global user.name \"<name>\"', then '$RUN_HINT up' again"
HOST_EMAIL_FIX="run 'git config --global user.email \"<email>\"', then '$RUN_HINT up' again"
NO_APP_NAME='git_author is app, but git_app_name is not set; the agent gets no user.name'
NO_APP_EMAIL='git_author is app, but git_app_email is not set; the agent gets no user.email'
APP_NAME_FIX="set git_app_name in [agent], then run '$RUN_HINT up' again"
APP_EMAIL_FIX="set git_app_email in [agent], then run '$RUN_HINT up' again"

@test "WS-08 the default none does not touch the agent's git config" {
  host_identity 'Host User' host@example.com
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(identity_calls)" ]
  [[ $output$stderr != *'git identity'* ]]
}

@test "WS-08 WS-05 host sets the global identity of the host, not that of a repo" {
  host_identity 'Host User' host@example.com
  # the repo demo has the identity Test User
  set_key agent working_dir /workspaces/demo
  set_key agent git_author host
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_identity_calls 'user.name Host User' 'user.email host@example.com'
  assert_order '^podman start demo.agent$' '^podman exec demo.agent git config --global user.name'
  output_has_status 'git identity Set host'
  lacks_line_re 'warning: ' "$stderr"
}

@test "WS-08 app sets git_app_name and git_app_email" {
  write_proj '[agent]' 'git_author = "app"' 'git_app_name = "bot[bot]"' \
    'git_app_email = "bot@example.com"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_identity_calls 'user.name bot[bot]' 'user.email bot@example.com'
  output_has_status 'git identity Set app'
}

@test "WS-08 RV-10 host without a value warns, removes it from the agent, and goes on" {
  set_key agent git_author host
  git config --global user.name 'Host User'
  # with --global, Git does not follow [include]
  git config --file "$HOME/inc" user.email inc@example.com
  git config --global include.path "$HOME/inc"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_HOST_EMAIL" "$HOST_EMAIL_FIX"
  [[ $stderr != *'user.name is not set'* ]]
  assert_identity_calls 'user.name Host User' '--unset-all user.email'
  output_has_status 'git identity Set host'
}

@test "WS-08 host without any value prints both warnings and no Set line" {
  set_key agent git_author host
  # 5 is the exit status of --unset-all for a value that is not set
  STUB_EXEC_RC=5 sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_HOST_NAME" "$HOST_NAME_FIX"
  warned "$NO_HOST_EMAIL" "$HOST_EMAIL_FIX"
  assert_identity_calls '--unset-all user.name' '--unset-all user.email'
  lacks_line_re 'could not (set|remove) ' "$stderr"
  [[ $output != *'git identity'* ]]
}

@test "WS-08 O96 app without git_app_name or git_app_email warns and goes on" {
  write_proj '[agent]' 'git_author = "app"' 'git_app_email = "bot@example.com"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_APP_NAME" "$APP_NAME_FIX"
  assert_identity_calls '--unset-all user.name' 'user.email bot@example.com'
  : >"$STUB_LOG"
  write_proj '[agent]' 'git_author = "app"' 'git_app_name = "bot"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_APP_EMAIL" "$APP_EMAIL_FIX"
  assert_identity_calls 'user.name bot' '--unset-all user.email'
}

@test "WS-08 a failing git config in the agent is a warning" {
  host_identity 'Host User' host@example.com
  set_key agent git_author host
  STUB_EXEC_RC=1 sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^sbxctr.sh: warning: could not set user.name in the agent' <<<"$stderr"
  grep -q '^sbxctr.sh: warning: could not set user.email in the agent' <<<"$stderr"
  [[ $output != *'git identity Set'* ]]
  # a failed removal too, unlike exit status 5
  git config --global --unset user.email
  STUB_EXEC_RC=1 sbx up
  [ "$status" -eq 0 ]
  grep -q '^sbxctr.sh: warning: could not remove user.email from the agent' <<<"$stderr"
}

@test "WS-08 a mounted git config is left alone" {
  host_identity 'Host User' host@example.com
  set_key agent git_author host
  local t
  for t in .gitconfig .config .config/git .config/git/config; do
    : >"$STUB_LOG"
    mkdir -p "$DEMO/mnt-home/$t"
    set_mounts "$t"
    sbx up
    [ "$status" -eq 0 ] || { echo "$t: $stderr" >&2; return 1; }
    output_has_status "git identity Skipped $DEMO/mnt-home/$t is mounted; set user.name and user.email there"
    [ -z "$(identity_calls)" ] || { echo "$t" >&2; return 1; }
    [[ $output != *'git identity Set'* ]]
  done
}

@test "WS-08 a mount elsewhere in .config is no git config" {
  host_identity 'Host User' host@example.com
  set_key agent git_author host
  mkdir -p "$DEMO/mnt-home/.config/gh" "$DEMO/mnt-home/.gitconfig.d"
  set_mounts .config/gh .gitconfig.d
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'git identity Set host'
}

@test "WS-08 none prints nothing about a mounted git config" {
  : >"$DEMO/mnt-home/.gitconfig"
  set_mounts .gitconfig
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output$stderr != *'git identity'* ]]
}

@test "WS-08 an invalid git_author stops up before any change, but not start or stop" {
  sbx up
  : >"$STUB_LOG"
  set_key agent git_author bot
  sbx up
  assert_error_hint "[agent] git_author is 'bot'" 'use "none", "host", or "app"'
  no_change
  local c
  for c in start stop; do
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
  done
}

@test "WS-08 CM-09 config validate reports an invalid git_author as one error" {
  set_key agent git_author bot
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_status "settings Error [agent] git_author is 'bot'" \
    "use \"none\", \"host\", or \"app\""
  [ "$(error_count)" -eq 1 ]
}

@test "WS-08 CM-09 config validate warns about missing values of host and app" {
  set_key agent git_author host
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status "git identity Warning $NO_HOST_NAME" "$HOST_NAME_FIX"
  output_has_status "git identity Warning $NO_HOST_EMAIL" "$HOST_EMAIL_FIX"
  [ -z "$stderr" ]
  set_key agent git_author app
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status "git identity Warning $NO_APP_NAME" "$APP_NAME_FIX"
  output_has_status "git identity Warning $NO_APP_EMAIL" "$APP_EMAIL_FIX"
  [ -z "$(identity_calls)" ]
}

@test "WS-08 CM-09 config validate has no identity line for none, a full identity, or a mounted git config" {
  sbx config validate
  [ "$status" -eq 0 ]
  [[ $output != *'git identity'* ]]
  set_key agent git_author host
  : >"$DEMO/mnt-home/.gitconfig"
  set_mounts .gitconfig
  sbx config validate
  [ "$status" -eq 0 ]
  [[ $output != *'git identity'* ]]
  set_mounts
  host_identity 'Host User' host@example.com
  sbx config validate
  [ "$status" -eq 0 ]
  [[ $output != *'git identity'* ]]
}

# The agent git config calls of WS-04 in the stub log
relpath_calls() {
  stub_log | grep -E '^podman exec demo.agent git -C /workspaces/[^ ]+ config worktree\.useRelativePaths true$' || true
}

@test "WS-04 AD-69 up sets relative worktrees in the agent for each repo without them" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  make_workspace_repo "$WS/fine" https://example.com/fine.git t t@t
  make_workspace_repo "$WS/later" https://example.com/later.git t t@t
  git -C "$WS/later" config worktree.useRelativePaths false
  mkdir "$WS/notes"
  git init -q "$WS/worktrees"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(relpath_calls)" = "podman exec demo.agent git -C /workspaces/demo config worktree.useRelativePaths true
podman exec demo.agent git -C /workspaces/later config worktree.useRelativePaths true" ] ||
    { stub_log >&2; return 1; }
  assert_order '^podman start demo.agent' '^podman exec demo.agent git -C /workspaces/demo config'
  # OUT-10 WS-04: one status line per repo on stdout
  output_has_line "mnt-workspaces/demo/ Set worktree.useRelativePaths"
  output_has_line "mnt-workspaces/later/ Set worktree.useRelativePaths"
  [[ $output$stderr != *"sbxctr.sh: set worktree"* ]]
  [[ $output$stderr != *mnt-workspaces/fine* ]]
}

@test "WS-04 BUG-19 a repo whose name starts with a dot gets relative worktrees too" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  local r
  for r in .github ..x; do
    make_workspace_repo "$WS/$r" https://example.com/x.git t t@t
    git -C "$WS/$r" config --unset worktree.useRelativePaths
  done
  # neither mnt-workspaces/ itself (.) nor the project (..) is such a repo
  git init -q "$WS"
  git init -q "$DEMO"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status "mnt-workspaces/.github/ Missing worktree.useRelativePaths is not true" \
    "run '$RUN_HINT up', which sets it"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(relpath_calls | LC_ALL=C sort)" = "podman exec demo.agent git -C /workspaces/..x config worktree.useRelativePaths true
podman exec demo.agent git -C /workspaces/.github config worktree.useRelativePaths true" ] ||
    { stub_log >&2; return 1; }
}

@test "WS-04 relative_worktrees = off sets nothing" {
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  set_key project relative_worktrees off
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(relpath_calls)" ]
}

@test "WS-04 S13 env SBXCTR_RELATIVE_WORKTREES=off sets nothing" {
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  SBXCTR_RELATIVE_WORKTREES=off sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(relpath_calls)" ]
}

@test "WS-04 with a host Git older than 2.48 up sets nothing and warns once" {
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  make_workspace_repo "$WS/two" https://example.com/two.git t t@t
  git -C "$WS/two" config --unset worktree.useRelativePaths
  fake_git_version 2.43.0
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(relpath_calls)" ]
  local err=$stderr
  run grep -c "^sbxctr.sh: warning: host git 2.43.0 is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container$" <<<"$err"
  [ "$output" = 1 ]
  [[ $err == *"install Git 2.48 or later on the host"* ]]
}

@test "WS-04 a failed git config in the agent is a warning, not an error" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  mkdir -p "$TMP/wrap"
  printf '#!/usr/bin/env bash\ncase "$*" in *"config worktree.useRelativePaths true") echo "$*" >>%q; exit 1 ;; esac\nexec %q "$@"\n' \
    "$STUB_LOG" "$TMP/stubs/podman" >"$TMP/wrap/podman"
  chmod +x "$TMP/wrap/podman"
  PATH=$TMP/wrap:$PATH sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "could not set worktree.useRelativePaths in mnt-workspaces/demo; worktrees will not resolve in the container" \
    "run 'git -C $WS/demo config worktree.useRelativePaths true'"
}

@test "WS-04 the agent can name a repo, so the hint to paste quotes the name" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  make_workspace_repo "$WS/x;id" https://example.com/x.git t t@t
  git -C "$WS/x;id" config --unset worktree.useRelativePaths
  mkdir -p "$TMP/wrap"
  printf '#!/usr/bin/env bash\ncase "$*" in *"config worktree.useRelativePaths true") exit 1 ;; esac\nexec %q "$@"\n' \
    "$TMP/stubs/podman" >"$TMP/wrap/podman"
  chmod +x "$TMP/wrap/podman"
  PATH=$TMP/wrap:$PATH sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"run 'git -C $WS/x\\;id config worktree.useRelativePaths true'"* ]] || { echo "$stderr" >&2; return 1; }
}

@test "WS-04 the name of a repo cannot send escape sequences to the terminal" {
  local name=$'x\e]0;t\a'
  make_workspace_repo "$WS/$name" https://example.com/x.git t t@t
  git -C "$WS/$name" config --unset worktree.useRelativePaths
  sbx config validate
  [[ $output == *'mnt-workspaces/x?]0;t?/ '* ]] || { printf '%q\n' "$output" >&2; return 1; }
  [[ $output$stderr != *$'\e'* ]]
}

@test "WS-04 config validate warns when useRelativePaths is not true" {
  git -C "$WS/demo" config worktree.useRelativePaths false
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # CM-09, OUT-08: a warning status line (not Error) for the repo
  output_has_status 'mnt-workspaces/demo/ Missing worktree.useRelativePaths is not true' \
    "run '$RUN_HINT up', which sets it"
  [ "$(error_count)" -eq 0 ]
}

@test "WS-04 config validate is silent about it with relative_worktrees = off" {
  git -C "$WS/demo" config worktree.useRelativePaths false
  set_key project relative_worktrees off
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *useRelativePaths* ]]
}

@test "WS-04 S13.2 config validate reports a relative_worktrees value other than on or off" {
  local v
  for v in false no 0; do
    set_key project relative_worktrees "$v"
    sbx config validate
    [ "$status" -eq 1 ] || { echo "$v: status $status" >&2; return 1; }
    output_has_error "[project] relative_worktrees is '$v'" "use \"on\" or \"off\"" || return 1
  done
}

@test "WS-04 S13.2 up stops on an invalid relative_worktrees before any change" {
  local v
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  for v in false no 0; do
    : >"$STUB_LOG"
    set_key project relative_worktrees "$v"
    sbx up
    assert_error_hint "[project] relative_worktrees is '$v'" 'use "on" or "off"'
    no_change
  done
}

@test "WS-01 AC2 mnt-workspaces is one bind mount at /workspaces; a new repo needs no change" {
  sbx up
  [ "$status" -eq 0 ]
  [ "$(created_opt agent mount | grep -F "$WS")" = "type=bind,source=$WS,target=/workspaces" ]
  make_workspace_repo "$WS/newrepo" https://example.com/new.git t t@t
  : >"$STUB_LOG"
  sbx up
  [ "$status" -eq 0 ]
  no_change
}

@test "WS-03 AC3 a host worktree with relative paths resolves at another mount path" {
  git_at_least 2.48 || skip "worktree.useRelativePaths needs Git 2.48"
  git -C "$WS/demo" worktree add -q ../worktrees/demo/feat -b feat
  [ "$(cat "$WS/worktrees/demo/feat/.git")" = "gitdir: ../../../demo/.git/worktrees/feat" ]
  [ "$(cat "$WS/demo/.git/worktrees/feat/gitdir")" = "../../../../worktrees/demo/feat/.git" ]
  mkdir -p "$TMP/container"
  cp -a "$WS" "$TMP/container/workspaces"
  run git -C "$TMP/container/workspaces/worktrees/demo/feat" rev-parse --abbrev-ref HEAD
  [ "$status" -eq 0 ]
  [ "$output" = feat ]
  run git -C "$TMP/container/workspaces/worktrees/demo/feat" status --porcelain
  [ "$status" -eq 0 ]
  run git -C "$TMP/container/workspaces/demo" worktree list --porcelain
  [[ $output == *"worktree $TMP/container/workspaces/worktrees/demo/feat"* ]]
}

@test "WS-03 AC3 a worktree made at the container path resolves on the host" {
  git_at_least 2.48 || skip "worktree.useRelativePaths needs Git 2.48"
  mkdir -p "$TMP/container"
  cp -a "$WS" "$TMP/container/workspaces"
  git -C "$TMP/container/workspaces/demo" worktree add -q ../worktrees/demo/fix -b fix
  rm -rf "$WS"
  cp -a "$TMP/container/workspaces" "$WS"
  run git -C "$WS/worktrees/demo/fix" rev-parse --abbrev-ref HEAD
  [ "$status" -eq 0 ]
  [ "$output" = fix ]
  run git -C "$WS/worktrees/demo/fix" status --porcelain
  [ "$status" -eq 0 ]
}

# --- home mounts (WS-06, SH-07) ---

@test "WS-06 config validate reports a mount source missing in mnt-home/" {
  set_mounts .gone
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "source missing: mnt-home/.gone" "create it, or remove the entry"
}

# --- config validate, project part (CM-09) ---

@test "CM-09 a clean project prints the success line with the mounts" {
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "local files OK 0 mounts"
}

@test "CM-09 WS-02 IM-03 invalid keys are errors" {
  set_key agent working_dir Bad
  set_key proxy pull_policy sometimes
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error_start "[agent] working_dir 'Bad' is invalid"
  output_has_error_start "[proxy] pull_policy 'sometimes' is invalid"
}

@test "CM-09 errors of several steps are all reported" {
  set_key agent working_dir Bad
  set_mounts .gone
  set_key proxy proxy_timeout 1
  sbx config validate
  [ "$status" -eq 1 ]
  [ "$(error_count)" -eq 3 ]
  lacks_line_re '^sbxctr\.sh: error: ' "$stderr"
  [[ $output != *"local files OK"* ]]
}

# --- doctor (CM-10) ---

@test "CM-10 doctor warns about Git older than 2.48 without failing" {
  stub_tool git 'git version 2.47.3'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -Eq '^git Outdated 2\.47\.3 .*2\.48' <<<"$output" || { echo "$output" >&2; return 1; }
}

# --- help, usage, completion, version (V7) ---

@test "V7-02 short help is verbatim" {
  script_as_sbxctr
  run --separate-stderr "$SBXCTR" -h
  [ "$status" -eq 0 ]
  cat >"$TMP/want" <<'EOF'
Usage: sbxctr <command> [options]

Project:
  init           create a project folder (--here: use the current folder)
  update         look for newer images, and use them after a question
  exec           run a command in a container (default: bash in agent)
  attach         open the terminal of an agent in a microVM
  keep           copy files of a container to a new folder in sbx-keep/
  doctor         check the tools and settings on this host

Sandbox (see 'sbxctr help pm'):
  pm             sandbox commands with podman (alias podman)
  dk             sandbox commands with docker (alias docker; not implemented)
  up             start the sandbox
  ps             list the containers
  stop           stop the containers
  start          start stopped containers
  down           remove the containers and their volumes
  proxy-restart  check squid.conf and restart the proxy

Config (see 'sbxctr help config'):
  config         show, generate, and validate config and policy files

Credentials (see 'sbxctr help cred'):
  cred           give the agent logins without their secrets

Other:
  completion     print or install shell completion for bash or zsh
  install        install sbxctr.sh, the sbxctr link, aliases, and completion
  help           show this text, or help for a group or command

Options:
  -h, --help     show this help
  -v, --version  show the version

Groups: config (alias cf), cred (alias credential), pm (alias podman)
Exit codes: 0 ok, 1 error, 2 usage
Run 'sbxctr help <group>' for the commands of a group.
EOF
  printf '%s\n' "$output" | assert_file_is "$TMP/want"
}

@test "V7-03 pm group help names its commands" {
  script_as_sbxctr
  run "$SBXCTR" help pm
  [ "$status" -eq 0 ]
  output_has_line "  proxy-restart  check squid.conf and restart the proxy"
}

@test "V7-04 V7-09 config group help has no policy command" {
  script_as_sbxctr
  run "$SBXCTR" help config
  [ "$status" -eq 0 ]
  output_has_line "Manage the TOML config files and the local files of the project."
  output_has_line "  validate  check the config and the mounts"
  output_has_line "  mounts    merge the folders of mnt-home/ into mounts of sbxctr.toml"
  output_has_line "  --diff       gen, mounts: print a diff; write nothing"
  output_has_line "  --force      gen, mounts: overwrite; keep a backup"
  [[ $output != *policy* ]]
}

@test "V7-06 command help: usage and description of the new and changed rows" {
  script_as_sbxctr
  local words usage desc
  while IFS='^' read -r words usage desc; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SBXCTR" help $words </dev/null
    [ "$status" -eq 0 ] || { echo "$words: $stderr" >&2; return 1; }
    [ "${lines[0]}" = "Usage: sbxctr $usage" ] || { echo "$words: ${lines[0]}" >&2; return 1; }
    [ "${lines[1]}" = "$desc" ] || { echo "$words: ${lines[1]}" >&2; return 1; }
  done <<'EOF'
init^init [--here|--dir <p>] [--name <n>] [--repo <url>] [options]^Create a project folder with the repo.
update^update [--dry-run] [--yes]^Show newer images, then ask and apply.
config validate^config validate [--user|--project]^Check the config files; in a project also the mounts.
config mounts^config mounts [--update|--force] [--diff]^Merge the folders of mnt-home/ into mounts of sbxctr.toml.
pm up^pm up [--allow-proxy-restart] [--allow-proxy-pull]^Start the sandbox.
pm proxy-restart^pm proxy-restart^Check squid.conf with squid and restart the proxy.
EOF
}

@test "V7-07 option lines of init" {
  script_as_sbxctr
  run "$SBXCTR" help init
  output_has_line "$(opt_line '--repo <url>' 'repo to clone into mnt-workspaces/<repo>')"
}

@test "V7-09 config policy is an unknown command" {
  sbx config policy
  assert_usage_error "config: unknown command 'policy'" config
}

@test "V7-15 completion: config verbs have no policy" {
  gen_completion
  [ "$(bash_complete sbxctr config '')" = "$(words show path gen keys validate mounts ca --help)" ]
}

@test "V7-18 -v prints the repository version, and the binary its commit" {
  repo_version
  sbx -v
  [ "$status" -eq 0 ]
  [ -n "$REPO_VERSION" ]
  [[ $output =~ ^"sbxctr.sh version $REPO_VERSION"(, build [0-9a-f]{10,})?$ ]]
}

# --- keys and sections (S13, V7-21) ---

@test "S13 V7-21 config keys prints the section of each key" {
  sbx config keys
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local want
  for want in \
    $'relative_worktrees\n  env:       SBXCTR_RELATIVE_WORKTREES\n  files:     user, project\n  section:   project\n  default:   on\n' \
    $'hints\n  env:       SBXCTR_HINTS\n  files:     user\n  section:   user\n  default:   on\n  print a hint line after each error and warning: on or off' \
    $'working_dir\n  env:       SBXCTR_AGENT_WORKING_DIR\n  files:     project\n  section:   agent\n  default:   ""\n' \
    $'proxy_timeout\n  env:       SBXCTR_PROXY_TIMEOUT\n  files:     user, project\n  section:   proxy\n'; do
    [[ $output == *"$want"* ]] || { echo "missing block: ${want%%$'\n'*}" >&2; return 1; }
  done
  [[ $output != *$'\n  sections:'* ]]
}

@test "S13 V7-21 config show names each key <section>.<key>" {
  sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local k
  for k in user.code_dir project.runtime agent.working_dir \
    agent.git_author proxy.proxy_timeout; do
    grep -Eq "^$(re_escape "$k")( |$)" <<<"$output" || { echo "no row $k: $output" >&2; return 1; }
  done
}

@test "S13.1 a key in a section it does not belong to warns and is skipped" {
  write_proj '[agent]' 'runtime = "podman"' '[project]' 'working_dir = "/workspaces/x"'
  sbx config show
  [ "$status" -eq 0 ]
  warned "$PROJFILE:2: 'runtime' is not a key of [agent]" 'move it to [project]'
  warned "$PROJFILE:4: 'working_dir' is not a key of [project]" 'move it to [agent]'
}

@test "S13.1 [user] in the project file warns once and its keys are skipped" {
  write_proj '[user]' 'code_dir = "/x"' 'hints = "off"'
  sbx config show
  [ "$status" -eq 0 ]
  local err=$stderr
  run grep -c "user file only" <<<"$err"
  [ "$output" = 1 ]
  [[ $err == *"$PROJFILE:1: [user] is allowed in the user file only"$'\n'"hint: move it to $CONF"* ]] || { echo "$err" >&2; return 1; }
}

@test "S13.1 the v6 sections are unknown and share one warning (HN-08)" {
  write_conf '[general]' 'code_dir = "/x"' 'runtime = "podman"' '[container]' \
    '[container.agent]' 'git_author = "app"' '[container.proxy]'
  sbx config show
  [ "$status" -eq 0 ]
  local sec err=$stderr
  # the others are part of [container]
  for sec in general container; do
    run grep -c "\[$sec\]" <<<"$err"
    [ "$output" = 1 ] || { echo "[$sec]: $err" >&2; return 1; }
  done
  [ "$(grep -c ' warning: ' <<<"$err")" -eq 1 ]
  [[ $err != *"unknown key"* ]]
}

@test "S13.4 the project file beats the user file within the key's section" {
  write_conf '[project]' 'down_now_timeout = "8"' 'runtime = "docker"'
  write_proj '[project]' 'down_now_timeout = "9"'
  sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^project\.down_now_timeout +9 +project$' <<<"$output"
  grep -Eq '^project\.runtime +docker +user$' <<<"$output"
}

@test "S13.3 env names of multi-section keys carry the section" {
  SBXCTR_PROXY_PULL_POLICY=always sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  log_lacks 'podman pull -- .*sbx-agent'
  grep -q '^podman pull -- .*sbx-proxy' "$STUB_LOG"
}

@test "S13.5 V7-21 the project template has [project], [agent], [proxy], and [proxy.credentials]" {
  sbx config gen --project --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(grep -E '^\[' <<<"$output" | tr '\n' ' ')" = "[project] [agent] [proxy] [proxy.credentials] " ]
  sed -n '/^\[project\]$/,/^\[agent\]$/p' <<<"$output" >"$TMP/project"
  sed -n '/^\[agent\]$/,/^\[proxy\]$/p' <<<"$output" >"$TMP/agent"
  sed -n '/^\[proxy\]$/,$p' <<<"$output" >"$TMP/proxy"
  local l
  for l in '#relative_worktrees = "on"' '#runtime = "podman"' \
    '#down_now_timeout = "3"'; do
    file_has_line "$TMP/project" "$l" || { echo "[project] lacks: $l" >&2; return 1; }
  done
  for l in '#working_dir = "/workspaces/<repo>"' '#git_author = "none"' \
    '#pull_policy = "missing"'; do
    file_has_line "$TMP/agent" "$l" || { echo "[agent] lacks: $l" >&2; return 1; }
  done
  file_has_line "$TMP/proxy" '#proxy_timeout = "60"'
  file_has_line "$TMP/proxy" '#pull_policy = "missing"'
  [[ $output != *code_dir* && $output != *hints* && $output != *primary* ]]
}

@test "S13.5 V7-21 the user template starts with the [user] body of S13.5" {
  sbx config gen --user --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sed -n '/^\[user\]$/,/^$/p' <<<"$output" >"$TMP/user"
  cat >"$TMP/want" <<'EOF2'
[user]
# folder that holds the project folders
#code_dir = "~/code"
# folder that 'install' copies sbxctr.sh to
#install_dir = "~/.local/bin"
# extra command names for install and completion, comma-separated
#aliases = ""
# print a hint line after each error and warning: on or off
#hints = "on"

EOF2
  assert_file_is "$TMP/user" <"$TMP/want"
  [ "$(grep -E '^\[' <<<"$output" | tr '\n' ' ')" = "[user] [project] [agent] [proxy] [proxy.credentials] " ]
  sed -n '/^\[agent\]$/,/^\[proxy\]$/p' <<<"$output" >"$TMP/agent"
  file_lacks "$TMP/agent" working_dir
  sed -n '/^\[project\]$/,/^\[agent\]$/p' <<<"$output" >"$TMP/project"
  file_has_line "$TMP/project" '#runtime = "podman"'
}

# --- hint lines (HN) ---

# The hint of `keep /proc`, an error of a command that changes nothing
PROC_HINT='name a deeper path, outside /proc, /sys, and /dev'

@test "HN-01 HN-03 an error that exits 1 is followed by its hint line" {
  sbx keep /proc
  assert_error_hint 'cannot copy /proc' "$PROC_HINT"
}

@test "HN-01 ER-01 the hint of a usage error is its help topic" {
  sbx cred set
  assert_usage_error 'cred set: credential required' cred
}

@test "HN-01 a warning is followed by its hint line" {
  write_proj '[project]' 'hints = "off"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$PROJFILE:2: 'hints' is a user setting" "put it in $CONF"
  # the general hint of HN-04 is never the hint of a warning
  [[ $stderr != *'to check the project'* ]]
}

@test "HN-01 CM-09 config validate problem lines get their hints on stdout" {
  set_mounts .gone .dup .dup
  mkdir -p "$DEMO/mnt-home/.dup"
  set_key proxy pull_policy maybe
  set_key project relative_worktrees no
  set_key agent working_dir /workspaces/nowhere
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "source missing: mnt-home/.gone" "create it, or remove the entry"
  output_has_error "duplicate source '.dup'" "remove one of them"
  output_has_error_start "mnt-workspaces/nowhere missing" "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  output_has_error "[proxy] pull_policy 'maybe' is invalid" 'use always, never, missing, daily, weekly, or every_<duration>'
  output_has_error "[project] relative_worktrees is 'no'" 'use "on" or "off"'
  lacks_line_re '^sbxctr\.sh: error: ' "$stderr"
  no_hint
}

@test "HN-01 O99 up prints the fix of each mount problem as its hint" {
  set_mounts .gone link .dup .dup .dup/sub
  mkdir -p "$DEMO/mnt-home/.dup/sub"
  ln -s "$TMP" "$DEMO/mnt-home/link"
  sbx up
  [ "$status" -eq 1 ]
  hint_after "source missing: mnt-home/.gone" 'create it, or remove the entry'
  hint_after "source mnt-home/link is a symlink" 'use the real file or folder'
  # HN-07: errors in a row with the same hint share it
  next_hint "sbxctr.sh: error: duplicate source '.dup'" 'remove one of them' "$stderr"
  next_hint "sbxctr.sh: error: nested sources '.dup' and '.dup/sub'" 'remove one of them' "$stderr"
  [ "$(grep -c '^hint: remove one of them$' <<<"$stderr")" -eq 1 ]
  # every error has its own step, so there is no default hint
  [[ $stderr != *"to check the project"* ]]
  no_change
}

@test "HN-01 a mount problem that states its rule has a hint of its own in up" {
  set_mounts ../x:/home/vscode/x
  sbx up
  assert_error_hint "invalid source '../x': must be relative, without '.' or '..' components or '\\'" \
    'correct the source path of this entry'
}

@test "HN-02 [user] hints = off drops only the hint lines" {
  write_conf '[user]' 'hints = "off"'
  sbx keep /proc
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: cannot copy /proc" ]
}

@test "HN-02 S13.3 env SBXCTR_HINTS=off drops the hint lines and beats the user file" {
  write_conf '[user]' 'hints = "on"'
  SBXCTR_HINTS=off run --separate-stderr "$SCRIPT" keep /proc
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: cannot copy /proc" ]
}

@test "HN-02 an invalid hints value warns once and counts as on" {
  write_conf '[user]' 'hints = "maybe"'
  sbx keep /proc
  [ "$status" -eq 1 ]
  [ "$(grep -c "warning: hints 'maybe' is invalid; using on" <<<"$stderr")" -eq 1 ] ||
    { echo "$stderr" >&2; return 1; }
  hint_after 'cannot copy /proc' "$PROC_HINT"
}

@test "HN-02 S13 hints in the project file is skipped with a warning" {
  write_proj '[project]' 'hints = "off"' '[proxy]' 'proxy_timeout = "1"'
  sbx up
  [ "$status" -eq 1 ]
  warned "$PROJFILE:2: 'hints' is a user setting" "put it in $CONF"
  hint_after "proxy_timeout '1' is invalid" 'use a number of seconds from 10 to 600'
}

@test "HN-02 a user file with a warning and no hints key does not recurse" {
  write_conf '[nope]' 'x = "1"'
  sbx config show
  [ "$status" -eq 0 ] || { echo "$status $stderr" >&2; return 1; }
  warned "$CONF:1: unknown section [nope]; skipping its keys" \
    "move the keys you need to a section listed by '$RUN_HINT config keys', then remove the unknown section"
  [ "$(wc -l <<<"$stderr")" -eq 2 ]
  # the quiet read of the hint switch prints none of the file's warnings
  sbx cred set
  [ "$status" -eq 2 ]
  SBXCTR_CONSOLE=loud run --separate-stderr "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  [[ $stderr != *nope* ]]
}

@test "HN-02 a warning and an invalid hints value in one file: each warns once, with a hint" {
  write_conf '[nope]' '[user]' 'hints = "maybe"'
  sbx config show
  [ "$status" -eq 0 ] || { echo "$status $stderr" >&2; return 1; }
  [ "$stderr" = "sbxctr.sh: warning: hints 'maybe' is invalid; using on
hint: set hints in [user] of $CONF, or SBXCTR_HINTS, to on or off
sbxctr.sh: warning: $CONF:1: unknown section [nope]; skipping its keys
hint: move the keys you need to a section listed by '$RUN_HINT config keys', then remove the unknown section" ] ||
    { echo "$stderr" >&2; return 1; }
  # config validate shows it as a warning line; it is no error
  write_conf '[user]' 'hints = "maybe"'
  sbx config validate --user
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  output_has_status "settings Warning hints 'maybe' is invalid; using on" \
    "set hints in [user] of $CONF, or SBXCTR_HINTS, to on or off"
}

@test "HN-02 hints = off holds for the warnings of the same file, also above the key" {
  write_conf '[nope]' '[proxy]' 'proxy_timeout = 1.5' '[user]' 'hints = "off"'
  sbx config show
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr.sh: warning: $CONF:1: unknown section [nope]; skipping its keys
sbxctr.sh: warning: $CONF:3: value must be text, a whole number, true, or false" ] || { echo "$stderr" >&2; return 1; }
}

@test "HN-08 several unknown sections and keys of a file are one warning each" {
  write_proj '[one]' 'a = "1"' '[two] # old' '[project]' 'x = "1"' 'runtime = 1.5' 'y = "1"'
  local secs="unknown sections [one] (line 1), [two] (line 3); skipping their keys"
  local keys="unknown keys 'x' (line 5), 'y' (line 7)"
  local secfix="move the keys you need to a section listed by '$RUN_HINT config keys', then remove the unknown sections"
  local keyfix="see '$RUN_HINT config keys' for the valid keys, or remove the unknown keys"
  sbx config show
  warned "$PROJFILE: $secs" "$secfix"
  warned "$PROJFILE: $keys" "$keyfix"
  warned "$PROJFILE:6: value must be text, a whole number, true, or false" 'put the value in double quotes'
  [ "$(grep -c ' warning: ' <<<"$stderr")" -eq 3 ]
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_status "$PROJFILE Error $secs" "$secfix"
  output_has_status "$PROJFILE Error $keys" "$keyfix"
}

@test "HN-07 collected messages in a row share an equal hint, others keep their own" {
  write_proj '[project]' 'runtime = 1.5' 'relative_worktrees = 2.5' '[agent]' 'code_dir = "x"' \
    'working_dir = [1]'
  sbx config show
  [ "$stderr" = "sbxctr.sh: warning: $PROJFILE:2: value must be text, a whole number, true, or false
sbxctr.sh: warning: $PROJFILE:3: value must be text, a whole number, true, or false
hint: put the value in double quotes
sbxctr.sh: warning: $PROJFILE:6: 'code_dir' is a user setting
hint: put it in $CONF
sbxctr.sh: warning: $PROJFILE:7: value must not be a list
hint: write one value in double quotes" ] || { echo "$stderr" >&2; return 1; }
  sbx config validate
  [ "$(head -n 8 <<<"$output" | tail -n 7)" = "$PROJFILE:2 Error value must be text, a whole number, true, or false
$PROJFILE:3 Error value must be text, a whole number, true, or false
hint: put the value in double quotes
$PROJFILE:6 Error 'code_dir' is a user setting
hint: put it in $CONF
$PROJFILE:7 Error value must not be a list
hint: write one value in double quotes" ] || { echo "$output" >&2; return 1; }
}

@test "HN-02 OUT-08 config validate and doctor: hints off drops the hint lines and nothing else" {
  write_conf '[nope]' '[user]' 'bogus = "1"'
  set_mounts .gone .dup .dup
  # doctor needs a finding, too
  fake_git_version 2.43.0
  local c form on rc
  for c in 'config validate' doctor; do
    for form in plain tty; do
      # shellcheck disable=SC2086
      run "$SCRIPT" $c --console "$form"
      on=$output rc=$status
      # shellcheck disable=SC2086
      SBXCTR_HINTS=off run "$SCRIPT" $c --console "$form"
      [ "$status" -eq "$rc" ]
      [[ $output != *hint:* ]]
      if [ "$form" = plain ]; then
        [[ $on == *$'\nhint: '* ]]
        [ "$(grep -v '^hint: ' <<<"$on")" = "$output" ] ||
          { diff <(echo "$on") <(echo "$output") >&2; return 1; }
      else
        # every line without hints is there, in this order; the rest are hints
        [ "$(diff <(echo "$on") <(echo "$output") | grep -c '^>')" -eq 0 ] ||
          { diff <(echo "$on") <(echo "$output") >&2; return 1; }
      fi
    done
  done
}

@test "OUT-08 a hint wraps under the details column" {
  command -v script >/dev/null || skip "script not installed"
  set_key proxy pull_policy maybe
  local line col cmd n=0
  printf -v cmd 'cd %q && NO_COLOR=1 %q config validate' "$DEMO" "$SCRIPT"
  run run_in_cols 80 "$cmd"
  [ "$status" -eq 1 ]
  tty_lines | grep -A9 'pull_policy .maybe. is' >"$TMP/rows" || { echo "$output" >&2; return 1; }
  # the hint and its later lines start where the details start
  line=$(head -n 1 "$TMP/rows")
  [[ $line =~ ^(.*\ Error\ +) ]]
  col=${#BASH_REMATCH[1]}
  sed -n '/hint: /,$p' "$TMP/rows" | sed -E '/^ ?[^ ]/,$d' >"$TMP/hint"
  while IFS= read -r line; do
    [[ $line =~ ^\ * ]]
    [ "${#BASH_REMATCH[0]}" -eq "$col" ] || { cat "$TMP/rows" >&2; return 1; }
    n=$((n + 1))
  done <"$TMP/hint"
  [ "$n" -ge 2 ] || { cat "$TMP/rows" >&2; return 1; }
}

@test "OUT-08 a quoted command that is wider than the details column is not broken" {
  command -v script >/dev/null || skip "script not installed"
  set_key project git_author host
  local cmd
  set_key agent git_author host
  printf -v cmd 'cd %q && %q config validate' "$DEMO" "$SCRIPT"
  run run_in_cols 80 "$cmd"
  tty_lines | grep -Fq "'git config --global user.email \"<email>\"'" || { echo "$output" >&2; return 1; }
  # and the hint moves left, so that the terminal does not break it either
  max_columns 80
}

@test "HN-06 OUT-08 the hint of a status line is cyan on a terminal" {
  command -v script >/dev/null || skip "script not installed"
  set_mounts .gone
  local cmd
  printf -v cmd 'cd %q && env -u NO_COLOR %q config validate' "$DEMO" "$SCRIPT"
  run run_in_tty "$cmd"
  [[ $output =~ $'\e[36m'\ +"hint: create it, or remove the entry"$'\e[0m' ]] || { echo "$output" | od -c | head -40 >&2; return 1; }
}

@test "HN-06 hint: is cyan on a terminal without NO_COLOR, plain when captured" {
  command -v script >/dev/null || skip "script not installed"
  sbx keep /proc
  [[ $stderr != *$'\e'* ]]
  local cmd
  printf -v cmd 'cd %q && env -u NO_COLOR %q keep /proc' "$DEMO" "$SCRIPT"
  run run_in_tty "$cmd"
  [ "$status" -eq 1 ]
  [[ $output == *$'\e[36mhint:'* ]] || { echo "$output" | od -c | head >&2; return 1; }
  printf -v cmd 'cd %q && NO_COLOR=1 %q keep /proc' "$DEMO" "$SCRIPT"
  run run_in_tty "$cmd"
  [[ $output != *$'\e['* ]]
}

# Fails unless the terminal output $output has line $1 in the SGR color $2
tty_colored() {
  tty_lines | grep -Fxq -- $'\e['"$2m$1"$'\e[0m' || {
    printf 'no line in color %s: %s\n%q\n' "$2" "$1" "$output" >&2
    return 1
  }
}

@test "OUT-04 HN-06 every error line is red and its hint cyan on a terminal" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  # a runtime error, a usage error, and errors that are collected first
  run run_in_tty "'$SCRIPT' keep /proc"
  [ "$status" -eq 1 ]
  tty_colored "sbxctr.sh: error: cannot copy /proc" 31
  run run_in_tty "'$SCRIPT' keep --bogus"
  [ "$status" -eq 2 ]
  tty_colored "sbxctr.sh: error: keep: unknown option '--bogus'" 31
  tty_colored "hint: see 'sbxctr.sh help keep'" 36
  set_mounts .gone
  run run_in_tty "'$SCRIPT' up"
  [ "$status" -eq 1 ]
  tty_colored "sbxctr.sh: error: source missing: mnt-home/.gone" 31
  tty_colored 'hint: create it, or remove the entry' 36
}

@test "OUT-04 error lines have no color with NO_COLOR, in the plain form, and in a pipe" {
  command -v script >/dev/null || skip "script not installed"
  set_mounts .gone
  local a
  for a in 'keep /proc' 'keep --bogus' up; do
    run run_in_tty "NO_COLOR= '$SCRIPT' $a"
    [ "$status" -ne 0 ]
    [[ $output == *'sbxctr.sh: error: '* ]]
    no_escape "$output" || { echo "NO_COLOR: $a" >&2; return 1; }
    run run_in_tty "env -u NO_COLOR SBXCTR_CONSOLE=plain '$SCRIPT' $a"
    [[ $output == *'sbxctr.sh: error: '* ]]
    no_escape "$output" || { echo "plain: $a" >&2; return 1; }
    # shellcheck disable=SC2086 # words of a command
    run --separate-stderr env -u NO_COLOR "$SCRIPT" $a
    [[ $stderr == *'sbxctr.sh: error: '* ]]
    no_escape "$stderr" || { echo "pipe: $a" >&2; return 1; }
  done
}

@test "OUT-04 a long error line is red as a whole, also when it wraps" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  cd "$TMP"
  run run_in_cols 80 "'$SCRIPT' keep x"
  [ "$status" -eq 1 ]
  # one code before the text and one after it, on another line
  [[ $(tty_lines) =~ $'\e[31m'"sbxctr.sh: error: no project root found: "[^$'\e']*$'\n'[^$'\e']*'or above'$'\e[0m' ]] ||
    { printf '%q\n' "$output" >&2; return 1; }
}

@test "ER-01 HN-02 hints = off leaves only the line of a usage error" {
  local a
  write_conf '[user]' 'hints = "off"'
  for a in bogus 'cred set' 'up --bogus' 'completion fish' 'help bogus'; do
    # shellcheck disable=SC2086 # words of a command
    sbx $a
    [ "$status" -eq 2 ] || { echo "$a: $status" >&2; return 1; }
    [[ $(wc -l <<<"$stderr") -eq 1 && $stderr == 'sbxctr.sh: error: '* ]] ||
      { echo "$a: $stderr" >&2; return 1; }
  done
  write_conf '[user]' 'hints = "on"'
  SBXCTR_HINTS=off run --separate-stderr "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: error: unknown command 'bogus'" ]
}

@test "ER-01 HN-02 an invalid hints value warns before the usage error, never below it" {
  local warning="sbxctr.sh: warning: hints 'maybe' is invalid; using on
hint: set hints in [user] of $CONF, or SBXCTR_HINTS, to on or off"
  write_conf '[user]' 'hints = "maybe"'
  sbx bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "$warning
sbxctr.sh: error: unknown command 'bogus'
hint: see 'sbxctr.sh help'" ] || { echo "$stderr" >&2; return 1; }
}

@test "ER-01 HN-03 a usage error never splits what the user typed into a hint" {
  run --separate-stderr "$SCRIPT" 'foo; use bar'
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: error: unknown command 'foo; use bar'
hint: see 'sbxctr.sh help'" ] || { echo "$stderr" >&2; return 1; }
}

@test "ER-01 a usage error without HOME keeps its text and exit code" {
  run --separate-stderr env -u HOME -u XDG_CONFIG_HOME "$SCRIPT" keep --bogus
  assert_usage_error "keep: unknown option '--bogus'" keep
  # the user file is read for its key hints; its other keys may need HOME
  write_conf '[user]' 'code_dir = "~/code"' 'install_dir = "~"'
  run --separate-stderr env -u HOME "$SCRIPT" keep --bogus
  assert_usage_error "keep: unknown option '--bogus'" keep
  write_conf '[user]' 'code_dir = "~/code"' 'hints = "off"'
  run --separate-stderr env -u HOME "$SCRIPT" keep --bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: error: keep: unknown option '--bogus'" ]
}

@test "HN-02 without HOME and XDG_CONFIG_HOME no user file is read or named" {
  run --separate-stderr env -u HOME -u XDG_CONFIG_HOME SBXCTR_HINTS=zz "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: warning: hints 'zz' is invalid; using on
hint: set SBXCTR_HINTS to on or off
sbxctr.sh: error: unknown command 'bogus'
hint: see 'sbxctr.sh help'" ] || { echo "$stderr" >&2; return 1; }
}
