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
    'allowed_hosts = ["a.org"]' 'allowed_hosts = []' 'allowed_hosts_file = "f"' \
    'allow_all_hosts = true' 'allow_all_hosts = false'; do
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

@test "init needs no setting of the proxy, and update refuses the variables too" {
  export SBX_PROXY_IMAGE=x:1
  mkdir "$TMP/new"
  cd "$TMP/new"
  run -0 "$SCRIPT" init --here --name new </dev/null
  grep -q ^SBX_AGENT_IMAGE sbx-local/IMAGES.lock
  run ! grep ^SBX_PROXY_IMAGE sbx-local/IMAGES.lock
  run -1 --separate-stderr "$SCRIPT" update
  [[ $stderr == *'error: SBX_PROXY_IMAGE cannot change the shared proxy'* ]]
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

# The networks of the shared proxy, without the hardware addresses
joined() { sed -n 's/,mac=.*//; s/^--network=//p' "$STUB_LOG.ctr/c/$SHARED/args" | sort | paste -sd' '; }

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
  assert_order "^podman network connect --ip=10.89.2.2 --mac-address=02:42:0a:59:02:02 shop.agent $SHARED\$" '^podman start shop.agent$'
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

@test "IM-14 stop --now of the last agent stops the shared proxy as fast" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  : >"$STUB_LOG"
  "$SCRIPT" stop --now
  # the other agent still uses the proxy
  log_has 'podman stop --time=3 shop.agent'
  run ! grep -E "^podman stop .*$SHARED\$" "$STUB_LOG"
  cd "$DEMO"
  "$SCRIPT" stop --now
  assert_order '^podman stop --time=3 demo.agent$' "^podman stop --time=3 $SHARED\$"
}

@test "ps, exec, and keep find the shared proxy" {
  "$SCRIPT" up
  run -0 "$SCRIPT" ps
  [ "$output" = $'NAMES  IMAGE\ndemo.agent\n'"$SHARED" ]
  "$SCRIPT" exec --service proxy ls </dev/null
  log_has "podman exec .*$SHARED ls"
}

@test "start needs the containers of up" {
  run --separate-stderr "$SCRIPT" start
  assert_error_hint 'container demo.agent does not exist' "run 'sbxctr up'"
  "$SCRIPT" up
  rm -r "$STUB_LOG.ctr/c/$SHARED"
  run --separate-stderr "$SCRIPT" start
  assert_error_hint "container $SHARED does not exist" "run 'sbxctr up'"
}

@test "a network with another address is connected again before the agent starts" {
  "$SCRIPT" up
  "$SCRIPT" stop
  sed -i 's/ip=10.89.0.2/ip=10.89.0.7/' "$STUB_LOG.ctr/c/$SHARED/args"
  : >"$STUB_LOG"
  "$SCRIPT" start
  assert_order "^podman network disconnect demo.agent $SHARED\$" \
    "^podman network connect --ip=10.89.0.2 --mac-address=02:42:0a:59:00:02 demo.agent $SHARED\$" '^podman start demo.agent$'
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
  "$SCRIPT" exec --service proxy ls </dev/null
  log_has 'podman exec .*shop.proxy ls'

  write_proj_name shared
  : >"$STUB_LOG"
  "$SCRIPT" up
  [ "$(containers running)" = "demo.agent $SHARED shop.agent" ]
  assert_order '^podman rm .*shop.proxy$' "^podman network connect --ip=10.89.2.2 --mac-address=02:42:0a:59:02:02 shop.agent $SHARED\$"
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
  [[ $stderr == *"hint: when an interruption is fine, run 'sbxctr up --allow-proxy-restart' or 'sbxctr proxy-restart'"* ]]
  no_change
  # a restart of the old proxy must not find the new host
  run ! grep a.org "$XDG_CONFIG_HOME/sbxctr/proxy/allowed-hosts"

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
  up_answer n
  [[ $output == *'for a short time:'*demo*'Do it now? [y/N]'*'old settings'* ]] || { echo "$output" >&2; return 1; }
  no_change
  up_answer y
  grep -q "^podman create --name=$SHARED.new " "$STUB_LOG" || { echo "$output" >&2; return 1; }
  [[ $output != *'old settings'* ]]
}

