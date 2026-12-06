#!/usr/bin/env bats
# Tests of sbxctr.sh (docs/spec-cli.md IM, TL-02, CF-06, VE-02, ER-07; docs/
# spec-toml-config.md S1 to S6 and S10): dk, project context, pm, repo files,
# templates, install, and TOML parsing; no container engine needed. Option
# parsing, help, messages, and version: sbxctr-help.bats; config group:
# sbxctr-cf.bats; init: sbxctr-init.bats; completion and the sourcing guard:
# sbxctr-completion.bats
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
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
  [[ "$stderr" == *"see 'sbxctr.sh help"* ]]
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

@test "context: the root is found from the root, sandbox/, mounts/, and a repo subfolder" {
  mkdir -p "$DEMO/demo/src" "$DEMO/mounts/x"
  local d
  for d in "$DEMO" "$SBX" "$DEMO/mounts/x" "$DEMO/demo/src"; do
    cd "$d"
    run "$SCRIPT" pm ps
    [ "$status" -eq 0 ]
    [ "$(compose_args)" = "ps -a" ]
    [ "$(compose_var SBXI_NAME)" = demo ]
    [[ "$(compose_var COMPOSE_FILE)" == "$SBX/cfg-01-compose.yaml:"* ]]
  done
}

@test "CF-06 context: the nearest sbxctr.toml wins and a folder named sbxctr.toml is no marker" {
  mkdir -p "$DEMO/demo/sbxctr.toml"
  cd "$DEMO/demo"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = demo ]
  mkdir "$DEMO/demo/sub"
  : >"$DEMO/demo/sub/sbxctr.toml"
  cd "$DEMO/demo/sub"
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"$DEMO/demo/sub/sandbox missing"* ]]
}

@test "context: a symlinked PWD resolves to the physical path" {
  ln -s "$DEMO/mounts" "$TMP/link"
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

@test "ER-07 context: no marker exits 1 with one line and writes nothing" {
  rm "$PROJFILE"
  local before cmd
  before=$(tree_sum "$DEMO")
  for cmd in "config show --project" "config policy" "pm up" "ps"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $cmd
    assert_runtime_error "no project root found: no sbxctr.toml in $SBX or above; run './sbxctr.sh init --here' in the project folder, or create a project with 'init'"
  done
  no_compose_call
  [ "$(tree_sum "$DEMO")" = "$before" ]
}

@test "context: a marker in a folder without a leading underscore works" {
  mv "$DEMO" "$TMP/demo"
  cd "$TMP/demo/mounts"
  run "$TMP/demo/sandbox/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = demo ]
}

@test "context: only one leading underscore is removed from the name" {
  mv "$DEMO" "$TMP/__demo"
  cd "$TMP/__demo/sandbox"
  run "$TMP/__demo/sandbox/sbxctr.sh" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"'_demo'"* ]]
}

@test "context: an invalid project name exits 1" {
  mv "$DEMO" "$TMP/_Bad_Name"
  cd "$TMP/_Bad_Name"
  run "$TMP/_Bad_Name/sandbox/sbxctr.sh" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"'Bad_Name'"* ]]
  no_compose_call
}

@test "context: a reserved name exits 1 and skips compose" {
  local n dir=$DEMO
  for n in sandbox worktrees mounts sandbox-local; do
    mv "$dir" "$TMP/_$n"
    dir=$TMP/_$n
    cd "$dir"
    run "$dir/sandbox/sbxctr.sh" pm ps
    [ "$status" -eq 1 ]
    [[ "$output" == *"sbxctr.sh: '$n' is reserved"* ]]
  done
  no_compose_call
}

@test "context: a missing sandbox/ or sandbox/sbxctr.sh exits 1 and names the path" {
  mkdir "$TMP/_nosbx"
  : >"$TMP/_nosbx/sbxctr.toml"
  cd "$TMP/_nosbx"
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/_nosbx/sandbox missing"* ]]
  mkdir -p "$TMP/_nosbx/sandbox/local"
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/_nosbx/sandbox/sbxctr.sh missing"* ]]
  no_compose_call
}

@test "context: missing local/ exits 1 with the git checkout hint" {
  rm -rf "$LOCAL"
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"git -C $SBX checkout -- local"* ]]
  no_compose_call
  [ ! -e "$LOCAL" ]
}

@test "context: local as a file exits 1 with the git checkout hint" {
  rm -rf "$LOCAL"
  echo x >"$LOCAL"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"git -C $SBX checkout -- local"* ]]
  [ "$(cat "$LOCAL")" = x ]
}

# Copy of the script outside any project, as installed in ~/.local/bin
installed_copy() {
  mkdir -p "$TMP/bin"
  cp "$SCRIPT" "$TMP/bin/sbxctr"
  INSTALLED=$TMP/bin/sbxctr
}

@test "context: a script copy of another project uses the project of the current folder" {
  rsync -a "$DEMO/" "$TMP/_other/"
  cd "$TMP/_other/mounts"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = other ]
  [[ "$(compose_var COMPOSE_FILE)" == "$TMP/_other/sandbox/cfg-01-compose.yaml:"* ]]
}

@test "context: an installed copy outside any project exits 1" {
  installed_copy
  cd "$TMP"
  run "$INSTALLED" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"no sbxctr.toml in $TMP or above; run 'sbxctr init --here' in the project folder"* ]]
  [[ "$output" == "sbxctr: no project root found"* ]]
  no_compose_call
}

@test "context: an installed copy older than the project copy warns and still runs" {
  installed_copy
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=5/' "$INSTALLED"
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=6/' "$SBX/sbxctr.sh"
  cd "$DEMO/mounts"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  output_has_line "sbxctr: warning: installed sbxctr.sh version 5 is older than the project copy version 6 in $SBX/sbxctr.sh; run '$SBX/sbxctr.sh install --force'"
  [ "$(compose_args)" = "ps -a" ]
}

