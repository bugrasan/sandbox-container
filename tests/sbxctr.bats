#!/usr/bin/env bats
# Tests of sbxctr.sh (docs/spec-cli.md IM, TL-02, CF-06, ER-07, V7; docs/
# spec-toml-config.md S1 to S6; docs/spec-layout-v2.md CM-01, LY-02): dk,
# project context, pm, repo files, base files, install, and TOML parsing; no
# container engine needed. Option parsing, help, messages, and version:
# sbxctr-help.bats; config group: sbxctr-cf.bats; init: sbxctr-init.bats;
# completion and the sourcing guard: sbxctr-completion.bats; the layout v2
# rules: sbxctr-layout.bats, sbxctr-shadow.bats, and sbxctr-images.bats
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
  no_compose_call
}

@test "IM-02 pm without a command prints the group help and exits 0" {
  run --separate-stderr "$SCRIPT" pm
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh pm <command> [options]"* ]]
  [ -z "$stderr" ]
  no_compose_call
}

@test "IM-02 pm ps with an extra operand is an unexpected argument" {
  run --separate-stderr "$SCRIPT" pm ps extra
  assert_usage_error "pm ps: unexpected argument 'extra'" pm
  no_compose_call
}

@test "IM-02 pm up with an unknown option names pm up" {
  run --separate-stderr "$SCRIPT" pm up --bogus
  assert_usage_error "pm up: unknown option '--bogus'" pm
  no_compose_call
}

@test "IM-02 the top-level shortcut errors use the shortcut name" {
  run --separate-stderr "$SCRIPT" ps extra
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"unexpected argument 'extra'"* ]]
  [[ "$stderr" == *"hint: see 'sbxctr.sh help"* ]]
  no_compose_call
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
  no_compose_call
}

@test "IM-03 dk -h prints the command help first" {
  run "$SCRIPT" dk -h
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr.sh dk" ]
  output_has_line "Docker runtime; not implemented yet."
  no_compose_call
}

# --- project context ---

@test "CM-01 context: the root is found from the root, sbx-local/, mnt-home/, and a repo subfolder" {
  mkdir -p "$WS/demo/src" "$DEMO/mnt-home/x"
  local d
  for d in "$DEMO" "$LOCAL" "$DEMO/mnt-home/x" "$WS/demo/src"; do
    cd "$d"
    run "$SCRIPT" pm ps
    [ "$status" -eq 0 ] || { echo "$d: $output" >&2; return 1; }
    [ "$(compose_args)" = "$PS_ARGS" ]
    [ "$(compose_var SBXI_NAME)" = demo ]
    [[ "$(compose_var COMPOSE_FILE)" == "$BASE/compose.yaml:"* ]]
  done
}

@test "CF-06 CM-02 context: the nearest sbxctr.toml wins and a folder named sbxctr.toml is no marker" {
  mkdir -p "$WS/demo/sbxctr.toml"
  cd "$WS/demo"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = demo ]
  mkdir "$DEMO/sub"
  with_name sub </dev/null >"$DEMO/sub/sbxctr.toml"
  cd "$DEMO/sub"
  run --separate-stderr "$SCRIPT" pm ps
  assert_error_hint "$DEMO/sub/sbx-base missing" "run 'sbxctr.sh update --base'"
}

@test "CM-01 context: a project that the agent of another project can write is refused" {
  ! is_script || skip "only the binary: the Bash script uses the project (AD-93)"
  local m d
  for m in mnt-workspaces mnt-home; do
    d=$DEMO/$m/repo/deep
    mkdir -p "$d/x" "$d/sbx-base"
    with_name sub </dev/null >"$d/sbxctr.toml"
    printf 'touch %q\n' "$TMP/planted" >"$d/sbx-base/acceptance.sh"
    cd "$d/x"
    run --separate-stderr "$SCRIPT" test
    [ "$status" -eq 1 ]
    assert_error_hint "$d/sbxctr.toml is refused: the agent of $DEMO can write in $m/" \
      "run 'sbxctr.sh' in $DEMO, or move this project out of it"
    run --separate-stderr "$SCRIPT" config show
    [[ $output != *sub* ]]
    [ ! -e "$TMP/planted" ]
  done
}

@test "CM-01 context: a project between the planted one and the outer one does not hide it" {
  ! is_script || skip "only the binary: the Bash script uses the project (AD-93)"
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
  [ "$(compose_var SBXI_NAME)" = demo ]
}

@test "context: a leftover .sbxctr or sbxctr.conf is ignored and is no marker" {
  local old
  for old in .sbxctr sbxctr.conf; do
    mv "$DEMO/sbxctr.toml" "$DEMO/$old"
    run --separate-stderr "$SCRIPT" pm ps
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"no sbxctr.toml in"* ]]
    [[ "$stderr" != *".sbxctr"* && "$stderr" != *"sbxctr.conf"* ]]
    no_compose_call
    mv "$DEMO/$old" "$DEMO/sbxctr.toml"
  done
}

@test "ER-07 V7-20 context: no marker exits 1 with the error and hint lines and writes nothing" {
  rm "$PROJFILE"
  local before cmd
  before=$(tree_sum "$DEMO")
  for cmd in "config show --project" "config mounts" "pm up" "ps" "update" \
    "shadow squid.conf" "diff squid.conf"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $cmd
    assert_error_hint "no project root found: no sbxctr.toml in $DEMO or above" \
      "run 'sbxctr.sh init --here' in the project folder, or create a project with 'init'" ||
      { echo "cmd: $cmd" >&2; return 1; }
  done
  no_compose_call
  log_lacks curl
  [ "$(tree_sum "$DEMO")" = "$before" ]
}

@test "WS-07 context: the name is [project] name, also in a moved or renamed folder" {
  mv "$DEMO" "$TMP/Moved.Folder"
  cd "$TMP/Moved.Folder/mnt-home"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(compose_var SBXI_NAME)" = demo ]
}