@test "AD-106 up --allow-proxy-restart makes the proxy new without a question" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  : >"$STUB_LOG"
  run -0 "$SCRIPT" up --allow-proxy-restart
  [[ $output == *'agents'*'Interrupted'*'demo'* ]]
  [[ $output != *'old settings'* ]]
  grep -q "^podman create --name=$SHARED.new " "$STUB_LOG"
  [ "$(joined)" = 'demo.agent:ip=10.89.0.2 sbxctr.shared.proxy shop.agent:ip=10.89.2.2' ]
  log_lacks 'podman stop demo.agent'
  # it is a permission, not an order
  : >"$STUB_LOG"
  run -0 "$SCRIPT" up --allow-proxy-restart
  [[ $output != *'Interrupted'* ]]
  no_change
}

@test "files that Squid refuses leave the shared proxy as it is" {
  "$SCRIPT" up
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  : >"$STUB_LOG"
  STUB_PARSE_RC=1 run -1 "$SCRIPT" proxy-restart
  no_change
  [ "$(ls "$XDG_CONFIG_HOME/sbxctr/proxy")" = allowed-hosts ]
  run ! grep a.org "$XDG_CONFIG_HOME/sbxctr/proxy/allowed-hosts"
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

@test "Ctrl-C while the shared proxy is made new leaves the other agents with a proxy" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  start_held stop proxy-restart
  signal_held INT
  wait_held
  [ "$HELD_STATUS" -eq 130 ]
  [ "$(containers running)" = "demo.agent $SHARED shop.agent" ]
  [ "$(containers)" = "demo.agent $SHARED shop.agent" ]
  [ "$(joined)" = 'demo.agent:ip=10.89.0.2 sbxctr.shared.proxy shop.agent:ip=10.89.2.2' ]
  grep -q target=/config/allowed-hosts "$STUB_LOG.ctr/c/$SHARED/args"
}

@test "proxy-restart stops the shared proxy when only an agent with its own proxy runs" {
  second
  "$SCRIPT" up
  "$SCRIPT" stop
  cd "$DEMO"
  SBXCTR_PROXY_MODE=dedicated "$SCRIPT" up
  "$SCRIPT" proxy-restart
  [ "$(containers running)" = 'demo.agent demo.proxy' ]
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
  hold_lock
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
  run "$SCRIPT" update --dry-run
  [[ $output == *"proxy Outdated $IMAGE (2027-01-02); shared by all projects"* ]] || { echo "$output" >&2; return 1; }
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  # without the date, which would be one more request
  [[ $output == *"proxy Outdated $IMAGE"* ]] || { echo "$output" >&2; return 1; }
  log_lacks 'podman manifest'
  [[ $output == *"run 'sbxctr update'"* ]]
  log_lacks 'podman pull'
  [ "$(containers running)" = "demo.agent $SHARED" ]
  # while it runs, up does not ask the registry
  : >"$STUB_LOG"
  "$SCRIPT" up
  log_lacks 'socket '
}

@test "in a terminal, up asks before it pulls a newer image" {
  export STUB_DIGEST_SALT=new
  up_answer n
  [[ $output == *"newer image for the shared proxy: $IMAGE"*'Pull it now? [y/N]'* ]] || { echo "$output" >&2; return 1; }
  log_lacks 'podman pull'
  "$SCRIPT" stop
  up_answer y
  log_has "podman pull -- $IMAGE"
  # it is up to date now
  "$SCRIPT" stop
  run -0 "$SCRIPT" up
  [[ $output != *Outdated* ]]
}

