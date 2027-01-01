#!/usr/bin/env bats
# Tests of the key isolation (AD-106), with stubbed container tools: the runtime of
# each container, its proof, and what differs in gVisor. tests/live/isolation.bats
# uses real containers
# shellcheck disable=SC2030,SC2031,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

SHARED=sbxctr.shared.proxy
FLAGS='--runtime-flag=ignore-cgroups --runtime-flag=overlay2=none'

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  unset SBXCTR_PROXY_MODE
  cd "$DEMO" || return 1
  export SBXCTR_ROOT=$TMP/root
  proof /usr/local/bin/gvisor-bin/gvisor_sentry
}

teardown() {
  teardown_fixture
}

# The program of the main process of each container
proof() {
  mkdir -p "$SBXCTR_ROOT/proc/4242"
  ln -sfn "$1" "$SBXCTR_ROOT/proc/4242/exe"
}

# Agent and shared proxy in gVisor
both() { write_conf '[agent]' 'isolation = "gvisor"' '[proxy]' 'isolation = "gvisor"'; }

second() {
  cp -a "$DEMO" "$TMP/shop"
  cd "$TMP/shop" || return 1
  sed -i 's/^name = .*/name = "shop"/' sbxctr.toml
}

args() { cat "$STUB_LOG.ctr/c/$1/args"; }
runtime() { cat "$STUB_LOG.ctr/c/$1/runtime"; }
running() { [ -e "$STUB_LOG.ctr/c/$1/running" ]; }

@test "a container is the default, without any option for a runtime" {
  "$SCRIPT" up
  run ! grep -e --runtime "$STUB_LOG"
  args demo.agent | grep -qx -- --restart=unless-stopped
}

@test "agent and proxy choose their isolation on their own" {
  write_proj '[agent]' 'isolation = "gvisor"'
  "$SCRIPT" up
  [ "$(runtime demo.agent) $(runtime "$SHARED")" = 'runsc crun' ]
  log_has 'podman --runtime=runsc create --name=demo.agent.new '
  log_has "podman $FLAGS start demo.agent\$"
  # Podman lacks the flags for a restart
  args demo.agent | grep -qx -- --restart=no
  "$SCRIPT" down
  write_proj
  write_conf '[proxy]' 'isolation = "gvisor"'
  "$SCRIPT" up
  [ "$(runtime demo.agent) $(runtime "$SHARED")" = 'crun runsc' ]
}

@test "start and config ca --replace pass the flags too" {
  both
  "$SCRIPT" up
  "$SCRIPT" stop
  : >"$STUB_LOG"
  "$SCRIPT" start
  log_has "podman $FLAGS start $SHARED\$"
  log_has "podman $FLAGS start demo.agent\$"
  "$SCRIPT" config ca --replace
  log_has "podman $FLAGS restart $SHARED\$"
}

@test "another value stops the command, and is never a container" {
  local value cmd
  for value in gVisor runsc ''; do
    write_proj '[agent]' "isolation = \"$value\""
    [ -n "$value" ] || { "$SCRIPT" config validate; continue; }
    run -1 "$SCRIPT" config validate
    [[ $output == *"Error [agent] isolation is '$value'"* ]]
    for cmd in up start proxy-restart; do
      : >"$STUB_LOG"
      run -1 --separate-stderr "$SCRIPT" "$cmd"
      assert_error_hint "[agent] isolation is '$value'" 'use "container", "gvisor", or "microvm"'
      no_change
    done
  done
  write_proj '[agent]' 'isolation = ["gvisor"]'
  run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"error: isolation for [agent] in $PROJFILE cannot be used"* ]]
  no_change
}

@test "a project cannot change the isolation of the shared proxy" {
  write_proj '[proxy]' 'isolation = "container"'
  run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"isolation in [proxy] of $PROJFILE cannot change the shared proxy"* ]]
  no_change
}

@test "without runsc, up and start stop before any change, and doctor names it" {
  both
  "$SCRIPT" up
  "$SCRIPT" stop
  export STUB_NO_RUNTIME=runsc
  local cmd
  for cmd in up start; do
    : >"$STUB_LOG"
    run -1 --separate-stderr "$SCRIPT" "$cmd"
    [[ $stderr == *'error: runsc, which isolation = "gvisor" needs, cannot be used: podman does not find it'* ]]
    no_change
  done
  run "$SCRIPT" doctor
  [[ $output == *'runsc Missing needed for isolation = "gvisor"; podman does not find it'* ]] || { echo "$output" >&2; return 1; }
  unset STUB_NO_RUNTIME
  run "$SCRIPT" doctor
  [[ $output == *'runsc OK release-20261230.0'* ]] || { echo "$output" >&2; return 1; }
  # not asked for
  write_conf
  run "$SCRIPT" doctor
  [[ $output != *runsc* ]]
}