@test "WS-07 context: valid names, also worktrees, digits first, and 31 characters" {
  local n
  for n in worktrees 9lives a_b-c_ x "$(printf 'a%.0s' {1..31})"; do
    set_key project name "$n"
    run --separate-stderr "$SCRIPT" pm ps
    [ "$status" -eq 0 ] || { echo "$n: $stderr" >&2; return 1; }
    [ "$(compose_var SBXI_NAME)" = "$n" ]
  done
}

@test "WS-07 context: an invalid name exits 1 before any compose call" {
  local n
  for n in Bad _x -x 'a b' a.b "$(printf 'a%.0s' {1..32})"; do
    set_key project name "$n"
    run --separate-stderr "$SCRIPT" up
    assert_runtime_error "[project] name '$n' is invalid" || return 1
    [[ $stderr == *"hint: use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31; set name = "* ]] || { echo "$stderr" >&2; return 1; }
  done
  no_compose_call
}

@test "WS-07 RV-15 context: without a name every project command exits 1 and suggests one" {
  mv "$DEMO" "$TMP/_My..App-"
  cd "$TMP/_My..App-"
  : >sbxctr.toml
  local cmd
  for cmd in up ps down "exec" "config mounts" "shadow squid.conf" "diff squid.conf"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $cmd
    assert_error_hint "[project] name is not set in $PWD/sbxctr.toml" \
      'add name = "my-app" under [project]' || { echo "cmd: $cmd" >&2; return 1; }
  done
  no_compose_call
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

@test "WS-07 config show, path, gen, and keys work without a valid name" {
  local toml cmd
  for toml in '# none' '[project]\nname = "Bad Name"'; do
    printf "$toml\n" >"$PROJFILE"
    for cmd in "config show" "config path" "config gen --project --dry-run" "config keys"; do
      # shellcheck disable=SC2086
      run --separate-stderr "$SCRIPT" $cmd
      [ "$status" -eq 0 ] || { echo "$cmd: $stderr" >&2; return 1; }
      [ -z "$stderr" ] || { echo "$cmd: $stderr" >&2; return 1; }
    done
  done
}

# Copy of the script outside any project, as installed in ~/.local/bin
installed_copy() {
  mkdir -p "$TMP/bin"
  cp "$SCRIPT" "$TMP/bin/sbxctr"
  INSTALLED=$TMP/bin/sbxctr
}

@test "context: a script copy of another project uses the project of the current folder" {
  rsync -a "$DEMO/" "$TMP/_other/"
  set_key_in "$TMP/_other/sbxctr.toml" project name other
  cd "$TMP/_other/mnt-home"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = other ]
  [[ "$(compose_var COMPOSE_FILE)" == "$TMP/_other/sbx-base/compose.yaml:"* ]]
}

@test "context: an installed copy outside any project exits 1" {
  installed_copy
  cd "$TMP"
  run "$INSTALLED" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"no sbxctr.toml in $TMP or above"$'\n'"hint: run 'sbxctr init --here' in the project folder"* ]]
  [[ "$output" == "sbxctr: error: no project root found"* ]]
  no_compose_call
}

@test "V7-18 CM-01 context: an installed copy of any version runs without a version warning" {
  installed_copy
  local v
  for v in 5 9 8-my_tag; do
    set_version "$v" "$INSTALLED"
    cd "$DEMO/mnt-home"
    run --separate-stderr "$INSTALLED" pm ps
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    [ -z "$stderr" ] || { echo "$v: $stderr" >&2; return 1; }
    [ "$(compose_args)" = "$PS_ARGS" ]
  done
}

@test "V7-18 IM-09 a tagged version with '_' prints with -v and install refuses it" {
  tag_version
  run "$SCRIPT" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh version 8-my_tag" ]
  run "$SCRIPT" install
  [ "$status" -eq 1 ]
  [[ "$output" == *"install: version 8-my_tag is a tagged build"$'\n'"hint: use --force to continue"* ]]
}

@test "context: a symlink to the script works from a project folder" {
  mkdir "$TMP/lbin"
  ln -s "$SCRIPT" "$TMP/lbin/sbxctr.sh"
  cd "$DEMO"
  run "$TMP/lbin/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = demo ]
  [[ "$(compose_var COMPOSE_FILE)" == "$BASE/compose.yaml:"* ]]
}

@test "context: pm and config validate read the config file" {
  write_conf '[project]' 'bogus = "1"'
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" == *"$CONF:2: unknown key"*bogus* ]]
  [ "$(compose_args)" = "$PS_ARGS" ]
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
  [[ "$stderr" == "sbxctr.sh: warning: $CONF:2: unknown key"* ]]
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$(grep -c "warning: .*unknown key" <<<"$stderr")" -eq 1 ]
}

@test "context: an installed copy in a folder named sandbox finds the project" {
  mkdir -p "$TMP/home-bin/sandbox"
  cp "$SCRIPT" "$TMP/home-bin/sandbox/sbxctr.sh"
  cd "$WS/demo"
  run "$TMP/home-bin/sandbox/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = demo ]
}

@test "V7-20 context: hints name the invoked command" {
  installed_copy
  remove_base squid.conf
  cd "$LOCAL"
  run --separate-stderr "$INSTALLED" pm ps
  assert_runtime_error "squid.conf missing in sbx-base/ and sbx-local/" sbxctr "run 'sbxctr update --base'"
  run --separate-stderr "$SCRIPT" pm ps
  assert_error_hint "squid.conf missing in sbx-base/ and sbx-local/" "run 'sbxctr.sh update --base'"
  [[ "$stderr" != *"./sbxctr.sh"* ]]
}

# --- pm: compose call and exports ---

@test "pm: ps runs docker-compose ps -a with its table format, without -f options" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "$PS_ARGS" ]
}