@test "AD-106 up --allow-proxy-pull pulls a newer image without a question" {
  "$SCRIPT" up --allow-proxy-pull
  log_lacks 'podman pull'
  "$SCRIPT" stop
  export STUB_DIGEST_SALT=new
  run -0 "$SCRIPT" up --allow-proxy-pull
  log_has "podman pull -- $IMAGE"
  [[ $output != *Outdated* ]]
}

@test "up goes on without the registry, and does not check images that never change" {
  STUB_RESOLVE_ERR='no route' run -0 --separate-stderr "$SCRIPT" up
  [ -z "$stderr" ]
  [[ $output != *Outdated* ]]
  "$SCRIPT" stop
  # no systemd for the user, as after su
  mv "$TMP/stubs/systemctl" "$TMP/systemctl"
  printf '#!/bin/sh\necho "Failed to connect to bus" >&2\nexit 1\n' >"$TMP/stubs/systemctl"
  chmod +x "$TMP/stubs/systemctl"
  run -0 --separate-stderr "$SCRIPT" up
  [ -z "$stderr" ]
  run --separate-stderr "$SCRIPT" update
  [ "$status" -eq 1 ]
  [[ $stderr == *'error: cannot start the socket of podman: Failed to connect to bus'* ]]
  mv "$TMP/systemctl" "$TMP/stubs/systemctl"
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
  "$SCRIPT" update --yes
  run ! grep ^SBX_PROXY_IMAGE sbx-local/IMAGES.lock
  grep -q ^SBX_AGENT_IMAGE sbx-local/IMAGES.lock
  run -0 "$SCRIPT" update
  [[ $output == *'proxy Up to date shared by all projects'* ]] || { echo "$output" >&2; return 1; }

  export STUB_DIGEST_SALT=new
  run "$SCRIPT" update --dry-run
  [[ $output == *"proxy Outdated $IMAGE; shared by all projects"* ]] || { echo "$output" >&2; return 1; }
  [[ $output == *'makes the shared proxy new'* ]]
  log_lacks 'podman pull'
  run -0 "$SCRIPT" update --yes
  [[ $output == *"proxy Pulled $IMAGE"* ]]
  log_has "podman pull -- $IMAGE"
  STUB_RESOLVE_ERR='no route' run -1 "$SCRIPT" update
  [[ $output == *'cannot check the images: no route; nothing was changed'* ]]
}

# --- credentials (AD-102) ---

VOLUME_NAME=sbxctr.shared.proxy.credentials

# Two credentials of the user, of which a is enabled
credentials() {
  USERDIR=$XDG_CONFIG_HOME/sbxctr
  mkdir -p "$USERDIR/credentials.available"
  local n
  for n in a b; do
    printf 'format = 1\n[env]\n%s_TOKEN = "dummy"\n[inject]\nhosts = ["%s.example.org"]\nheader = "Authorization"\nformat = "Bearer {secret}"\n' \
      "${n^^}" "$n" >"$USERDIR/credentials.available/$n.toml"
  done
  seal one
  "$SCRIPT" cred enable --yes a
}

# seal <secret of a> [folder]: writes an age file, as the stub of age reads it
seal() {
  printf '%s\n' 'sealed for passphrase' '[a]' "secret = \"$1\"" '[b]' 'secret = "two"' >"${2:-$USERDIR}/credentials.age"
}

asked() { grep -c '^age -d' "$STUB_LOG" || true; }
given() { cat "$STUB_LOG.ctr/vol.$VOLUME_NAME/files/credentials"; }

@test "the second project uses the credentials of the shared proxy without a question" {
  credentials
  [ "$(readlink "$USERDIR/credentials.enabled/a.toml")" = ../credentials.available/a.toml ]
  "$SCRIPT" up
  [ "$(given)" = $'a.example.org Authorization: Bearer one\nend' ]
  grep -q "type=volume,source=$VOLUME_NAME,target=/run/credentials,ro" "$STUB_LOG.ctr/c/$SHARED/args"
  second
  "$SCRIPT" up
  [ "$(asked)" = 1 ]
  # the dummy reaches the agent of each project
  grep -qx A_TOKEN=dummy "$STUB_LOG.ctr/c/shop.agent/env"
  # they stay with the proxy, not with the project that asked
  cd "$DEMO"
  "$SCRIPT" down
  [ "$(given)" = $'a.example.org Authorization: Bearer one\nend' ]
  cd "$TMP/shop"
  "$SCRIPT" stop
  "$SCRIPT" start
  [ "$(asked)" = 2 ]
  "$SCRIPT" down
  [ ! -e "$STUB_LOG.ctr/vol.$VOLUME_NAME" ]
}