@test "context: an installed copy newer than the project copy does not warn" {
  installed_copy
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=5/' "$INSTALLED"
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=4/' "$SBX/sbxctr.sh"
  cd "$DEMO/mounts"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" != *older* ]]
}

@test "context: an installed copy with the same version does not warn" {
  installed_copy
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=5/' "$INSTALLED" "$SBX/sbxctr.sh"
  cd "$DEMO/mounts"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" != *older* ]]
}

@test "VE-04 context: the project-copy check is skipped when a version is tagged" {
  installed_copy
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=5/' "$INSTALLED"
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=6-toml_conf/' "$SBX/sbxctr.sh"
  cd "$DEMO/mounts"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" != *older* && "$output" != *warning* ]]
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=5-toml_conf/' "$INSTALLED"
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=6/' "$SBX/sbxctr.sh"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" != *older* && "$output" != *warning* ]]
}

@test "VE-02 script_version reads <n> and <n>-<tag> with '_' after the first tag character" {
  local fn
  fn=$(sed -n '/^script_version() {/,/^}/p' "$SBX/sbxctr.sh")
  [ -n "$fn" ]
  eval "$fn"
  local v
  for v in 5 12 5-toml 5-toml_conf 5-toml_conf_broker 5-a_b 5-a_ 5-0_1; do
    printf '# x\nreadonly VERSION=%s\n' "$v" >"$TMP/v"
    [ "$(script_version "$TMP/v")" = "$v" ] ||
      { echo "not read: $v" >&2; return 1; }
  done
  for v in 5-_x 5-A 5- 5-a-b 5_x -5 x 5-a.b; do
    printf '# x\nreadonly VERSION=%s\n' "$v" >"$TMP/v"
    [ -z "$(script_version "$TMP/v")" ] ||
      { echo "read: $v" >&2; return 1; }
  done
}

@test "VE-05 a tagged version with '_' prints with -v and install refuses it" {
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=7-my_tag/' "$SBX/sbxctr.sh"
  run "$SCRIPT" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh version 7-my_tag" ]
  run "$SCRIPT" install
  [ "$status" -eq 1 ]
  [[ "$output" == *"install: version 7-my_tag is a tagged build; use --force to continue"* ]]
}

@test "context: a symlink to the script works from a project folder" {
  mkdir "$TMP/bin"
  ln -s "$SCRIPT" "$TMP/bin/sbxctr.sh"
  cd "$DEMO"
  run "$TMP/bin/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = demo ]
  [[ "$(compose_var COMPOSE_FILE)" == "$SBX/cfg-01-compose.yaml:"* ]]
}

@test "context: pm and config validate read the config file" {
  write_conf '[general]' 'bogus = "1"'
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" == *"$CONF:2: unknown key"*bogus* ]]
  [ "$(compose_args)" = "ps -a" ]
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"error: $CONF:2: unknown key"*bogus* ]]
}

@test "CF-07 context: a config warning prints once for the dispatch and for config show" {
  write_conf '[general]' 'bogus = "1"'
  run --separate-stderr "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(grep -c "unknown key" <<<"$stderr")" -eq 1 ]
  [[ "$stderr" == "sbxctr.sh: warning: $CONF:2: unknown key"* ]]
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$(grep -c "unknown key" <<<"$stderr")" -eq 1 ]
}

@test "context: an installed copy in a folder named sandbox finds the project" {
  mkdir -p "$TMP/home-bin/sandbox"
  cp "$SCRIPT" "$TMP/home-bin/sandbox/sbxctr.sh"
  cd "$DEMO/demo"
  run "$TMP/home-bin/sandbox/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXI_NAME)" = demo ]
}

@test "context: hints name the invoked command and config policy" {
  installed_copy
  rm "$LOCAL/squid.conf"
  cd "$SBX"
  run "$INSTALLED" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"local/squid.conf missing; create it with 'sbxctr config policy'"* ]]
  run "$SCRIPT" config validate
  [[ "$output" == *"create it with './sbxctr.sh config policy'"* ]]
}

# --- pm: compose call and exports ---

@test "pm: ps runs docker-compose ps -a without -f options" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "ps -a" ]
}

@test "pm: build, down, and up run the matching compose commands" {
  run "$SCRIPT" pm build
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = build ]
  run "$SCRIPT" pm down
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "down -v" ]
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d" ]
}

@test "pm: exports SBXI_NAME, not SBX_NAME or SBX_SQUID_CONF" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  compose_call | grep -q ' SBXI_NAME=demo '
  compose_call | grep -q ' SBX_NAME= '
  compose_call | grep -q ' SBX_SQUID_CONF= '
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
  [ "$(compose_args)" = "ps -a" ]
  [ "$(compose_var COMPOSE_PROJECT_NAME)" = "" ]
}

@test "pm: COMPOSE_FILE is base, podman, and local/compose.mounts.yaml" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var COMPOSE_FILE)" = "$SBX/cfg-01-compose.yaml:$SBX/cfg-01-compose-podman.yaml:$SBX/local/compose.mounts.yaml" ]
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
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *docker-compose* ]]
  log_lacks systemctl
}

@test "pm: a missing local file exits 1 with the config policy hint" {
  local f
  for f in squid.conf compose.mounts.yaml; do
    seed_local
    rm "$LOCAL/$f"
    run "$SCRIPT" pm ps
    [ "$status" -eq 1 ]
    [[ "$output" == *"local/$f"* ]]
    [[ "$output" == *"config policy"* ]]
    [[ "$output" != *"cf local"* ]]
    [ ! -e "$LOCAL/$f" ]
  done
  no_compose_call
}

@test "pm: up with an outdated local file warns and still runs compose" {
  sed -i 1d "$SQUID_FILE"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf; see './sbxctr.sh config policy --diff'"* ]]
  [ "$(compose_args)" = "up -d" ]
}

@test "pm: up --build runs up -d --build" {
  run "$SCRIPT" pm up --build
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d --build" ]
}

