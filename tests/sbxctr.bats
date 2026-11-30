#!/usr/bin/env bats
# Tests of sbxctr.sh v4 (spec v2 sections 1, 2, 4, 5, and 7): command line,
# dk, project context, pm, repo files, and templates; no container engine
# needed. cf: sbxctr-cf.bats; init and config: sbxctr-init.bats; completion
# and the sourcing guard: sbxctr-completion.bats
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup() {
  setup_fixture
}

# --- help and version ---

@test "cli: -h exits 0 and lists the groups and commands" {
  run "$SCRIPT" -h
  [ "$status" -eq 0 ]
  assert_usage
  local w
  for w in check show local mounts mark sh zsh sh-file zsh-file proxy-restart; do
    output_has_word "$w" || { echo "help lacks '$w'" >&2; return 1; }
  done
  [[ "$output" == *docker-compose* ]]
}

@test "cli: --help exits 0 with the same text as -h" {
  run "$SCRIPT" -h
  local short=$output
  run "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [ "$output" = "$short" ]
}

@test "cli: -v and --version print the version label" {
  run "$SCRIPT" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh version 5-broker" ]
  run "$SCRIPT" --version
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh version 5-broker" ]
}

@test "cli: -v with an extra argument exits 2" {
  run "$SCRIPT" -v extra
  [ "$status" -eq 2 ]
  assert_usage
}

@test "cli: no args prints usage and exits 2" {
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  assert_usage
}

@test "cli: unknown group prints usage and exits 2" {
  run "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  assert_usage
}

@test "cli: group help exits 0 for pm, cf, and init" {
  local g h
  for g in pm cf init; do
    for h in -h --help; do
      run "$SCRIPT" "$g" "$h"
      [ "$status" -eq 0 ]
      output_has_word "$g"
    done
  done
  no_compose_call
  [ ! -e "$HOME/code" ]
}

@test "cli: pm bogus prints usage and exits 2" {
  run "$SCRIPT" pm bogus
  [ "$status" -eq 2 ]
  assert_usage
  no_compose_call
}

@test "cli: pm without a command prints usage and exits 2" {
  run "$SCRIPT" pm
  [ "$status" -eq 2 ]
  assert_usage
  no_compose_call
}

@test "cli: pm ps extra prints usage and exits 2" {
  run "$SCRIPT" pm ps extra
  [ "$status" -eq 2 ]
  assert_usage
  no_compose_call
}

@test "cli: pm up with an unknown option exits 2" {
  run "$SCRIPT" pm up --bogus
  [ "$status" -eq 2 ]
  assert_usage
  no_compose_call
}

@test "cli: cf bogus prints usage and exits 2" {
  run "$SCRIPT" cf bogus
  [ "$status" -eq 2 ]
  assert_usage
}

@test "cli: cf check and cf show reject extra arguments with exit 2" {
  local c
  for c in check show; do
    run "$SCRIPT" cf "$c" extra
    [ "$status" -eq 2 ]
    assert_usage
  done
}

@test "cli: cf gen is gone and exits 2" {
  run "$SCRIPT" cf gen
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$LOCAL/compose.automounts.yaml" ]
}

# --- dk ---

@test "dk: any form exits 1 with the not-implemented message" {
  local args
  for args in "" up "ps -a"; do
    # shellcheck disable=SC2086
    run "$SCRIPT" dk $args
    [ "$status" -eq 1 ]
    [[ "$output" == *"dk (Docker) is not implemented yet"* ]]
  done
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
    [ "$(compose_var SBXCTR_NAME)" = demo ]
    [[ "$(compose_var COMPOSE_FILE)" == "$SBX/cfg-01-compose.yaml:"* ]]
  done
}

@test "context: the nearest .sbxctr wins and a folder named .sbxctr is no marker" {
  mkdir -p "$DEMO/demo/.sbxctr"
  cd "$DEMO/demo"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXCTR_NAME)" = demo ]
  mkdir "$DEMO/demo/sub"
  : >"$DEMO/demo/sub/.sbxctr"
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
  [ "$(compose_var SBXCTR_NAME)" = demo ]
}