@test "a new secret reaches the shared proxy without an interruption" {
  credentials
  "$SCRIPT" up
  second
  "$SCRIPT" up
  seal new
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  [ "$(given)" = $'a.example.org Authorization: Bearer new\nend' ]
  [[ $stderr != *'old settings'* ]]
  run ! grep -E '^podman (create|stop|start|restart) ' "$STUB_LOG"
}

@test "AD-104 a new secret reaches the old proxy, although a new host without a login must wait" {
  credentials
  "$SCRIPT" up
  second
  "$SCRIPT" up
  printf 'format = 1\n[allow]\nhosts = ["open.example.org"]\n' >"$USERDIR/credentials.available/open.toml"
  "$SCRIPT" cred enable --yes open
  seal new
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'the shared proxy still uses its old settings'* ]]
  no_change
  [[ $(given) == *'Bearer new'* ]]
  run ! grep open.example.org "$USERDIR/proxy/allowed-hosts"
  "$SCRIPT" proxy-restart
  grep -qx open.example.org "$USERDIR/proxy/allowed-hosts"
}

@test "another enabled credential waits for proxy-restart, and up asks for no secret until then" {
  credentials
  rm "$USERDIR/credentials.enabled/a.toml"
  "$SCRIPT" up
  second
  "$SCRIPT" up
  "$SCRIPT" cred enable --yes a
  : >"$STUB_LOG"
  # the old proxy has not even a volume
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'old settings, because agents of other projects run: demo'* ]]
  [ "$(asked)" = 0 ]
  "$SCRIPT" proxy-restart
  [ "$(given)" = $'a.example.org Authorization: Bearer one\nend' ]
  "$SCRIPT" cred enable --yes b
  run --separate-stderr "$SCRIPT" start
  assert_error_hint "container $SHARED was made for other enabled credentials" "run 'sbxctr up'"
}

# Both credentials, and a file without a login, for two projects that run
both() {
  credentials
  printf 'format = 1\n[allow]\nhosts = ["open.example.org"]\n' >"$USERDIR/credentials.available/open.toml"
  "$SCRIPT" cred enable --yes b open
  "$SCRIPT" up
  second
  "$SCRIPT" up
  : >"$STUB_LOG"
}
open() { grep -v '^#' "$USERDIR/proxy/allowed-hosts" | paste -sd' '; }

@test "TK-20 cred disable takes a login and its hosts from the shared proxy at once, without age" {
  both
  # also outside of a project
  cd "$HOME"
  run -0 --separate-stderr "$SCRIPT" cred disable --yes a open
  [[ $output == *'a Disabled'*'open Disabled'*'Interrupted'*'demo, shop'* ]] || { echo "$output" >&2; return 1; }
  [[ $stderr != *warning* ]]
  [ "$(asked)" = 0 ]
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
  [ "$(open)" = b.example.org ]
  [ "$(containers running)" = "demo.agent $SHARED shop.agent" ]
  run ! grep -E '^podman (stop|rm|create) [^ ]*(demo|shop)[.]agent' "$STUB_LOG"
  # the proxy is as up would make it
  cd "$DEMO"
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr != *'old settings'* ]]
  no_change
  [ "$(asked)" = 0 ]
  # the secret is still stored
  "$SCRIPT" cred enable --yes a
  "$SCRIPT" proxy-restart
  grep -q 'a.example.org Authorization: Bearer one' <<<"$(given)"
}

