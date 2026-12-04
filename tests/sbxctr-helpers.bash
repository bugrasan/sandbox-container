# Fixture and assertion helpers for the sbxctr*.bats files (plain bats, no
# bats-assert); $output, $stderr, and $status are set by bats `run`
# shellcheck shell=bash disable=SC2034,SC2154

# Builds the per-file template $BATS_FILE_TMPDIR/fixture: sbx/ (a copy of this
# sandbox folder), stubs/, and repos/ (project.git, sandbox.git); each test
# copies it; call it from setup_file
fixture_template() {
  local tpl=$BATS_FILE_TMPDIR/fixture wip=$BATS_FILE_TMPDIR/fixture.wip
  mkdir -p "$wip/sbx" "$wip/stubs" "$wip/repos"
  # local/ as in a fresh clone: only .gitkeep; /.git exists when this folder
  # is the root of the sandbox-container repo and must not be copied
  rsync -a --exclude=/.git --include=/local/.gitkeep --exclude='/local/*' \
    "$BATS_TEST_DIRNAME/../" "$wip/sbx/"
  write_stubs "$wip/stubs"
  # HOME and XDG_CONFIG_HOME hide the user's git config, as in the tests
  HOME=$BATS_FILE_TMPDIR XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/xdg \
    make_repo "$wip/repos/project.git"
  HOME=$BATS_FILE_TMPDIR XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/xdg \
    make_repo "$wip/repos/sandbox.git" "$wip/sbx"
  mv "$wip" "$tpl"
}

# Copies $BATS_FILE_TMPDIR/fixture to $TMP/_demo/sandbox with local/ seeded
# from templates/ and the sbxctr.toml marker in $TMP/_demo; stubs
# docker-compose, systemctl, and podman; HOME and XDG_* point into the test's
# temp dir; the test starts in the project's sandbox/ folder, where detection
# finds the root
setup_fixture() {
  [ -d "$BATS_FILE_TMPDIR/fixture" ] || {
    echo "setup_fixture: setup_file must call fixture_template" >&2
    return 1
  }
  REAL_COMPOSE=$(command -v docker-compose || true)
  REAL_GIT=$(command -v git)
  TMP=$(readlink -f "$BATS_TEST_TMPDIR")
  export HOME=$TMP/home NO_COLOR=1
  export XDG_CONFIG_HOME=$HOME/.config XDG_DATA_HOME=$HOME/.local/share
  # Block network clones: test URLs must fail fast, never prompt for credentials
  export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
  CONF=$XDG_CONFIG_HOME/sbxctr/config.toml
  mkdir -p "$HOME"
  # install detects the completion shell from SHELL (IM-07); a neutral value
  # keeps tests from writing completion files unless they ask for it
  export SHELL=/bin/sh
  unset COMPOSE_FILE COMPOSE_PROJECT_NAME SBX_NAME SBX_SQUID_CONF \
    SBX_MOUNT_TARGETS SBXI_NAME SBXI_MOUNT_TARGETS SBXCTR_CODE_DIR \
    SBXCTR_SANDBOX_URL SBXCTR_COMPLETE_NAMES SBXCTR_ALIASES SBXCTR_RUNTIME SBXCTR_INSTALL_DIR BASH_COMPLETION_USER_DIR \
    AGENT_UID AGENT_GID DOCKER_HOST PODMAN_RC SQUID_IMAGE STUB_EXEC_OUT \
    STUB_EXEC_RC SBXCTR_BROKER SBXCTR_GH_APPS_TOKEN_REPOS SBXCTR_GH_APPS_TOKEN_PERMS \
    SBXCTR_BROKER_REFRESH SBXCTR_BROKER_MAX_RUNTIME SBXCTR_GIT_AUTHOR \
    SBXCTR_GH_APPS_CLIENT_ID SBXCTR_GH_APPS_INSTALLATION_ID SBXCTR_GH_APPS_KEY_FILE \
    SBXCTR_AGE_IDENTITY SBXCTR_BROKER_KEY_TIMEOUT SBXCTR_GIT_APP_NAME \
    SBXCTR_GIT_APP_EMAIL STUB_UNAME STUB_MACHINE_STATE STUB_MACHINE_SOCK \
    STUB_BROKER_RC STUB_AGE_RC SBXCTR_ROOT STUB_BROKER_RUNNING \
    STUB_BROKER_EXISTS STUB_BROKER_STATE STUB_BROKER_FRESH STUB_BROKER_AFTER_KEY \
    STUB_BROKER_ADVANCE STUB_BROKER_UP_RECREATES STUB_UP_BROKER_RC \
    STUB_PROBE_FAIL STUB_PROXY_HEALTH STUB_AGENT_RUNNING STUB_CHECK_OUT \
    STUB_CHECK_RC STUB_HOLD SBXCTR_BROKER_REVOKE_GRACE SBXI_BROKER_MAX_RUNTIME \
    SBXI_BROKER_REVOKE_GRACE SBXCTR_DOWN_NOW_TIMEOUT STUB_OLD_CONTAINERS

  DEMO=$TMP/_demo
  SBX=$DEMO/sandbox
  mkdir -p "$SBX"
  cp -a "$BATS_FILE_TMPDIR/fixture/sbx/." "$SBX/"
  mkdir "$DEMO/demo" "$DEMO/worktrees" "$DEMO/mounts"
  PROJFILE=$DEMO/sbxctr.toml
  printf '# test marker\n' >"$PROJFILE"
  SCRIPT=$SBX/sbxctr.sh
  LOCAL=$SBX/local
  TEMPLATES=$SBX/templates
  SQUID_FILE=$LOCAL/squid.conf
  MOUNTS_FILE=$LOCAL/compose.mounts.yaml
  seed_local

  export STUB_LOG=$TMP/stub.log XDG_RUNTIME_DIR=$TMP/xdg
  : >"$STUB_LOG"
  mkdir -p "$XDG_RUNTIME_DIR" "$TMP/stubs"
  cp -a "$BATS_FILE_TMPDIR/fixture/stubs/." "$TMP/stubs/"
  export PATH="$TMP/stubs:$PATH"
  cd "$SBX" || return 1
}

