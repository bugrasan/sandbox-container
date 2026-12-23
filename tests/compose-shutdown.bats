#!/usr/bin/env bats
# Shutdown behavior of the proxy and agent services in sbx-base/compose.yaml:
# init: true, TERM forwarding to the background children, waiting for them,
# fail-fast when a child exits, and the optional broker bridge; the service
# command scripts run for real against fake squid and socat; no container
# engine needed, so live-engine behavior (exit code, stop duration) still
# needs a Podman run
# shellcheck disable=SC2154,SC2030,SC2031

bats_require_minimum_version 1.5.0

COMPOSE=$BATS_TEST_DIRNAME/../sbx-base/compose.yaml

# Prints the YAML block of service $1 (from "  name:" to the next service)
service_block() {
  awk -v s="  $1:" '
    $0 == s { on = 1; next }
    on && /^  [a-z-]+:$/ { exit }
    on && /^[a-z]/ { exit }
    on { print }' "$COMPOSE"
}

# Prints the bash -c script of service $1, de-indented, with Compose's $$
# escape resolved
service_script() {
  service_block "$1" | awk '
    /^      - \|$/ { on = 1; next }
    on && /^    [a-z]/ { exit }
    on { sub(/^        /, ""); gsub(/\$\$/, "$"); print }'
}

