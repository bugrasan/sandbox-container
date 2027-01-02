#!/usr/bin/env bats
# Tests of sbxctr (docs/spec-cli.md IM, TL-02, CF-06, ER-07, V7; docs/
# spec-toml-config.md S1 to S6; docs/spec-layout-v2.md CM-01, LY-02): dk,
# project context, pm, repo files, base files, install, and TOML parsing; no
# container engine needed. Option parsing, help, messages, and version:
# sbxctr-help.bats; config group: sbxctr-cf.bats; init: sbxctr-init.bats;
# completion and the sourcing guard: sbxctr-completion.bats; the layout v2
# rules: sbxctr-layout.bats and sbxctr-images.bats
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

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

# --- pm usage errors (IM-02, ER-01, ER-02) ---

@test "IM-02 pm bogus is an unknown command of the group" {
  run --separate-stderr "$SCRIPT" pm bogus
  assert_usage_error "pm: unknown command 'bogus'" pm
  no_change
}

@test "IM-02 pm without a command prints the group help and exits 0" {
  run --separate-stderr "$SCRIPT" pm
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr pm <command> [options]"* ]]
  [ -z "$stderr" ]
  no_change
}

@test "IM-02 pm ps with an extra operand is an unexpected argument" {
  run --separate-stderr "$SCRIPT" pm ps extra
  assert_usage_error "pm ps: unexpected argument 'extra'" pm
  no_change
}

@test "IM-02 pm up with an unknown option names pm up" {
  run --separate-stderr "$SCRIPT" pm up --bogus
  assert_usage_error "pm up: unknown option '--bogus'" pm
  no_change
}

@test "IM-02 the top-level shortcut errors use the shortcut name" {
  run --separate-stderr "$SCRIPT" ps extra
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"unexpected argument 'extra'"* ]]
  [[ "$stderr" == *"hint: see 'sbxctr help"* ]]
  no_change
}

# --- dk ---

@test "IM-03 dk: any form exits 1 with the not-implemented message" {
  local args
  for args in "" up "ps -a"; do
    # shellcheck disable=SC2086
    run "$SCRIPT" dk $args
    [ "$status" -eq 1 ]
    [[ "$output" == *"dk (Docker) is not implemented yet; see INSTRUCTIONS.md"* ]]
  done
  no_change
}

@test "IM-03 dk -h prints the command help first" {
  run "$SCRIPT" dk -h
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr dk" ]
  output_has_line "Docker runtime; not implemented yet."
  no_change
}

# --- project context ---

# The project name of the last lookup of containers
ps_name() {
  sed -n 's/^podman ps .*label=sbxctr.project=\([^ ]*\) .*/\1/p' "$STUB_LOG" | grep -vx sbxctr.shared | tail -n 1
}

@test "CM-01 context: the root is found from the root, sbx-local/, mnt-home/, and a repo subfolder" {
  mkdir -p "$WS/demo/src" "$DEMO/mnt-home/x"
  local d
  for d in "$DEMO" "$LOCAL" "$DEMO/mnt-home/x" "$WS/demo/src"; do
    cd "$d"
    run "$SCRIPT" pm ps
    [ "$status" -eq 0 ] || { echo "$d: $output" >&2; return 1; }
    [ "$(ps_name)" = demo ]
  done
}

@test "CF-06 CM-02 context: the nearest sbxctr.toml wins and a folder named sbxctr.toml is no marker" {
  mkdir -p "$WS/demo/sbxctr.toml"
  cd "$WS/demo"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = demo ]
  mkdir "$DEMO/sub"
  with_name sub </dev/null >"$DEMO/sub/sbxctr.toml"
  cd "$DEMO/sub"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = sub ]
}

@test "CM-01 context: a project that the agent of another project can write is refused" {
  local m d
  for m in mnt-workspaces mnt-home; do
    d=$DEMO/$m/repo/deep
    mkdir -p "$d/x"
    with_name sub </dev/null >"$d/sbxctr.toml"
    cd "$d/x"
    run --separate-stderr "$SCRIPT" pm ps
    [ "$status" -eq 1 ]
    assert_error_hint "$d/sbxctr.toml is refused: the agent of $DEMO can write in $m/" \
      "run 'sbxctr' in $DEMO, or move this project out of it"
    run --separate-stderr "$SCRIPT" config show
    [[ $output != *sub* ]]
  done
}

@test "CM-01 context: a project between the planted one and the outer one does not hide it" {
  local d=$DEMO/mnt-workspaces/repo
  mkdir -p "$d/sub"
  with_name one </dev/null >"$d/sbxctr.toml"
  with_name two </dev/null >"$d/sub/sbxctr.toml"
  cd "$d/sub"
  run --separate-stderr "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ $stderr == *"is refused: the agent of $DEMO can write in mnt-workspaces/"* ]] || { echo "$stderr" >&2; return 1; }
}

@test "context: a symlinked PWD resolves to the physical path" {
  ln -s "$DEMO/mnt-home" "$TMP/link"
  cd "$TMP/link"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = demo ]
}

@test "context: a leftover .sbxctr or sbxctr.conf is ignored and is no marker" {
  local old
  for old in .sbxctr sbxctr.conf; do
    mv "$DEMO/sbxctr.toml" "$DEMO/$old"
    run --separate-stderr "$SCRIPT" pm ps
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"no sbxctr.toml in"* ]]
    [[ "$stderr" != *".sbxctr"* && "$stderr" != *"sbxctr.conf"* ]]
    no_change
    mv "$DEMO/$old" "$DEMO/sbxctr.toml"
  done
}

@test "ER-07 V7-20 context: no marker exits 1 with the error and hint lines and writes nothing" {
  rm "$PROJFILE"
  local before cmd
  before=$(tree_sum "$DEMO")
  for cmd in "config show --project" "config mounts" "pm up" "ps" "update"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $cmd
    assert_error_hint "no project root found: no sbxctr.toml in $DEMO or above" \
      "run 'sbxctr init --here' in the project folder, or create a project with 'init'" ||
      { echo "cmd: $cmd" >&2; return 1; }
  done
  no_change
  log_lacks curl
  [ "$(tree_sum "$DEMO")" = "$before" ]
}

@test "WS-07 context: the name is [project] name, also in a moved or renamed folder" {
  mv "$DEMO" "$TMP/Moved.Folder"
  cd "$TMP/Moved.Folder/mnt-home"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(ps_name)" = demo ]
}

@test "WS-07 context: valid names, also worktrees, digits first, and 31 characters" {
  local n
  for n in worktrees 9lives a_b-c_ x "$(printf 'a%.0s' {1..31})"; do
    set_key project name "$n"
    run --separate-stderr "$SCRIPT" pm ps
    [ "$status" -eq 0 ] || { echo "$n: $stderr" >&2; return 1; }
    [ "$(ps_name)" = "$n" ]
  done
}

@test "WS-07 context: an invalid name exits 1 before any change" {
  local n
  for n in Bad _x -x 'a b' a.b "$(printf 'a%.0s' {1..32})"; do
    set_key project name "$n"
    run --separate-stderr "$SCRIPT" up
    assert_runtime_error "[project] name '$n' is invalid" || return 1
    [[ $stderr == *"hint: use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31; set name = "* ]] || { echo "$stderr" >&2; return 1; }
  done
  no_change
}

@test "WS-07 RV-15 context: without a name every project command exits 1 and suggests one" {
  mv "$DEMO" "$TMP/_My..App-"
  cd "$TMP/_My..App-"
  : >sbxctr.toml
  local cmd
  for cmd in up ps down "exec"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $cmd
    assert_error_hint "[project] name is not set in $PWD/sbxctr.toml" \
      'add name = "my-app" under [project]' || { echo "cmd: $cmd" >&2; return 1; }
  done
  no_change
}

@test "WS-07 V7-14 context: without a suggestion the hint shows <name>" {
  mv "$DEMO" "$TMP/_.-"
  cd "$TMP/_.-"
  : >sbxctr.toml
  run --separate-stderr "$SCRIPT" ps
  assert_error_hint "[project] name is not set in $PWD/sbxctr.toml" \
    'add name = "<name>" under [project]'
}

@test "WS-07 context: a name in the user file is skipped with a warning" {
  write_conf '[project]' 'name = "user"'
  : >"$PROJFILE"
  run --separate-stderr "$SCRIPT" ps
  [ "$status" -eq 1 ]
  warned "$CONF:2: 'name' is a project setting" \
    "put it in the sbxctr.toml of the project"
  hint_after "[project] name is not set in $PROJFILE" 'add name = "demo" under [project]'
}