# Copies both templates to local/, as 'config policy' does
seed_local() {
  cp "$TEMPLATES/squid.conf" "$SQUID_FILE"
  cp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

# The stubs emulate the broker container as a state machine (CMD-31); the
# state lives in $STUB_LOG.ctr/logical and persists across commands of a test:
#   STUB_BROKER_STATE   initial state: none (default), init, waiting, minting,
#                       serving, stale, or serving-nosock (state file says
#                       serving, socket missing); STUB_BROKER_RUNNING=1 means
#                       serving; set_broker_state changes it mid-test
#   STUB_BROKER_FRESH   state of a started or recreated broker (default waiting)
#   STUB_BROKER_AFTER_KEY  state after a successful key load (default serving)
#   STUB_BROKER_ADVANCE "<state>:<n>[:<next>]" words; the probe after the first
#                       n probes in <state> sees <next> (default: init to
#                       waiting, minting to serving); a state without a word
#                       never advances
#   STUB_BROKER_UP_RECREATES=1  `up ... broker` recreates a running
#                       broker, as compose does after a configuration change
#   STUB_UP_BROKER_RC   `up` that includes the broker fails with this status
#   STUB_BROKER_RC      status of `exec -T broker broker-load-key`
#   STUB_PROBE_FAIL     number of state probes that fail with exit 1, or
#                       "always"; a probe is any other `exec -T broker`
#   STUB_PROXY_HEALTH   words consumed one per proxy health check (starting,
#                       unhealthy, healthy); the last one repeats; default
#                       healthy; checks: `podman healthcheck run|inspect
#                       <name>.proxy` and `docker-compose exec -T proxy ...`
#   STUB_AGENT_RUNNING  0: the agent is not running (ps -q is empty, exec fails)
#   STUB_CHECK_OUT, STUB_CHECK_RC  output and status of
#                       `exec -T agent gh-token-client check ...`
#   STUB_HOLD           words of hold points (up, start, stop, probe, age); the
#                       stub touches $TMP/held and waits for $TMP/release
# A probe runs its command with /tmp/broker, /tmp/key, and /run/broker mapped
# to a fake folder that shows the state, and with a stub broker-health on PATH,
# so any probe made of sh, cat, test, and broker-health works. Waits use sleep
# and `date +%s`, both stubbed with a fake clock ($STUB_LOG.sleep lists the
# sleeps); loops must not use $SECONDS. docker-compose logs its arguments and
# the exported SBXI_G* and SBXI_BROKER* variables; `exec` prints
# $STUB_EXEC_OUT (default: a current Git) and exits $STUB_EXEC_RC; the
# key-load call logs its stdin; age logs its arguments and prints a fake key
# (STUB_AGE_RC); uname prints $STUB_UNAME (default Linux); `podman machine
# inspect` prints $STUB_MACHINE_STATE (default running) or $STUB_MACHINE_SOCK,
# by its --format; brew and sysctl are stubbed on demand by the tests;
# STUB_COMPOSE_GATE=1 makes `up` of the named broker, without --no-deps, wait
# for a healthy proxy like compose does, and the key-load call writes its PID
# to $STUB_LOG.ctr/load.pid; STUB_IGNORE_TERM=1 makes age and the key-load
# call ignore TERM; STUB_STOP_PROBE_AGE=1 logs whether age still ran at `stop`;
# STUB_STOP_RC makes a stop of the broker fail with that code
write_stubs() {
  local real_sleep real_date
  real_sleep=$(command -v sleep)
  real_date=$(command -v date)
  cat >"$1/_stublib.bash" <<STUB
# shellcheck shell=bash
REAL_SLEEP=$real_sleep
REAL_DATE=$real_date
STUB
  cat >>"$1/_stublib.bash" <<'STUB'
ctr=$STUB_LOG.ctr
mkdir -p "$ctr"

ctr_state() {
  if [ ! -f "$ctr/logical" ]; then
    local s=${STUB_BROKER_STATE:-none}
    [ -n "${STUB_BROKER_STATE-}" ] || [ "${STUB_BROKER_RUNNING:-0}" != 1 ] || s=serving
    printf '%s\n' "$s" >"$ctr/logical"
    echo 0 >"$ctr/seen"
  fi
  cat "$ctr/logical"
}

ctr_set() {
  printf '%s\n' "$1" >"$ctr/logical"
  echo 0 >"$ctr/seen"
}

# Blocks while the hold point $1 is named in STUB_HOLD; the signal that
# interrupts a test's command kills this loop
stub_hold() {
  local i
  [[ " ${STUB_HOLD-} " == *" $1 "* ]] || return 0
  echo "$1 $$" >"${STUB_LOG%/*}/held"
  for ((i = 0; i < 600; i++)); do
    [ ! -e "${STUB_LOG%/*}/release" ] || return 0
    "$REAL_SLEEP" 0.05
  done
  echo "stub: hold $1 was never released" >&2
  exit 99
}

# Prints the next word of STUB_PROXY_HEALTH
proxy_health_next() {
  local -a w
  local n=0
  read -ra w <<<"${STUB_PROXY_HEALTH:-healthy}"
  [ ! -f "$ctr/proxy.n" ] || n=$(<"$ctr/proxy.n")
  echo $((n + 1)) >"$ctr/proxy.n"
  ((n < 500)) || { echo "stub: too many proxy checks" >&2; exit 97; }
  echo "${w[n]:-${w[-1]}}"
  echo "proxy-health: ${w[n]:-${w[-1]}}" >>"$STUB_LOG"
}

# Applies the STUB_BROKER_ADVANCE rule "state:n[:next]" of the current state
# once n probes saw it; init and minting advance after one probe by default
ctr_advance() {
  local s seen rule st n next hit=0
  s=$(ctr_state)
  seen=$(<"$ctr/seen")
  for rule in ${STUB_BROKER_ADVANCE-}; do
    IFS=: read -r st n next <<<"$rule"
    [ "$st" = "$s" ] || continue
    hit=1
    if [ -z "$next" ]; then
      case $s in init) next=waiting ;; minting) next=serving ;; *) continue ;; esac
    fi
    if ((seen >= n)); then ctr_set "$next"; fi
  done
  ((hit)) || ((seen < 1)) || case $s in
    init) ctr_set waiting ;;
    minting) ctr_set serving ;;
  esac
}