@test "TK-20 cred disable asks before it interrupts the agents, and names them" {
  both
  answer n cred disable a
  [[ $output == *'The running proxy still uses a. Making it new interrupts the agents of these projects for a short time: demo, shop'* ]] || { echo "$output" >&2; return 1; }
  [[ $output == *'warning: the running proxy still uses a'*"run 'sbxctr cred disable --yes a' when an interruption is fine"* ]]
  [ ! -e "$USERDIR/credentials.enabled/a.toml" ]
  no_change
  # without a terminal, the same without the question
  run -0 --separate-stderr "$SCRIPT" cred disable b </dev/null
  [[ $stderr == *'warning: the running proxy still uses b'* ]]
  no_change
  # the link is gone already, and the proxy still has the login
  answer y cred disable a
  [[ $output != *warning* ]]
  # no login is left, and nothing of it in the memory of the proxy
  run ! given
  [ "$(open)" = open.example.org ]
}

@test "TK-20 after cred disable, up asks age when a secret was changed before" {
  both
  seal new
  "$SCRIPT" cred disable --yes b
  [ "$(given)" = $'a.example.org Authorization: Bearer one\nend' ]
  "$SCRIPT" up
  [ "$(asked)" = 1 ]
  [ "$(given)" = $'a.example.org Authorization: Bearer new\nend' ]
}

@test "TK-20 cred disable needs neither age, nor its files, nor the registry" {
  both
  hide_command age
  rm "$USERDIR/credentials.age"
  write_conf '[proxy]' 'pull_policy = "always"' '[proxy.credentials]' 'age_identity = "/nowhere"'
  run -0 --separate-stderr "$SCRIPT" cred disable --yes a
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
  log_lacks 'podman pull'
}

@test "TK-20 a disabled login does not stay behind another file for the same host" {
  both
  sed 's/a_TOKEN/C_TOKEN/; s/A_TOKEN/C_TOKEN/; s/Authorization/X-Api-Key/; s/Bearer //' \
    "$USERDIR/credentials.available/a.toml" >"$USERDIR/credentials.available/c.toml"
  "$SCRIPT" cred disable a </dev/null
  "$SCRIPT" cred enable --yes c
  # the proxy has a still, now under the host of c
  : >"$STUB_LOG"
  "$SCRIPT" cred disable --yes open
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
  [ "$(open)" = b.example.org ]
  [ "$(asked)" = 0 ]
  # up brings the new one
  printf '[c]\nsecret = "three"\n' >>"$USERDIR/credentials.age"
  "$SCRIPT" proxy-restart
  grep -qx 'a.example.org X-Api-Key: three' <<<"$(given)"
}

@test "TK-20 cred disable leaves a login that waits for up out of the proxy" {
  both
  "$SCRIPT" cred disable --yes b
  write_conf '[proxy]' 'allowed_hosts = ["b.example.org"]'
  "$SCRIPT" cred enable --yes b
  run -0 --separate-stderr "$SCRIPT" cred disable --yes open
  [[ $stderr == *"hint: run 'sbxctr up' to apply b"* ]]
  # open without a login, as before, and not refused for a missing one
  [ "$(open)" = "b.example.org a.example.org" ]
  [ "$(grep -v '^#' "$USERDIR/proxy/credential-hosts")" = a.example.org ]
  "$SCRIPT" proxy-restart
  grep -q 'b.example.org Authorization: Bearer two' <<<"$(given)"
}

@test "TK-20 cred disable leaves a proxy alone that never used the file" {
  both
  "$SCRIPT" cred disable --yes b
  "$SCRIPT" cred enable --yes b
  : >"$STUB_LOG"
  # b waits for up, so the proxy differs from the enabled files, but not by these
  "$SCRIPT" cred enable --yes b
  run -0 --separate-stderr "$SCRIPT" cred disable --yes b
  [[ $output != *Interrupted* && $stderr != *'still uses'* ]]
  no_change
}