@test "WS-07 config show, gen, and keys work without a valid name" {
  local toml cmd
  for toml in '# none' '[project]\nname = "Bad Name"'; do
    printf "$toml\n" >"$PROJFILE"
    for cmd in "config show" "config gen --project --dry-run" "config keys"; do
      # shellcheck disable=SC2086
      run --separate-stderr "$SCRIPT" $cmd
      [ "$status" -eq 0 ] || { echo "$cmd: $stderr" >&2; return 1; }
      [ -z "$stderr" ] || { echo "$cmd: $stderr" >&2; return 1; }
    done
  done
}

@test "context: a script copy of another project uses the project of the current folder" {
  rsync -a "$DEMO/" "$TMP/_other/"
  set_key_in "$TMP/_other/sbxctr.toml" project name other
  cd "$TMP/_other/mnt-home"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = other ]
}

@test "context: an installed copy outside any project exits 1" {
  cd "$TMP"
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"no sbxctr.toml in $TMP or above"$'\n'"hint: run 'sbxctr init --here' in the project folder"* ]]
  [[ "$output" == "sbxctr: error: no project root found"* ]]
  no_change
}

@test "V7-18 CM-01 context: an installed copy of any version runs without a version warning" {
  local v
  for v in 5 9 8-my_tag; do
    set_version "$v" "$SCRIPT"
    cd "$DEMO/mnt-home"
    run --separate-stderr "$SCRIPT" pm ps
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    [ -z "$stderr" ] || { echo "$v: $stderr" >&2; return 1; }
    [ "$(ps_name)" = demo ]
  done
}

@test "V7-18 IM-09 a tagged version with '_' prints with -v and install refuses it" {
  tag_version
  run "$SCRIPT" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr version 8-my_tag" ]
  run "$SCRIPT" install
  [ "$status" -eq 1 ]
  [[ "$output" == *"install: version 8-my_tag is a tagged build"$'\n'"hint: use --force to continue"* ]]
}

@test "context: a symlink to the script works from a project folder" {
  mkdir "$TMP/lbin"
  ln -s "$SCRIPT" "$TMP/lbin/sbxctr"
  cd "$DEMO"
  run "$TMP/lbin/sbxctr" pm ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = demo ]
}

@test "context: pm and config validate read the config file" {
  write_conf '[project]' 'bogus = "1"'
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" == *"$CONF:2: unknown key"*bogus* ]]
  [ "$(ps_name)" = demo ]
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "$CONF:2: unknown key"
  [[ "$output" == *" Error "*bogus* ]]
}

@test "CF-07 context: a config warning prints once for the dispatch and for config show" {
  write_conf '[project]' 'bogus = "1"'
  run --separate-stderr "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(grep -c "warning: .*unknown key" <<<"$stderr")" -eq 1 ]
  [[ "$stderr" == "sbxctr: warning: $CONF:2: unknown key"* ]]
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$(grep -c "warning: .*unknown key" <<<"$stderr")" -eq 1 ]
}

@test "context: an installed copy in a folder named sandbox finds the project" {
  mkdir -p "$TMP/home-bin/sandbox"
  cp "$SCRIPT" "$TMP/home-bin/sandbox/sbxctr"
  cd "$WS/demo"
  run "$TMP/home-bin/sandbox/sbxctr" pm ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = demo ]
}

@test "V7-20 context: hints name the invoked command" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" pm ps
  assert_runtime_error "no project root found: no sbxctr.toml in $TMP or above" sbxctr \
    "run 'sbxctr init --here' in the project folder, or create a project with 'init'"
  run --separate-stderr "$SCRIPT" pm ps
  assert_error_hint "no project root found: no sbxctr.toml in $TMP or above" \
    "run 'sbxctr init --here' in the project folder, or create a project with 'init'"
  [[ "$stderr" != *"./sbxctr"* ]]
}

# --- pm: the calls of podman (AD-97) ---

# The changing calls of the last command, on one line
calls() {
  changes | sed 's/ demo\./ /' | paste -sd,
}

@test "pm: up makes and starts the proxy, waits for its health, then the agent" {
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(calls)" = 'create,start proxy,create,start agent' ] || { calls >&2; return 1; }
  assert_order '^podman network create --ignore --label=sbxctr.project=demo --internal --disable-dns demo.agent$' \
    '^podman network create --ignore --label=sbxctr.project=demo --opt=isolate=strict demo.proxy$' \
    '^podman create --name=demo.proxy.new ' '^podman start demo.proxy$' '^proxy-health: healthy$' \
    '^podman create --name=demo.agent.new ' '^podman start demo.agent$'
  [ "$(created_opt agent label)" = "$(printf 'sbxctr.%s\n' project=demo role=agent "root=$DEMO" \
    "config=$(cat "$STUB_LOG.ctr/c/demo.agent/label.sbxctr.config")" image="$(created_image agent)" "ca=$XDG_CONFIG_HOME/sbxctr/ca" credentials= open=)" ]
  # no lookup of a digest, so no socket
  log_lacks systemctl
}

@test "pm: up changes nothing when nothing changed, and starts a stopped container" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  run "$SCRIPT" up
  [ "$status" -eq 0 ]
  output_has_line 'demo.proxy Running'
  output_has_line 'demo.agent Running'
  no_change
  "$SCRIPT" stop
  : >"$STUB_LOG"
  run "$SCRIPT" up
  [ "$status" -eq 0 ]
  [ "$(calls)" = 'start proxy,start agent' ]
}

@test "pm: a changed setting makes only its container new" {
  "$SCRIPT" up
  mkdir mnt-home/.claude
  set_mounts .claude
  : >"$STUB_LOG"
  run "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(calls)" = 'create,stop agent,rm agent,start agent' ] || { calls >&2; return 1; }
  created_opt agent mount | grep -q "source=$DEMO/mnt-home/.claude,"
  echo a.org >hosts.txt
  set_key proxy allowed_hosts_file hosts.txt
  : >"$STUB_LOG"
  run "$SCRIPT" up
  [ "$(calls)" = 'create,stop proxy,rm proxy,start proxy' ] || { calls >&2; return 1; }
}

@test "pm: up waits for the proxy, and stops before the agent when it stays unhealthy" {
  STUB_PROXY_HEALTH='starting unhealthy healthy' run "$SCRIPT" up
  [ "$status" -eq 0 ]
  [ "$(grep -c '^proxy-health' "$STUB_LOG")" -eq 3 ]
  "$SCRIPT" down
  : >"$STUB_LOG"
  rm "$STUB_LOG.ctr/proxy.n"
  set_key proxy proxy_timeout 12
  STUB_PROXY_HEALTH=unhealthy run --separate-stderr "$SCRIPT" up
  assert_error_hint 'the proxy is not healthy within 12s' "see 'podman logs demo.proxy', or raise proxy_timeout"
  log_lacks 'podman create --name=demo.agent.new'
}

@test "pm: a container that cannot be made new leaves the old one running" {
  local how
  "$SCRIPT" up
  mkdir mnt-home/.claude
  set_mounts .claude
  for how in STUB_FAIL=create STUB_FAIL=inspect 'STUB_WALLS=.[0].HostConfig.Privileged = true'; do
    : >"$STUB_LOG"
    run --separate-stderr env "$how" "$SCRIPT" up
    [ "$status" -eq 1 ] || { echo "$how: status $status" >&2; return 1; }
    log_lacks 'podman stop'
    [ "$(ls "$STUB_LOG.ctr/c")" = $'demo.agent\ndemo.proxy' ] || { ls "$STUB_LOG.ctr/c" >&2; return 1; }
    [ -e "$STUB_LOG.ctr/c/demo.agent/running" ]
  done
}

@test "pm: a failing podman call ends up with its last error line" {
  STUB_FAIL=create:agent run --separate-stderr "$SCRIPT" up
  assert_runtime_error 'cannot create demo.agent: stub: create failed'
  : >"$STUB_LOG"
  "$SCRIPT" down
  STUB_FAIL=start run --separate-stderr "$SCRIPT" up
  assert_runtime_error 'cannot start demo.proxy: stub: start failed'
}

@test "pm: stop and down end the agent before the proxy; down also removes the networks" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [ "$(calls)" = 'stop agent,stop proxy' ]
  # a container that Podman lists as exited can be between two restarts, so it
  # is stopped as well, without a line for it
  run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [[ $output != *Stopped* ]]
  [ "$(grep -c '^podman stop ' "$STUB_LOG")" -eq 4 ]
  run "$SCRIPT" pm down
  [ "$status" -eq 0 ]
  assert_order '^podman rm --force --volumes demo.agent$' '^podman rm --force --volumes demo.proxy$' \
    '^podman network rm demo.agent$' '^podman network rm demo.proxy$'
  : >"$STUB_LOG"
  run "$SCRIPT" pm down
  [ "$status" -eq 0 ]
  no_change
  log_lacks 'podman network rm'
}