# Shows the container state as files below $ctr/fs
ctr_materialize() {
  local fs=$ctr/fs
  rm -rf "$fs"
  mkdir -p "$fs/tmp/broker" "$fs/tmp/key" "$fs/run/broker" "$ctr/bin"
  case $1 in
    init | waiting | minting) echo "$1" >"$fs/tmp/broker/state" ;;
    *) echo serving >"$fs/tmp/broker/state" ;;
  esac
  [ "$1" != waiting ] || mkfifo "$fs/tmp/key/key.fifo"
  case $1 in
    serving | stale)
      : >"$fs/tmp/broker/token"
      (cd "$fs/run/broker" && python3 -c 'import socket; socket.socket(socket.AF_UNIX).bind("token.sock")') ;;
  esac
  [ "$1" != stale ] || : >"$fs/health_fail"
  cat >"$ctr/bin/broker-health" <<'EOS'
#!/bin/sh
[ -S "$STUB_CTR_FS/run/broker/token.sock" ] && [ ! -e "$STUB_CTR_FS/health_fail" ]
EOS
  chmod +x "$ctr/bin/broker-health"
}
STUB
  cat >"$1/docker-compose" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
sub=${1-}
log_call() {
  echo "docker-compose $* | COMPOSE_FILE=${COMPOSE_FILE-} SBXI_NAME=${SBXI_NAME-} SBX_NAME=${SBX_NAME-} SBX_SQUID_CONF=${SBX_SQUID_CONF-} AGENT_UID=${AGENT_UID-} AGENT_GID=${AGENT_GID-} DOCKER_HOST=${DOCKER_HOST-} COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME-}" >>"$STUB_LOG"
  echo "$PATH" >"$STUB_LOG.path"
  { echo; env | grep -E '^SBXI_(G|BROKER)'; } >"$STUB_LOG.env"
  echo "$* :: runtime=${SBXI_BROKER_MAX_RUNTIME-unset} grace=${SBXI_BROKER_REVOKE_GRACE-unset} refresh=${SBXI_BROKER_REFRESH-unset}" >>"$STUB_LOG.calls"
}
if [ "$sub" = ps ] && [[ " $* " == *" -q "* ]]; then
  echo "docker-compose $*" >>"$STUB_LOG"
  svc=${*: -1}
  case $svc in
    broker) [ "$(ctr_state)" = none ] || echo id1 ;;
    agent) [ "${STUB_AGENT_RUNNING:-1}" = 0 ] || echo agent1 ;;
    *) echo "$svc-1" ;;
  esac
  exit 0