@test "pm: down and up run the matching compose commands" {
  run "$SCRIPT" pm down
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "down -v" ]
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d" ]
}

@test "pm: exports SBXI_NAME, not SBX_NAME" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  compose_call | grep -q ' SBXI_NAME=demo '
  compose_call | grep -q ' SBX_NAME= '
}

@test "pm: exports AGENT_UID, AGENT_GID, and DOCKER_HOST" {
  export AGENT_UID=4242 AGENT_GID=4343
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var AGENT_UID)" = 1000 ]
  [ "$(compose_var AGENT_GID)" = 1000 ]
  [ "$(compose_var DOCKER_HOST)" = "unix://$XDG_RUNTIME_DIR/podman/podman.sock" ]
}

@test "pm: unsets COMPOSE_PROJECT_NAME" {
  export COMPOSE_PROJECT_NAME=other
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "$PS_ARGS" ]
  [ "$(compose_var COMPOSE_PROJECT_NAME)" = "" ]
}

@test "pm: ps starts the podman user socket" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  grep -Fxq 'systemctl --user start podman.socket' "$STUB_LOG"
}

@test "pm: without XDG_RUNTIME_DIR exits 1 and skips compose" {
  unset XDG_RUNTIME_DIR
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *XDG_RUNTIME_DIR* ]]
  no_compose_call
}

@test "pm: without docker-compose on PATH exits 1" {
  rm "$TMP/stubs/docker-compose"
  hide_command docker-compose
  run --separate-stderr "$SCRIPT" pm ps
  assert_error_hint "docker-compose not found" \
    "install it; '$RUN_HINT doctor' lists the required tools"
  log_lacks systemctl
}

@test "WS-06 pm: up with a missing mount source exits 1 and skips compose" {
  write_mounts_file .nope
  run --separate-stderr "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: source missing: mnt-home/.nope"
  no_compose_call
}

@test "WS-06 pm: up with an enabled mount runs compose" {
  mkdir "$DEMO/mnt-home/.claude"
  write_mounts_file .claude
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [[ "$output" != *error* ]]
  [ "$(compose_args)" = "up -d" ]
}

# --- pm up: Git in the agent image ---

@test "pm: up checks Git in the agent after compose up" {
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  grep '^docker-compose ' "$STUB_LOG" | tail -n 1 |
    grep -q '^docker-compose exec -T agent git --version '
  grep -q '^docker-compose up -d ' "$STUB_LOG"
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
  grep -q '^docker-compose exec -T agent git --version ' "$STUB_LOG"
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

# --- pm proxy-restart ---

@test "V7-17 pm: proxy-restart checks the effective squid.conf then recreates proxy" {
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 0 ]
  local p
  p=$(grep '^podman ' "$STUB_LOG")
  [[ "$p" == *"squid -k parse -f /c.conf"* ]]
  [[ "$p" == *"-v $BASE/squid.conf:/c.conf:ro"* ]] || { echo "$p" >&2; return 1; }
  [ "$(compose_args)" = "up -d --no-deps --force-recreate proxy" ]
  [ "$(compose_var SBX_SQUID_CONF)" = "$BASE/squid.conf" ]
  # a new shadow changes the mount source: restart would keep the old one
  make_shadow squid.conf
  : >"$STUB_LOG"
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 0 ]
  p=$(grep '^podman ' "$STUB_LOG")
  [[ "$p" == *"-v $LOCAL/squid.conf:/c.conf:ro"* ]] || { echo "$p" >&2; return 1; }
  [ "$(compose_args)" = "up -d --no-deps --force-recreate proxy" ]
  [ "$(compose_var SBX_SQUID_CONF)" = "$LOCAL/squid.conf" ]
}

@test "pm: proxy-restart with a failing check exits 1 without restart" {
  export PODMAN_RC=1
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *"squid.conf check failed; proxy not restarted"* ]]
  grep -q '^podman ' "$STUB_LOG"
  log_lacks "docker-compose restart"
  log_lacks "docker-compose up"
}

@test "pm: proxy-restart without podman exits 1 without restart" {
  rm "$TMP/stubs/podman"
  hide_command podman
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *podman* ]]
  no_compose_call
}

@test "RS-03 pm: proxy-restart without any squid.conf exits 1 without podman" {
  remove_base squid.conf
  run --separate-stderr "$SCRIPT" pm proxy-restart
  assert_error_hint "squid.conf missing in sbx-base/ and sbx-local/" "run 'sbxctr.sh update --base'"
  log_lacks 'podman run'
  no_compose_call
}

# --- pm test ---

@test "CM-07 pm: test runs acceptance.sh with COMPOSE and SBXI_MOUNT_TARGETS" {
  mkdir "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.copilot"
  write_mounts_file .claude .copilot
  make_shadow acceptance.sh
  cat >"$LOCAL/acceptance.sh" <<'EOF'
echo "COMPOSE=$COMPOSE SBXI_NAME=$SBXI_NAME"
printf 'target=%s\n' $SBXI_MOUNT_TARGETS
EOF
  run "$SCRIPT" pm test
  [ "$status" -eq 0 ]
  output_has_line "COMPOSE=docker-compose SBXI_NAME=demo"
  output_has_line "target=/home/vscode/.claude"
  output_has_line "target=/home/vscode/.copilot"
}

@test "CM-07 acceptance: refuses to run without SBXI_NAME" {
  COMPOSE_FILE=x SBX_NAME=demo run bash "$BASE/acceptance.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *"run through 'sbxctr test'"* ]]
  no_compose_call
}

# --- group aliases, stop/start, runtime dispatch ---

@test "alias: podman, docker, and config work like pm, dk, and cf" {
  run "$SCRIPT" podman ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "$PS_ARGS" ]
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

@test "pm: stop and start run docker-compose stop and start" {
  run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = stop ]
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = start ]
  run "$SCRIPT" pm down
  [ "$(compose_args)" = "down -v" ]
}