@test "pm: a network that cannot be made leaves the containers alone" {
  STUB_FAIL=network:agent run --separate-stderr "$SCRIPT" up
  assert_runtime_error 'cannot create the network demo.agent: stub: network create failed'
  no_change
}

@test "pm: start starts the proxy first, and names up without containers" {
  run --separate-stderr "$SCRIPT" pm start
  assert_error_hint 'container demo.proxy does not exist' "run '$RUN_HINT up'"
  "$SCRIPT" up
  "$SCRIPT" stop
  : >"$STUB_LOG"
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [ "$(calls)" = 'start proxy,start agent' ]
}

@test "pm: ps lists the containers of the project, also of a broken config" {
  "$SCRIPT" up
  set_key agent working_dir Bad
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$output" = $'NAMES  IMAGE\ndemo.agent\ndemo.proxy' ]
  grep -qF "podman ps -a --filter=label=sbxctr.project=demo --format=table {{.Names}}" "$STUB_LOG"
}

@test "WS-06 pm: up with mounts that are no valid list changes nothing" {
  local v
  mkdir mnt-home/.claude
  set_mounts .claude
  "$SCRIPT" up
  : >"$STUB_LOG"
  for v in '".claude:/home/vscode/.claude"' '[1]'; do
    write_proj '[agent]' "mounts = $v"
    run --separate-stderr "$SCRIPT" pm up
    [ "$status" -eq 1 ] || { echo "$v: status $status" >&2; return 1; }
    stderr_has_line "sbxctr: error: mounts in [agent] of $PROJFILE is not a valid list"
    no_change
  done
  # S4: not valid TOML
  for v in '["a:/home/vscode/a" "b:/home/vscode/b"]' ''; do
    write_proj '[agent]' "mounts = $v"
    run --separate-stderr "$SCRIPT" pm up
    [ "$status" -eq 1 ] || { echo "$v: status $status" >&2; return 1; }
    [[ $stderr == "sbxctr: error: $PROJFILE:2: invalid TOML: "* ]] || { echo "$stderr" >&2; return 1; }
    no_change
  done
}

@test "WS-06 pm: up with a missing mount source exits 1 before any change" {
  set_mounts .nope
  run --separate-stderr "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr: error: source missing: mnt-home/.nope"
  no_change
}

# --- pm up: Git in the agent image ---

@test "pm: up checks Git in the agent after its start" {
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  assert_order '^podman start demo.agent$' '^podman exec demo.agent git --version$'
  [[ "${output,,}" != *warning* ]]
}

@test "pm: up warns about Git 2.47.3 in the agent and exits 0" {
  export STUB_EXEC_OUT="git version 2.47.3"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  local lower=${output,,}
  [[ "$lower" == *warning* ]]
  [[ "$lower" == *relative* ]]
  [[ "$lower" == *worktree* ]]
  [[ "$lower" != *"could not check"* ]]
}

@test "pm: up does not warn about Git 2.53.0 in the agent" {
  export STUB_EXEC_OUT="git version 2.53.0"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [[ "${output,,}" != *warning* ]]
  grep -q '^podman exec demo.agent git --version$' "$STUB_LOG"
}

@test "pm: up with a failing Git check warns and exits 0" {
  export STUB_EXEC_RC=1 STUB_EXEC_OUT="Error: no container"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: could not check Git in the agent"* ]]
}

@test "pm: up with unparsable Git output warns and exits 0" {
  export STUB_EXEC_OUT="something else"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: could not check Git in the agent"* ]]
}

@test "pm: git in the agent that does not end is only a warning, silent or not" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  write_proj '[agent]' 'git_author = "app"' 'git_app_name = "bot"'
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  # a second repo gets no try of its own
  cp -R "$WS/demo" "$WS/two"
  export SBXCTR_TEST_AGENT_TIME=1
  local cmd again start text
  for cmd in "tail -f /dev/null" yes; do
    start=$SECONDS
    : >"$STUB_LOG"
    STUB_EXEC_RUN=$cmd run -0 --separate-stderr "$SCRIPT" up
    # four commands with 1 s each
    [ $((SECONDS - start)) -lt 20 ]
    warned "could not check Git in the agent: 'git --version' did not end in the agent within 1s" \
      "run 'sbxctr exec git --version' to see why"
    text="'git -C /workspaces/demo config worktree.useRelativePaths true' did not end in the agent within 1s"
    warned "could not set worktree.useRelativePaths in mnt-workspaces/demo; worktrees will not resolve in the container: $text" \
      "run 'git -C $WS/demo config worktree.useRelativePaths true'"
    warned "could not set worktree.useRelativePaths in mnt-workspaces/two; worktrees will not resolve in the container: $text" \
      "run 'git -C $WS/two config worktree.useRelativePaths true'"
    log_lacks 'podman exec demo.agent git -C /workspaces/two'
    again="run 'sbxctr up' again"
    warned "could not set user.name in the agent: 'git config --global user.name bot' did not end in the agent within 1s" "$again"
    warned "could not remove user.email from the agent: 'git config --global --unset-all user.email' did not end in the agent within 1s" "$again"
    [[ $output != *'git identity Set'* ]]
  done
}

@test "WS-04 a repo with a pipe as its config holds up neither validate nor up" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  rm "$WS/demo/.git/config"
  mkfifo "$WS/demo/.git/config"
  export SBXCTR_TEST_AGENT_TIME=1
  local start=$SECONDS
  run -0 --separate-stderr "$SCRIPT" config validate
  output_has_status 'mnt-workspaces/demo/ Missing worktree.useRelativePaths is not true' \
    "run 'sbxctr up', which sets it"
  run -0 --separate-stderr "$SCRIPT" up
  log_has 'podman exec demo.agent git -C /workspaces/demo config worktree.useRelativePaths true'
  [ $((SECONDS - start)) -lt 20 ]
}

@test "pm: a warning has the last message of git in the agent, without its control characters" {
  write_proj '[agent]' 'git_author = "app"' 'git_app_name = "bot"'
  STUB_EXEC_RC=1 STUB_EXEC_ERR=$'first\nno \e[31mlock' run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'warning: could not set user.name in the agent: no ?[31mlock'* ]]
  [[ $stderr != *first* ]]
}

# --- pm proxy-restart ---

@test "V7-17 pm: proxy-restart checks the Squid files, then makes only the proxy new" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^podman run .*--network=none .*target=/ca/ca-key.pem,ro .* squid -k parse -f /config/squid.conf$' \
    '^podman create --name=demo.proxy.new ' '^podman stop demo.proxy$' '^podman start demo.proxy$'
  log_lacks 'demo.agent'
}

@test "pm: proxy-restart with a failing check exits 1 without restart" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  STUB_PARSE_RC=1 run --separate-stderr "$SCRIPT" pm proxy-restart
  assert_error_hint 'Squid cannot use the files of the proxy image; the proxy is not changed' \
    "run '$RUN_HINT update' to get a newer image"
  no_change
}

@test "pm: proxy-restart takes no other image when the settings of the images are wrong" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  write_proj '[proxy]' 'image = "a b"'
  run --separate-stderr "$SCRIPT" proxy-restart
  assert_error_hint "[proxy] image 'a b' is invalid" 'use an image name without whitespace'
  write_proj
  echo broken >sbx-local/IMAGES.lock
  run --separate-stderr "$SCRIPT" proxy-restart
  assert_error_hint 'sbx-local/IMAGES.lock:1: malformed record' "run 'sbxctr update'"
  no_change
}

@test "pm: proxy-restart without containers names up" {
  run --separate-stderr "$SCRIPT" pm proxy-restart
  assert_error_hint 'container demo.proxy does not exist' "run '$RUN_HINT up'"
  no_change
}

@test "pm: proxy-restart without podman exits 1 without restart" {
  rm "$TMP/stubs/podman"
  hide_command podman
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *podman* ]]
  no_change
}

# --- group aliases, stop/start, runtime dispatch ---

@test "alias: podman, docker, and config work like pm, dk, and cf" {
  run "$SCRIPT" podman ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = demo ]
  run "$SCRIPT" docker ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  run "$SCRIPT" cf validate
  [ "$status" -eq 0 ]
}