@test "on macOS, gVisor is an error" {
  both
  STUB_UNAME=Darwin run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'[agent] isolation = "gvisor" works on Linux only'* ]] || { echo "$stderr" >&2; return 1; }
  no_change
}

@test "a container that Podman made with another runtime never starts" {
  write_proj '[agent]' 'isolation = "gvisor"'
  STUB_RUNTIME=crun run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"podman made demo.agent without the settings of the sandbox: its runtime is 'crun'; it is removed"* ]] || { echo "$stderr" >&2; return 1; }
  [ ! -e "$STUB_LOG.ctr/c/demo.agent" ]
  log_lacks 'start demo.agent'
}

@test "a container without the process of gVisor is stopped after its start" {
  write_proj '[agent]' 'isolation = "gvisor"'
  proof /run/podman-init
  run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'error: demo.agent does not run in gvisor; it is stopped'* ]] || { echo "$stderr" >&2; return 1; }
  run ! running demo.agent
  # no message says that it is stopped when it is not
  STUB_FAIL=stop run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'error: demo.agent runs without a proof of its isolation, and cannot be stopped: stub: stop failed'* ]] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"hint: end it with 'podman rm --force demo.agent'"* ]]
  rm "$STUB_LOG.ctr/c/demo.agent/running"
  # one that ended at once is no wrong runtime
  STUB_PID=0 run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'error: demo.agent ended right after its start'* ]]
}

@test "a container that was not proven after its start is proven by the next up" {
  write_proj '[agent]' 'isolation = "gvisor"'
  "$SCRIPT" up
  proof /run/podman-init
  run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'error: demo.agent does not run in gvisor; it is stopped'* ]] || { echo "$stderr" >&2; return 1; }
  run ! running demo.agent
}

@test "Squid checks the files of a proxy in gVisor in gVisor too" {
  both
  "$SCRIPT" up
  log_has "podman --runtime=runsc $FLAGS run --rm --network=none .* squid -k parse"
}

@test "a changed isolation makes new containers, and start refuses the old ones" {
  "$SCRIPT" up
  "$SCRIPT" stop
  write_proj '[agent]' 'isolation = "gvisor"'
  run -1 --separate-stderr "$SCRIPT" start
  assert_error_hint '[agent] isolation has changed since demo.agent was made' "run 'sbxctr.sh up'"
  run ! running demo.agent
  "$SCRIPT" up
  [ "$(runtime demo.agent)" = runsc ]
}

# --- the shared proxy in gVisor joins a network only at its start ---

@test "a new agent makes the proxy new, and never connects it while it runs" {
  both
  "$SCRIPT" up
  "$SCRIPT" stop
  second
  : >"$STUB_LOG"
  # nobody is interrupted
  run -0 --separate-stderr "$SCRIPT" up
  [ -z "$stderr" ]
  log_lacks 'network connect'
  args "$SHARED" | grep -q '^--network=demo.agent:ip=10.89.0.2'
  args "$SHARED" | grep -q '^--network=shop.agent:ip=10.89.2.2'
  running "$SHARED"
  # it has the network now, also after a stop
  : >"$STUB_LOG"
  "$SCRIPT" stop
  "$SCRIPT" start
  "$SCRIPT" up
  log_lacks 'podman .*create --name'
}

@test "while another agent runs, up stops before any change, unless it may restart the proxy" {
  both
  "$SCRIPT" up
  second
  : >"$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" up
  assert_error_hint 'the shared proxy must be made new, as it runs in gVisor and cannot join the network of a new agent; this would interrupt agents of other projects: demo' \
    "run 'sbxctr.sh up --allow-proxy-restart' when that is fine, or set mode = \"dedicated\" in [proxy]"
  no_change
  up_answer n || [ "$status" -eq 1 ]
  [[ $output == *'must be made new, as it runs in gVisor'*'Do it now? [y/N]'*'error:'* ]] || { echo "$output" >&2; return 1; }
  no_change

  run -0 "$SCRIPT" up --allow-proxy-restart
  [[ $output == *'agents'*'Interrupted'*'demo'* ]]
  log_has "podman --runtime=runsc create --name=$SHARED.new "
  log_lacks 'network connect'
  log_lacks 'stop demo.agent'
  running shop.agent
  # the next up has nothing to ask
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  [ -z "$stderr" ]
  no_change
}