# --- down --now (IM-14) ---

@test "IM-14 down --now runs compose down -v --timeout 3 by default" {
  local c
  for c in "pm down" "podman down" "down"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $c --now
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
    [ "$(compose_args)" = "down -v --timeout 3" ] || { echo "$c: $(compose_args)" >&2; return 1; }
    [ -z "$stderr" ]
  done
}

@test "IM-14 plain down and stop are unchanged, even with a bad down_now_timeout" {
  SBXCTR_DOWN_NOW_TIMEOUT=bogus run "$SCRIPT" pm down
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "down -v" ]
  SBXCTR_DOWN_NOW_TIMEOUT=7 run "$SCRIPT" down
  [ "$(compose_args)" = "down -v" ]
  SBXCTR_DOWN_NOW_TIMEOUT=7 run "$SCRIPT" pm stop
  [ "$(compose_args)" = stop ]
}

@test "IM-14 down_now_timeout: env beats the project file, which beats the user file" {
  write_conf '[project]' 'down_now_timeout = "5"'
  run "$SCRIPT" down --now
  [ "$(compose_args)" = "down -v --timeout 5" ]
  write_proj '[project]' 'down_now_timeout = "7"'
  run "$SCRIPT" down --now
  [ "$(compose_args)" = "down -v --timeout 7" ]
  SBXCTR_DOWN_NOW_TIMEOUT=9 run "$SCRIPT" pm down --now
  [ "$(compose_args)" = "down -v --timeout 9" ]
  SBXCTR_DOWN_NOW_TIMEOUT= run "$SCRIPT" down --now
  [ "$(compose_args)" = "down -v --timeout 7" ]
}

@test "IM-14 down_now_timeout accepts 1 and 3600" {
  local v
  for v in 1 3600; do
    SBXCTR_DOWN_NOW_TIMEOUT=$v run "$SCRIPT" pm down --now
    [ "$status" -eq 0 ] || { echo "$v: $output" >&2; return 1; }
    [ "$(compose_args)" = "down -v --timeout $v" ] || { echo "$v: $(compose_args)" >&2; return 1; }
  done
}

@test "IM-14 an invalid down_now_timeout dies before any compose command" {
  local v
  for v in 0 3601 -1 1.5 abc ' 5' 5s 99999999999999999999999999; do
    SBXCTR_DOWN_NOW_TIMEOUT=$v run --separate-stderr "$SCRIPT" pm down --now
    [ "$status" -eq 1 ] || { echo "'$v': status $status" >&2; return 1; }
    [[ "$stderr" == *"down_now_timeout '$v' is invalid"$'\n'"hint: use whole seconds from 1 to 3600"* ]] || { echo "'$v': $stderr" >&2; return 1; }
    no_compose_call
  done
}

@test "IM-14 an invalid down_now_timeout from a file dies too" {
  write_proj '[project]' 'down_now_timeout = "0"'
  run --separate-stderr "$SCRIPT" down --now
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"down_now_timeout '0' is invalid"$'\n'"hint: use whole seconds from 1 to 3600"* ]]
  no_compose_call
}

@test "IM-14 --now takes no value and is not repeatable" {
  run --separate-stderr "$SCRIPT" pm down --now=1
  [ "$status" -eq 2 ]
  run --separate-stderr "$SCRIPT" pm down --now --now
  assert_usage_error "pm down: --now given twice" pm
  run --separate-stderr "$SCRIPT" down --now extra
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"unexpected argument 'extra'"* ]]
  no_compose_call
}

@test "IM-14 --now belongs to down only" {
  local c
  for c in stop start ps build; do
    run --separate-stderr "$SCRIPT" pm "$c" --now
    [ "$status" -eq 2 ]
    [[ "$stderr" == *"unknown option '--now'"* ]]
  done
  no_compose_call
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
  no_compose_call
}

@test "runtime: top-level commands forward to pm by default" {
  run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "$PS_ARGS" ]
  run "$SCRIPT" up
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d" ]
  local c
  for c in stop start down; do
    run "$SCRIPT" "$c"
    [ "$status" -eq 0 ]
    [ "$(compose_args)" = "${c/down/down -v}" ]
  done
  run "$SCRIPT" ps extra
  [ "$status" -eq 2 ]
}

@test "runtime: SBXCTR_RUNTIME=podman in env forwards to pm" {
  SBXCTR_RUNTIME=podman run "$SCRIPT" up
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d" ]
}

@test "runtime: SBXCTR_RUNTIME=docker forwards to the dk stub" {
  local c
  for c in build up ps stop start down proxy-restart test broker-restart broker-check; do
    SBXCTR_RUNTIME=docker run "$SCRIPT" "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not implemented yet"* ]]
  done
  no_compose_call
}

@test "runtime: the config file sets the runtime and env wins" {
  write_conf '[project]' 'runtime = "docker"'
  run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
  SBXCTR_RUNTIME=podman run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "$PS_ARGS" ]
  SBXCTR_RUNTIME= run "$SCRIPT" ps
  [ "$status" -eq 1 ]
}