@test "alias: help works for the long group names" {
  local g
  for g in podman config; do
    run "$SCRIPT" "$g" --help
    [ "$status" -eq 0 ]
  done
}

# --- stop --now and down --now (IM-14) ---

# The timeouts of the podman stop calls, one per container
stop_times() {
  sed -n 's/^podman stop \(--time=[0-9]*\)\{0,1\}.*/\1/p' "$STUB_LOG" | paste -sd,
}

# stop or down with the arguments $@ from a running sandbox; sets TIMES
down_from_up() {
  "$SCRIPT" up >/dev/null
  : >"$STUB_LOG"
  run --separate-stderr "$SCRIPT" "$@"
  TIMES=$(stop_times)
}

@test "IM-14 stop --now and down --now stop each container within 3 s by default" {
  local c
  for c in "pm stop" "podman stop" stop "pm down" "podman down" down; do
    # shellcheck disable=SC2086
    down_from_up $c --now
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
    [ "$TIMES" = '--time=3,--time=3' ] || { echo "$c: $TIMES" >&2; return 1; }
    [ -z "$stderr" ]
  done
}

@test "IM-14 stop --now keeps the containers, which start again" {
  down_from_up stop --now
  [ "$status" -eq 0 ]
  output_has_status 'demo.agent Stopped'
  output_has_status 'demo.proxy Stopped'
  log_lacks 'podman rm '
  run -0 "$SCRIPT" start
}

@test "IM-14 plain down and stop keep the stop time of the containers, even with a bad down_now_timeout" {
  local c
  export SBXCTR_DOWN_NOW_TIMEOUT=bogus
  for c in down stop; do
    down_from_up "$c"
    [ "$status" -eq 0 ]
    [ "$TIMES" = , ] || { echo "$c: $TIMES" >&2; return 1; }
  done
}

@test "IM-14 down_now_timeout: env beats the project file, which beats the user file" {
  write_conf '[project]' 'down_now_timeout = "5"'
  down_from_up down --now
  [ "$TIMES" = "--time=5,--time=5" ]
  write_proj '[project]' 'down_now_timeout = "7"'
  down_from_up down --now
  [ "$TIMES" = "--time=7,--time=7" ]
  SBXCTR_DOWN_NOW_TIMEOUT=9 down_from_up pm down --now
  [ "$TIMES" = "--time=9,--time=9" ]
  SBXCTR_DOWN_NOW_TIMEOUT= down_from_up down --now
  [ "$TIMES" = "--time=7,--time=7" ]
}

@test "IM-14 down_now_timeout accepts 1 and 3600" {
  local v
  for v in 1 3600; do
    SBXCTR_DOWN_NOW_TIMEOUT=$v down_from_up pm down --now
    [ "$status" -eq 0 ] || { echo "$v: $output" >&2; return 1; }
    [ "$TIMES" = "--time=$v,--time=$v" ] || { echo "$v: $TIMES" >&2; return 1; }
  done
}

@test "IM-14 an invalid down_now_timeout dies before any change" {
  local v
  for v in 0 3601 -1 1.5 abc ' 5' 5s 99999999999999999999999999; do
    SBXCTR_DOWN_NOW_TIMEOUT=$v run --separate-stderr "$SCRIPT" pm down --now
    [ "$status" -eq 1 ] || { echo "'$v': status $status" >&2; return 1; }
    [[ "$stderr" == *"down_now_timeout '$v' is invalid"$'\n'"hint: use whole seconds from 1 to 3600"* ]] || { echo "'$v': $stderr" >&2; return 1; }
    no_change
  done
}

@test "IM-14 an invalid down_now_timeout from a file dies too" {
  write_proj '[project]' 'down_now_timeout = "0"'
  local c
  for c in stop down; do
    run --separate-stderr "$SCRIPT" "$c" --now
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"down_now_timeout '0' is invalid"$'\n'"hint: use whole seconds from 1 to 3600"* ]]
    no_change
  done
}

@test "IM-14 --now takes no value and is not repeatable" {
  run --separate-stderr "$SCRIPT" pm down --now=1
  [ "$status" -eq 2 ]
  run --separate-stderr "$SCRIPT" pm down --now --now
  assert_usage_error "pm down: --now given twice" pm
  run --separate-stderr "$SCRIPT" pm stop --now --now
  assert_usage_error "pm stop: --now given twice" pm
  run --separate-stderr "$SCRIPT" down --now extra
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"unexpected argument 'extra'"* ]]
  no_change
}

@test "IM-14 --now belongs to stop and down only" {
  local c
  for c in up start ps proxy-restart; do
    run --separate-stderr "$SCRIPT" pm "$c" --now
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown option '--now'"* ]]
  done
  no_change
}

@test "IM-14 config show lists down_now_timeout with its source" {
  run --separate-stderr "$SCRIPT" config show
  grep -Eq '^project\.down_now_timeout +3 +default$' <<<"$output"
  write_proj '[project]' 'down_now_timeout = "8"'
  run --separate-stderr "$SCRIPT" config show
  grep -Eq '^project\.down_now_timeout +8 +project$' <<<"$output"
  SBXCTR_DOWN_NOW_TIMEOUT=9 run --separate-stderr "$SCRIPT" config show
  grep -Eq '^project\.down_now_timeout +9 +env$' <<<"$output"
}

@test "OP-10 pm stop and start reject operands" {
  local c
  for c in stop start; do
    run --separate-stderr "$SCRIPT" pm "$c" extra
    assert_usage_error "pm $c: unexpected argument 'extra'" pm
  done
  no_change
}

@test "runtime: top-level commands forward to pm by default" {
  local c
  for c in up ps stop start down; do
    run "$SCRIPT" "$c"
    [ "$status" -eq 0 ] || { echo "$c: $output" >&2; return 1; }
    [ "$(ps_name)" = demo ]
  done
  run "$SCRIPT" ps extra
  [ "$status" -eq 2 ]
}

@test "runtime: SBXCTR_RUNTIME=podman in env forwards to pm" {
  SBXCTR_RUNTIME=podman run "$SCRIPT" up
  [ "$status" -eq 0 ]
  grep -q '^podman create ' "$STUB_LOG"
}

@test "runtime: SBXCTR_RUNTIME=docker forwards to the dk stub" {
  local c
  for c in up ps stop start down proxy-restart; do
    SBXCTR_RUNTIME=docker run "$SCRIPT" "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not implemented yet"* ]]
  done
  no_change
}

@test "runtime: the config file sets the runtime and env wins" {
  write_conf '[project]' 'runtime = "docker"'
  run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
  SBXCTR_RUNTIME=podman run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(ps_name)" = demo ]
  SBXCTR_RUNTIME= run "$SCRIPT" ps
  [ "$status" -eq 1 ]
}

@test "TL-02 runtime: an invalid value in env or config exits 1 before any change" {
  SBXCTR_RUNTIME=lxc run --separate-stderr "$SCRIPT" ps
  assert_error_hint "runtime is 'lxc'" "use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)"
  write_conf '[project]' 'runtime = "Podman"'
  run --separate-stderr "$SCRIPT" up
  assert_error_hint "runtime is 'Podman'" "use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)"
  no_change
}

# --- TOML config: sections, keys, values, and precedence ---

# Loads both config files through config show; warnings land in $stderr
run_load() {
  run --separate-stderr "$SCRIPT" config show
}

# Asserts that top-level commands use docker (the dk stub exits 1)
runtime_is_docker() {
  run "$SCRIPT" ps
  [ "$status" -eq 1 ] && [[ "$output" == *"not implemented yet"* ]] ||
    { echo "not docker: $status $output" >&2; return 1; }
}

# Asserts that top-level commands use podman (pm ps succeeds)
runtime_is_podman() {
  run "$SCRIPT" ps
  [ "$status" -eq 0 ] && [ "$(ps_name)" = demo ] ||
    { echo "not podman: $status $output" >&2; return 1; }
}

# Pins the copy to a plain version, so the tests do not depend on the
# repository version
plain_version() {
  set_version 5
}

# Makes the script a tagged build, whatever the repository version is
tag_version() {
  set_version 8-my_tag
}