@test "context: no marker exits 1, names mark, and writes nothing" {
  rm "$DEMO/.sbxctr"
  local before cmd
  before=$(tree_sum "$DEMO")
  for cmd in "cf show" "cf local" "pm up" "ps"; do
    # shellcheck disable=SC2086
    run "$SCRIPT" $cmd
    [ "$status" -eq 1 ]
    [[ "$output" == *"sbxctr.sh: no project root found: no .sbxctr in $SBX or above; run './sbxctr.sh mark' in the project folder"* ]]
    [[ "$output" == *"'init'"* ]]
  done
  no_compose_call
  [ "$(tree_sum "$DEMO")" = "$before" ]
}

@test "context: a marker in a folder without a leading underscore works" {
  mv "$DEMO" "$TMP/demo"
  cd "$TMP/demo/mounts"
  run "$TMP/demo/sandbox/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXCTR_NAME)" = demo ]
}

@test "context: only one leading underscore is removed from the name" {
  mv "$DEMO" "$TMP/__demo"
  cd "$TMP/__demo/sandbox"
  run "$TMP/__demo/sandbox/sbxctr.sh" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"'_demo'"* ]]
}

@test "context: an invalid project name exits 1" {
  mv "$DEMO" "$TMP/_Bad_Name"
  cd "$TMP/_Bad_Name"
  run "$TMP/_Bad_Name/sandbox/sbxctr.sh" cf check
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
  : >"$TMP/_nosbx/.sbxctr"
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
  run "$SCRIPT" cf check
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
  [ "$(compose_var SBXCTR_NAME)" = other ]
  [[ "$(compose_var COMPOSE_FILE)" == "$TMP/_other/sandbox/cfg-01-compose.yaml:"* ]]
}

@test "context: an installed copy outside any project exits 1" {
  installed_copy
  cd "$TMP"
  run "$INSTALLED" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"no .sbxctr in $TMP or above; run 'sbxctr mark' in the project folder"* ]]
  no_compose_call
}

@test "context: an installed copy older than the project copy warns and still runs" {
  installed_copy
  sed -i 's/^readonly VERSION=5$/readonly VERSION=6/' "$SBX/sbxctr.sh"
  cd "$DEMO/mounts"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: warning: installed sbxctr.sh version 5 is older than the project copy version 6 in $SBX/sbxctr.sh; run '$SBX/sbxctr.sh install --force'"
  [ "$(compose_args)" = "ps -a" ]
}

@test "context: an installed copy newer than the project copy does not warn" {
  installed_copy
  sed -i 's/^readonly VERSION=5$/readonly VERSION=4/' "$SBX/sbxctr.sh"
  cd "$DEMO/mounts"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" != *older* ]]
}

@test "context: an installed copy with the same version does not warn" {
  installed_copy
  cd "$DEMO/mounts"
  run "$INSTALLED" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" != *older* ]]
}

@test "context: a symlink to the script works from a project folder" {
  mkdir "$TMP/bin"
  ln -s "$SCRIPT" "$TMP/bin/sbxctr.sh"
  cd "$DEMO"
  run "$TMP/bin/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXCTR_NAME)" = demo ]
  [[ "$(compose_var COMPOSE_FILE)" == "$SBX/cfg-01-compose.yaml:"* ]]
}

@test "context: pm and cf read the config file" {
  write_conf 'SBXCTR_BOGUS=1'
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" == *"unknown key 'SBXCTR_BOGUS'"* ]]
  [ "$(compose_args)" = "ps -a" ]
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" == *"unknown key 'SBXCTR_BOGUS'"* ]]
}

@test "context: a config warning prints once for the dispatch and for cf check" {
  write_conf 'SBXCTR_BOGUS=1'
  run --separate-stderr "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(grep -c "unknown key" <<<"$stderr")" -eq 1 ]
  run --separate-stderr "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [ "$(grep -c "unknown key" <<<"$stderr")" -eq 1 ]
}

@test "context: an installed copy in a folder named sandbox finds the project" {
  mkdir -p "$TMP/home-bin/sandbox"
  cp "$SCRIPT" "$TMP/home-bin/sandbox/sbxctr.sh"
  cd "$DEMO/demo"
  run "$TMP/home-bin/sandbox/sbxctr.sh" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBXCTR_NAME)" = demo ]
}