@test "the permission also counts for an agent that started after the question" {
  both
  "$SCRIPT" up
  second
  # the first agent starts while this command waits for the lock
  rm "$STUB_LOG.ctr/c/demo.agent/running"
  hold_lock
  : >"$STUB_LOG"
  "$SCRIPT" up --allow-proxy-restart >"$TMP/out" 2>&1 9<&- &
  local up=$! i
  for ((i = 0; i < 100; i++)); do ! grep -q '^sleep\|^podman network inspect shop.agent' "$STUB_LOG" || break; command -p sleep 0.05; done
  command -p sleep 0.5
  : >"$STUB_LOG.ctr/c/demo.agent/running"
  exec 9<&-
  wait "$up" || { cat "$TMP/out" >&2; return 1; }
  grep -q 'Interrupted.*demo' "$TMP/out"
  running shop.agent
}

@test "update --rebuild asks before it takes the sandbox down" {
  both
  "$SCRIPT" up
  second
  "$SCRIPT" up --allow-proxy-restart
  : >"$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" update --images --rebuild --yes
  [[ $stderr == *'error: the shared proxy must be made new'*': demo'* ]] || { echo "$stderr" >&2; return 1; }
  no_change
  # a missing runtime is found before, too
  STUB_NO_RUNTIME=runsc run -1 --separate-stderr "$SCRIPT" update --images --rebuild --yes
  [[ $stderr == *'runsc, which isolation'*'podman does not find it'* ]] || { echo "$stderr" >&2; return 1; }
  no_change
}

@test "another isolation of the shared proxy does not wait behind a warning" {
  "$SCRIPT" up
  second
  "$SCRIPT" up
  both
  : >"$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'error: the shared proxy must be made new, as it has another isolation than the settings;'*': demo'* ]] || { echo "$stderr" >&2; return 1; }
  no_change
}

@test "a project can change from its own proxy to the shared one in gVisor" {
  both
  write_proj '[proxy]' 'mode = "dedicated"'
  "$SCRIPT" up
  [ "$(runtime demo.proxy)" = runsc ]
  write_proj
  : >"$STUB_LOG"
  "$SCRIPT" up
  # the address is free before the shared proxy starts, and others do not wait for it
  assert_order '^podman rm .*demo.proxy$' "create --name=$SHARED.new" "start $SHARED\$"
  log_lacks 'network connect'
  running "$SHARED"
}

# --- what Podman cannot do with gVisor ---

@test "the variables of credentials are set when the agent is made" {
  local dir=$XDG_CONFIG_HOME/sbxctr
  mkdir -p "$dir/credentials.enabled"
  def() { printf 'format = 1\n[env]\nX_TOKEN = "%s"\n[inject]\nhosts = ["a.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' "$1" >"$dir/credentials.enabled/x.toml"; }
  def one
  printf '%s\n' 'sealed for passphrase' '[x]' 'secret = "s"' >"$dir/credentials.age"
  both
  "$SCRIPT" up
  args demo.agent | grep -qx -- --env=X_TOKEN=one
  log_lacks 'podman update'
  : >"$STUB_LOG"
  "$SCRIPT" up
  no_change
  def two
  run -1 --separate-stderr "$SCRIPT" cred provision
  [[ $stderr == *'the variables of demo.agent are not those of the enabled credentials, and cannot change with isolation = "gvisor"'* ]] || { echo "$stderr" >&2; return 1; }
  "$SCRIPT" up
  args demo.agent | grep -qx -- --env=X_TOKEN=two
  log_lacks 'podman update'
}

@test "keep needs a stopped agent, and names the log for a proxy" {
  both
  "$SCRIPT" up
  run -1 --separate-stderr "$SCRIPT" keep f
  assert_error_hint 'podman cannot copy files out of demo.agent while it runs, as it is in gVisor' \
    "run 'sbxctr.sh stop', then the same command, then 'sbxctr.sh start'"
  run -1 --separate-stderr "$SCRIPT" keep /tmp/f
  [[ $stderr == *'a stop can delete files in /tmp; copy them to /workspaces first'* ]]
  run -1 --separate-stderr "$SCRIPT" keep --service proxy /tmp/log
  assert_error_hint "podman cannot copy files out of $SHARED while it runs, as it is in gVisor" \
    "see 'podman logs $SHARED'; its files in /tmp are gone after a stop"
  log_lacks 'podman cp'
}