@test "pm: up without repo folder exits 1 and skips compose" {
  rmdir "$DEMO/demo"
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$DEMO/demo"* ]]
  no_compose_call
}

@test "pm: up without worktrees folder exits 1 and skips compose" {
  rmdir "$DEMO/worktrees"
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$DEMO/worktrees"* ]]
  no_compose_call
}

@test "pm: up with a missing mount source exits 1 and skips compose" {
  write_mounts_file .nope
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"source missing"* ]]
  no_compose_call
}

@test "pm: up with an enabled mount runs compose" {
  mkdir "$DEMO/mounts/.claude"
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

@test "pm: proxy-restart checks local/squid.conf then restarts proxy" {
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 0 ]
  local p
  p=$(grep '^podman ' "$STUB_LOG")
  [[ "$p" == *"squid -k parse -f /c.conf"* ]]
  [[ "$p" == *"-v $SBX/local/squid.conf:/c.conf:ro"* || "$p" == *"-v $SBX/./local/squid.conf:/c.conf:ro"* ]]
  [ "$(compose_args)" = "restart proxy" ]
}

@test "pm: proxy-restart with a failing check exits 1 without restart" {
  export PODMAN_RC=1
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *"not restarted"* ]]
  grep -q '^podman ' "$STUB_LOG"
  no_compose_call
}

@test "pm: proxy-restart without podman exits 1 without restart" {
  rm "$TMP/stubs/podman"
  hide_command podman
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *podman* ]]
  no_compose_call
}

@test "pm: proxy-restart without local/squid.conf exits 1 without podman" {
  rm "$SQUID_FILE"
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *"config policy"* ]]
  log_lacks podman
  no_compose_call
}

# --- pm test ---

@test "pm: test runs acceptance.sh with COMPOSE and SBXI_MOUNT_TARGETS" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  write_mounts_file .claude .copilot
  cat >"$SBX/tests/acceptance.sh" <<'EOF'
#!/usr/bin/env bash
echo "COMPOSE=$COMPOSE SBXI_NAME=$SBXI_NAME"
printf 'target=%s\n' $SBXI_MOUNT_TARGETS
EOF
  run "$SCRIPT" pm test
  [ "$status" -eq 0 ]
  output_has_line "COMPOSE=docker-compose SBXI_NAME=demo"
  output_has_line "target=/home/vscode/.claude"
  output_has_line "target=/home/vscode/.copilot"
}

@test "acceptance: refuses to run without SBXI_NAME" {
  COMPOSE_FILE=x SBX_NAME=demo run "$SBX/tests/acceptance.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *"run through 'sbxctr.sh pm test'"* ]]
  no_compose_call
}

# --- group aliases, stop/start, runtime dispatch ---

@test "alias: podman, docker, and config work like pm, dk, and cf" {
  run "$SCRIPT" podman ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "ps -a" ]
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
  write_conf '[general]' 'down_now_timeout = "5"'
  run "$SCRIPT" down --now
  [ "$(compose_args)" = "down -v --timeout 5" ]
  write_proj '[general]' 'down_now_timeout = "7"'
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
    [[ "$stderr" == *"down_now_timeout '$v' is invalid; use whole seconds from 1 to 3600"* ]] || { echo "'$v': $stderr" >&2; return 1; }
    no_compose_call
  done
}

@test "IM-14 an invalid down_now_timeout from a file dies too" {
  write_proj '[general]' 'down_now_timeout = "0"'
  run --separate-stderr "$SCRIPT" down --now
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"down_now_timeout '0' is invalid; use whole seconds from 1 to 3600"* ]]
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
  grep -Eq '^down_now_timeout +3 +default$' <<<"$output"
  write_proj '[general]' 'down_now_timeout = "8"'
  run --separate-stderr "$SCRIPT" config show
  grep -Eq '^down_now_timeout +8 +project$' <<<"$output"
  SBXCTR_DOWN_NOW_TIMEOUT=9 run --separate-stderr "$SCRIPT" config show
  grep -Eq '^down_now_timeout +9 +env$' <<<"$output"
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
  [ "$(compose_args)" = "ps -a" ]
  run "$SCRIPT" up --build
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d --build" ]
  local c
  for c in stop start build down; do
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
  write_conf '[general]' 'runtime = "docker"'
  run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
  SBXCTR_RUNTIME=podman run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "ps -a" ]
  SBXCTR_RUNTIME= run "$SCRIPT" ps
  [ "$status" -eq 1 ]
}

@test "TL-02 runtime: an invalid value in env or config exits 1 without compose" {
  SBXCTR_RUNTIME=lxc run --separate-stderr "$SCRIPT" ps
  assert_runtime_error "runtime is 'lxc'; use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)"
  write_conf '[general]' 'runtime = "Podman"'
  run --separate-stderr "$SCRIPT" up
  assert_runtime_error "runtime is 'Podman'; use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)"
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
  [ "$status" -eq 0 ] && [ "$(compose_args)" = "ps -a" ] ||
    { echo "not podman: $status $output" >&2; return 1; }
}

# Pins the copy to a plain version, so the tests do not depend on the
# repository version
plain_version() {
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=5/' "$SBX/sbxctr.sh"
}

# Makes the script a tagged build, whatever the repository version is
tag_version() {
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=7-my_tag/' "$SBX/sbxctr.sh"
}

@test "S2 config: every section header is accepted without a warning" {
  write_conf '[general]' '[container]' '[container.agent]' \
    '[container.proxy]' '[container.broker]'
  write_proj '[ general ]' '[container]' '[ container.agent ]' \
    '[container.proxy]' '[container.broker]'
  run_load
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "S2 config: a relative gh_apps_key_file resolves against ~ in the user file and the project root in the project file" {
  write_conf '[container.broker]' 'gh_apps_key_file = "keys/u.age"' 'age_identity = "/abs/id"'
  write_proj '[container.broker]' 'gh_apps_key_file = "keys/p.age"' 'gh_apps_client_id = "Iv1.x"'
  run --separate-stderr "$SCRIPT" config show --user
  [ "$status" -eq 0 ] && [ -z "$stderr" ]
  [[ "$output" == *"gh_apps_key_file"*"$HOME/keys/u.age"* ]]
  [[ "$output" == *"age_identity"*"/abs/id"* ]]
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ] && [ -z "$stderr" ]
  [[ "$output" == *"gh_apps_key_file"*"$DEMO/keys/p.age"* ]]
  [[ "$output" == *"gh_apps_client_id"*"Iv1.x"* ]]
}