@test "context: hints name the invoked command" {
  installed_copy
  rm "$LOCAL/squid.conf"
  cd "$SBX"
  run "$INSTALLED" cf check
  [ "$status" -eq 1 ]
  [[ "$output" == *"create it with 'sbxctr cf local'"* ]]
  run "$SCRIPT" cf check
  [[ "$output" == *"create it with './sbxctr.sh cf local'"* ]]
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

@test "pm: exports SBXCTR_NAME, not SBX_NAME or SBX_SQUID_CONF" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  compose_call | grep -q ' SBXCTR_NAME=demo '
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

@test "pm: a missing local file exits 1 with the cf local hint" {
  local f
  for f in squid.conf compose.mounts.yaml; do
    seed_local
    rm "$LOCAL/$f"
    run "$SCRIPT" pm ps
    [ "$status" -eq 1 ]
    [[ "$output" == *"local/$f"* ]]
    [[ "$output" == *"cf local"* ]]
    [ ! -e "$LOCAL/$f" ]
  done
  no_compose_call
}

@test "pm: up with an outdated local file warns and still runs compose" {
  sed -i 1d "$SQUID_FILE"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf; see './sbxctr.sh cf local --diff'"* ]]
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

@test "pm: proxy-restart checks local/squid.conf then restarts egress-proxy" {
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 0 ]
  local p
  p=$(grep '^podman ' "$STUB_LOG")
  [[ "$p" == *"squid -k parse -f /c.conf"* ]]
  [[ "$p" == *"-v $SBX/local/squid.conf:/c.conf:ro"* || "$p" == *"-v $SBX/./local/squid.conf:/c.conf:ro"* ]]
  [ "$(compose_args)" = "restart egress-proxy" ]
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
  [[ "$output" == *"cf local"* ]]
  log_lacks podman
  no_compose_call
}

# --- pm test ---

@test "pm: test runs acceptance.sh with COMPOSE and SBXCTR_MOUNT_TARGETS" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  write_mounts_file .claude .copilot
  cat >"$SBX/tests/acceptance.sh" <<'EOF'
#!/usr/bin/env bash
echo "COMPOSE=$COMPOSE SBXCTR_NAME=$SBXCTR_NAME"
printf 'target=%s\n' $SBXCTR_MOUNT_TARGETS
EOF
  run "$SCRIPT" pm test
  [ "$status" -eq 0 ]
  output_has_line "COMPOSE=docker-compose SBXCTR_NAME=demo"
  output_has_line "target=/home/vscode/.claude"
  output_has_line "target=/home/vscode/.copilot"
}

@test "acceptance: refuses to run without SBXCTR_NAME" {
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
  run "$SCRIPT" config check
  [ "$status" -eq 0 ]
  run "$SCRIPT" cf check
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

@test "pm: stop and start reject arguments" {
  local c
  for c in stop start; do
    run "$SCRIPT" pm "$c" extra
    [ "$status" -eq 2 ]
    assert_usage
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
  for c in build up ps stop start down proxy-restart test broker-restart; do
    SBXCTR_RUNTIME=docker run "$SCRIPT" "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not implemented yet"* ]]
  done
  no_compose_call
}

@test "runtime: the config file sets the runtime and env wins" {
  write_conf 'SBXCTR_RUNTIME=docker'
  run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
  SBXCTR_RUNTIME=podman run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "ps -a" ]
  SBXCTR_RUNTIME= run "$SCRIPT" ps
  [ "$status" -eq 1 ]
}

@test "runtime: an invalid value in env or config exits 1 without compose" {
  SBXCTR_RUNTIME=lxc run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"SBXCTR_RUNTIME"* && "$output" == *"'lxc'"* && "$output" == *"podman"* && "$output" == *"docker"* ]]
  write_conf 'SBXCTR_RUNTIME=Podman'
  run "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ "$output" == *"'Podman'"* ]]
  no_compose_call
}

@test ".sbxctr: SBXCTR_RUNTIME=docker makes up hit the docker stub" {
  printf 'SBXCTR_RUNTIME=docker\n' >"$DEMO/.sbxctr"
  run "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
  no_compose_call
}