@test "TK-20 cred disable keeps another login whose file names a new host" {
  both
  sed -i.bak 's/"b.example.org"/"b.example.org", "b2.example.org"/' "$USERDIR/credentials.available/b.toml"
  "$SCRIPT" cred disable --yes a
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
}

@test "TK-20 cred disable says so when the proxy cannot be made new" {
  both
  echo nonsense >"$USERDIR/credentials.available/b.toml"
  run -1 --separate-stderr "$SCRIPT" cred disable --yes a
  [[ $stderr == *'error: '*b.toml*'warning: the running proxy still uses a'*"hint: correct the error, then run 'sbxctr cred disable --yes a'"* ]] || { echo "$stderr" >&2; return 1; }
  [ ! -e "$USERDIR/credentials.enabled/a.toml" ]
  no_change
}

@test "TK-25 cred cleanup asks once, and ends what cred disable left in the proxy" {
  both
  rm "$USERDIR/credentials.available"/{a,open}.toml
  # the files are gone, so the hint names a command that works without them
  run -0 --separate-stderr "$SCRIPT" cred disable a open </dev/null
  [[ $stderr == *'warning: the running proxy still uses a, open'*"run 'sbxctr cred cleanup --force' when"* ]] || { echo "$stderr" >&2; return 1; }
  answer n cred cleanup
  [[ $output == *'a Remove its secret, its hosts in the running proxy'*'open Remove its hosts in the running proxy'* ]] || { echo "$output" >&2; return 1; }
  [[ $(tr -s '\r\n ' ' ' <<<"$output") == *'for a short time: demo, shop'*'Remove? [y/N]'* ]]
  no_change
  run -0 --separate-stderr "$SCRIPT" cred cleanup --force </dev/null
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
  [ "$(open)" = b.example.org ]
  run ! grep -F '[a]' "$USERDIR/credentials.age"
  grep -qF '[b]' "$USERDIR/credentials.age"
  run -0 --separate-stderr "$SCRIPT" cred cleanup </dev/null
  [[ $output == *'nothing to remove'* ]]
}

@test "TK-25 the hint after a question names both commands, when only one file is gone" {
  both
  rm "$USERDIR/credentials.available/a.toml"
  run -0 --separate-stderr "$SCRIPT" cred disable a b </dev/null
  [[ $stderr == *"run 'sbxctr cred disable --yes b' and 'sbxctr cred cleanup --force' when"* ]] || { echo "$stderr" >&2; return 1; }
}

@test "credentials that are lost while age asks are asked for again" {
  credentials
  "$SCRIPT" up
  second
  # the proxy has them at the first look, and the other project stops it then: the
  # lock is held until this is done
  hold_lock
  : >"$STUB_LOG"
  "$SCRIPT" up >"$TMP/out" 2>&1 9<&- &
  local up=$! i
  for ((i = 0; i < 100; i++)); do ! grep -q '^sleep\|^podman network inspect shop.agent' "$STUB_LOG" || break; command -p sleep 0.05; done
  command -p sleep 0.5
  [ "$(asked)" = 0 ]
  rm -f "$STUB_LOG.ctr/c/$SHARED/running" "$STUB_LOG.ctr/c/demo.agent/running" "$STUB_LOG.ctr/vol.$VOLUME_NAME/files/"*
  exec 9<&-
  wait "$up" || { cat "$TMP/out" >&2; return 1; }
  [ "$(asked)" = 1 ]
  [ "$(given)" = $'a.example.org Authorization: Bearer one\nend' ]
}

@test "proxy-restart without a running agent asks for no secret" {
  credentials
  "$SCRIPT" up
  "$SCRIPT" stop
  : >"$STUB_LOG"
  "$SCRIPT" proxy-restart
  [ "$(asked)" = 0 ]
  [ -z "$(containers running)" ]
}

