#!/usr/bin/env bats
# Tests of the proxy that all projects share (AD-103), with stubbed container
# tools: the key mode and what may change this proxy, its start and end, and the
# question before it is made new. tests/live/shared-proxy.bats uses real containers
# shellcheck disable=SC2030,SC2031,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  unset SBXCTR_PROXY_MODE
  cd "$DEMO" || return 1
}

teardown() {
  teardown_fixture
}

# refused <text of the error> <hint>: config validate shows it, and up and
# proxy-restart end with it before any change
refused() {
  local cmd
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ] || { echo "validate: $status $output" >&2; return 1; }
  [[ $output == *"Error $1"* ]] || { echo "validate: $output" >&2; return 1; }
  for cmd in up proxy-restart; do
    : >"$STUB_LOG"
    run --separate-stderr "$SCRIPT" "$cmd"
    [ "$status" -eq 1 ] || { echo "$cmd: $status" >&2; return 1; }
    assert_error_hint "$1" "$2"
    no_change
  done
}

# --- the key mode ---

@test "mode is shared by default, and the project wins over the user file" {
  mode() { "$SCRIPT" config show | grep '^proxy\.mode ' | tr -s ' '; }
  [ "$(mode)" = 'proxy.mode shared default' ]
  write_conf '[proxy]' 'mode = "dedicated"'
  [ "$(mode)" = 'proxy.mode dedicated user' ]
  write_proj '[proxy]' 'mode = "shared"'
  [ "$(mode)" = 'proxy.mode shared project' ]
  [ "$(SBXCTR_PROXY_MODE=dedicated mode)" = 'proxy.mode dedicated env' ]
}

@test "another mode is refused" {
  write_proj '[proxy]' 'mode = "Shared"'
  refused "[proxy] mode is 'Shared'" 'use "shared" or "dedicated"'
}

@test "a mode that cannot be read does not count as shared" {
  local lines
  for lines in '[proxy]|mode = ["dedicated"]' '[agent]|mode = "dedicated"'; do
    write_proj "${lines%%|*}" "${lines#*|}"
    : >"$STUB_LOG"
    run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    [[ $stderr == *"error: mode for [proxy] in $PROJFILE cannot be used"* ]] || { echo "$stderr" >&2; return 1; }
    no_change
    run -1 "$SCRIPT" config validate
  done
}

@test "a project cannot change the shared proxy, and the error names mode = \"dedicated\"" {
  local key value
  for key in 'image = "x:1"' 'pull_policy = "never"' 'proxy_timeout = "30"' 'squid_file = "a"' \
    'allowed_hosts = ["a.org"]' 'allowed_hosts = []' 'allowed_hosts_file = "f"'; do
    write_proj '[proxy]' "$key"
    value=${key%% *}
    refused "$value in [proxy] of $PROJFILE cannot change the shared proxy" \
      "set mode = \"dedicated\" in [proxy] of $PROJFILE, or move $value to $CONF"
  done
  # a wrong type is no way around it
  write_proj '[proxy]' 'allowed_hosts = "a.org"'
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: allowed_hosts in [proxy] of $PROJFILE cannot change the shared proxy"* ]]
  no_change
  write_proj '[proxy]' 'mode = "dedicated"' 'allowed_hosts = ["a.org"]'
  "$SCRIPT" config validate
}

@test "variables of the environment cannot change the shared proxy" {
  local var
  for var in SBX_PROXY_IMAGE=x:1 SBXCTR_PROXY_TIMEOUT=30 SBXCTR_SQUID_FILE=/x; do
    export "${var?}"
    refused "${var%%=*} cannot change the shared proxy" \
      "unset it, or set mode = \"dedicated\" in [proxy] of $PROJFILE"
    unset "${var%%=*}"
  done
}