@test "S13.1 config: every section header is accepted without a warning" {
  write_conf '[user]' '[project]' '[agent]' '[proxy]'
  write_proj '[ project ]' '[agent]' '[ proxy ]'
  run_load
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "S13.1 config: a [general] header is an unknown section and its keys are skipped" {
  write_proj '[general]' 'runtime = "docker"'
  write_conf '[general]' 'runtime = "docker"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:1: "*general* ]]
  [[ "$stderr" == *"$CONF:1: "*general* ]]
  [[ "$stderr" != *":2:"* ]]
  runtime_is_podman
}

@test "S2 config: an unknown section warns and skips its keys until the next header" {
  write_proj '[bogus]' 'runtime = "docker"' 'a.b = 1' '[project]' \
    'runtime = "podman"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:1: "*bogus* ]]
  [[ "$stderr" != *"sbxctr.toml:3:"* ]]
  [[ "$stderr" != *"sbxctr.toml:2:"* && "$stderr" != *"sbxctr.toml:4:"* ]]
  runtime_is_podman
  write_proj '[bogus]' 'runtime = "podman"' '[project]' 'runtime = "docker"'
  runtime_is_docker
}

@test "S2 config: a key before any section warns and is skipped" {
  write_proj 'runtime = "docker"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:1: "* ]]
  runtime_is_podman
}

@test "S3 config: a key in a section that does not allow it warns and is skipped" {
  plain_version
  write_proj '[agent]' "code_dir = \"$TMP/wrong\"" \
    "install_dir = \"$TMP/wrong\""
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:2: "*code_dir* ]]
  [[ "$stderr" == *"$PROJFILE:3: "*install_dir* ]]
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/.local/bin/sbxctr" ]
  [ ! -e "$TMP/wrong" ]
}

@test "S13.1 config: runtime belongs in [project] only" {
  write_proj '[agent]' 'runtime = "docker"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:2: 'runtime' is not a key of [agent]"$'\n'"hint: move it to [project]"* ]]
  runtime_is_podman
}

@test "S3 config: an unknown key warns and is skipped" {
  write_proj '[project]' 'bogus = "1"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:2: unknown key"*bogus* ]]
}

@test "S4 config: every way of TOML to write a key is read" {
  local text
  local -a texts=(
    $'[project]\nruntime = """docker"""\n'
    $'[project]\nruntime = \'\'\'\ndocker\'\'\'\n'
    $'[project]\n"runtime" = "docker"\n'
    $'project.runtime = "docker"\n'
    $'project = { runtime = "docker" }\n'
    $'[project]\r\nruntime = "docker"\r\n'
  )
  for text in "${texts[@]}"; do
    printf '%s' "$text" >"$PROJFILE"
    run_load
    [[ "$status" -eq 0 && -z "$stderr" ]] || { echo "$text: $stderr" >&2; return 1; }
    runtime_is_docker || { echo "not read: $text" >&2; return 1; }
  done
}

@test "S4 config: a file that is not valid TOML stops the command, with its line" {
  local line
  for line in 'runtime = docker' 'runtime = "docker' "runtime = 'docker" 'runtime "docker"' \
    'runtime =' 'runtime = "a\q"' 'runtime = "a" b' 'down_now_timeout = "again"' '[agent]'; do
    printf '%s\n' '[agent]' '[project]' 'down_now_timeout = "x"' "$line" >"$PROJFILE"
    run --separate-stderr "$SCRIPT" config show
    [[ "$status" -eq 1 && -z "$output" &&
      "$stderr" == "sbxctr: error: $PROJFILE:4: invalid TOML: "*$'\nhint: correct this line; '* ]] ||
      { echo "$line: $status $stderr" >&2; return 1; }
  done
}

@test "S4 config: a value of a wrong type warns and is skipped" {
  local line
  for line in 'runtime = ["docker"]' 'runtime = { a = 1 }' 'runtime = 1.5' 'runtime = 2026-12-31'; do
    write_proj '[project]' "$line" 'down_now_timeout = "x"'
    run_load
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"$PROJFILE:2: value must "* ]] || { echo "$line: $stderr" >&2; return 1; }
    runtime_is_podman
  done
}

@test "config: trailing comments, both string kinds, and escapes are read" {
  plain_version
  local -a conf=(
    "install_dir = \"$TMP/q\\\"x\" # comment"
    "install_dir = '$TMP/lit\\x' # comment"
    "install_dir = \"$TMP/h#x\""
    "install_dir = \"$TMP/t\\tn\""
  )
  local -a want=("$TMP/q\"x" "$TMP/lit\\x" "$TMP/h#x" "$TMP/t"$'\t'n)
  local i
  for i in "${!conf[@]}"; do
    write_conf '[user]' "${conf[$i]}"
    run --separate-stderr "$SCRIPT" install
    [ "$status" -eq 0 ]
    [[ "$stderr" != *"config.toml:"* ]]
    [ -f "${want[$i]}/sbxctr" ] ||
      { echo "not installed to: ${want[$i]}" >&2; return 1; }
  done
}

@test "config: integers and booleans are accepted" {
  local v
  for v in 42 -7 +3 true false; do
    write_proj '[project]' "runtime = $v"
    run_load
    [ "$status" -eq 0 ]
    [ -z "$stderr" ] || { echo "warning for $v: $stderr" >&2; return 1; }
  done
}

@test "S13.4 runtime: precedence is env, project [project], user [project], default" {
  runtime_is_podman
  write_conf '[project]' 'runtime = "docker"'
  runtime_is_docker
  write_proj '[project]' 'runtime = "podman"'
  runtime_is_podman
  write_conf '[project]' 'runtime = "podman"'
  write_proj '[project]' 'runtime = "docker"'
  runtime_is_docker
  SBXCTR_RUNTIME=podman runtime_is_podman
  export SBXCTR_RUNTIME=docker
  write_proj '[project]' 'runtime = "podman"'
  runtime_is_docker
}

@test "S6 runtime: empty values fall back to the next level" {
  write_conf '[project]' 'runtime = "docker"'
  write_proj '[project]' 'runtime = ""'
  runtime_is_docker
  write_proj '[project]' 'runtime = "podman"'
  export SBXCTR_RUNTIME=
  runtime_is_podman
}

@test "config: a user-only key in the project file is skipped, the user file wins" {
  plain_version
  write_conf '[user]' "install_dir = \"$TMP/user-bin\""
  write_proj '[project]' "install_dir = \"$TMP/proj-bin\""
  run --separate-stderr "$SCRIPT" install
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:2: 'install_dir' is a user setting"* ]]
  [ -f "$TMP/user-bin/sbxctr" ]
  [ ! -e "$TMP/proj-bin" ]
}

# --- install ---

@test "IM-09 install: refuses a tagged version without --force and writes nothing" {
  tag_version
  run "$SCRIPT" install
  [ "$status" -eq 1 ]
  [[ "$output" == *"install: version 8-my_tag is a tagged build"$'\n'"hint: use --force to continue"* ]]
  [ ! -e "$HOME/.local/bin" ]
  run "$SCRIPT" install --install-dir "$TMP/opt"
  [ "$status" -eq 1 ]
  [ ! -e "$TMP/opt" ]
}

@test "IM-04 install: usage errors come before the tagged-build guard" {
  tag_version
  run --separate-stderr "$SCRIPT" install --bogus
  assert_usage_error "install: unknown option '--bogus'" install
  run "$SCRIPT" install -h
  [ "$status" -eq 0 ]
}

@test "V7-18 install: the repository version needs --force only between releases" {
  local force=()
  repo_version
  if ! repo_is_release; then
    run --separate-stderr "$SCRIPT" install
    [ "$status" -eq 1 ]
    [[ $stderr == *"install: version $REPO_VERSION is a tagged build"* ]]
    [ ! -e "$HOME/.local/bin/sbxctr" ]
    force=(--force)
  fi
  run "$SCRIPT" install "${force[@]}"
  [ "$status" -eq 0 ]
  [ -x "$HOME/.local/bin/sbxctr" ]
  [[ $("$HOME/.local/bin/sbxctr" --version) == "sbxctr version $REPO_VERSION"* ]]
}

@test "IM-08 install: copies the script to ~/.local/bin/sbxctr with mode 755" {
  plain_version
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"$HOME/.local/bin/sbxctr Installed"* ]]
  [ -x "$HOME/.local/bin/sbxctr" ]
  [ ! -L "$HOME/.local/bin/sbxctr" ]
  [ "$(stat -c %a "$HOME/.local/bin/sbxctr")" = 755 ]
  cmp "$SCRIPT" "$HOME/.local/bin/sbxctr"
}

@test "IM-08 install: without aliases, sbxctr is the only file" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  [ "$output" = "$TMP/ibin/sbxctr Installed" ]
  [ "$(ls -A "$TMP/ibin")" = sbxctr ]
}