@test "S2 config: a [project] header is an unknown section and its keys are skipped" {
  write_proj '[project]' 'runtime = "docker"'
  write_conf '[project]' 'runtime = "docker"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:1: "*project* ]]
  [[ "$stderr" == *"$CONF:1: "*project* ]]
  [[ "$stderr" != *":2:"* ]]
  runtime_is_podman
}

@test "S2 config: an unknown section warns and skips its keys until the next header" {
  write_proj '[bogus]' 'runtime = "docker"' 'a.b = 1' '[general]' \
    'runtime = "podman"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:1: "*bogus* ]]
  [[ "$stderr" != *"sbxctr.toml:3:"* ]]
  [[ "$stderr" != *"sbxctr.toml:2:"* && "$stderr" != *"sbxctr.toml:4:"* ]]
  runtime_is_podman
  write_proj '[bogus]' 'runtime = "podman"' '[general]' 'runtime = "docker"'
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
  write_proj '[container]' "code_dir = \"$TMP/wrong\"" \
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

@test "S3 config: runtime is allowed in [general] only" {
  write_proj '[container]' 'runtime = "docker"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:2: "*runtime* ]]
  runtime_is_podman
}

@test "S3 config: an unknown key warns and is skipped" {
  write_proj '[general]' 'bogus = "1"'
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
    'general.runtime = "docker"'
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
    write_proj '[general]' "$line"
    run_load
    [ "$status" -eq 0 ]
    [[ "$stderr" == *"$PROJFILE:2: "*"$reason"* ]] ||
      { echo "no warning for: $line: $stderr" >&2; return 1; }
    runtime_is_podman || { echo "line was read: $line" >&2; return 1; }
  done
}

@test "S4 config: a duplicate key in one section keeps the first value and warns" {
  write_proj '[general]' 'runtime = "docker"' 'runtime = "podman"'
  run_load
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJFILE:3: "* ]]
  [[ "$stderr" != *"sbxctr.toml:2:"* ]]
  runtime_is_docker
}

@test "S4 config: a repeated section warns and its keys are still read" {
  write_proj '[general]' '[container]' '[general]' 'runtime = "docker"'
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
    write_conf '[general]' "${conf[$i]}"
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
    write_proj '[general]' "runtime = $v"
    run_load
    [ "$status" -eq 0 ]
    [ -z "$stderr" ] || { echo "warning for $v: $stderr" >&2; return 1; }
  done
}

@test "S6 runtime: precedence is env, project [general], user [general], default" {
  runtime_is_podman
  write_conf '[general]' 'runtime = "docker"'
  runtime_is_docker
  write_proj '[general]' 'runtime = "podman"'
  runtime_is_podman
  write_conf '[general]' 'runtime = "podman"'
  write_proj '[general]' 'runtime = "docker"'
  runtime_is_docker
  SBXCTR_RUNTIME=podman runtime_is_podman
  export SBXCTR_RUNTIME=docker
  write_proj '[general]' 'runtime = "podman"'
  runtime_is_docker
}

@test "S6 runtime: empty values fall back to the next level" {
  write_conf '[general]' 'runtime = "docker"'
  write_proj '[general]' 'runtime = ""'
  runtime_is_docker
  write_proj '[general]' 'runtime = "podman"'
  export SBXCTR_RUNTIME=
  runtime_is_podman
}

@test "config: a user-only key in the project file is skipped, the user file wins" {
  plain_version
  write_conf '[general]' "install_dir = \"$TMP/user-bin\""
  write_proj '[general]' "install_dir = \"$TMP/proj-bin\""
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
  [[ "$output" == *"install: version 7-my_tag is a tagged build; use --force to continue"* ]]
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

@test "VE-05 install: the plain repository version installs without --force" {
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -x "$HOME/.local/bin/sbxctr.sh" ]
  grep -qx 'readonly VERSION=6' "$HOME/.local/bin/sbxctr.sh"
}

@test "IM-08 install: copies the script to ~/.local/bin/sbxctr.sh with mode 755" {
  plain_version
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"sbxctr.sh: installed $HOME/.local/bin/sbxctr.sh"* ]]
  [ -x "$HOME/.local/bin/sbxctr.sh" ]
  [ ! -L "$HOME/.local/bin/sbxctr.sh" ]
  [ "$(stat -c %a "$HOME/.local/bin/sbxctr.sh")" = 755 ]
  cmp "$SCRIPT" "$HOME/.local/bin/sbxctr.sh"
}

@test "IM-08 install: sbxctr is a symlink with the relative value sbxctr.sh" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/sbxctr" ]
  [ "$(readlink "$TMP/bin/sbxctr")" = sbxctr.sh ]
  [ "$output" = "sbxctr.sh: installed $TMP/bin/sbxctr.sh
sbxctr.sh: linked $TMP/bin/sbxctr" ]
}

@test "IM-08 install: the sbxctr link makes the installed copy report PROG sbxctr" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 0 ]
  run "$TMP/bin/sbxctr" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr version 5" ]
}

@test "IM-08 install: one symlink per alias, in list order, after sbxctr" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc,sbx --no-completion
  [ "$status" -eq 0 ]
  [ "$(readlink "$TMP/bin/sc")" = sbxctr.sh ]
  [ "$(readlink "$TMP/bin/sbx")" = sbxctr.sh ]
  [ "$output" = "sbxctr.sh: installed $TMP/bin/sbxctr.sh
sbxctr.sh: linked $TMP/bin/sbxctr
sbxctr.sh: linked $TMP/bin/sc
sbxctr.sh: linked $TMP/bin/sbx" ]
}