@test ".sbxctr: env beats .sbxctr and .sbxctr beats the user config file" {
  write_conf 'SBXCTR_RUNTIME=docker'
  printf 'SBXCTR_RUNTIME=podman\n' >"$DEMO/.sbxctr"
  run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "ps -a" ]
  printf 'SBXCTR_RUNTIME=docker\n' >"$DEMO/.sbxctr"
  write_conf 'SBXCTR_RUNTIME=podman'
  SBXCTR_RUNTIME=podman run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  SBXCTR_RUNTIME=lxc run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"'lxc'"* ]]
}

@test ".sbxctr: an empty env value falls back to .sbxctr" {
  printf 'SBXCTR_RUNTIME=docker\n' >"$DEMO/.sbxctr"
  SBXCTR_RUNTIME= run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
}

@test ".sbxctr: an empty value falls back to the user config file" {
  printf 'SBXCTR_RUNTIME=\n' >"$DEMO/.sbxctr"
  write_conf 'SBXCTR_RUNTIME=docker'
  run "$SCRIPT" ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"not implemented yet"* ]]
}

@test ".sbxctr: a user-level key warns once and is skipped; an unknown key warns" {
  printf '# c\nSBXCTR_CODE_DIR=/x\nSBXCTR_BOGUS=1\nbad line\n' >"$DEMO/.sbxctr"
  run --separate-stderr "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [ "$(grep -c 'SBXCTR_CODE_DIR' <<<"$stderr")" -eq 1 ]
  [[ "$stderr" == *"$DEMO/.sbxctr:2: 'SBXCTR_CODE_DIR' is a user setting; put it in $CONF"* ]]
  [[ "$stderr" == *"$DEMO/.sbxctr:3: unknown key 'SBXCTR_BOGUS'"* ]]
  [[ "$stderr" == *"$DEMO/.sbxctr:4: malformed line"* ]]
}

@test ".sbxctr: a user-level key in .sbxctr does not set the setting" {
  printf 'SBXCTR_INSTALL_DIR=%s\n' "$TMP/wrong" >"$DEMO/.sbxctr"
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/.local/bin/sbxctr" ]
  [ ! -e "$TMP/wrong" ]
}

@test ".sbxctr: a quoted value is unquoted and a template-only file loads without warnings" {
  printf 'SBXCTR_RUNTIME="podman"\n' >"$DEMO/.sbxctr"
  run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* ]]
}

@test "runtime: the config file accepts SBXCTR_RUNTIME and SBXCTR_INSTALL_DIR" {
  write_conf 'SBXCTR_RUNTIME=podman' 'SBXCTR_INSTALL_DIR=~/x'
  run "$SCRIPT" ps
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* ]]
}

# --- mark ---

# Project folder $1 with sandbox/ but without a marker
unmarked_project() {
  mkdir -p "$1/sandbox"
  UNMARKED=$1
}

@test "mark: --force writes the template to the current folder" {
  unmarked_project "$TMP/_proj"
  cd "$TMP/_proj"
  run "$SCRIPT" mark --force </dev/null
  [ "$status" -eq 0 ]
  output_has_line "root: $TMP/_proj"
  output_has_line "name: proj"
  output_has_line "sbxctr.sh: wrote $TMP/_proj/.sbxctr"
  [ "$(sed -n 1p "$TMP/_proj/.sbxctr")" = '# sbxctr project root marker and project config; parsed, never sourced' ]
  file_has_line "$TMP/_proj/.sbxctr" '# container runtime for top-level commands: podman or docker'
  file_has_line "$TMP/_proj/.sbxctr" '# SBXCTR_RUNTIME=podman'
  run "$SCRIPT" mark --force </dev/null
  [ "$status" -eq 1 ]
}

@test "mark: a folder argument, with or without a leading underscore, and --force first" {
  unmarked_project "$TMP/a"
  unmarked_project "$TMP/_b"
  cd "$TMP"
  run "$SCRIPT" mark a --force </dev/null
  [ "$status" -eq 0 ]
  output_has_line "name: a"
  run "$SCRIPT" mark --force ./_b/../_b </dev/null
  [ "$status" -eq 0 ]
  output_has_line "root: $TMP/_b"
  output_has_line "name: b"
  [ -f "$TMP/a/.sbxctr" ] && [ -f "$TMP/_b/.sbxctr" ]
}