@test "OUT-01 OUT-10 install --console tty: done glyphs and aligned columns" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq "^ ✔ $(ere "$TMP/ibin/sbxctr") +Installed *\$" <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
  grep -Eq "^ ✔ $(ere "$TMP/ibin/sc") +Linked *\$" <<<"$(tty_lines)"
  assert_tty_columns
  no_color_codes
}

@test "OUT-12 OUT-13 install: two long targets that differ at the end stay distinguishable" {
  local d=$TMP/a-long-install-folder-name-for-this-test/with-another-long-folder-name/and-one-more
  run --separate-stderr "$SCRIPT" install --install-dir "$d" --aliases sc --no-completion --console tty
  [ "$status" -eq 0 ]
  max_columns 120
  grep -Eq '^ ✔ \.\.\..*/sbxctr +Installed$' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -Eq '^ ✔ \.\.\..*/sc +Linked$' <<<"$output"
  [ "$(tail -n 1 <<<"$output")" = "hint: use '--console plain' to see the full content" ]
}

@test "OUT-04 install: an invalid --console is a usage error and installs nothing" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --console x
  assert_usage_error "install: --console 'x' is invalid" install '' 'use auto, tty, or plain'
  [ ! -e "$TMP/ibin" ]
}

@test "OUT-07 install status lines carry no program prefix" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  no_prog_prefix
}

@test "IM-08 install: through an alias, the installed copy reports the version of sbxctr" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  run "$TMP/ibin/sbxctr" -v
  [ "$output" = "sbxctr version 5" ]
  run "$TMP/ibin/sc" -v
  [ "$output" = "sbxctr version 5" ]
}

@test "IM-08 install: one symlink per alias, in list order, after sbxctr" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc,sbx --no-completion
  [ "$status" -eq 0 ]
  [ "$(readlink "$TMP/ibin/sc")" = sbxctr ]
  [ "$(readlink "$TMP/ibin/sbx")" = sbxctr ]
  [ "$output" = "$TMP/ibin/sbxctr Installed
$TMP/ibin/sc Linked
$TMP/ibin/sbx Linked" ]
}

@test "IM-08 install: --aliases takes a separate value and trims items (OP-12)" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases ' sc , sbx,' --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/sc" ] && [ -L "$TMP/ibin/sbx" ]
}

@test "IM-06 install: reserved alias names are a usage error" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc,sbxctr
  assert_usage_error "install: alias 'sbxctr' is reserved" install
  [ ! -e "$TMP/ibin" ]
}

@test "IM-06 install: invalid and duplicate aliases are a usage error" {
  plain_version
  local bad
  for bad in 'a/b' '.x' '-x' 'a b'; do
    run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases="$bad"
    assert_usage_error "install: invalid alias '$bad'" install '' \
      "use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"
  done
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc,sbx,sc
  assert_usage_error "install: --aliases lists 'sc' twice" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=a --aliases=b
  assert_usage_error "install: --aliases given twice" install
  [ ! -e "$TMP/ibin" ]
}

@test "IM-06 install: the aliases key in the user file is used" {
  plain_version
  write_conf '[user]' 'aliases = "sc,sbx"'
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/sc" ] && [ -L "$TMP/ibin/sbx" ]
}

@test "IM-06 install: SBXCTR_ALIASES wins over the user file" {
  plain_version
  write_conf '[user]' 'aliases = "sc"'
  SBXCTR_ALIASES=envx run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/envx" ]
  [ ! -e "$TMP/ibin/sc" ]
}

@test "IM-06 install: an empty --aliases= overrides the key with an empty list" {
  plain_version
  write_conf '[user]' 'aliases = "sc"'
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases= --no-completion
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/ibin/sc" ]
  [ -f "$TMP/ibin/sbxctr" ]
}

@test "IM-06 install: --aliases beats the key, which is not read" {
  plain_version
  write_conf '[user]' 'aliases = "bad/x"'
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/sc" ]
  [[ "$stderr" != *alias* ]]
}

@test "IM-06 install: the aliases key is not read from the project file" {
  plain_version
  write_proj '[project]' 'aliases = "sc"'
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/ibin/sc" ]
}

@test "IM-06 install: bad items in the key are skipped with warnings" {
  plain_version
  write_conf '[user]' 'aliases = "sc,a/b,sbxctr,sc,ok"'
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/sc" ] && [ -L "$TMP/ibin/ok" ]
  [[ "$stderr" == *"sbxctr: warning: skipping alias 'a/b': the name is invalid"$'\n'"hint: use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"* ]]
  [[ "$stderr" == *"skipping alias 'sbxctr': the name is reserved"* ]]
  [[ "$stderr" == *"skipping alias 'sc': listed twice"* ]]
}

@test "IM-07 install: completion follows SHELL bash by default" {
  plain_version
  SHELL=/usr/bin/bash run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc
  [ "$status" -eq 0 ]
  local d=$XDG_DATA_HOME/bash-completion/completions
  [ -f "$d/sbxctr" ]
  [ "$(readlink "$d/sc")" = sbxctr ]
  [ ! -e "$XDG_DATA_HOME/zsh" ]
  [[ "$stderr" != *"SHELL is"* ]]
}

@test "IM-07 install: completion follows SHELL zsh by default" {
  plain_version
  SHELL=/opt/homebrew/bin/zsh run "$SCRIPT" install --install-dir "$TMP/ibin"
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/zsh/site-functions/_sbxctr" ]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ]
  output_has_line "add this line to ~/.zshrc before compinit:"
  output_has_line "  fpath=($XDG_DATA_HOME/zsh/site-functions \$fpath)"
}

@test "IM-07 install: any other SHELL warns and skips completion" {
  plain_version
  SHELL=/usr/bin/fish run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr: warning: SHELL is '/usr/bin/fish', not bash or zsh; no completion installed"$'\n'"hint: use '--completion bash' or '--completion zsh'"* ]]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ] && [ ! -e "$XDG_DATA_HOME/zsh" ]
  [ -f "$TMP/ibin/sbxctr" ]
  SHELL= run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --force
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"SHELL is '', not bash or zsh; no completion installed"* ]]
  unset SHELL
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --force
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"SHELL is '', not bash or zsh"* ]]
}

@test "IM-07 install: --completion lists the shells and ignores SHELL" {
  plain_version
  SHELL=/usr/bin/fish run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --completion=zsh,bash
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/zsh/site-functions/_sbxctr" ]
  [ -f "$XDG_DATA_HOME/bash-completion/completions/sbxctr" ]
  [[ "$stderr" != *"SHELL is"* ]]
  [[ "$output" == *"$XDG_DATA_HOME/zsh/site-functions/_sbxctr Written"*"$XDG_DATA_HOME/bash-completion/completions/sbxctr Written"* ]]
}

@test "IM-07 install: --no-completion installs no completion and does not warn" {
  plain_version
  SHELL=/usr/bin/fish run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ] && [ ! -e "$XDG_DATA_HOME/zsh" ]
  [[ "$stderr" != *"SHELL is"* ]]
  SHELL=/bin/bash run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --force
  [ "$status" -eq 0 ]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ]
}

@test "IM-04 install: --completion and --no-completion exclude each other" {
  plain_version
  run --separate-stderr "$SCRIPT" install --completion=bash --no-completion
  assert_usage_error "install: --completion and --no-completion exclude each other" install
  run --separate-stderr "$SCRIPT" install --no-completion --completion=bash
  assert_usage_error "install: --no-completion and --completion exclude each other" install
}

@test "IM-04 install: --completion needs an item and knows only bash and zsh" {
  plain_version
  run --separate-stderr "$SCRIPT" install --completion=
  assert_usage_error "install: --completion needs a value" install
  run --separate-stderr "$SCRIPT" install --completion=' , '
  assert_usage_error "install: --completion needs a value" install
  run --separate-stderr "$SCRIPT" install --completion=bash,fish
  assert_usage_error "install: unknown shell 'fish'" install '' 'use bash or zsh'
  run --separate-stderr "$SCRIPT" install --completion=bash,bash
  assert_usage_error "install: --completion lists 'bash' twice" install
  [ ! -e "$HOME/.local" ]
}

@test "IM-04 install: no operands are accepted" {
  plain_version
  run --separate-stderr "$SCRIPT" install extra
  assert_usage_error "install: unexpected argument 'extra'" install
}