@test "a project cannot set the credentials of the shared proxy" {
  local key
  for key in folder age_file age_identity; do
    write_proj '[proxy.credentials]' "$key = \"x\""
    refused "$key in [proxy.credentials] of $PROJFILE cannot change the shared proxy" \
      "set mode = \"dedicated\" in [proxy] of $PROJFILE, or move $key to $CONF"
    for cmd in start 'cred list'; do
      run --separate-stderr "$SCRIPT" $cmd
      assert_error_hint "$key in [proxy.credentials] of $PROJFILE cannot change the shared proxy" \
        "set mode = \"dedicated\" in [proxy] of $PROJFILE, or move $key to $CONF"
    done
  done
}

@test "a project with its own proxy never gets the credentials of the user by itself" {
  credentials
  # also not when the user file names them, which is for the shared proxy
  write_conf '[proxy.credentials]' "folder = \"$USERDIR/credentials.enabled\"" "age_file = \"$USERDIR/credentials.age\""
  write_proj '[proxy]' 'mode = "dedicated"'
  "$SCRIPT" up
  [ "$(asked)" = 0 ]
  run ! grep -q type=volume "$STUB_LOG.ctr/c/demo.proxy/args"
  run -0 "$SCRIPT" config show
  grep -Eq "^proxy\.credentials\.age_file +$LOCAL/credentials\.age " <<<"$output"
  # its own ones
  run -0 "$SCRIPT" cred enable --yes b
  [ "$output" = $'b Enabled for this project' ] || [[ $output == 'b Enabled for this project'* ]]
  seal own "$LOCAL"
  "$SCRIPT" up
  [ "$(cat "$STUB_LOG.ctr/vol.demo.proxy.credentials/files/credentials")" = $'b.example.org Authorization: Bearer two\nend' ]
  [ ! -e "$USERDIR/credentials.enabled/b.toml" ]
  # and those of the user when it names them
  write_proj '[proxy]' 'mode = "dedicated"' '[proxy.credentials]' \
    "folder = \"$USERDIR/credentials.enabled\"" "age_file = \"$USERDIR/credentials.age\""
  "$SCRIPT" up
  [ "$(cat "$STUB_LOG.ctr/vol.demo.proxy.credentials/files/credentials")" = $'a.example.org Authorization: Bearer one\nend' ]
}

@test "start gives no credential to the proxy of the other mode" {
  credentials
  "$SCRIPT" up
  "$SCRIPT" stop
  write_proj '[proxy]' 'mode = "dedicated"'
  mkdir -p sbx-local/credentials
  ln -s "$USERDIR/credentials.available/a.toml" sbx-local/credentials/
  seal own "$LOCAL"
  run --separate-stderr "$SCRIPT" start
  assert_error_hint '[proxy] mode has changed since the containers were made' "run 'sbxctr up'"
  "$SCRIPT" up
  "$SCRIPT" stop
  write_proj
  run --separate-stderr "$SCRIPT" start
  assert_error_hint '[proxy] mode has changed since the containers were made' "run 'sbxctr up'"
}

# --- the open proxy (AD-112) ---

OPEN='the shared proxy is open: the agents of all projects reach all public hosts'

shared_open() { sed -n 's/^--label=sbxctr\.open=//p' "$STUB_LOG.ctr/c/$SHARED/args"; }

@test "AD-112 an open shared proxy stays open for the up of another project, and up warns" {
  "$SCRIPT" up
  "$SCRIPT" proxy-restart --allow-all-hosts
  second
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  warned "$OPEN" "to close it, run 'sbxctr proxy-restart'"
  log_lacks "create --name=$SHARED.new"
  # also when it keeps its old settings
  write_conf '[proxy]' 'allowed_hosts = ["a.org"]'
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'still uses its old settings'* ]]
  warned "$OPEN" "to close it, run 'sbxctr proxy-restart'"
  "$SCRIPT" proxy-restart
  [ -z "$(shared_open)" ]
  # the setting is gone, and the proxy has to wait for it
  write_conf '[proxy]' 'allow_all_hosts = true'
  "$SCRIPT" proxy-restart
  [ "$(shared_open)" = always ]
  write_conf '[proxy]'
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'still uses its old settings'* ]]
  warned "$OPEN" "to close it, run 'sbxctr proxy-restart'"
}