setup() {
  PIDS=$BATS_TEST_TMPDIR/pids
  FAKEBIN=$BATS_TEST_TMPDIR/bin
  BROKER_DIR=$BATS_TEST_TMPDIR/egress-broker
  mkdir -p "$PIDS" "$FAKEBIN"
  # Fake squid/socat: record the PID, note TERM, optionally linger (an active
  # connection), exit when a die-<name> flag file appears
  for n in squid socat; do
    cat >"$FAKEBIN/$n" <<'FAKE'
#!/usr/bin/env bash
n=${0##*/}
echo $$ >"$PIDS/$n.$$.pid"
# like socat's fork: a connection handler in the same process group
if [ -n "${FAKE_HANDLER:-}" ] && [ "$n" = socat ]; then
  sleep 30 &
  echo $! >"$PIDS/handler.$$.hpid"
fi
d=FAKE_TERM_DELAY_$n
trap 'echo term >"$PIDS/$n.$$.term"; sleep "${!d:-${FAKE_TERM_DELAY:-0}}"; exit 0' TERM
while [ ! -e "$PIDS/die-$n" ]; do sleep 0.05; done
exit 3
FAKE
    chmod +x "$FAKEBIN/$n"
  done
  export PIDS PATH=$FAKEBIN:$PATH
}

# Never leave fakes behind, even when a test fails
teardown() {
  local f
  [ -z "${SVC:-}" ] || kill -KILL "$SVC" 2>/dev/null || true
  for f in "$PIDS"/*.pid "$PIDS"/*.hpid; do
    [ -e "$f" ] || continue
    kill -KILL "$(cat "$f")" 2>/dev/null || true
  done
}

# Starts service $1 in the background as $SVC; the broker path is redirected
# into the test dir
start_service() {
  service_script "$1" | sed "s#/run/egress-broker#$BROKER_DIR#g" \
    >"$BATS_TEST_TMPDIR/$1.sh"
  [ -s "$BATS_TEST_TMPDIR/$1.sh" ]
  bash "$BATS_TEST_TMPDIR/$1.sh" >/dev/null 2>&1 3>&- &
  SVC=$!
  # wait until every expected child has started
  local want=$2
  for _ in $(seq 100); do
    [ "$(find "$PIDS" -name '*.pid' | wc -l)" -ge "$want" ] && return 0
    sleep 0.05
  done
  echo "children did not start" >&2
  return 1
}

# Waits up to 5 s for $SVC to exit; sets $rc
wait_exit() {
  for _ in $(seq 100); do
    kill -0 "$SVC" 2>/dev/null || { wait "$SVC" && rc=0 || rc=$?; return 0; }
    sleep 0.05
  done
  echo "service still running" >&2
  kill -KILL "$SVC"
  return 1
}

# Every recorded child is gone
children_gone() {
  local f
  for f in "$PIDS"/*.pid "$PIDS"/*.hpid; do
    [ -e "$f" ] || continue
    ! kill -0 "$(cat "$f")" 2>/dev/null || { echo "alive: $f" >&2; return 1; }
  done
}

# Every recorded child saw TERM
children_termed() {
  local f
  for f in "$PIDS"/*.pid; do
    [ -e "${f%.pid}.term" ] || { echo "no TERM: $f" >&2; return 1; }
  done
}

@test "proxy and agent set init: true" {
  service_block proxy | grep -qx '    init: true'
  service_block agent | grep -qx '    init: true'
}

@test "proxy grace period exceeds the base squid.conf's 15 s shutdown_lifetime" {
  l=$(sed -n 's/^shutdown_lifetime \([0-9]*\) seconds$/\1/p' "$BATS_TEST_DIRNAME/../sbx-base/squid.conf")
  [ "$l" -eq 15 ]
  g=$(service_block proxy | sed -n 's/^    stop_grace_period: \([0-9]*\)s$/\1/p')
  [ "${g:-0}" -gt "$l" ]
}

@test "proxy: TERM reaches squid and socat, all children end, exit 0" {
  start_service proxy 2
  kill -TERM "$SVC"
  wait_exit
  [ "$rc" -eq 0 ]
  children_termed
  children_gone
}

@test "proxy with broker bridge: all three children get TERM" {
  mkdir -p "$BROKER_DIR"
  start_service proxy 3
  kill -TERM "$SVC"
  wait_exit
  [ "$rc" -eq 0 ]
  [ "$(find "$PIDS" -name '*.term' | wc -l)" -eq 3 ]
  children_gone
}

@test "proxy without broker dir starts only two children" {
  start_service proxy 2
  [ "$(find "$PIDS" -name '*.pid' | wc -l)" -eq 2 ]
  kill -TERM "$SVC"
  wait_exit
}

@test "proxy: waits for a lingering child instead of exiting early" {
  export FAKE_TERM_DELAY=1
  start_service proxy 2
  kill -TERM "$SVC"
  sleep 0.4
  kill -0 "$SVC"
  wait_exit
  [ "$rc" -eq 0 ]
  children_gone
}

@test "proxy: connection handlers of the bridges end with the service" {
  export FAKE_HANDLER=1
  mkdir -p "$BROKER_DIR"
  start_service proxy 3
  kill -TERM "$SVC"
  wait_exit
  [ "$rc" -eq 0 ]
  [ "$(find "$PIDS" -name '*.hpid' | wc -l)" -eq 2 ]
  children_gone
}

@test "proxy: bridges keep running while squid drains, then end" {
  export FAKE_TERM_DELAY_squid=1
  start_service proxy 2
  kill -TERM "$SVC"
  sleep 0.4
  [ -n "$(find "$PIDS" -name 'squid.*.term')" ]
  [ -z "$(find "$PIDS" -name 'socat.*.term')" ]
  wait_exit
  [ "$rc" -eq 0 ]
  children_termed
  children_gone
}

@test "proxy: squid exit fails fast with 1 and stops the other children" {
  mkdir -p "$BROKER_DIR"
  start_service proxy 3
  : >"$PIDS/die-squid"
  wait_exit
  [ "$rc" -eq 1 ]
  children_gone
}

@test "proxy: a bridge exit fails fast with 1 and stops squid" {
  start_service proxy 2
  : >"$PIDS/die-socat"
  wait_exit
  [ "$rc" -eq 1 ]
  children_gone
}

@test "agent: TERM reaches socat, child ends, exit 0" {
  start_service agent 1
  kill -TERM "$SVC"
  wait_exit
  [ "$rc" -eq 0 ]
  children_termed
  children_gone
}

@test "agent: connection handlers end with the service" {
  export FAKE_HANDLER=1
  start_service agent 1
  kill -TERM "$SVC"
  wait_exit
  [ "$rc" -eq 0 ]
  [ "$(find "$PIDS" -name '*.hpid' | wc -l)" -eq 1 ]
  children_gone
}

@test "agent: socat exit fails fast with 1" {
  start_service agent 1
  : >"$PIDS/die-socat"
  wait_exit
  [ "$rc" -eq 1 ]
}