fi
# Models the depends_on service_healthy wait of compose: 40 checks 2 s apart,
# then the failure
gate_proxy() {
  local i
  for ((i = 0; i < 40; i++)); do
    [ "$(proxy_health_next)" != healthy ] || return 0
    "${BASH_SOURCE[0]%/*}/sleep" 2
  done
  echo 'dependency failed to start: container proxy is unhealthy' >&2
  return 1
}
targets=() force=0
for a in "${@:2}"; do
  case $a in
    --force-recreate) force=1 ;;
    -*) ;;
    *) targets+=("$a") ;;
  esac
done
broker_targeted() {
  ((${#targets[@]} == 0)) || [[ " ${targets[*]} " == *" broker "* ]]
}
fresh=${STUB_BROKER_FRESH:-waiting}
state=$(ctr_state)
case $sub in
  up)
    log_call "$@"
    stub_hold up
    if broker_targeted; then
      if [ "${STUB_COMPOSE_GATE:-0}" = 1 ] && ((${#targets[@]})) && [[ " $* " != *" --no-deps "* ]]; then
        gate_proxy || exit 1
      fi
      [ "${STUB_UP_BROKER_RC:-0}" = 0 ] || {
        echo 'dependency failed to start: container proxy is unhealthy' >&2
        exit "$STUB_UP_BROKER_RC"
      }
      if [ "$state" = none ] || { ((${#targets[@]})) && [ $force = 1 ]; } ||
        { [ "${STUB_BROKER_UP_RECREATES:-0}" = 1 ] && ((${#targets[@]})); }; then
        ctr_set "$fresh"
      fi
    fi
    exit 0 ;;
  start)
    log_call "$@"
    stub_hold start
    if broker_targeted && [ "$state" = none ]; then ctr_set "$fresh"; fi
    exit 0 ;;
  stop | down)
    log_call "$@"
    if [ "${STUB_STOP_RC:-0}" != 0 ] && broker_targeted; then
      echo 'stop failed' >&2
      exit "$STUB_STOP_RC"
    fi
    if [ "${STUB_STOP_PROBE_AGE:-0}" = 1 ] && read -r _ apid <"${STUB_LOG%/*}/held" 2>/dev/null; then
      if kill -0 "$apid" 2>/dev/null; then echo "stop: age running" >>"$STUB_LOG"; else echo "stop: age gone" >>"$STUB_LOG"; fi
    fi
    stub_hold stop
    if broker_targeted; then ctr_set none; fi
    exit 0 ;;
  exec) ;;
  *)
    log_call "$@"
    exit 0 ;;
esac
# exec: skip options, then the service, then the command
shift
while [[ ${1-} == -* ]]; do shift; done
service=${1-}
shift || true
cmd=("$@")
log_call exec -T "$service" "${cmd[@]}"
case $service in
  broker)
    if [ "$state" = none ]; then
      echo 'service "broker" is not running' >&2
      exit 1
    fi
    if [ "${cmd[0]-}" = broker-load-key ]; then
      echo "$$" >"$ctr/load.pid"
      [ "${STUB_IGNORE_TERM:-0}" != 1 ] || trap '' TERM
      key=$(cat)
      echo "key-stdin: $key" >>"$STUB_LOG"
      [ "${STUB_BROKER_RC:-0}" = 0 ] || exit "$STUB_BROKER_RC"
      [ "$state" = waiting ] || { echo 'broker-load-key: no key FIFO' >&2; exit 3; }
      ctr_set "${STUB_BROKER_AFTER_KEY:-serving}"
      exit 0
    fi
    stub_hold probe
    n=0
    [ ! -f "$ctr/probes" ] || n=$(<"$ctr/probes")
    echo $((n + 1)) >"$ctr/probes"
    ((n < 500)) || { echo "stub: too many probes" >&2; exit 97; }
    failed=0
    [ ! -f "$ctr/failed" ] || failed=$(<"$ctr/failed")
    if [ "${STUB_PROBE_FAIL-}" = always ] || ((failed < ${STUB_PROBE_FAIL:-0})); then
      echo $((failed + 1)) >"$ctr/failed"
      echo "broker-probe: error" >>"$STUB_LOG"
      echo 'Error: exec failed' >&2
      exit 1
    fi
    ctr_advance
    state=$(ctr_state)
    if [ "$state" = none ]; then
      echo "broker-probe: none" >>"$STUB_LOG"
      echo 'service "broker" is not running' >&2
      exit 1
    fi
    echo $(($(<"$ctr/seen") + 1)) >"$ctr/seen"
    echo "broker-probe: $state" >>"$STUB_LOG"
    ctr_materialize "$state"
    fs=$ctr/fs
    out=()
    for a in "${cmd[@]}"; do
      for p in /tmp/broker /tmp/key /run/broker; do a=${a//"$p"/"$fs$p"}; done
      out+=("$a")
    done
    ((${#out[@]})) || exit 0
    PATH=$ctr/bin:$PATH STUB_CTR_FS=$fs exec "${out[@]}" ;;
  proxy)
    word=$(proxy_health_next)
    [ "$word" = healthy ]
    exit ;;
  agent)
    if [ "${STUB_AGENT_RUNNING:-1}" = 0 ]; then
      echo 'service "agent" is not running' >&2
      exit 1
    fi
    if [[ " ${cmd[*]} " == *" gh-token-client check "* ]]; then
      printf '%s\n' "${STUB_CHECK_OUT-check ok}"
      exit "${STUB_CHECK_RC:-0}"
    fi ;;
esac
printf '%s\n' "${STUB_EXEC_OUT-git version 2.53.0}"
exit "${STUB_EXEC_RC:-0}"
STUB
  cat >"$1/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"$STUB_LOG"
STUB
  cat >"$1/podman" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
echo "podman $*" >>"$STUB_LOG"
[ "${1-}" != --version ] || { echo "podman version 5.4.0"; exit 0; }
if [ "${1-} ${2-}" = "container exists" ]; then
  name=${3-}
  case "$name" in
    *.socket-owner|*.token-broker) [ "${STUB_OLD_CONTAINERS:-0}" = 1 ] || exit 1 ;;
    *.broker) [ "${STUB_BROKER_EXISTS:-0}" = 1 ] || exit 1 ;;
  esac
fi
if [ "${1-} ${2-}" = "machine inspect" ]; then
  case $* in
    *State*) printf '%s\n' "${STUB_MACHINE_STATE-running}" ;;
    *PodmanSocket*) printf '%s\n' "${STUB_MACHINE_SOCK-/tmp/podman-machine.sock}" ;;
  esac
  exit 0
fi
last=${*: -1}
if [[ $last == *.proxy ]]; then
  case "${1-} ${2-}" in
    "healthcheck run") word=$(proxy_health_next); [ "$word" = healthy ]; exit ;;
    "inspect "* | "container inspect") word=$(proxy_health_next); echo "$word"; exit 0 ;;
  esac
fi
exit "${PODMAN_RC:-0}"
STUB
  cat >"$1/age" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
echo "age $*" >>"$STUB_LOG"
[ "${1-}" != --version ] || { echo v1.2.1; exit 0; }
[ "${STUB_IGNORE_TERM:-0}" != 1 ] || trap '' TERM
stub_hold age
echo FAKE-KEY
exit "${STUB_AGE_RC:-0}"
STUB
  cat >"$1/uname" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_UNAME:-Linux}"
STUB
  # sleep and date +%s share a fake clock, so waits end fast and
  # deterministically
  cat >"$1/sleep" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
echo "$1" >>"$STUB_LOG.sleep"
n=0
[ ! -f "$ctr/clock" ] || n=$(<"$ctr/clock")
awk -v a="$n" -v b="${1%[smhd]}" 'BEGIN { printf "%d\n", a + b + 0.999 }' >"$ctr/clock"
"$REAL_SLEEP" 0.01
STUB
  cat >"$1/date" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
if [ "$*" = +%s ]; then
  n=0
  [ ! -f "$ctr/clock" ] || n=$(<"$ctr/clock")
  [ -f "$ctr/epoch" ] || "$REAL_DATE" +%s >"$ctr/epoch"
  echo $(($(<"$ctr/epoch") + n))
  exit 0
fi
exec "$REAL_DATE" "$@"
STUB
  chmod +x "$1/docker-compose" "$1/systemctl" "$1/podman" "$1/age" "$1/uname" \
    "$1/sleep" "$1/date"
}

# Last docker-compose call in the stub log, except the image Git check (exec)
compose_call() {
  grep '^docker-compose ' "$STUB_LOG" |
    grep -Ev '^docker-compose (exec |ps -q)' | tail -n 1
}

# Value of one exported variable in the last docker-compose call
compose_var() {
  compose_call | sed -n "s/.* $1=\([^ ]*\).*/\1/p"
}

# Compose arguments of the last call, e.g. "up -d"
compose_args() {
  compose_call | sed -n 's/^docker-compose \(.*\) | COMPOSE_FILE=.*/\1/p'
}

no_compose_call() {
  if grep -q '^docker-compose ' "$STUB_LOG"; then
    echo "unexpected compose call: $(grep '^docker-compose ' "$STUB_LOG")" >&2
    return 1
  fi
}

output_has_line() {
  grep -Fxq -- "$1" <<<"$output"
}

# True if $output contains $1 as a whole word (not part of e.g. sh-file)
output_has_word() {
  local re="(^|[^[:alnum:]_.-])$1([^[:alnum:]_.-]|\$)"
  [[ "$output" =~ $re ]]
}

assert_usage() {
  local w
  for w in init pm dk cf; do
    output_has_word "$w" || { echo "usage lacks '$w': $output" >&2; return 1; }
  done
}

# Asserts the usage error of spec-cli ER-01 after `run --separate-stderr`:
# exit 2, empty stdout, and on stderr exactly the line "<PROG>: $1" and the
# line "see '<PROG> help $2'" ($2 may be empty); $3 is PROG (default sbxctr.sh)
assert_usage_error() {
  local prog=${3:-sbxctr.sh} want
  want="$prog: $1"$'\n'"see '$prog help${2:+ $2}'"
  [ "$status" -eq 2 ] || { echo "status $status, stderr: $stderr" >&2; return 1; }
  [ "$stderr" = "$want" ] || {
    printf 'stderr differs\nwant: %s\ngot:  %s\n' "$want" "$stderr" >&2
    return 1
  }
  [ -z "$output" ] || { echo "stdout not empty: $output" >&2; return 1; }
}

# Asserts a runtime error (ER-03) after `run --separate-stderr`: exit 1 and
# exactly one stderr line "<PROG>: $1"; $2 is PROG (default sbxctr.sh)
assert_runtime_error() {
  local want="${2:-sbxctr.sh}: $1"
  [ "$status" -eq 1 ] || { echo "status $status, stderr: $stderr" >&2; return 1; }
  [ "$stderr" = "$want" ] || {
    printf 'stderr differs\nwant: %s\ngot:  %s\n' "$want" "$stderr" >&2
    return 1
  }
}

file_has_line() {
  grep -Fxq -- "$2" "$1"
}

file_lacks() {
  if grep -Fq -- "$2" "$1"; then
    echo "$1 unexpectedly contains: $2" >&2
    return 1
  fi
}

checksum() {
  sha256sum <"$1"
}

# Paths, types, and checksums below folder $1, for "writes nothing" checks
tree_sum() {
  # bats leaves separate-stderr-* files here after run --separate-stderr
  (cd "$1" && find . ! -name 'separate-stderr-*' -printf '%y %p\n' | LC_ALL=C sort &&
    find . -type f ! -name 'separate-stderr-*' -exec sha256sum {} + | LC_ALL=C sort)
}

# Entry line for source $1 and target $2 (default: same as source)
entry() {
  printf '      - "../mounts/%s:/home/vscode/%s"\n' "$1" "${2:-$1}"
}

# Commented entry line, as 'config mounts --update' disables an entry
commented_entry() {
  printf '      # - "../mounts/%s:/home/vscode/%s"\n' "$1" "${2:-$1}"
}

# Version line of templates/compose.mounts.yaml, so test files are current
template_version_line() {
  head -n 1 "$TEMPLATES/compose.mounts.yaml"
}

# Writes local/compose.mounts.yaml with the version line and one entry per
# argument (source = target)
write_mounts_file() {
  local p
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    for p in "$@"; do entry "$p"; done
  } >"$MOUNTS_FILE"
}

# Prints file $1 with the commented entry line of source $2 uncommented
uncommented() {
  awk -v p="# - \"../mounts/$2:" '{
    i = index($0, p)
    if (i && substr($0, 1, i - 1) ~ /^[ ]*$/) $0 = substr($0, 1, i - 1) substr($0, i + 2)
    print
  }' "$1"
}