@test "TL-02 runtime: an invalid value in env or config exits 1 without compose" {
  SBXCTR_RUNTIME=lxc run --separate-stderr "$SCRIPT" ps
  assert_error_hint "runtime is 'lxc'" "use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)"
  write_conf '[project]' 'runtime = "Podman"'
  run --separate-stderr "$SCRIPT" up
  assert_error_hint "runtime is 'Podman'" "use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)"
  no_compose_call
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
  [ "$status" -eq 0 ] && [ "$(compose_args)" = "$PS_ARGS" ] ||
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
  write_conf '[user]' '[project]' '[agent]' '[proxy]' '[broker]'
  write_proj '[ project ]' '[agent]' '[ proxy ]' '[broker]'
  run_load
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "S4 S13 config: a relative gh_apps_key_file resolves against ~ in the user file and the project root in the project file" {
  write_conf '[broker]' 'gh_apps_key_file = "keys/u.age"' 'age_identity = "/abs/id"'
  write_proj '[broker]' 'gh_apps_key_file = "keys/p.age"' 'gh_apps_client_id = "Iv1.x"'
  run --separate-stderr "$SCRIPT" config show --user
  [ "$status" -eq 0 ] && [ -z "$stderr" ]
  [[ "$output" == *"gh_apps_key_file"*"$HOME/keys/u.age"* ]]
  [[ "$output" == *"age_identity"*"/abs/id"* ]]
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ] && [ -z "$stderr" ]
  [[ "$output" == *"gh_apps_key_file"*"$DEMO/keys/p.age"* ]]
  [[ "$output" == *"gh_apps_client_id"*"Iv1.x"* ]]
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
  [ -f "$HOME/.local/bin/sbxctr.sh" ]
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

@test "S4 config: syntax outside the TOML subset warns and the line is skipped" {
  local line reason i=0
  local -a lines=(
    'runtime = docker'
    'runtime = ["docker"]'
    'runtime = { a = 1 }'
    'runtime = """docker"""'
    "runtime = '''docker'''"
    'project.runtime = "docker"'
    '"runtime" = "docker"'
    'runtime = "docker'
    "runtime = 'docker"
    'runtime "docker"'
  )
  local -a reasons=(
    'value must be quoted' 'arrays are not supported yet' '' '' '' '' '' '' '' ''
  )
  for line in "${lines[@]}"; do
    reason=${reasons[$i]}
    i=$((i + 1))
    write_proj '[project]' "$line"
    run_load
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"$PROJFILE:2: "*"$reason"* ]] ||
      { echo "no warning for: $line: $stderr" >&2; return 1; }
    runtime_is_podman || { echo "line was read: $line" >&2; return 1; }
  done
}

@test "S4 config: a duplicate key in one section keeps the first value and warns" {
  write_proj '[project]' 'runtime = "docker"' 'runtime = "podman"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:3: "* ]]
  [[ "$stderr" != *"sbxctr.toml:2:"* ]]
  runtime_is_docker
}

@test "S4 config: a repeated section warns and its keys are still read" {
  write_proj '[project]' '[agent]' '[project]' 'runtime = "docker"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:3: "* ]]
  runtime_is_docker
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
    [ -f "${want[$i]}/sbxctr.sh" ] ||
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
  [ -f "$TMP/user-bin/sbxctr.sh" ]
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
    [ ! -e "$HOME/.local/bin/sbxctr.sh" ]
    force=(--force)
  fi
  run "$SCRIPT" install "${force[@]}"
  [ "$status" -eq 0 ]
  [ -x "$HOME/.local/bin/sbxctr.sh" ]
  [[ $("$HOME/.local/bin/sbxctr.sh" --version) == "sbxctr.sh version $REPO_VERSION"* ]]
}

@test "IM-08 install: copies the script to ~/.local/bin/sbxctr.sh with mode 755" {
  plain_version
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"$HOME/.local/bin/sbxctr.sh Installed"* ]]
  [ -x "$HOME/.local/bin/sbxctr.sh" ]
  [ ! -L "$HOME/.local/bin/sbxctr.sh" ]
  [ "$(stat -c %a "$HOME/.local/bin/sbxctr.sh")" = 755 ]
  cmp "$SCRIPT" "$HOME/.local/bin/sbxctr.sh"
}

@test "IM-08 install: sbxctr is a symlink with the relative value sbxctr.sh" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/sbxctr" ]
  [ "$(readlink "$TMP/ibin/sbxctr")" = sbxctr.sh ]
  [ "$output" = "$TMP/ibin/sbxctr.sh Installed
$TMP/ibin/sbxctr Linked" ]
}

@test "OUT-01 OUT-10 install --console tty: done glyphs and aligned columns" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq "^ ✔ $(ere "$TMP/ibin/sbxctr.sh") +Installed *\$" <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
  grep -Eq "^ ✔ $(ere "$TMP/ibin/sbxctr") +Linked *\$" <<<"$(tty_lines)"
  assert_tty_columns
  no_color_codes
}

@test "OUT-12 OUT-13 install: two long targets that differ at the end stay distinguishable" {
  local d=$TMP/a-long-install-folder-name-for-this-test/with-another-long-folder-name/and-one-more
  run --separate-stderr "$SCRIPT" install --install-dir "$d" --aliases sc --no-completion --console tty
  [ "$status" -eq 0 ]
  max_columns 120
  grep -Eq '^ ✔ \.\.\..*/sbxctr\.sh +Installed$' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -Eq '^ ✔ \.\.\..*/sbxctr +Linked$' <<<"$output"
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

@test "IM-08 install: the sbxctr link makes the installed copy report PROG sbxctr" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 0 ]
  run "$TMP/ibin/sbxctr" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr version 5" ]
}

@test "IM-08 install: one symlink per alias, in list order, after sbxctr" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc,sbx --no-completion
  [ "$status" -eq 0 ]
  [ "$(readlink "$TMP/ibin/sc")" = sbxctr.sh ]
  [ "$(readlink "$TMP/ibin/sbx")" = sbxctr.sh ]
  [ "$output" = "$TMP/ibin/sbxctr.sh Installed
$TMP/ibin/sbxctr Linked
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
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sbxctr.sh
  assert_usage_error "install: alias 'sbxctr.sh' is reserved" install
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
  [ -L "$TMP/ibin/sbxctr" ]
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
  [[ "$stderr" == *"sbxctr.sh: warning: skipping alias 'a/b': the name is invalid"$'\n'"hint: use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"* ]]
  [[ "$stderr" == *"skipping alias 'sbxctr': the name is reserved"* ]]
  [[ "$stderr" == *"skipping alias 'sc': listed twice"* ]]
}