@test "IM-11 install: the example output, in order" {
  plain_version
  mkdir -p "$TMP/home2"
  HOME=$TMP/home2 XDG_DATA_HOME= run --separate-stderr "$SCRIPT" install \
    --install-dir "$TMP/home2/bin" --aliases=sc --completion=bash,zsh
  [ "$status" -eq 0 ]
  local h=$TMP/home2
  [ "$output" = "$h/bin/sbxctr Installed
$h/bin/sc Linked
$h/.local/share/bash-completion/completions/sbxctr Written
$h/.local/share/bash-completion/completions/sc Linked
$h/.local/share/zsh/site-functions/_sbxctr Written

add this line to ~/.zshrc before compinit:
  fpath=($h/.local/share/zsh/site-functions \$fpath)" ]
  warned "$h/bin is not on PATH" \
    "add this line to the startup file of your shell: 'export PATH=\"$h/bin:\$PATH\"'"
}

@test "IM-05 install: --install-dir wins over the env var and the config file" {
  plain_version
  write_conf '[user]' "install_dir = \"$TMP/conf-bin\""
  SBXCTR_INSTALL_DIR=$TMP/env-bin run "$SCRIPT" install --install-dir "$TMP/opt/bin"
  [ "$status" -eq 0 ]
  [ -f "$TMP/opt/bin/sbxctr" ]
  [ ! -e "$TMP/env-bin" ] && [ ! -e "$TMP/conf-bin" ]
  [[ "$output" == *"$TMP/opt/bin/sbxctr Installed"* ]]
}

@test "IM-05 install: the env var wins over the config file, which wins over the default" {
  plain_version
  write_conf '[user]' "install_dir = \"$TMP/conf-bin\""
  SBXCTR_INSTALL_DIR=$TMP/env-bin run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$TMP/env-bin/sbxctr" ]
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$TMP/conf-bin/sbxctr" ]
  [ ! -e "$HOME/.local/bin" ]
}

@test "IM-05 install: expands ~/ in --install-dir, in the env var, and in the config file" {
  plain_version
  run "$SCRIPT" install --install-dir '~/a'
  [ "$status" -eq 0 ]
  [ -f "$HOME/a/sbxctr" ]
  SBXCTR_INSTALL_DIR='~/b' run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/b/sbxctr" ]
  write_conf '[user]' 'install_dir = "~/c"'
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/c/sbxctr" ]
}

# Runs install with args $@ into $TMP/i/bin, whose text has extra slashes, and
# fails when a printed path or a link differs from the clean path (PA-01)
clean_install() {
  local d=$TMP/i/bin
  run --separate-stderr "$SCRIPT" install --aliases=sc "$@"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "$d/sbxctr Installed
$d/sc Linked" ] || { echo "$output" >&2; return 1; }
  [[ $stderr == *"warning: $d is not on PATH"* && $stderr != *//* ]] ||
    { echo "$stderr" >&2; return 1; }
  rm -r "$TMP/i"
}

@test "PA-01 install: a trailing slash and double slashes are removed from every source" {
  plain_version
  local v
  for v in "$TMP/i/bin/" "$TMP/i/bin//" "$TMP//i///bin"; do
    clean_install --no-completion --install-dir "$v"
    SBXCTR_INSTALL_DIR=$v clean_install --no-completion
    write_conf '[user]' "install_dir = \"$v\""
    clean_install --no-completion
    rm "$CONF"
  done
}

@test "PA-01 install: the completion folders have no double slashes" {
  plain_version
  XDG_DATA_HOME=$TMP/x// run --separate-stderr "$SCRIPT" install --install-dir "$TMP/i/bin" --completion bash,zsh
  [ "$status" -eq 0 ]
  output_has_line "$TMP/x/bash-completion/completions/sbxctr Written"
  output_has_line "$TMP/x/zsh/site-functions/_sbxctr Written"
  [ -f "$TMP/x/zsh/site-functions/_sbxctr" ]
  [[ $output != *//* ]]
}

@test "PA-01 install: the slashes are removed after ~/ is expanded, also in the default" {
  plain_version
  run --separate-stderr "$SCRIPT" install --no-completion --install-dir '~//a/'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$HOME/a/sbxctr Installed" ]
  # HOME with a trailing slash gives the default folder
  HOME=$HOME/ run --separate-stderr "$SCRIPT" install --no-completion
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$HOME/.local/bin/sbxctr Installed" ]
}

@test "IM-09 install: an existing copy needs --force and is replaced atomically" {
  plain_version
  mkdir -p "$TMP/ibin"
  echo old >"$TMP/ibin/sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sbxctr exists"$'\n'"hint: use --force to replace it"* ]]
  [ "$(cat "$TMP/ibin/sbxctr")" = old ]
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --force
  [ "$status" -eq 0 ]
  cmp "$SCRIPT" "$TMP/ibin/sbxctr"
  [ "$(find "$TMP/ibin" -mindepth 1 | wc -l)" -eq 1 ]
}

@test "IM-09 install: a second run needs --force, also for links with the wanted value" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  rm "$TMP/ibin/sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sc exists"$'\n'"hint: use --force to replace it"* ]]
  [ ! -e "$TMP/ibin/sbxctr" ]
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion --force
  [ "$status" -eq 0 ]
  [ -f "$TMP/ibin/sbxctr" ] && [ -L "$TMP/ibin/sc" ]
}

@test "IM-09 install: an existing alias link or completion file is checked before any write" {
  plain_version
  mkdir -p "$TMP/ibin"
  echo x >"$TMP/ibin/sc"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sc exists"$'\n'"hint: use --force to replace it"* ]]
  [ ! -e "$TMP/ibin/sbxctr" ]
  local d=$XDG_DATA_HOME/zsh/site-functions
  mkdir -p "$d"
  echo x >"$d/_sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/ibin2" --completion=zsh
  [ "$status" -eq 1 ]
  [[ "$output" == *"$d/_sbxctr exists"$'\n'"hint: use --force to replace it"* ]]
  [ ! -e "$TMP/ibin2" ]
}

@test "IM-09 install: a dangling symlink counts as existing" {
  plain_version
  mkdir -p "$TMP/ibin"
  ln -s nowhere "$TMP/ibin/sc"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sc exists"$'\n'"hint: use --force to replace it"* ]]
  [ "$(readlink "$TMP/ibin/sc")" = nowhere ]
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion --force
  [ "$status" -eq 0 ]
  [ "$(readlink "$TMP/ibin/sc")" = sbxctr ]
}

@test "IM-09 install: a folder target is refused, also with --force" {
  plain_version
  mkdir -p "$TMP/ibin/sbxctr" "$TMP/real"
  ln -s ../real "$TMP/ibin/sc"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sbxctr is a folder"$'\n'"hint: $FOLDER_FIX"* ]]
  rmdir "$TMP/ibin/sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sc is a folder"$'\n'"hint: $FOLDER_FIX"* ]]
  [ ! -e "$TMP/ibin/sbxctr" ] && [ -z "$(ls -A "$TMP/real")" ]
}

@test "IM-12 install: --force replaces the link sbxctr of version 10, and leaves its file" {
  plain_version
  mkdir -p "$TMP/ibin"
  echo old >"$TMP/ibin/sbxctr.sh"
  ln -s sbxctr.sh "$TMP/ibin/sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --force
  [ "$status" -eq 0 ]
  [ ! -L "$TMP/ibin/sbxctr" ]
  cmp "$SCRIPT" "$TMP/ibin/sbxctr"
  [ "$(cat "$TMP/ibin/sbxctr.sh")" = old ]
}

@test "IM-12 install: an alias dropped from the list keeps its old link" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases= --no-completion --force
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/sc" ]
}

@test "IM-12 install: shell startup files are never edited" {
  plain_version
  echo keep >"$HOME/.zshrc"
  echo keep >"$HOME/.bashrc"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --completion=bash,zsh
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.zshrc")" = keep ] && [ "$(cat "$HOME/.bashrc")" = keep ]
}

@test "IM-09 install: the same file as source and target exits 1" {
  plain_version
  mkdir -p "$TMP/ibin"
  cp "$SCRIPT" "$TMP/ibin/sbxctr"
  run "$TMP/ibin/sbxctr" install --install-dir "$TMP/ibin" --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"same file"* ]]
  ln -s "$TMP/ibin/sbxctr" "$TMP/ibin2"
  run "$TMP/ibin2" install --install-dir "$TMP/ibin" --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"same file"* ]]
}

@test "IM-10 install: warns when the folder is not on PATH and not when it is" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/off"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: $TMP/off is not on PATH"* ]]
  PATH=$TMP/on:$PATH run "$SCRIPT" install --install-dir "$TMP/on"
  [ "$status" -eq 0 ]
  [[ "$output" != *"not on PATH"* ]]
}