# Prints the one backup of file $1 made by --force (<file>.bak-<UTC time>)
backup_of() {
  local -a baks
  mapfile -t baks < <(find "${1%/*}" -maxdepth 1 -name "${1##*/}.bak-*")
  [ ${#baks[@]} -eq 1 ] || { echo "backups of $1: ${baks[*]}" >&2; return 1; }
  [[ ${baks[0]} =~ \.bak-[0-9]{8}T[0-9]{6}Z$ ]] || return 1
  echo "${baks[0]}"
}

# Stubs `date -u +%Y%m%dT%H%M%SZ` to print $1; other calls run the real date
stub_date() {
  local real
  real=$(command -v date)
  printf '#!/usr/bin/env bash\n[ "$*" = "-u +%%Y%%m%%dT%%H%%M%%SZ" ] && { echo %q; exit; }\nexec %q "$@"\n' \
    "$1" "$real" >"$TMP/stubs/date"
  chmod +x "$TMP/stubs/date"
}

# Shows a diff and fails unless file $1 equals the text on stdin
assert_file_is() {
  diff -u - "$1" >&2
}

# Bare repo at $1 with the files of folder $2 (default: one README)
make_repo() {
  local bare=$1 src=${2:-} work=$1.work
  git init -q --bare -b main "$bare"
  git init -q -b main "$work"
  if [ -n "$src" ]; then
    rsync -a --exclude=/.git "$src/" "$work/"
  else
    echo x >"$work/README"
  fi
  git -C "$work" add -A
  git -C "$work" -c user.name=t -c user.email=t@t commit -q -m init
  git -C "$work" push -q "$bare" main
}

# Copies the template repos: project.git and sandbox.git, made from the
# fixture copy (its .gitignore keeps only local/.gitkeep); env defaults for init
init_fixture() {
  mkdir -p "$TMP/repos"
  cp -a "$BATS_FILE_TMPDIR/fixture/repos/." "$TMP/repos/"
  REPO=$TMP/repos/project.git
  export SBXCTR_CODE_DIR=$TMP/code SBXCTR_SANDBOX_URL=$TMP/repos/sandbox.git
  PROJ=$SBXCTR_CODE_DIR/_demo
}

# Runs `sbxctr.sh init <args>` from $TMP with stdin from /dev/null
run_init() {
  cd "$TMP" || return 1
  run "$SCRIPT" init "$@" </dev/null
}

# Runs `sbxctr.sh init <args>` from $TMP; stdin is $1, one answer per line
run_init_input() {
  local input=$1
  shift
  cd "$TMP" || return 1
  run bash -c 'printf "%s\n" "$1" | "$2" init "${@:3}"' _ "$input" "$SCRIPT" "$@"
}

# Writes the config file from the lines given as arguments
write_conf() {
  mkdir -p "$(dirname "$CONF")"
  printf '%s\n' "$@" >"$CONF"
}

# Writes the project file from the lines given as arguments
write_proj() {
  printf '%s\n' "$@" >"$PROJFILE"
}

# Fails if the stub log has a line starting with $1
log_lacks() {
  if grep -q "^$1" "$STUB_LOG"; then
    echo "unexpected call: $(grep "^$1" "$STUB_LOG")" >&2
    return 1
  fi
}

# Sets PATH to one folder with links to all commands on PATH except $1, so
# the stub and the host copy of $1 are both hidden. One GNU cp -s per folder;
# -n keeps the first match, as a PATH lookup does
hide_command() {
  local farm=$TMP/path-without-$1 d
  local -a dirs
  mkdir -p "$farm"
  IFS=: read -ra dirs <<<"$PATH"
  for d in "${dirs[@]}"; do cp -sn -- "$d"/* "$farm"/ 2>/dev/null || true; done
  rm -f -- "$farm/$1"
  export PATH=$farm
}

# Runs the shell command string $1 on a pseudo terminal and returns its exit
# status; util-linux script takes -c, BSD script (macOS) takes the command as
# arguments and returns the child status by default; callers skip when
# script is missing, as skip does not work inside run
run_in_tty() {
  if script --version 2>&1 | grep -q util-linux; then
    script -qefc "$1" /dev/null
  else
    script -q /dev/null bash -c "$1"
  fi
}

# Turns the broker on for the fixture: app keys in [container.broker] of the
# user file, broker in [general] of the project file, a key file, a git origin and
# identity in the repo folder, and a squid.conf with the broker listener
broker_fixture() {
  mkdir -p "$HOME/.config/sbxctr"
  printf 'age-encrypted\n' >"$HOME/.config/sbxctr/gh-app.pem.age"
  write_conf '[container.broker]' 'gh_apps_client_id = "Iv1.abc"' \
    'gh_apps_installation_id = "12345"'
  write_proj '[general]' 'broker = "on"'
  git init -q -b main "$DEMO/demo"
  git -C "$DEMO/demo" remote add origin https://github.com/acme/widgets.git
  git -C "$DEMO/demo" config user.name 'Test User'
  git -C "$DEMO/demo" config user.email test@example.com
  add_broker_listener
}

# Adds the PRX-07 line to local/squid.conf
add_broker_listener() {
  printf 'http_port 127.0.0.1:3129 name=broker\n' >>"$SQUID_FILE"
}

# Prints the stub log without the compose environment. load_broker_key runs
# age and broker-load-key as two background processes, so their stub lines
# come in either order; a load-key line right before an age line is swapped
stub_log() {
  sed 's/ | COMPOSE_FILE=.*//' "$STUB_LOG" | awk '
    /^docker-compose exec -T broker broker-load-key$/ { held = $0; next }
    held != "" && /^age / { print; print held; held = ""; next }
    held != "" { print held; held = "" }
    { print }
    END { if (held != "") print held }'
}

# Prints the stub log lines for docker-compose, age, without the Git check
# and without the broker probes, proxy health checks, and ps -q lookups
call_log() {
  stub_log | awk '
    /^docker-compose (exec -T (agent|proxy) |exec -T broker true|ps -q)/ { next }
    /^docker-compose exec -T broker/ && !/broker-load-key/ { next }
    /^(broker-probe|proxy-health): / { next }
    /^podman (healthcheck run|container inspect|inspect) .*\.proxy$/ { next }
    /^podman container exists .*\.(socket-owner|token-broker)$/ { next }
    /^podman (stop|rm)( --time 60)? .*\.(socket-owner|token-broker)$/ { next }
    { print }'
}

# Number of the first line of the stripped stub log that matches the ERE $1,
# at or after line $2 (default 1)
log_line() {
  stub_log |
    awk -v re="$1" -v from="${2:-1}" 'NR >= from && $0 ~ re { print NR; exit }'
}

# Fails unless the EREs match stub log lines in the given order
assert_order() {
  local from=1 n re
  for re in "$@"; do
    n=$(log_line "$re" "$from")
    [ -n "$n" ] || {
      printf 'no line from %s matches: %s\n--- log\n%s\n' "$from" "$re" \
        "$(stub_log)" >&2
      return 1
    }
    from=$((n + 1))
  done
}

# Number of stub log lines that match the ERE $1
log_count() {
  stub_log | grep -Ec -- "$1" || true
}

# The states of the broker probes in order, as one line of words
probe_states() {
  sed -n 's/^broker-probe: //p' "$STUB_LOG" | tr '\n' ' '
}

# The SBXI_NAME of the last compose call
sbxi_name() {
  sed -n 's/.* SBXI_NAME=\([^ ]*\) .*/\1/p' "$STUB_LOG" | tail -n 1
}

# Number of broker state probes the stub answered
probe_count() {
  log_count '^broker-probe: '
}

# Seconds the script slept on the fake clock
sleep_total() {
  awk '{ s += $1 } END { print s + 0 }' "$STUB_LOG.sleep" 2>/dev/null || echo 0
}

# SBXI_BROKER_* values of the last compose call: "runtime grace"
call_env() {
  sed -n 's/.* :: runtime=\([^ ]*\) grace=\([^ ]*\) .*/\1 \2/p' "$STUB_LOG.calls" |
    tail -n 1
}

# Runs the script bounded in real time; a hang shows as status 124
run_sbx() {
  run timeout -k 5 60 "$SCRIPT" "$@"
}

# --- held commands: lock, interrupt, and race tests ---

# Directories below $TMP, without the stub state that changes while running
dirs_now() {
  find "$TMP" -path "$STUB_LOG.ctr" -prune -o -type d -print | LC_ALL=C sort
}

# spawn_session OUT ARGS...: runs the script in the background in its own
# session and process group, with SIGINT at its default (a background shell
# ignores it); sets SPAWN_PID. STUB_HOLD from the caller applies
spawn_session() {
  local out=$1
  shift
  python3 -c '
import os, signal, sys
os.setsid()
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])' "$SCRIPT" "$@" >"$out" 2>&1 3>&- &
  SPAWN_PID=$!
}