@test "mark: -- ends the options, so a path may start with '-'" {
  mkdir -p "$TMP/-p"
  unmarked_project "$TMP/-p/_d"
  cd "$TMP"
  run "$SCRIPT" mark --force -- -p/_d </dev/null
  [ "$status" -eq 0 ]
  output_has_line "name: d"
  [ -f "$TMP/-p/_d/.sbxctr" ]
  run "$SCRIPT" mark --force -- a b </dev/null
  [ "$status" -eq 2 ]
}

@test "mark: the written file loads without warnings and a project can be used" {
  rm "$DEMO/.sbxctr"
  cd "$DEMO"
  run "$SCRIPT" mark --force </dev/null
  [ "$status" -eq 0 ]
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* ]]
}

@test "mark: without a terminal and without --force exits 1 and writes nothing" {
  unmarked_project "$TMP/_proj"
  cd "$TMP/_proj"
  run "$SCRIPT" mark </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"stdin is not a terminal; use --force"* ]]
  [ ! -e "$TMP/_proj/.sbxctr" ]
}

# Runs `sbxctr.sh mark` on a pseudo terminal; $1 is the answer
run_mark_tty() {
  command -v script >/dev/null || skip "script not installed"
  run bash -c 'printf "%s\n" "$1" | script -qec "$2 mark" /dev/null' _ "$1" "$SCRIPT"
}

@test "mark: asks on a terminal; y writes and anything else aborts" {
  unmarked_project "$TMP/_proj"
  cd "$TMP/_proj"
  run_mark_tty n
  [ "$status" -ne 0 ]
  [[ "$output" == *"Create $TMP/_proj/.sbxctr? [y/N]"* ]]
  [ ! -e "$TMP/_proj/.sbxctr" ]
  run_mark_tty y
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrote $TMP/_proj/.sbxctr"* ]]
  [ -f "$TMP/_proj/.sbxctr" ]
}

@test "mark: an existing marker exits 1 and keeps the file" {
  unmarked_project "$TMP/_proj"
  echo keep >"$TMP/_proj/.sbxctr"
  cd "$TMP/_proj"
  run "$SCRIPT" mark --force </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/_proj/.sbxctr"*"exists"* ]]
  [ "$(cat "$TMP/_proj/.sbxctr")" = keep ]
}

@test "mark: a missing sandbox/, a missing folder, or a bad name exits 1" {
  mkdir "$TMP/_nosbx" "$TMP/Bad_Name"
  mkdir "$TMP/Bad_Name/sandbox"
  mkdir -p "$TMP/_sandbox/sandbox"
  cd "$TMP"
  run "$SCRIPT" mark --force _nosbx </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/_nosbx/sandbox missing"* ]]
  run "$SCRIPT" mark --force nope </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/nope"* ]]
  run "$SCRIPT" mark --force Bad_Name </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid name 'Bad_Name'"* ]]
  run "$SCRIPT" mark --force _sandbox </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"'sandbox' is reserved"* ]]
  [ ! -e "$TMP/_nosbx/.sbxctr" ] && [ ! -e "$TMP/Bad_Name/.sbxctr" ] && [ ! -e "$TMP/_sandbox/.sbxctr" ]
}

@test "mark: unknown options and a second folder exit 2" {
  run "$SCRIPT" mark --bogus
  [ "$status" -eq 2 ]
  assert_usage
  run "$SCRIPT" mark a b --force
  [ "$status" -eq 2 ]
  output_has_word mark
}

# --- install ---

@test "install: copies the script to ~/.local/bin/sbxctr with mode 755" {
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [[ "$output" == *"sbxctr.sh: installed $HOME/.local/bin/sbxctr"* ]]
  [ -x "$HOME/.local/bin/sbxctr" ]
  [ "$(stat -c %a "$HOME/.local/bin/sbxctr")" = 755 ]
  cmp "$SCRIPT" "$HOME/.local/bin/sbxctr"
}