@test "the shared proxy is not built, also not with the user file" {
  mkdir -p img && echo FROM x >img/Dockerfile
  write_proj '[proxy]' 'build = "img"'
  refused "build in [proxy] of $PROJFILE cannot change the shared proxy" \
    "set mode = \"dedicated\" in [proxy] of $PROJFILE, or use an image"
  write_proj
  write_conf '[proxy]' "build = \"$DEMO/img\""
  refused "build in [proxy] of $CONF is not possible for the shared proxy" \
    "remove it, or set mode = \"dedicated\" in [proxy] of $PROJFILE"
}

# --- start, connect, and end ---

SHARED=sbxctr.shared.proxy

# A second project next to $DEMO, with another name; changes to its folder
second() {
  cp -a "$DEMO" "$TMP/${1:-shop}"
  cd "$TMP/${1:-shop}" || return 1
  sed -i "s/^name = .*/name = \"${1:-shop}\"/" sbxctr.toml
}

# The names of the containers, or with "running" only of those that run
containers() {
  local d
  for d in "$STUB_LOG.ctr"/c/*/; do
    [ -e "$d/args" ] && { [ -z "${1-}" ] || [ -e "$d/running" ]; } || continue
    basename "$d"
  done | paste -sd' '
}

# The networks of the shared proxy
joined() { sed -n 's/^--network=//p' "$STUB_LOG.ctr/c/$SHARED/args" | sort | paste -sd' '; }

@test "two projects use one proxy, and it ends with the last of them" {
  "$SCRIPT" up
  [ "$(containers running)" = "demo.agent $SHARED" ]
  [ "$(joined)" = 'demo.agent:ip=10.89.0.2 sbxctr.shared.proxy' ]
  # nothing in it names a project
  run ! grep -E "$DEMO|label=.*demo" "$STUB_LOG.ctr/c/$SHARED/args"
  grep -qx -- "--label=sbxctr.root=$XDG_CONFIG_HOME/sbxctr" "$STUB_LOG.ctr/c/$SHARED/args"

  : >"$STUB_LOG"
  second
  run -0 "$SCRIPT" up
  [ "$(containers running)" = "demo.agent $SHARED shop.agent" ]
  [ "$(joined)" = 'demo.agent:ip=10.89.0.2 sbxctr.shared.proxy shop.agent:ip=10.89.2.2' ]
  # only connected: no other command touches the proxy
  assert_order "^podman network connect --ip=10.89.2.2 shop.agent $SHARED\$" '^podman start shop.agent$'
  run ! grep -E "^podman (create|start|stop|restart|rm|rename) .*$SHARED( |\$)" "$STUB_LOG"

  : >"$STUB_LOG"
  run -0 "$SCRIPT" stop
  [[ $output == *"$SHARED"*'Kept'*'used by demo'* ]]
  run -0 "$SCRIPT" start
  run -0 "$SCRIPT" down
  assert_order "^podman network disconnect shop.agent $SHARED\$" '^podman network rm shop.agent$'
  run ! grep -E "^podman (create|start|stop|restart|rm|rename) .*$SHARED( |\$)" "$STUB_LOG"
  [ "$(containers running)" = "demo.agent $SHARED" ]

  cd "$DEMO"
  "$SCRIPT" stop
  [ "$(containers) / $(containers running)" = "demo.agent $SHARED / " ]
  "$SCRIPT" start
  [ "$(containers running)" = "demo.agent $SHARED" ]
  "$SCRIPT" down
  [ -z "$(containers)" ]
  [ -z "$(ls "$STUB_LOG.ctr" | grep ^net)" ]
}

@test "the last running agent stops the proxy, which stays for the stopped project" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  "$SCRIPT" stop
  cd "$DEMO"
  : >"$STUB_LOG"
  "$SCRIPT" down
  # the agent ends first
  assert_order '^podman stop demo.agent$' "^podman stop $SHARED\$"
  [ "$(containers) / $(containers running)" = "$SHARED shop.agent / " ]
  [ "$(joined)" = 'sbxctr.shared.proxy shop.agent:ip=10.89.2.2' ]
}

@test "ps, exec, and keep find the shared proxy" {
  "$SCRIPT" up
  run -0 "$SCRIPT" ps
  [ "$output" = $'NAMES  IMAGE\ndemo.agent\n'"$SHARED" ]
  "$SCRIPT" exec --service proxy ls
  log_has "podman exec .*$SHARED ls"
}

@test "start needs the containers of up" {
  run --separate-stderr "$SCRIPT" start
  assert_error_hint 'container demo.agent does not exist' "run 'sbxctr.sh up'"
  "$SCRIPT" up
  rm -r "$STUB_LOG.ctr/c/$SHARED"
  run --separate-stderr "$SCRIPT" start
  assert_error_hint "container $SHARED does not exist" "run 'sbxctr.sh up'"
}

@test "a network with another address is connected again before the agent starts" {
  "$SCRIPT" up
  "$SCRIPT" stop
  sed -i 's/ip=10.89.0.2/ip=10.89.0.7/' "$STUB_LOG.ctr/c/$SHARED/args"
  : >"$STUB_LOG"
  "$SCRIPT" start
  assert_order "^podman network disconnect demo.agent $SHARED\$" \
    "^podman network connect --ip=10.89.0.2 demo.agent $SHARED\$" '^podman start demo.agent$'
  STUB_FAIL=connect run --separate-stderr "$SCRIPT" down
  "$SCRIPT" up
  second
  STUB_FAIL=connect run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"cannot connect $SHARED to the network shop.agent"* ]]
  [[ " $(containers) " != *' shop.agent '* ]]
}

@test "a change of the mode moves the project, in both directions" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  write_proj_name() { printf '[project]\nname = "shop"\n[proxy]\nmode = "%s"\n' "$1" >sbxctr.toml; }
  write_proj_name dedicated
  : >"$STUB_LOG"
  "$SCRIPT" up
  [ "$(containers running)" = "demo.agent $SHARED shop.agent shop.proxy" ]
  [ "$(joined)" = 'demo.agent:ip=10.89.0.2 sbxctr.shared.proxy' ]
  # the address is free before the own proxy takes it, and the agent stays
  assert_order "^podman network disconnect shop.agent $SHARED\$" '^podman start shop.proxy$'
  log_lacks 'podman stop shop.agent'
  "$SCRIPT" exec --service proxy ls
  log_has 'podman exec .*shop.proxy ls'

  write_proj_name shared
  : >"$STUB_LOG"
  "$SCRIPT" up
  [ "$(containers running)" = "demo.agent $SHARED shop.agent" ]
  assert_order '^podman rm .*shop.proxy$' "^podman network connect --ip=10.89.2.2 shop.agent $SHARED\$"
  [ ! -e "$STUB_LOG.ctr/net.shop.proxy" ]
}

@test "mode = \"dedicated\" in the user file gives each project its own proxy" {
  write_conf '[proxy]' 'mode = "dedicated"'
  "$SCRIPT" up
  second
  "$SCRIPT" up
  [ "$(containers running)" = 'demo.agent demo.proxy shop.agent shop.proxy' ]
}

# --- the proxy is made new ---

@test "new settings make the proxy new at once when no other agent runs" {
  "$SCRIPT" up
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  "$SCRIPT" up
  grep -q "source=$XDG_CONFIG_HOME/sbxctr/proxy/allowed-hosts,target=/config/allowed-hosts,ro" \
    "$STUB_LOG.ctr/c/$SHARED/args"
  grep -qx a.org "$XDG_CONFIG_HOME/sbxctr/proxy/allowed-hosts"
  [ ! -e sbx-local/allowed-hosts ]
  [ "$(stat -c %a "$XDG_CONFIG_HOME/sbxctr/proxy")" = 700 ]
}

@test "with other agents, up keeps the old proxy and warns; proxy-restart makes it new" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  : >"$STUB_LOG"
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ]
  [[ $stderr == *'warning: the shared proxy still uses its old settings, because agents of other projects run: demo'* ]]
  [[ $stderr == *"hint: run 'sbxctr.sh proxy-restart' when an interruption is fine"* ]]
  no_change
  # a restart of the old proxy must not find the new file
  [ ! -e "$XDG_CONFIG_HOME/sbxctr/proxy/allowed-hosts" ]

  run -0 "$SCRIPT" proxy-restart
  [[ $output == *'agents'*'Interrupted'*'demo'* ]]
  [ "$(containers running)" = "demo.agent $SHARED shop.agent" ]
  # with the addresses that both agents know
  [ "$(joined)" = 'demo.agent:ip=10.89.0.2 sbxctr.shared.proxy shop.agent:ip=10.89.2.2' ]
  log_lacks 'podman stop demo.agent'
  : >"$STUB_LOG"
  run --separate-stderr "$SCRIPT" up
  [ "$stderr" = '' ] || { echo "$stderr" >&2; return 1; }
  no_change
}

@test "in a terminal, up asks before it interrupts other agents" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  : >"$STUB_LOG"
  run run_in_tty "'$SCRIPT' up" <<<n
  [[ $output == *'for a short time:'*demo*'Do it now? [y/N]'*'old settings'* ]] || { echo "$output" >&2; return 1; }
  no_change
  run run_in_tty "'$SCRIPT' up" <<<y
  grep -q "^podman create --name=$SHARED.new " "$STUB_LOG" || { echo "$output" >&2; return 1; }
  [[ $output != *'old settings'* ]]
}

@test "files that Squid refuses leave the shared proxy as it is" {
  "$SCRIPT" up
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  : >"$STUB_LOG"
  STUB_PARSE_RC=1 run -1 "$SCRIPT" proxy-restart
  no_change
  [ -z "$(ls "$XDG_CONFIG_HOME/sbxctr/proxy")" ]
}

@test "proxy-restart without a running agent leaves the shared proxy stopped" {
  "$SCRIPT" up
  "$SCRIPT" stop
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  "$SCRIPT" proxy-restart
  [ -z "$(containers running)" ]
  grep -q target=/config/allowed-hosts "$STUB_LOG.ctr/c/$SHARED/args"
}

@test "down removes a new proxy that a signal left" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  cp -r "$STUB_LOG.ctr/c/$SHARED" "$STUB_LOG.ctr/c/$SHARED.new"
  : >"$STUB_LOG"
  "$SCRIPT" down
  assert_order "^podman rm .*$SHARED.new$" '^podman network rm shop.agent$'
  [ "$(containers)" = "demo.agent $SHARED" ]
}

@test "a failed change to an own proxy leaves the agent with the shared one" {
  "$SCRIPT" up
  write_proj '[proxy]' 'mode = "dedicated"'
  STUB_FAIL=create:proxy run -1 "$SCRIPT" up
  [ "$(containers running)" = "demo.agent $SHARED" ]
  [ "$(joined)" = 'demo.agent:ip=10.89.0.2 sbxctr.shared.proxy' ]
}

# --- the lock ---

@test "a second command waits until the first one is done with the shared proxy" {
  local first i
  "$SCRIPT" up
  second
  "$SCRIPT" up
  # down holds the lock while it stops nothing: hold it from outside
  exec 9<"$XDG_CONFIG_HOME/sbxctr/proxy"
  flock 9
  : >"$STUB_LOG"
  "$SCRIPT" down >"$TMP/out" 2>&1 9<&- &
  first=$!
  for ((i = 0; i < 100; i++)); do ! grep -q '^podman rm .*shop.agent$' "$STUB_LOG" || break; command -p sleep 0.05; done
  command -p sleep 0.3
  log_lacks 'podman network disconnect'
  exec 9<&-
  wait "$first"
  log_has 'podman network disconnect shop.agent'
}

@test "config ca --replace restarts the shared proxy once for all projects" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  : >"$STUB_LOG"
  "$SCRIPT" config ca --replace
  [ "$(grep -c '^podman restart ' "$STUB_LOG")" = 1 ]
  log_has "podman restart $SHARED"
}

# --- its image (IM-17) ---

IMAGE=ghcr.io/bugrasan/sbx-proxy:2

@test "IMAGES.lock of a project does not pin the shared proxy" {
  printf 'SBX_PROXY_IMAGE\t%s\t%s@sha256:%064d\n' "$IMAGE" "${IMAGE%:*}" 1 >sbx-local/IMAGES.lock
  run -0 --separate-stderr "$SCRIPT" up
  [ -z "$stderr" ]
  grep -qx "$IMAGE" "$STUB_LOG.ctr/c/$SHARED/args"
}

@test "up without a terminal names a newer image, and goes on with the one here" {
  export STUB_DIGEST_SALT=new STUB_CREATED="$(printf '%s' "${IMAGE}new" | sha256sum | sed 's/ .*//; s/^/sha256:/')=2027-01-02T00:00:00Z"
  run -0 --separate-stderr "$SCRIPT" up
  [[ $output == *"proxy Outdated $IMAGE (2027-01-02)"* ]] || { echo "$output" >&2; return 1; }
  [[ $output == *"run 'sbxctr.sh update --images'"* ]]
  log_lacks 'podman pull'
  [ "$(containers running)" = "demo.agent $SHARED" ]
  # while it runs, up does not ask the registry
  : >"$STUB_LOG"
  "$SCRIPT" up
  log_lacks 'socket '
}