@test "IM-08 install: --aliases takes a separate value and trims items (OP-12)" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases ' sc , sbx,' --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/sc" ] && [ -L "$TMP/bin/sbx" ]
}

@test "IM-06 install: reserved alias names are a usage error" {
  plain_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc,sbxctr
  assert_usage_error "install: alias 'sbxctr' is reserved" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sbxctr.sh
  assert_usage_error "install: alias 'sbxctr.sh' is reserved" install
  [ ! -e "$TMP/bin" ]
}

@test "IM-06 install: invalid and duplicate aliases are a usage error" {
  plain_version
  local bad
  for bad in 'a/b' '.x' '-x' 'a b'; do
    run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases="$bad"
    assert_usage_error "install: invalid alias '$bad': use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'" install
  done
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc,sbx,sc
  assert_usage_error "install: --aliases lists 'sc' twice" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=a --aliases=b
  assert_usage_error "install: --aliases given twice" install
  [ ! -e "$TMP/bin" ]
}

@test "IM-06 install: the aliases key in the user file is used" {
  plain_version
  write_conf '[general]' 'aliases = "sc,sbx"'
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/sc" ] && [ -L "$TMP/bin/sbx" ]
}

@test "IM-06 install: SBXCTR_ALIASES wins over the user file" {
  plain_version
  write_conf '[general]' 'aliases = "sc"'
  SBXCTR_ALIASES=envx run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/envx" ]
  [ ! -e "$TMP/bin/sc" ]
}

@test "IM-06 install: an empty --aliases= overrides the key with an empty list" {
  plain_version
  write_conf '[general]' 'aliases = "sc"'
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases= --no-completion
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/bin/sc" ]
  [ -L "$TMP/bin/sbxctr" ]
}

@test "IM-06 install: --aliases beats the key, which is not read" {
  plain_version
  write_conf '[general]' 'aliases = "bad/x"'
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/sc" ]
  [[ "$stderr" != *alias* ]]
}

@test "IM-06 install: the aliases key is not read from the project file" {
  plain_version
  write_proj '[general]' 'aliases = "sc"'
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/bin/sc" ]
}

@test "IM-06 install: bad items in the key are skipped with warnings" {
  plain_version
  write_conf '[general]' 'aliases = "sc,a/b,sbxctr,sc,ok"'
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/sc" ] && [ -L "$TMP/bin/ok" ]
  [[ "$stderr" == *"sbxctr.sh: warning: skipping alias 'a/b': use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"* ]]
  [[ "$stderr" == *"skipping alias 'sbxctr': the name is reserved"* ]]
  [[ "$stderr" == *"skipping alias 'sc': listed twice"* ]]
}

@test "IM-07 install: completion follows SHELL bash by default" {
  plain_version
  SHELL=/usr/bin/bash run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc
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
  SHELL=/opt/homebrew/bin/zsh run "$SCRIPT" install --install-dir "$TMP/bin"
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/zsh/site-functions/_sbxctr" ]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ]
  output_has_line "add this line to ~/.zshrc before compinit:"
  output_has_line "  fpath=($XDG_DATA_HOME/zsh/site-functions \$fpath)"
}

@test "IM-07 install: any other SHELL warns and skips completion" {
  plain_version
  SHELL=/usr/bin/fish run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: SHELL is '/usr/bin/fish', not bash or zsh; no completion installed (use --completion)"* ]]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ] && [ ! -e "$XDG_DATA_HOME/zsh" ]
  [ -f "$TMP/bin/sbxctr.sh" ]
  SHELL= run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --force
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"SHELL is '', not bash or zsh; no completion installed (use --completion)"* ]]
  unset SHELL
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --force
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"SHELL is '', not bash or zsh"* ]]
}

@test "IM-07 install: --completion lists the shells and ignores SHELL" {
  plain_version
  SHELL=/usr/bin/fish run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --completion=zsh,bash
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/zsh/site-functions/_sbxctr" ]
  [ -f "$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh" ]
  [[ "$stderr" != *"SHELL is"* ]]
  [[ "$output" == *"wrote $XDG_DATA_HOME/zsh/site-functions/_sbxctr"*"wrote $XDG_DATA_HOME/bash-completion/completions/sbxctr.sh"* ]]
}

@test "IM-07 install: --no-completion installs no completion and does not warn" {
  plain_version
  SHELL=/usr/bin/fish run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 0 ]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ] && [ ! -e "$XDG_DATA_HOME/zsh" ]
  [[ "$stderr" != *"SHELL is"* ]]
  SHELL=/bin/bash run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion --force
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
  assert_usage_error "install: unknown shell 'fish' in --completion (use bash or zsh)" install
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
  [ "$output" = "sbxctr.sh: installed $h/bin/sbxctr.sh
sbxctr.sh: linked $h/bin/sbxctr
sbxctr.sh: linked $h/bin/sc
sbxctr.sh: wrote $h/.local/share/bash-completion/completions/sbxctr.sh
sbxctr.sh: linked $h/.local/share/bash-completion/completions/sbxctr
sbxctr.sh: linked $h/.local/share/bash-completion/completions/sc
sbxctr.sh: wrote $h/.local/share/zsh/site-functions/_sbxctr
add this line to ~/.zshrc before compinit:
  fpath=($h/.local/share/zsh/site-functions \$fpath)" ]
  [[ "$stderr" == *"sbxctr.sh: warning: $h/bin is not on PATH"* ]]
}