@test "install: --install-dir wins over the env var and the config file" {
  write_conf "SBXCTR_INSTALL_DIR=$TMP/conf-bin"
  SBXCTR_INSTALL_DIR=$TMP/env-bin run "$SCRIPT" install --install-dir "$TMP/opt/bin"
  [ "$status" -eq 0 ]
  [ -f "$TMP/opt/bin/sbxctr" ]
  [ ! -e "$TMP/env-bin" ] && [ ! -e "$TMP/conf-bin" ]
  [[ "$output" == *"installed $TMP/opt/bin/sbxctr"* ]]
}

@test "install: the env var wins over the config file, which wins over the default" {
  write_conf "SBXCTR_INSTALL_DIR=$TMP/conf-bin"
  SBXCTR_INSTALL_DIR=$TMP/env-bin run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$TMP/env-bin/sbxctr" ]
  run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$TMP/conf-bin/sbxctr" ]
  [ ! -e "$HOME/.local/bin" ]
}

@test "install: expands ~/ in --install-dir and in the env var" {
  run "$SCRIPT" install --install-dir '~/a'
  [ "$status" -eq 0 ]
  [ -f "$HOME/a/sbxctr" ]
  SBXCTR_INSTALL_DIR='~/b' run "$SCRIPT" install
  [ "$status" -eq 0 ]
  [ -f "$HOME/b/sbxctr" ]
}

@test "install: an existing target needs --force and is replaced atomically" {
  mkdir -p "$TMP/bin"
  echo old >"$TMP/bin/sbxctr"
  run "$SCRIPT" install --install-dir "$TMP/bin"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/bin/sbxctr exists"* && "$output" == *"--force"* ]]
  [ "$(cat "$TMP/bin/sbxctr")" = old ]
  run "$SCRIPT" install --install-dir "$TMP/bin" --force
  [ "$status" -eq 0 ]
  cmp "$SCRIPT" "$TMP/bin/sbxctr"
  [ "$(find "$TMP/bin" -mindepth 1 | wc -l)" -eq 1 ]
}

@test "install: the same file as source and target exits 1" {
  mkdir -p "$TMP/bin"
  cp "$SCRIPT" "$TMP/bin/sbxctr"
  run "$TMP/bin/sbxctr" install --install-dir "$TMP/bin" --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"same file"* ]]
  ln -s "$TMP/bin/sbxctr" "$TMP/bin2"
  run "$TMP/bin2" install --install-dir "$TMP/bin" --force
  [ "$status" -eq 1 ]
  [[ "$output" == *"same file"* ]]
}

@test "install: warns when the folder is not on PATH and not when it is" {
  run "$SCRIPT" install --install-dir "$TMP/off"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: $TMP/off is not on PATH"* ]]
  PATH=$TMP/on:$PATH run "$SCRIPT" install --install-dir "$TMP/on"
  [ "$status" -eq 0 ]
  [[ "$output" != *"not on PATH"* ]]
}

@test "install: an unknown option or a missing value exits 2" {
  run "$SCRIPT" install --bogus
  [ "$status" -eq 2 ]
  run "$SCRIPT" install --install-dir
  [ "$status" -eq 2 ]
  [ ! -e "$HOME/.local/bin" ]
}

# --- repo files ---