@test "IM-07 install: completion follows SHELL bash by default" {
  plain_version
  SHELL=/usr/bin/bash run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc
  [ "$status" -eq 0 ]
  local d=$XDG_DATA_HOME/bash-completion/completions
  [ -f "$d/sbxctr.sh" ]
  [ "$(readlink "$d/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$d/sc")" = sbxctr.sh ]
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
  [[ "$stderr" == *"sbxctr.sh: warning: SHELL is '/usr/bin/fish', not bash or zsh; no completion installed"$'\n'"hint: use '--completion bash' or '--completion zsh'"* ]]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ] && [ ! -e "$XDG_DATA_HOME/zsh" ]
  [ -f "$TMP/ibin/sbxctr.sh" ]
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
  [ -f "$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh" ]
  [[ "$stderr" != *"SHELL is"* ]]
  [[ "$output" == *"$XDG_DATA_HOME/zsh/site-functions/_sbxctr Written"*"$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh Written"* ]]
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
  [ "$output" = "$h/bin/sbxctr.sh Installed
$h/bin/sbxctr Linked
$h/bin/sc Linked
$h/.local/share/bash-completion/completions/sbxctr.sh Written
$h/.local/share/bash-completion/completions/sbxctr Linked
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
  [ -f "$TMP/opt/bin/sbxctr.sh" ]
  [ ! -e "$TMP/env-bin" ] && [ ! -e "$TMP/conf-bin" ]
  [[ "$output" == *"$TMP/opt/bin/sbxctr.sh Installed"* ]]
}

@test "IM-05 install: the env var wins over the config file, which wins over the default" {
  plain_version
  write_conf '[user]' "install_dir = \"$TMP/conf-bin\""
  SBXCTR_INSTALL_DIR=$TMP/env-bin run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$TMP/env-bin/sbxctr.sh" ]
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$TMP/conf-bin/sbxctr.sh" ]
  [ ! -e "$HOME/.local/bin" ]
}

@test "IM-05 install: expands ~/ in --install-dir, in the env var, and in the config file" {
  plain_version
  run "$SCRIPT" install --install-dir '~/a'
  [ "$status" -eq 0 ]
  [ -f "$HOME/a/sbxctr.sh" ]
  SBXCTR_INSTALL_DIR='~/b' run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/b/sbxctr.sh" ]
  write_conf '[user]' 'install_dir = "~/c"'
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/c/sbxctr.sh" ]
}

# Runs install with args $@ into $TMP/i/bin, whose text has extra slashes, and
# fails when a printed path or a link differs from the clean path (PA-01)
clean_install() {
  local d=$TMP/i/bin
  run --separate-stderr "$SCRIPT" install --aliases=sc "$@"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "$d/sbxctr.sh Installed
$d/sbxctr Linked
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
  output_has_line "$TMP/x/bash-completion/completions/sbxctr.sh Written"
  output_has_line "$TMP/x/zsh/site-functions/_sbxctr Written"
  [ -f "$TMP/x/zsh/site-functions/_sbxctr" ]
  [[ $output != *//* ]]
}

@test "PA-01 install: the slashes are removed after ~/ is expanded, also in the default" {
  plain_version
  run --separate-stderr "$SCRIPT" install --no-completion --install-dir '~//a/'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$HOME/a/sbxctr.sh Installed" ]
  # HOME with a trailing slash gives the default folder
  HOME=$HOME/ run --separate-stderr "$SCRIPT" install --no-completion
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$HOME/.local/bin/sbxctr.sh Installed" ]
}

@test "IM-09 install: an existing copy needs --force and is replaced atomically" {
  plain_version
  mkdir -p "$TMP/ibin"
  echo old >"$TMP/ibin/sbxctr.sh"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sbxctr.sh exists"$'\n'"hint: use --force to replace it"* ]]
  [ "$(cat "$TMP/ibin/sbxctr.sh")" = old ]
  [ ! -e "$TMP/ibin/sbxctr" ]
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --force
  [ "$status" -eq 0 ]
  cmp "$SCRIPT" "$TMP/ibin/sbxctr.sh"
  [ "$(find "$TMP/ibin" -mindepth 1 | wc -l)" -eq 2 ]
}

@test "IM-09 install: a second run needs --force, also for links with the wanted value" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  rm "$TMP/ibin/sbxctr.sh"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sbxctr exists"$'\n'"hint: use --force to replace it"* ]]
  [ ! -e "$TMP/ibin/sbxctr.sh" ]
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion --force
  [ "$status" -eq 0 ]
  [ -f "$TMP/ibin/sbxctr.sh" ] && [ -L "$TMP/ibin/sc" ]
}

@test "IM-09 install: an existing alias link or completion file is checked before any write" {
  plain_version
  mkdir -p "$TMP/ibin"
  echo x >"$TMP/ibin/sc"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sc exists"$'\n'"hint: use --force to replace it"* ]]
  [ ! -e "$TMP/ibin/sbxctr.sh" ] && [ ! -e "$TMP/ibin/sbxctr" ]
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
  [ "$(readlink "$TMP/ibin/sc")" = sbxctr.sh ]
}

@test "IM-09 install: a folder target is refused, also with --force" {
  plain_version
  mkdir -p "$TMP/ibin/sbxctr.sh" "$TMP/real"
  ln -s ../real "$TMP/ibin/sc"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sbxctr.sh is a folder"$'\n'"hint: $FOLDER_FIX"* ]]
  [ ! -e "$TMP/ibin/sbxctr" ]
  rmdir "$TMP/ibin/sbxctr.sh"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --no-completion --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sc is a folder"$'\n'"hint: $FOLDER_FIX"* ]]
  [ ! -e "$TMP/ibin/sbxctr.sh" ] && [ -z "$(ls -A "$TMP/real")" ]
}

@test "IM-12 install: a plain file sbxctr from an older install is replaced only with --force" {
  plain_version
  mkdir -p "$TMP/ibin"
  echo old >"$TMP/ibin/sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/ibin/sbxctr exists"$'\n'"hint: use --force to replace it"* ]]
  [ "$(cat "$TMP/ibin/sbxctr")" = old ] && [ ! -e "$TMP/ibin/sbxctr.sh" ]
  run "$SCRIPT" install --install-dir "$TMP/ibin" --no-completion --force
  [ "$status" -eq 0 ]
  [ -L "$TMP/ibin/sbxctr" ] && [ "$(readlink "$TMP/ibin/sbxctr")" = sbxctr.sh ]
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
  cp "$SCRIPT" "$TMP/ibin/sbxctr.sh"
  run "$TMP/ibin/sbxctr.sh" install --install-dir "$TMP/ibin" --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"same file"* ]]
  ln -s "$TMP/ibin/sbxctr.sh" "$TMP/ibin2"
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
  output_has_line "$bin/sbxctr.sh Installed"
  output_has_line "$bin/sbxctr Linked"
  output_has_line "$bin/sc Linked"
  output_has_line "$bd/sbxctr.sh Written"
  output_has_line "$zd/_sbxctr Written"
  [ -x "$bin/sbxctr.sh" ]
  [ ! -L "$bin/sbxctr.sh" ]
  cmp "$SCRIPT" "$bin/sbxctr.sh"
  [ "$(readlink "$bin/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$bin/sc")" = sbxctr.sh ]
  [ "$(readlink "$bd/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$bd/sc")" = sbxctr.sh ]
  [ "$(tail -n 1 "$bd/sbxctr.sh")" = "complete -F _sbxctr sbxctr.sh sbxctr sc" ]
  [ "$(head -n 1 "$zd/_sbxctr")" = "#compdef sbxctr.sh sbxctr sc" ]
  run "$bin/sbxctr" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr version 8-my_tag" ]
}