@test "IM-04 install: an unknown option or a missing value exits 2 with the two-line error" {
  plain_version
  run --separate-stderr "$SCRIPT" install --bogus
  assert_usage_error "install: unknown option '--bogus'" install
  run --separate-stderr "$SCRIPT" install --install-dir
  assert_usage_error "install: --install-dir needs a value" install
  run --separate-stderr "$SCRIPT" install --aliases
  assert_usage_error "install: --aliases needs a value" install
  [ ! -e "$HOME/.local/bin" ]
}

# --- install --force on a tagged build (ISSUE-13) ---

@test "ISSUE-13 IM-09 install: --force installs a tagged build with its links and completion" {
  tag_version
  local bin=$HOME/.local/bin bd=$XDG_DATA_HOME/bash-completion/completions
  local zd=$XDG_DATA_HOME/zsh/site-functions
  run --separate-stderr "$SCRIPT" install --aliases=sc --completion=bash,zsh --force
  [ "$status" -eq 0 ]
  output_has_line "$bin/sbxctr Installed"
  output_has_line "$bin/sc Linked"
  output_has_line "$bd/sbxctr Written"
  output_has_line "$zd/_sbxctr Written"
  [ -x "$bin/sbxctr" ]
  [ ! -L "$bin/sbxctr" ]
  cmp "$SCRIPT" "$bin/sbxctr"
  [ "$(readlink "$bin/sc")" = sbxctr ]
  [ "$(readlink "$bd/sc")" = sbxctr ]
  [ "$(tail -n 1 "$bd/sbxctr")" = "complete -F _sbxctr sbxctr sc" ]
  [ "$(head -n 1 "$zd/_sbxctr")" = "#compdef sbxctr sc" ]
  run "$bin/sbxctr" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr version 8-my_tag" ]
}

@test "ISSUE-13 IM-09 install: --force on a tagged build replaces every existing target" {
  tag_version
  local bd=$XDG_DATA_HOME/bash-completion/completions
  local zd=$XDG_DATA_HOME/zsh/site-functions
  mkdir -p "$TMP/ibin" "$bd" "$zd"
  echo old >"$TMP/ibin/sbxctr"
  ln -s nowhere "$TMP/ibin/sc"
  echo old >"$bd/sbxctr"
  echo old >"$bd/sc"
  echo old >"$zd/_sbxctr"
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --completion=bash,zsh --force
  [ "$status" -eq 0 ]
  cmp "$SCRIPT" "$TMP/ibin/sbxctr"
  [ "$(readlink "$TMP/ibin/sc")" = sbxctr ]
  [ "$(find "$TMP/ibin" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" = $'sbxctr\nsc' ]
  [ "$(tail -n 1 "$bd/sbxctr")" = "complete -F _sbxctr sbxctr sc" ]
  [ "$(readlink "$bd/sc")" = sbxctr ]
  [ "$(find "$bd" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" = $'sbxctr\nsc' ]
  [ "$(head -n 1 "$zd/_sbxctr")" = "#compdef sbxctr sc" ]
  [ "$(ls -A "$zd")" = _sbxctr ]
}

@test "ISSUE-13 IM-09 install: a tagged build without --force fails before the config is read and writes nothing" {
  tag_version
  mkdir -p "$TMP/ibin"
  echo old >"$TMP/ibin/sbxctr"
  write_conf '[project]' 'bogus = "1"'
  local before
  before=$(tree_sum "$TMP")
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --completion=bash,zsh
  assert_error_hint "install: version 8-my_tag is a tagged build" "use --force to continue"
  [ -z "$output" ]
  [ "$(tree_sum "$TMP")" = "$before" ]
}

@test "ISSUE-13 IM-04 IM-06 install: --force on a tagged build keeps the option, alias, and shell usage errors" {
  tag_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --force --bogus
  assert_usage_error "install: unknown option '--bogus'" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc,sbxctr --force
  assert_usage_error "install: alias 'sbxctr' is reserved" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=a/b --force
  assert_usage_error "install: invalid alias 'a/b'" install '' \
    "use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --completion=bash,fish --force
  assert_usage_error "install: unknown shell 'fish'" install '' 'use bash or zsh'
  [ ! -e "$TMP/ibin" ]
  [ ! -e "$XDG_DATA_HOME" ]
  # Without the error, the same options install the tagged build
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion --force
  [ "$status" -eq 0 ]
  [ -f "$TMP/ibin/sbxctr" ]
}

@test "ISSUE-13 IM-09 install: --force on a tagged build still refuses a folder and the same file, and writes nothing" {
  tag_version
  local zd=$XDG_DATA_HOME/zsh/site-functions
  mkdir -p "$zd/_sbxctr"
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --completion=zsh --force
  assert_error_hint "$zd/_sbxctr is a folder" "$FOLDER_FIX"
  [ ! -e "$TMP/ibin" ]
  [ -z "$(ls -A "$zd/_sbxctr")" ]
  rm -r "$XDG_DATA_HOME"
  mkdir -p "$TMP/ibin"
  cp "$SCRIPT" "$TMP/ibin/sbxctr"
  run --separate-stderr "$TMP/ibin/sbxctr" install --install-dir "$TMP/ibin" --aliases=sc --completion=zsh --force
  assert_runtime_error "$TMP/ibin/sbxctr and $TMP/ibin/sbxctr are the same file"
  [ "$(ls -A "$TMP/ibin")" = sbxctr ]
  [ ! -e "$XDG_DATA_HOME" ]
}

# --- repo files (LY-02, LY-03) ---

# The repository checkout under test
REPO_ROOT=$BATS_TEST_DIRNAME/..

@test "repo: code files use SBXI_ and SBXCTR_ names, not the old internal names" {
  run grep -nwE 'SBX_(NAME|MOUNT_TARGETS)|SBXCTR_(NAME|MOUNT_TARGETS)|egress-proxy' \
    "$REPO_ROOT"/tests/live/acceptance.sh "$REPO_ROOT"/src/*.rs
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

# --- user and project file names (S1) ---

@test "IM-05 install: an empty --install-dir is a usage error" {
  run "$SCRIPT" install --install-dir ''
  [ "$status" -eq 2 ]
}

@test "S1 config: an empty XDG_CONFIG_HOME means ~/.config and the file is config.toml" {
  export XDG_CONFIG_HOME=
  run "$SCRIPT" config gen --user
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.config/sbxctr/config.toml Written" ]
  [ -f "$HOME/.config/sbxctr/config.toml" ]
  [ ! -e "$HOME/.config/sbxctr/sbxctr.conf" ]
}

@test "S1 config: the user file is config.toml and a user sbxctr.conf is not read" {
  mkdir -p "$(dirname "$CONF")"
  printf '[project]\nruntime = "docker"\n' >"$(dirname "$CONF")/sbxctr.conf"
  runtime_is_podman
  write_conf '[project]' 'runtime = "docker"'
  runtime_is_docker
}

@test "S1 config: the project file is sbxctr.toml and a project sbxctr.conf is not read" {
  printf '[project]\nruntime = "docker"\n' >"$DEMO/sbxctr.conf"
  runtime_is_podman
  write_proj '[project]' 'runtime = "docker"'
  runtime_is_docker
}

@test "S9 config: the generated and the init-written files load without warnings" {
  fake_git_version 2.56.1
  run "$SCRIPT" config gen --user
  [ "$status" -eq 0 ]
  run_load
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* ]]
  [ -f "$PROJ/sbxctr.toml" ]
  cd "$PROJ"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

# --- test helper hide_command ---

@test "helper: hide_command hides the tool, keeps the rest, and is fast" {
  stub_tool_fake() { printf '#!/usr/bin/env bash\necho stub\n' >"$TMP/stubs/$1"; chmod +x "$TMP/stubs/$1"; }
  stub_tool_fake jq
  # Fast means a few commands per PATH folder, not some per file: count them,
  # because the run time depends on the machine and its load. The count stops
  # above the limit, so a slow helper fails at once
  local n max
  local -a dirs
  IFS=: read -ra dirs <<<"$PATH"
  max=$((4 * ${#dirs[@]} + 10))
  n=$(
    set -T
    n=0
    trap '((++n <= max)) || { echo "$n"; exit; }' DEBUG
    hide_command jq
    trap - DEBUG
    echo "$n"
  )
  [ "$n" -ge "${#dirs[@]}" ]
  [ "$n" -le "$max" ] || {
    echo "hide_command ran more than $max commands for ${#dirs[@]} folders" >&2
    return 1
  }
  hide_command jq
  run ! command -v jq
  command -v bash sed awk git
}