@test "IM-05 install: --install-dir wins over the env var and the config file" {
  plain_version
  write_conf '[general]' "install_dir = \"$TMP/conf-bin\""
  SBXCTR_INSTALL_DIR=$TMP/env-bin run "$SCRIPT" install --install-dir "$TMP/opt/bin"
  [ "$status" -eq 0 ]
  [ -f "$TMP/opt/bin/sbxctr.sh" ]
  [ ! -e "$TMP/env-bin" ] && [ ! -e "$TMP/conf-bin" ]
  [[ "$output" == *"installed $TMP/opt/bin/sbxctr.sh"* ]]
}

@test "IM-05 install: the env var wins over the config file, which wins over the default" {
  plain_version
  write_conf '[general]' "install_dir = \"$TMP/conf-bin\""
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
  write_conf '[general]' 'install_dir = "~/c"'
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/c/sbxctr.sh" ]
}

@test "IM-09 install: an existing copy needs --force and is replaced atomically" {
  plain_version
  mkdir -p "$TMP/bin"
  echo old >"$TMP/bin/sbxctr.sh"
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sbxctr.sh exists; use --force to replace it"* ]]
  [ "$(cat "$TMP/bin/sbxctr.sh")" = old ]
  [ ! -e "$TMP/bin/sbxctr" ]
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion --force
  [ "$status" -eq 0 ]
  cmp "$SCRIPT" "$TMP/bin/sbxctr.sh"
  [ "$(find "$TMP/bin" -mindepth 1 | wc -l)" -eq 2 ]
}

@test "IM-09 install: a second run needs --force, also for links with the wanted value" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  rm "$TMP/bin/sbxctr.sh"
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sbxctr exists; use --force to replace it"* ]]
  [ ! -e "$TMP/bin/sbxctr.sh" ]
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion --force
  [ "$status" -eq 0 ]
  [ -f "$TMP/bin/sbxctr.sh" ] && [ -L "$TMP/bin/sc" ]
}

@test "IM-09 install: an existing alias link or completion file is checked before any write" {
  plain_version
  mkdir -p "$TMP/bin"
  echo x >"$TMP/bin/sc"
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sc exists; use --force to replace it"* ]]
  [ ! -e "$TMP/bin/sbxctr.sh" ] && [ ! -e "$TMP/bin/sbxctr" ]
  local d=$XDG_DATA_HOME/zsh/site-functions
  mkdir -p "$d"
  echo x >"$d/_sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/bin2" --completion=zsh
  [ "$status" -eq 1 ]
  [[ "$output" == *"$d/_sbxctr exists; use --force to replace it"* ]]
  [ ! -e "$TMP/bin2" ]
}

@test "IM-09 install: a dangling symlink counts as existing" {
  plain_version
  mkdir -p "$TMP/bin"
  ln -s nowhere "$TMP/bin/sc"
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sc exists; use --force to replace it"* ]]
  [ "$(readlink "$TMP/bin/sc")" = nowhere ]
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion --force
  [ "$status" -eq 0 ]
  [ "$(readlink "$TMP/bin/sc")" = sbxctr.sh ]
}

@test "IM-09 install: a folder target is refused, also with --force" {
  plain_version
  mkdir -p "$TMP/bin/sbxctr.sh" "$TMP/real"
  ln -s ../real "$TMP/bin/sc"
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sbxctr.sh is a folder; remove it first"* ]]
  [ ! -e "$TMP/bin/sbxctr" ]
  rmdir "$TMP/bin/sbxctr.sh"
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sc is a folder; remove it first"* ]]
  [ ! -e "$TMP/bin/sbxctr.sh" ] && [ -z "$(ls -A "$TMP/real")" ]
}

@test "IM-12 install: a plain file sbxctr from an older install is replaced only with --force" {
  plain_version
  mkdir -p "$TMP/bin"
  echo old >"$TMP/bin/sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sbxctr exists; use --force to replace it"* ]]
  [ "$(cat "$TMP/bin/sbxctr")" = old ] && [ ! -e "$TMP/bin/sbxctr.sh" ]
  run "$SCRIPT" install --install-dir "$TMP/bin" --no-completion --force
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/sbxctr" ] && [ "$(readlink "$TMP/bin/sbxctr")" = sbxctr.sh ]
}

@test "IM-12 install: an alias dropped from the list keeps its old link" {
  plain_version
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion
  [ "$status" -eq 0 ]
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases= --no-completion --force
  [ "$status" -eq 0 ]
  [ -L "$TMP/bin/sc" ]
}

@test "IM-12 install: shell startup files are never edited" {
  plain_version
  echo keep >"$HOME/.zshrc"
  echo keep >"$HOME/.bashrc"
  run "$SCRIPT" install --install-dir "$TMP/bin" --completion=bash,zsh
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.zshrc")" = keep ] && [ "$(cat "$HOME/.bashrc")" = keep ]
}

@test "IM-09 install: the same file as source and target exits 1" {
  plain_version
  mkdir -p "$TMP/bin"
  cp "$SCRIPT" "$TMP/bin/sbxctr.sh"
  run "$TMP/bin/sbxctr.sh" install --install-dir "$TMP/bin" --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"same file"* ]]
  ln -s "$TMP/bin/sbxctr.sh" "$TMP/bin2"
  run "$TMP/bin2" install --install-dir "$TMP/bin" --force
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
  output_has_line "sbxctr.sh: installed $bin/sbxctr.sh"
  output_has_line "sbxctr.sh: linked $bin/sbxctr"
  output_has_line "sbxctr.sh: linked $bin/sc"
  output_has_line "sbxctr.sh: wrote $bd/sbxctr.sh"
  output_has_line "sbxctr.sh: wrote $zd/_sbxctr"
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
  [ "$output" = "sbxctr version 7-my_tag" ]
}