# start_held POINT ARGS...: spawns the script with the stub blocked at POINT
# (up, start, stop, probe, age) and returns when the stub is there. HELD_PID,
# HELD_OUT, and HELD_NEW (the new directories) are set
start_held() {
  local point=$1 i
  shift
  rm -f "$TMP/held" "$TMP/release"
  dirs_now >"$TMP/dirs.before"
  HELD_OUT=$TMP/held.out
  STUB_HOLD=$point spawn_session "$HELD_OUT" "$@"
  HELD_PID=$SPAWN_PID
  for ((i = 0; i < 400; i++)); do
    if [ -e "$TMP/held" ]; then
      HELD_NEW=$(comm -13 "$TMP/dirs.before" <(dirs_now))
      return 0
    fi
    kill -0 "$HELD_PID" 2>/dev/null || break
    command -p sleep 0.05
  done
  echo "start_held: '$point' not reached: $(cat "$HELD_OUT")" >&2
  return 1
}

# The lock directory that the held command created: the one new innermost
# directory, or the one new directory named like a lock
held_lock_dir() {
  local d e skip
  local -a top=() named=()
  while read -r d; do
    [ -n "$d" ] || continue
    skip=0
    while read -r e; do
      [[ -z $e || $e != "$d"/* ]] || skip=1
    done <<<"$HELD_NEW"
    ((skip)) || top+=("$d")
  done <<<"$HELD_NEW"
  for d in "${top[@]}"; do
    [[ ${d,,} != *lock* ]] || named+=("$d")
  done
  if ((${#top[@]} == 1)); then
    echo "${top[0]}"
  elif ((${#named[@]} == 1)); then
    echo "${named[0]}"
  else
    echo "held_lock_dir: expected one new lock directory while the command was held; new: '${HELD_NEW}'" >&2
    return 1
  fi
}

# Lets the held stub go on
release_held() {
  : >"$TMP/release"
}

# Waits up to 10 s for the held command; sets HELD_STATUS
wait_held() {
  local i
  for ((i = 0; i < 200; i++)); do
    kill -0 "$HELD_PID" 2>/dev/null || break
    command -p sleep 0.05
  done
  if kill -0 "$HELD_PID" 2>/dev/null; then
    kill -KILL -- "-$HELD_PID" 2>/dev/null || true
    echo "wait_held: the command did not end: $(cat "$HELD_OUT")" >&2
    return 1
  fi
  HELD_STATUS=0
  wait "$HELD_PID" || HELD_STATUS=$?
}

# Sends the signal $1 to the process group of the held command
signal_held() {
  kill "-$1" -- "-$HELD_PID"
}

# For teardown: leaves no held process group behind
cleanup_held() {
  [ -z "${HELD_PID-}" ] || kill -KILL -- "-$HELD_PID" 2>/dev/null || true
  return 0
}