@test "repo: code files use SBXCTR_ names, not SBX_NAME or SBX_SQUID_CONF" {
  run grep -nwE 'SBX_(NAME|SQUID_CONF|MOUNT_TARGETS)' \
    "$SBX/sbxctr.sh" "$SBX/cfg-01-compose.yaml" \
    "$SBX/cfg-01-compose-podman.yaml" "$SBX/tests/acceptance.sh"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  grep -q 'SBXCTR_NAME' "$SBX/cfg-01-compose.yaml"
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
    v=1; [ "$f" = squid.conf ] && v=3
    [ "$(sed -n 1p "$TEMPLATES/$f")" = "# sbxctr-template: $v" ]
    [ "$(sed -n 2p "$TEMPLATES/$f")" = "# Copied to local/ by 'sbxctr.sh init' or 'sbxctr.sh cf local'; edit the copy in local/, not this file" ]
  done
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

@test "templates: squid.conf passes squid -k parse as is" {
  [ -n "$REAL_SQUID" ] || skip "squid not installed"
  run "$REAL_SQUID" -k parse -f "$TEMPLATES/squid.conf"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Processing: acl allowlist any-of vscode claude copilot github harness"* ]]
  [[ "$output" != *FATAL* && "$output" != *ERROR* ]]
}

@test "templates: squid.conf passes squid -k parse with the examples enabled" {
  [ -n "$REAL_SQUID" ] || skip "squid not installed"
  local conf=$TMP/squid-examples.conf
  sed -E -e 's/^# (acl (project|lan|allowlist) .*)$/\1/' \
    -e 's/^# (http_access allow lan)$/\1/' \
    -e 's/^(acl allowlist any-of vscode claude copilot github harness)$/# \1/' \
    "$TEMPLATES/squid.conf" >"$conf"
  file_has_line "$conf" 'acl allowlist any-of vscode claude copilot github harness project lan'
  file_has_line "$conf" '# acl allowlist any-of vscode claude copilot github harness'
  file_has_line "$conf" 'http_access allow lan'
  run "$REAL_SQUID" -k parse -f "$conf"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Processing: acl project   dstdomain -n .example.org"* ]]
  [[ "$output" == *"Processing: acl lan       dst -n 192.168.1.10"* ]]
  [[ "$output" == *"Processing: http_access allow lan"* ]]
  [[ "$output" != *FATAL* && "$output" != *ERROR* ]]
}

@test "templates: squid.conf passes squid -k parse with each open-up example enabled" {
  [ -n "$REAL_SQUID" ] || skip "squid not installed"
  local conf=$TMP/squid-open.conf
  sed -E -e 's/^(http_access (deny !allowlist|allow allowlist))$/# \1/' \
    -e 's/^# (acl denylist .*|http_access (deny denylist|allow all))$/\1/' \
    "$TEMPLATES/squid.conf" >"$conf"
  run "$REAL_SQUID" -k parse -f "$conf"
  [ "$status" -eq 0 ]
  [[ "$output" != *FATAL* && "$output" != *ERROR* ]]
  sed -E -e 's/^(http_access (deny !allowlist|allow allowlist|deny !CONNECT|deny !SSL_ports))$/# \1/' \
    -e 's/^# (http_access allow all)$/\1/' "$TEMPLATES/squid.conf" >"$conf"
  run "$REAL_SQUID" -k parse -f "$conf"
  [ "$status" -eq 0 ]
  [[ "$output" != *FATAL* && "$output" != *ERROR* ]]
}

@test "templates: squid.conf passes squid -k parse with project only, as in README" {
  [ -n "$REAL_SQUID" ] || skip "squid not installed"
  local conf=$TMP/squid-project.conf
  sed -E -e 's/^# (acl project .*)$/\1/' \
    -e 's/^(acl allowlist any-of vscode claude copilot github harness)$/# \1/' \
    -e 's/^# (acl allowlist any-of .* project) lan$/\1/' \
    "$TEMPLATES/squid.conf" >"$conf"
  file_has_line "$conf" 'acl project   dstdomain -n .example.org'
  file_has_line "$conf" '# acl allowlist any-of vscode claude copilot github harness'
  file_has_line "$conf" 'acl allowlist any-of vscode claude copilot github harness project'
  file_has_line "$conf" '# acl lan       dst -n 192.168.1.10'
  file_has_line "$conf" '# http_access allow lan'
  run "$REAL_SQUID" -k parse -f "$conf"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Processing: acl allowlist any-of vscode claude copilot github harness project"* ]]
  [[ "$output" != *FATAL* && "$output" != *ERROR* ]]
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
  run --separate-stderr env -u DOCKER_HOST SBXCTR_NAME=demo \
    COMPOSE_FILE="$SBX/cfg-01-compose.yaml:$SBX/cfg-01-compose-podman.yaml:$SBX/local/compose.mounts.yaml" \
    "$REAL_COMPOSE" config --format json
}

@test "compose: config with the mounts template resolves squid.conf, repo, and worktrees" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  compose_config
  [ "$status" -eq 0 ]
  [ "$(jq -r '.name' <<<"$output")" = demo ]
  [ "$(jq -c '.services["egress-proxy"].volumes[]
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

@test "compose: config without SBXCTR_NAME fails with the hint" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  cd "$SBX"
  run env -u SBXCTR_NAME SBX_NAME=demo "$REAL_COMPOSE" \
    -f cfg-01-compose.yaml config
  [ "$status" -ne 0 ]
  [[ "$output" == *"run through sbxctr.sh or set SBXCTR_NAME"* ]]
}

@test "compose: containers are named <name>.<service>; agent builds the image" {
  f=$BATS_TEST_DIRNAME/../cfg-01-compose.yaml
  for s in agent egress-proxy socket-owner; do
    grep -qF "container_name: \${SBXCTR_NAME}.$s" "$f"
  done
  grep -q 'image: docker.io/library/debian:trixie-slim' "$f"
  [ "$(grep -c 'dockerfile: Dockerfile.agent' "$f")" = 1 ]
}

# --- user-config ---

@test "uc keys: prints the key names in table order" {
  run "$SCRIPT" uc keys
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' SBXCTR_CODE_DIR SBXCTR_SANDBOX_URL \
    SBXCTR_COMPLETE_NAMES SBXCTR_RUNTIME SBXCTR_INSTALL_DIR \
    SBXCTR_GH_BROKER SBXCTR_GH_REPOS SBXCTR_GH_PERMS SBXCTR_GH_REFRESH \
    SBXCTR_GH_MAX_RUNTIME SBXCTR_GIT_AUTHOR SBXCTR_GH_CLIENT_ID \
    SBXCTR_GH_INSTALLATION_ID SBXCTR_GH_KEY_FILE SBXCTR_GH_AGE_IDENTITY \
    SBXCTR_GH_KEY_TIMEOUT SBXCTR_GIT_APP_NAME SBXCTR_GIT_APP_EMAIL)" ]
  run "$SCRIPT" user-config keys
  [ "$status" -eq 0 ]
}

@test "uc gen: writes a commented config file" {
  run "$SCRIPT" uc gen
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: wrote $CONF" ]
  grep -q '^# SBXCTR_CODE_DIR=~/code$' "$CONF"
  grep -q '^# SBXCTR_RUNTIME=podman$' "$CONF"
  grep -q '^# SBXCTR_COMPLETE_NAMES=$' "$CONF"
  run ! grep -q '^[^#]' <(grep -v '^$' "$CONF")
}

@test "uc gen: an existing file needs --force and is backed up" {
  run "$SCRIPT" uc gen
  echo mine >>"$CONF"
  run "$SCRIPT" uc gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"--force"* ]]
  grep -q '^mine$' "$CONF"
  run "$SCRIPT" uc gen --force
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: wrote $CONF"
  [[ "$output" == "saved $CONF.bak-"* ]]
  grep -q '^mine$' "$(backup_of "$CONF")"
  run ! grep -q '^mine$' "$CONF"
}