@test "ISSUE-13 IM-09 install: --force on a tagged build replaces every existing target" {
  tag_version
  local bd=$XDG_DATA_HOME/bash-completion/completions
  local zd=$XDG_DATA_HOME/zsh/site-functions
  mkdir -p "$TMP/bin" "$bd" "$zd"
  echo old >"$TMP/bin/sbxctr.sh"
  echo old >"$TMP/bin/sbxctr"
  ln -s nowhere "$TMP/bin/sc"
  echo old >"$bd/sbxctr.sh"
  echo old >"$bd/sc"
  echo old >"$zd/_sbxctr"
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --completion=bash,zsh --force
  [ "$status" -eq 0 ]
  cmp "$SCRIPT" "$TMP/bin/sbxctr.sh"
  [ "$(readlink "$TMP/bin/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$TMP/bin/sc")" = sbxctr.sh ]
  [ "$(find "$TMP/bin" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh\nsc' ]
  [ "$(tail -n 1 "$bd/sbxctr.sh")" = "complete -F _sbxctr sbxctr.sh sbxctr sc" ]
  [ "$(readlink "$bd/sc")" = sbxctr.sh ]
  [ "$(find "$bd" -mindepth 1 -printf '%f\n' | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh\nsc' ]
  [ "$(head -n 1 "$zd/_sbxctr")" = "#compdef sbxctr.sh sbxctr sc" ]
  [ "$(ls -A "$zd")" = _sbxctr ]
}

@test "ISSUE-13 IM-09 install: a tagged build without --force fails before the config is read and writes nothing" {
  tag_version
  mkdir -p "$TMP/bin"
  echo old >"$TMP/bin/sbxctr.sh"
  write_conf '[general]' 'bogus = "1"'
  local before
  before=$(tree_sum "$TMP")
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --completion=bash,zsh
  assert_runtime_error "install: version 7-my_tag is a tagged build; use --force to continue"
  [ -z "$output" ]
  [ "$(tree_sum "$TMP")" = "$before" ]
}

@test "ISSUE-13 IM-04 IM-06 install: --force on a tagged build keeps the option, alias, and shell usage errors" {
  tag_version
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --force --bogus
  assert_usage_error "install: unknown option '--bogus'" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc,sbxctr --force
  assert_usage_error "install: alias 'sbxctr' is reserved" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=a/b --force
  assert_usage_error "install: invalid alias 'a/b': use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'" install
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --completion=bash,fish --force
  assert_usage_error "install: unknown shell 'fish' in --completion (use bash or zsh)" install
  [ ! -e "$TMP/bin" ]
  [ ! -e "$XDG_DATA_HOME" ]
  # Without the error, the same options install the tagged build
  run "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --no-completion --force
  [ "$status" -eq 0 ]
  [ -f "$TMP/bin/sbxctr.sh" ]
}

@test "ISSUE-13 IM-09 install: --force on a tagged build still refuses a folder and the same file, and writes nothing" {
  tag_version
  local zd=$XDG_DATA_HOME/zsh/site-functions
  mkdir -p "$zd/_sbxctr"
  run --separate-stderr "$SCRIPT" install --install-dir "$TMP/bin" --aliases=sc --completion=zsh --force
  assert_runtime_error "$zd/_sbxctr is a folder; remove it first"
  [ ! -e "$TMP/bin" ]
  [ -z "$(ls -A "$zd/_sbxctr")" ]
  rm -r "$XDG_DATA_HOME"
  mkdir -p "$TMP/bin"
  cp "$SCRIPT" "$TMP/bin/sbxctr.sh"
  run --separate-stderr "$TMP/bin/sbxctr.sh" install --install-dir "$TMP/bin" --aliases=sc --completion=zsh --force
  assert_runtime_error "$TMP/bin/sbxctr.sh and $TMP/bin/sbxctr.sh are the same file"
  [ "$(ls -A "$TMP/bin")" = sbxctr.sh ]
  [ ! -e "$XDG_DATA_HOME" ]
}

# --- repo files ---

@test "repo: code files use SBXI_ and SBXCTR_ names, not the old internal names" {
  run grep -nwE 'SBX_(NAME|SQUID_CONF|MOUNT_TARGETS)|SBXCTR_(NAME|MOUNT_TARGETS)|egress-proxy' \
    "$SBX/sbxctr.sh" "$SBX/cfg-01-compose.yaml" \
    "$SBX/cfg-01-compose-podman.yaml" "$SBX/tests/acceptance.sh"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  grep -q 'SBXI_NAME' "$SBX/cfg-01-compose.yaml"
}

@test "repo: squid.conf lives in templates/, not at the root" {
  local root=$BATS_TEST_DIRNAME/..
  [ ! -e "$root/squid.conf" ]
  [ -f "$root/templates/squid.conf" ]
  [ -f "$root/templates/compose.mounts.yaml" ]
  [ -f "$root/local/.gitkeep" ]
  [ ! -s "$root/local/.gitkeep" ]
}

@test "repo: .gitignore ignores local/ except .gitkeep" {
  local r=$TMP/gitrepo
  git init -q "$r"
  rsync -a --exclude=/.git --include=/local/.gitkeep --exclude='/local/*' \
    "$BATS_TEST_DIRNAME/../" "$r/"
  [ "$(cat "$r/.gitignore")" = $'/local/*\n!/local/.gitkeep' ]
  touch "$r/local/squid.conf" "$r/local/compose.mounts.yaml" "$r/local/x.bak-20260101T000000Z"
  run git -C "$r" check-ignore -v local/squid.conf
  [ "$status" -eq 0 ]
  [[ "$output" == ".gitignore:1:/local/*"*"local/squid.conf" ]]
  run git -C "$r" check-ignore local/compose.mounts.yaml local/x.bak-20260101T000000Z
  [ "$status" -eq 0 ]
  [ "$(wc -l <<<"$output")" -eq 2 ]
  run git -C "$r" check-ignore local/.gitkeep templates/squid.conf
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  git -C "$r" add -A
  run git -C "$r" ls-files local
  [ "$output" = local/.gitkeep ]
}

# --- templates ---

@test "templates: both start with the version and copy lines" {
  local f v
  for f in squid.conf compose.mounts.yaml; do
    v=1; [ "$f" = squid.conf ] && v=4
    [ "$(sed -n 1p "$TEMPLATES/$f")" = "# sbxctr-template: $v" ]
    [ "$(sed -n 2p "$TEMPLATES/$f")" = "# Copied to local/ by 'sbxctr.sh init' or 'sbxctr.sh config policy'; edit the copy in local/, not this file" ]
  done
}

@test "templates: squid.conf sets shutdown_lifetime to 15 seconds" {
  [ "$(grep -c '^shutdown_lifetime ' "$TEMPLATES/squid.conf")" -eq 1 ]
  grep -qx 'shutdown_lifetime 15 seconds' "$TEMPLATES/squid.conf"
}

@test "templates: squid.conf has a comment above every directive and open-up examples" {
  local t=$TEMPLATES/squid.conf prev="" line n=0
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

@test "templates: squid.conf keeps project and lan as commented examples" {
  local t=$TEMPLATES/squid.conf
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

@test "templates: compose.mounts.yaml has only commented entries" {
  run grep -cE '^ +# - "\.\./mounts/' "$TEMPLATES/compose.mounts.yaml"
  [ "$output" -eq 5 ]
  run grep -E '^ +- ' "$TEMPLATES/compose.mounts.yaml"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

# --- compose files with a real docker-compose ---

# Runs `docker-compose config --format json` with the env pm sets up
compose_config() {
  cd "$SBX" || return 1
  run --separate-stderr env -u DOCKER_HOST SBXI_NAME=demo \
    COMPOSE_FILE="$SBX/cfg-01-compose.yaml:$SBX/cfg-01-compose-podman.yaml:$SBX/local/compose.mounts.yaml" \
    "$REAL_COMPOSE" config --format json
}

@test "compose: config with the mounts template resolves squid.conf, repo, and worktrees" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  compose_config
  [ "$status" -eq 0 ]
  [ "$(jq -r '.name' <<<"$output")" = demo ]
  [ "$(jq -c '.services.proxy.volumes[]
      | select(.target == "/config/squid.conf") | [.source, .read_only]' \
      <<<"$output")" = "[\"$SBX/local/squid.conf\",true]" ]
  [ "$(jq -r '.services.agent.volumes[] | select(.target == "/workspaces/demo")
      | .source' <<<"$output")" = "$DEMO/demo" ]
  [ "$(jq -r '.services.agent.volumes[]
      | select(.target == "/workspaces/worktrees") | .source' \
      <<<"$output")" = "$DEMO/worktrees" ]
  [ "$(jq -r '.services.agent.working_dir' <<<"$output")" = /workspaces/demo ]
  [ "$(jq -r '.services.agent.environment.HOME' <<<"$output")" = /home/vscode ]
  [ "$(jq '[.services.agent.volumes[] | select(.target | startswith("/home/"))]
      | length' <<<"$output")" -eq 0 ]
}

@test "compose: config adds an enabled home mount" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  mkdir "$DEMO/mounts/.claude"
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude >"$MOUNTS_FILE"
  compose_config
  [ "$status" -eq 0 ]
  [ "$(jq -r '.services.agent.volumes[]
      | select(.target == "/home/vscode/.claude") | .source' \
      <<<"$output")" = "$DEMO/mounts/.claude" ]
}

@test "compose: config without SBXI_NAME fails with the hint" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  cd "$SBX"
  run env -u SBXI_NAME SBX_NAME=demo "$REAL_COMPOSE" \
    -f cfg-01-compose.yaml config
  [ "$status" -ne 0 ]
  [[ "$output" == *"run through sbxctr.sh or set SBXI_NAME"* ]]
}

@test "compose: containers are named <name>.<service>; agent builds the image" {
  f=$BATS_TEST_DIRNAME/../cfg-01-compose.yaml
  for s in agent proxy socket; do
    grep -qF "container_name: \${SBXI_NAME}.$s" "$f"
  done
  grep -q 'image: docker.io/library/debian:trixie-slim' "$f"
  [ "$(grep -c 'dockerfile: Dockerfile.agent' "$f")" = 1 ]
}

@test "lifecycle removes containers using the old names safely" {
  cd "$DEMO/demo"
  STUB_OLD_CONTAINERS=1 run "$SCRIPT" pm down </dev/null
  [ "$status" -eq 0 ]
  grep -Fq 'podman container exists demo.socket-owner' "$STUB_LOG"
  grep -Fq 'podman container exists demo.token-broker' "$STUB_LOG"
  grep -Fq 'podman stop --time 60 demo.token-broker' "$STUB_LOG"
  grep -Fq 'podman rm demo.socket-owner' "$STUB_LOG"
  grep -Fq 'podman rm demo.token-broker' "$STUB_LOG"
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
  [ "$output" = "sbxctr.sh: wrote $HOME/.config/sbxctr/config.toml" ]
  [ -f "$HOME/.config/sbxctr/config.toml" ]
  [ ! -e "$HOME/.config/sbxctr/sbxctr.conf" ]
}

@test "S1 config: the user file is config.toml and a user sbxctr.conf is not read" {
  mkdir -p "$(dirname "$CONF")"
  printf '[general]\nruntime = "docker"\n' >"$(dirname "$CONF")/sbxctr.conf"
  runtime_is_podman
  write_conf '[general]' 'runtime = "docker"'
  runtime_is_docker
}

@test "S1 config: the project file is sbxctr.toml and a project sbxctr.conf is not read" {
  printf '[general]\nruntime = "docker"\n' >"$DEMO/sbxctr.conf"
  runtime_is_podman
  write_proj '[general]' 'runtime = "docker"'
  runtime_is_docker
}

@test "S9 config: the generated and the init-written files load without warnings" {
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
  local start=$EPOCHREALTIME
  hide_command jq
  local ms=$(( (${EPOCHREALTIME/./} - ${start/./}) / 1000 ))
  ! command -v jq
  command -v bash sed awk git
  [ "$ms" -lt 1000 ] || { echo "hide_command took ${ms} ms" >&2; return 1; }
}