@test "in a terminal, up asks before it pulls a newer image" {
  export STUB_DIGEST_SALT=new
  run run_in_tty "'$SCRIPT' up" <<<n
  [[ $output == *"newer image for the shared proxy: $IMAGE"*'Pull it now? [y/N]'* ]] || { echo "$output" >&2; return 1; }
  log_lacks 'podman pull'
  "$SCRIPT" stop
  run run_in_tty "'$SCRIPT' up" <<<y
  log_has "podman pull -- $IMAGE"
  # it is up to date now
  "$SCRIPT" stop
  run -0 "$SCRIPT" up
  [[ $output != *Outdated* ]]
}

@test "up goes on without the registry, and does not check images that never change" {
  STUB_RESOLVE_ERR='no route' run -0 --separate-stderr "$SCRIPT" up
  [ -z "$stderr" ]
  [[ $output != *Outdated* ]]
  "$SCRIPT" stop
  local key
  export STUB_DIGEST_SALT=new
  for key in 'image = "localhost/p:1"' 'pull_policy = "never"' 'pull_policy = "daily"'; do
    write_conf '[proxy]' "$key"
    : >"$STUB_LOG"
    "$SCRIPT" up
    log_lacks 'socket '
    "$SCRIPT" stop
  done
}

@test "a missing image is pulled without a question" {
  STUB_NO_IMAGE=$IMAGE run -0 "$SCRIPT" up
  log_has "podman pull -- $IMAGE"
  log_lacks 'socket '
}

@test "update pulls a newer image of the shared proxy, and writes no lock for it" {
  # the lock of the agent is up to date only without the salt
  "$SCRIPT" update --images --yes
  run ! grep ^SBX_PROXY_IMAGE sbx-local/IMAGES.lock
  grep -q ^SBX_AGENT_IMAGE sbx-local/IMAGES.lock
  run -0 "$SCRIPT" update --images
  [[ $output == *'proxy Up to date shared by all projects'* ]] || { echo "$output" >&2; return 1; }

  export STUB_DIGEST_SALT=new
  run "$SCRIPT" update --images --dry-run
  [[ $output == *"proxy Outdated $IMAGE; shared by all projects"* ]] || { echo "$output" >&2; return 1; }
  [[ $output == *'makes the shared proxy new'* ]]
  log_lacks 'podman pull'
  run -0 "$SCRIPT" update --images --yes
  [[ $output == *"proxy Pulled $IMAGE"* ]]
  log_has "podman pull -- $IMAGE"
  STUB_RESOLVE_ERR='no route' run -1 "$SCRIPT" update --images
  [[ $output == *'cannot check the images: no route; nothing was changed'* ]]
}