@test "AD-112 cred disable leaves the proxy open" {
  both
  "$SCRIPT" proxy-restart --allow-all-hosts
  run -0 --separate-stderr "$SCRIPT" cred disable --yes a
  warned "$OPEN" "to close it, run 'sbxctr proxy-restart'"
  [ "$(shared_open)" = until-stop ]
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
}

@test "AD-112 cred disable works whatever the open mode says, and never opens the proxy" {
  both
  # no agent runs any more, but the proxy does
  "$SCRIPT" proxy-restart --allow-all-hosts
  rm "$STUB_LOG.ctr"/c/{demo,shop}.agent/running
  "$SCRIPT" cred disable --yes a
  [ -z "$(containers running)" ]
  # an own file is no reason to keep the login
  "$SCRIPT" cred enable --yes a
  "$SCRIPT" up
  "$SCRIPT" proxy-restart --allow-all-hosts
  printf '%s\n' 'acl a dstdomain "/config/allowed-hosts"' 'acl b dstdomain "/config/credential-hosts"' >"$USERDIR/my.conf"
  write_conf '[proxy]' 'squid_file = "my.conf"'
  "$SCRIPT" cred disable --yes a
  [ -z "$(shared_open)" ]
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
  # an old image that cannot open stays closed
  rm "$CONF"
  "$SCRIPT" cred enable --yes a
  "$SCRIPT" proxy-restart
  write_conf '[proxy]' 'allow_all_hosts = true'
  STUB_NO_MODE=1 "$SCRIPT" cred disable --yes a
  [ -z "$(shared_open)" ]
  [ "$(given)" = $'b.example.org Authorization: Bearer two\nend' ]
}

@test "AD-112 the open mode ends with the last agent, and a stopped proxy is made new" {
  "$SCRIPT" up
  "$SCRIPT" proxy-restart --allow-all-hosts
  "$SCRIPT" stop
  # nothing keeps the proxy running
  : >"$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" proxy-restart --allow-all-hosts
  assert_error_hint 'no agent uses the shared proxy, so it would stop at once, and not stay open' "run 'sbxctr up' first"
  no_change
  run -1 "$SCRIPT" start
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr != *'is open'* ]]
  [ -z "$(shared_open)" ]
  # a proxy that ended while an agent of another project runs
  "$SCRIPT" proxy-restart --allow-all-hosts
  rm "$STUB_LOG.ctr/c/$SHARED/running"
  second
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr != *'is open'* && $stderr != *'old settings'* ]] || { echo "$stderr" >&2; return 1; }
  [ -z "$(shared_open)" ]
  [ "$(containers running)" = "demo.agent $SHARED shop.agent" ]
}

@test "AD-112 an up that waited for the lock sees that the proxy was closed meanwhile" {
  local closed
  "$SCRIPT" up
  closed=$(<"$STUB_LOG.ctr/c/$SHARED/label.sbxctr.config")
  "$SCRIPT" proxy-restart --allow-all-hosts
  second
  hold_lock
  : >"$STUB_LOG"
  "$SCRIPT" up >"$TMP/out" 2>&1 9<&- &
  local up=$! i
  for ((i = 0; i < 100; i++)); do ! grep -q '^sleep\|^podman network inspect shop.agent' "$STUB_LOG" || break; command -p sleep 0.05; done
  command -p sleep 0.5
  # as the other command leaves it
  : >"$STUB_LOG.ctr/c/$SHARED/label.sbxctr.open"
  printf %s "$closed" >"$STUB_LOG.ctr/c/$SHARED/label.sbxctr.config"
  exec 9<&-
  wait "$up" || { cat "$TMP/out" >&2; return 1; }
  run ! grep 'is open\|old settings' "$TMP/out"
  log_lacks "create --name=$SHARED.new"
}