@test "ISSUE-13 IM-09 install: --force on a tagged build replaces every existing target" {
  tag_version
  local bd=$XDG_DATA_HOME/bash-completion/completions
  local zd=$XDG_DATA_HOME/zsh/site-functions
  mkdir -p "$TMP/ibin" "$bd" "$zd"
  echo old >"$TMP/ibin/sbxctr.sh"
  echo old >"$TMP/ibin/sbxctr"
  ln -s nowhere "$TMP/ibin/sc"
  echo old >"$bd/sbxctr.sh"
  echo old >"$bd/sc"
  echo old >"$zd/_sbxctr"
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/ibin" --aliases=sc --completion=bash,zsh --force
  [ "$status" -eq 0 ]
  cmp "$SCRIPT" "$TMP/ibin/sbxctr.sh"
  [ "$(readlink "$TMP/ibin/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$TMP/ibin/sc")" = sbxctr.sh ]
  [ "$(find "$TMP/ibin" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh\nsc' ]
  [ "$(tail -n 1 "$bd/sbxctr.sh")" = "complete -F _sbxctr sbxctr.sh sbxctr sc" ]
  [ "$(readlink "$bd/sc")" = sbxctr.sh ]
  [ "$(find "$bd" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh\nsc' ]
  [ "$(head -n 1 "$zd/_sbxctr")" = "#compdef sbxctr.sh sbxctr sc" ]
  [ "$(ls -A "$zd")" = _sbxctr ]
}

@test "ISSUE-13 IM-09 install: a tagged build without --force fails before the config is read and writes nothing" {
  tag_version
  mkdir -p "$TMP/ibin"
  echo old >"$TMP/ibin/sbxctr.sh"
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
  [ -f "$TMP/ibin/sbxctr.sh" ]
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
  cp "$SCRIPT" "$TMP/ibin/sbxctr.sh"
  run --separate-stderr "$TMP/ibin/sbxctr.sh" install --install-dir "$TMP/ibin" --aliases=sc --completion=zsh --force
  assert_runtime_error "$TMP/ibin/sbxctr.sh and $TMP/ibin/sbxctr.sh are the same file"
  [ "$(ls -A "$TMP/ibin")" = sbxctr.sh ]
  [ ! -e "$XDG_DATA_HOME" ]
}

# --- repo files (LY-02, LY-03) ---

# The repository checkout under test
REPO_ROOT=$BATS_TEST_DIRNAME/..

@test "repo: code files use SBXI_ and SBXCTR_ names, not the old internal names" {
  run grep -nwE 'SBX_(NAME|MOUNT_TARGETS)|SBXCTR_(NAME|MOUNT_TARGETS)|egress-proxy' \
    "$REPO_ROOT/sbxctr.sh" "$REPO_ROOT/sbx-base/compose.yaml" \
    "$REPO_ROOT/sbx-base/compose.podman.yaml" "$REPO_ROOT/sbx-base/acceptance.sh"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  grep -q 'SBXI_NAME' "$REPO_ROOT/sbx-base/compose.yaml"
}

@test "LY-02 LY-03 repo: sbx-base/ holds the base files and no MANIFEST" {
  [ "$(entries "$REPO_ROOT/sbx-base")" = "acceptance.sh compose.broker.yaml compose.mounts.yaml compose.podman.yaml compose.yaml squid.conf " ]
  [ ! -e "$REPO_ROOT/tests/acceptance.sh" ]
  local d
  for d in templates local squid.conf cfg-01-compose.yaml; do
    [ ! -e "$REPO_ROOT/$d" ] || { echo "still there: $d" >&2; return 1; }
  done
}

# --- base files ---

@test "base: squid.conf sets shutdown_lifetime to 15 seconds" {
  [ "$(grep -c '^shutdown_lifetime ' "$BASE/squid.conf")" -eq 1 ]
  grep -qx 'shutdown_lifetime 15 seconds' "$BASE/squid.conf"
}

@test "base: squid.conf has a comment above every directive and open-up examples" {
  local t=$BASE/squid.conf prev="" line
  while IFS= read -r line; do
    if [[ $line =~ ^(acl|http_access|http_port|cache|pid_filename|hosts_file|pinger_enable|access_log|cache_log|coredump_dir)\  ]] \
      && [[ $prev != "#"* ]]; then
      echo "no comment above: $line" >&2; return 1
    fi
    prev=$line
  done <"$t"
  run grep -c 'Open up the proxy' "$t"
  [ "$output" -eq 2 ]
  file_has_line "$t" '# acl denylist dstdomain -n .example.net'
}

@test "base: squid.conf keeps project and lan as commented examples" {
  local t=$BASE/squid.conf
  file_has_line "$t" 'acl allowlist any-of vscode claude copilot github harness'
  file_has_line "$t" '# acl allowlist any-of vscode claude copilot github harness project lan'
  file_has_line "$t" '# acl project   dstdomain -n .example.org'
  file_has_line "$t" '# acl lan       dst -n 192.168.1.10'
  file_has_line "$t" '# http_access allow lan'
  run grep -nE '^[[:space:]]*[^#[:space:]].*\b(project|lan)\b' "$t"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  file_lacks "$t" codeberg
  file_lacks "$t" 192.168.1.67
  grep -q 'proxy-restart' "$t"
}

@test "WS-06 base: compose.mounts.yaml has only commented mnt-home entries" {
  run grep -cE '^ +# - "\.\./mnt-home/' "$BASE/compose.mounts.yaml"
  [ "$output" -eq 5 ]
  run grep -E '^ +- ' "$BASE/compose.mounts.yaml"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

# --- compose files with a real docker-compose ---

# Runs `docker-compose config --format json` with the env pm sets up
compose_config() {
  cd "$BASE" || return 1
  run --separate-stderr env -u DOCKER_HOST SBXI_NAME=demo \
    SBX_SQUID_CONF="$BASE/squid.conf" \
    COMPOSE_FILE="$BASE/compose.yaml:$BASE/compose.podman.yaml:$BASE/compose.mounts.yaml" \
    "$REAL_COMPOSE" config --format json
}

@test "RS-05 RS-07 WS-01 compose: config resolves squid.conf read-only, the workspaces, and HOME" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  compose_config
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(jq -r '.name' <<<"$output")" = demo ]
  [ "$(jq -c '.services.proxy.volumes[]
      | select(.target == "/config/squid.conf") | [.source, .read_only]' \
      <<<"$output")" = "[\"$BASE/squid.conf\",true]" ]
  [ "$(jq -r '.services.agent.volumes[] | select(.target == "/workspaces")
      | .source' <<<"$output")" = "$WS" ]
  [ "$(jq -r '.services.agent.working_dir' <<<"$output")" = null ]
  [ "$(jq -r '.services.agent.environment.HOME' <<<"$output")" = /home/vscode ]
  [ "$(jq '[.services.agent.volumes[] | select(.target | startswith("/home/"))]
      | length' <<<"$output")" -eq 0 ]
}

@test "compose: config without SBXI_NAME fails with the hint" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  cd "$BASE"
  run env -u SBXI_NAME SBX_NAME=demo \
    SBX_SQUID_CONF="$BASE/squid.conf" "$REAL_COMPOSE" -f compose.yaml config
  [ "$status" -ne 0 ]
  [[ "$output" == *"run through sbxctr.sh or set SBXI_NAME"* ]]
}

@test "compose: containers are named <name>.<service>" {
  local f=$REPO_ROOT/sbx-base/compose.yaml s
  for s in agent proxy socket; do
    grep -qF "container_name: \${SBXI_NAME}.$s" "$f"
  done
  grep -qF 'container_name: ${SBXI_NAME}.broker' "$REPO_ROOT/sbx-base/compose.broker.yaml"
}

@test "lifecycle leaves containers with the names from before version 6 alone" {
  ! is_script || skip "only the binary: the Bash script still removes them"
  cd "$WS/demo"
  STUB_OLD_CONTAINERS=1 run "$SCRIPT" pm down </dev/null
  [ "$status" -eq 0 ]
  grep -Fq 'docker-compose down -v' "$STUB_LOG"
  ! grep -Eq 'socket-owner|token-broker' "$STUB_LOG"
}

@test "lifecycle removes containers using the old names safely" {
  script_only 'the cleanup of old names; version 10 dropped it'
  cd "$WS/demo"
  STUB_OLD_CONTAINERS=1 run "$SCRIPT" pm down </dev/null
  [ "$status" -eq 0 ]
  grep -Fq 'podman container exists demo.socket-owner' "$STUB_LOG"
  grep -Fq 'podman container exists demo.token-broker' "$STUB_LOG"
  grep -Fq 'podman stop --time 60 demo.token-broker' "$STUB_LOG"
  grep -Fq 'podman rm demo.socket-owner' "$STUB_LOG"
  grep -Fq 'podman rm demo.token-broker' "$STUB_LOG"
}

@test "HN-03 an old container that cannot be removed gets a hint with a slow stop" {
  script_only 'the cleanup of old names; version 10 dropped it'
  mv "$TMP/stubs/podman" "$TMP/stubs/podman-orig"
  printf '#!/bin/sh\n[ "$1" != rm ] || exit 1\nexec "${0%%/*}/podman-orig" "$@"\n' >"$TMP/stubs/podman"
  chmod +x "$TMP/stubs/podman"
  STUB_OLD_CONTAINERS=1 run --separate-stderr "$SCRIPT" pm down </dev/null
  # never rm -f: it can kill the broker before it revokes its tokens
  assert_error_hint 'cannot remove old container demo.socket-owner' \
    "run 'podman stop --time 60 demo.socket-owner' and 'podman rm demo.socket-owner', then run the command again"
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