@test "uc gen: --force replaces a dangling symlink without a backup" {
  mkdir -p "$(dirname "$CONF")"
  ln -s "$TMP/nowhere" "$CONF"
  run "$SCRIPT" uc gen --force
  [ "$status" -eq 0 ]
  [ -f "$CONF" ] && [ ! -L "$CONF" ]
  [[ "$output" != *"saved"* ]]
}

@test "install: an empty --install-dir is a usage error" {
  run "$SCRIPT" install --install-dir ''
  [ "$status" -eq 2 ]
  [[ "$output" == *"--install-dir needs a folder"* ]]
}

@test "uc gen: an empty XDG_CONFIG_HOME means ~/.config" {
  export XDG_CONFIG_HOME=
  run "$SCRIPT" uc gen
  [ "$status" -eq 0 ]
  [ -f "$HOME/.config/sbxctr/sbxctr.conf" ]
}

@test "uc gen: the file loads without warnings" {
  run "$SCRIPT" uc gen
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* ]]
}

@test "uc: no command, an unknown command, or extra arguments exit 2" {
  run "$SCRIPT" uc
  [ "$status" -eq 2 ]
  run "$SCRIPT" uc bogus
  [ "$status" -eq 2 ]
  run "$SCRIPT" uc keys extra
  [ "$status" -eq 2 ]
  run "$SCRIPT" uc gen --bogus
  [ "$status" -eq 2 ]
  run "$SCRIPT" uc -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"user-config"* ]]
}
