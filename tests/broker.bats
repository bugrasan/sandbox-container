#!/usr/bin/env bats
# Tests of the broker scripts (spec sections 3, 4, and 7; TST-02, TST-06,
# TST-07) against the mock GitHub API; no container engine needed. Needs
# socat, jq, openssl, python3, and gh (the check runs the real gh against a
# TLS mock). The RSA key and a throwaway test CA are generated once per run.
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0

setup_file() {
  openssl genrsa -out "$BATS_FILE_TMPDIR/key.pem" 2048 2>/dev/null
  openssl rsa -in "$BATS_FILE_TMPDIR/key.pem" -pubout \
    -out "$BATS_FILE_TMPDIR/pub.pem" 2>/dev/null
  openssl genrsa -out "$BATS_FILE_TMPDIR/key2.pem" 2048 2>/dev/null
  # Throwaway CA and a server certificate for 127.0.0.1 (TLS mock)
  local d=$BATS_FILE_TMPDIR
  printf '[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ca\n[dn]\nCN=sbxctr test CA\n[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\n' \
    > "$d/ca.cnf"
  printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' \
    > "$d/srv.ext"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$d/ca.key" \
    -out "$d/ca.pem" -days 2 -config "$d/ca.cnf" 2>/dev/null
  openssl req -new -newkey rsa:2048 -nodes -keyout "$d/srv.key" \
    -out "$d/srv.csr" -subj /CN=127.0.0.1 2>/dev/null
  openssl x509 -req -in "$d/srv.csr" -CA "$d/ca.pem" -CAkey "$d/ca.key" \
    -CAcreateserial -out "$d/srv.pem" -days 2 -extfile "$d/srv.ext" \
    2>/dev/null
}

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  KEY=$BATS_FILE_TMPDIR/key.pem
  LOG=$BATS_TEST_TMPDIR/mock.log
  KEYDIR=$BATS_TEST_TMPDIR/key
  SOCK=$BATS_TEST_TMPDIR/token.sock
  : > "$LOG"
  mkdir -p "$BATS_TEST_TMPDIR/run"
  MOCK_PID=""
  start_mock
  export PATH="$ROOT/images/broker:$PATH"
  export GH_APP_CLIENT_ID=Iv1.test GH_APP_INSTALLATION_ID=42
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
  export BROKER_KEY_DIR="$KEYDIR" BROKER_SOCK="$SOCK" BROKER_EGRESS_SOCK=
  export BROKER_WORKDIR="$BATS_TEST_TMPDIR/broker-work"
  export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
  unset GH_APP_KEY GH_APP_KEY_FIFO GH_APP_KEY_TIMEOUT GH_TOKEN GITHUB_TOKEN
  unset GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST
  unset GH_APP_STATE_FILE GH_APP_WORKDIR BROKER_REVOKE_GRACE
  unset GH_APP_REFRESH_GRACE GH_APP_REFRESH_MIN BROKER_REFRESH
  BG_PIDS=()
}

teardown() {
  local p
  for p in "${BG_PIDS[@]}" "$MOCK_PID"; do
    kill "$p" 2>/dev/null || true
    wait "$p" 2>/dev/null || true
  done
}

# --- helpers ---

# Start the mock GitHub API (again, when one runs); the options go to
# mock-github-api.py. --tls adds the test certificate, serves /api/v3 for
# GH_API like a GitHub Enterprise host, and makes curl and gh trust the CA.
# Exports PORT and GH_API; a mock that does not start fails the test
start_mock() {
  local opts=() scheme=http prefix=""
  if [ "${1:-}" = --tls ]; then
    shift
    opts=(--cert "$BATS_FILE_TMPDIR/srv.pem" --key "$BATS_FILE_TMPDIR/srv.key")
    scheme=https prefix=/api/v3
    export SSL_CERT_FILE="$BATS_FILE_TMPDIR/ca.pem"
    export CURL_CA_BUNDLE="$BATS_FILE_TMPDIR/ca.pem"
  fi
  if [ -n "$MOCK_PID" ]; then
    kill "$MOCK_PID" 2>/dev/null || true
    wait "$MOCK_PID" 2>/dev/null || true
  fi
  rm -f "$BATS_TEST_TMPDIR/port"
  python3 "$ROOT/tests/mock-github-api.py" "${opts[@]}" "$@" 0 "$LOG" \
    "$BATS_TEST_TMPDIR/port" 3>&- &
  MOCK_PID=$!
  local i
  for i in $(seq 500); do
    [ -s "$BATS_TEST_TMPDIR/port" ] && break
    kill -0 "$MOCK_PID" 2>/dev/null || break
    sleep 0.02
  done
  if [ ! -s "$BATS_TEST_TMPDIR/port" ]; then
    echo "mock GitHub API did not start" >&2
    return 1
  fi
  PORT=$(cat "$BATS_TEST_TMPDIR/port")
  export GH_API="$scheme://127.0.0.1:$PORT$prefix"
}

# Mock control endpoint: control <name> [body]
control() {
  curl -fsS --noproxy '*' -X POST -d "${2:-}" "$GH_API/_control/$1" > /dev/null
}

# Wait up to N * 0.1 s for a background process; sets WAIT_RC to its status
wait_exit() { # pid [tries of 0.1 s]
  local i
  for i in $(seq $(( ${2:-100} * 5 ))); do
    if ! kill -0 "$1" 2>/dev/null; then
      WAIT_RC=0
      wait "$1" || WAIT_RC=$?
      return 0
    fi
    sleep 0.02
  done
  echo "process $1 is still running" >&2
  return 1
}

# Environment of a running process, one NAME=value per line: /proc on
# Linux, ps -E on macOS; the test fails when neither source works
process_env() {
  local out
  if [ -r "/proc/$1/environ" ]; then
    out=$(tr '\0' '\n' < "/proc/$1/environ")
  else
    out=$(ps -E -ww -o command= -p "$1" | tr ' ' '\n')
  fi
  [ -n "$out" ] || {
    echo "cannot read the environment of process $1" >&2
    return 1
  }
  printf '%s\n' "$out"
}

# Line number of the first line equal to $1 in the mock log
log_line() {
  grep -n -x -m1 -- "$1" "$LOG" | cut -d: -f1
}

# Unix socket file with no listener
make_socket() {
  python3 -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$1"
}

# Runs a command in a new session and process group; setsid(1) is util-linux
# only, so macOS has none
new_session() {
  python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "$@"
}

# Fails unless the new_session job $1 ends within 10 s; else kills its session.
# The job is a shell whose only child leads the session, so ask ps for the child
ends_in_10s() { # pid
  local n=0 child
  while kill -0 "$1" 2>/dev/null && [ "$n" -lt 500 ]; do
    sleep 0.02
    n=$((n + 1))
  done
  kill -0 "$1" 2>/dev/null || return 0
  child=$(ps -A -o pid= -o ppid= | awk -v p="$1" '$2 == p { print $1; exit }')
  kill -KILL -- "-${child:-$1}"
  echo "run still alive 10 s after its command exited"
  return 1
}

# Make a file N seconds old
age_file() { # file seconds
  python3 -c 'import os,sys,time; t=time.time()-int(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$1" "$2"
}

# The gh shim of images/agent/Dockerfile: it sets GH_REAL and delegates to
# gh-token-client gh; the log records each invocation
install_gh_shim() {
  local real
  real=$(command -v gh)
  SHIM_DIR=$BATS_TEST_TMPDIR/shims
  SHIM_LOG=$BATS_TEST_TMPDIR/shim.log
  export SHIM_LOG
  mkdir -p "$SHIM_DIR"
  printf '#!/bin/sh\necho "$*" >> "$SHIM_LOG"\nGH_REAL=%s exec gh-token-client gh "$@"\n' \
    "$real" > "$SHIM_DIR/gh"
  chmod 755 "$SHIM_DIR/gh"
  : > "$SHIM_LOG"
}

# Run the agent-side check as the agent does: the broker socket, the mock as
# the enterprise host, the gh shim first on PATH and named by GH_SHIM_PATH,
# the test stand-in for /usr/local/bin/gh (GH_REAL is the shim's)
run_check() {
  install_gh_shim
  PATH=$SHIM_DIR:$PATH GH_SHIM_PATH=$SHIM_DIR/gh GH_BROKER_SOCK=$SOCK GH_TOKEN_HOST=127.0.0.1:$PORT \
    GH_CONFIG_DIR=$BATS_TEST_TMPDIR/ghcfg GH_NO_UPDATE_NOTIFIER=1 \
    GH_PROMPT_DISABLED=1 NO_COLOR=1 run gh-token-client check "$@"
}

# Number of gh-app-token processes below the given pid, from one ps listing
# that works on Linux and macOS; fails when the pid is not listed
broker_procs() { # root pid
  ps -A -o pid=,ppid=,command= | awk -v root="$1" '
    { ppid[$1] = $2; if (index($0, "gh-app-token")) match_[$1] = 1 }
    END {
      if (!(root in ppid)) exit 1
      for (p in match_) {
        for (q = p; q != "" && q != root; q = ppid[q]) ;
        if (q == root) n++
      }
      print n + 0
    }'
}

# Highest broker_procs of a few samples
max_procs() { # root pid
  local i n max=0
  for i in 1 2 3 4 5 6 7 8; do
    n=$(broker_procs "$1")
    [ "$n" -le "$max" ] || max=$n
    sleep 0.2
  done
  echo "$max"
}

# Create the key FIFO the way broker-entrypoint does
make_fifo() {
  mkdir -m 0700 -p "$KEYDIR"
  mkfifo -m 0600 "$KEYDIR/key.fifo"
  export GH_APP_KEY_FIFO="$KEYDIR/key.fifo"
}

# Write a key file into the FIFO in the background
feed_key() {
  local file="${1:-$KEY}"
  { cat "$file" > "$KEYDIR/key.fifo"; } 3>&- >/dev/null 2>&1 &
  BG_PIDS+=($!)
}

# Poll every 0.02 s for at most N * 0.1 s
wait_for() { # pattern file [tries of 0.1 s]
  local i
  for i in $(seq $(( ${3:-100} * 5 ))); do
    grep -q -- "$1" "$2" 2>/dev/null && return 0
    sleep 0.02
  done
  echo "timeout waiting for '$1' in $2" >&2
  return 1
}

# Wait until every given file has content
wait_for_files() {
  local i f ok
  for i in $(seq 500); do
    ok=1
    for f in "$@"; do [ -s "$f" ] || ok=0; done
    [ "$ok" = 1 ] && return 0
    sleep 0.02
  done
  return 1
}

wait_for_socket() {
  local i
  for i in $(seq 500); do
    [ -S "$SOCK" ] && return 0
    sleep 0.02
  done
  echo "socket $SOCK did not appear" >&2
  return 1
}

# Start broker-entrypoint in the background with a key on its FIFO
start_broker() {
  BROKER_REPOS=my-repo BROKER_PERMS='{"contents":"read"}' \
    broker-entrypoint > "$BATS_TEST_TMPDIR/broker.out" 2>&1 3>&- &
  BROKER_PID=$!
  BG_PIDS+=("$BROKER_PID")
  local i
  for i in $(seq 500); do
    [ -p "$KEYDIR/key.fifo" ] && break
    sleep 0.02
  done
  feed_key
  wait_for_socket
}

b64url_decode() {
  local s
  s=$(printf '%s' "$1" | tr '_-' '/+')
  while [ $((${#s} % 4)) -ne 0 ]; do s+==; done
  printf '%s' "$s" | openssl base64 -d -A
}

# --- key custody ---

@test "key: mint through the FIFO returns the token and removes the FIFO" {
  make_fifo
  feed_key
  run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 0 ]
  [ "$output" = ghs_1 ]
  [ ! -e "$KEYDIR/key.fifo" ]
  [ ! -e "$KEYDIR" ]
}

@test "key: host mode reads the file named by GH_APP_KEY" {
  GH_APP_KEY=$KEY run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 0 ]
  [ "$output" = ghs_1 ]
}

@test "key: GH_APP_KEY_FIFO wins over GH_APP_KEY" {
  make_fifo
  feed_key
  GH_APP_KEY=/nonexistent run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 0 ]
  [ "$output" = ghs_1 ]
}

@test "key: no key delivered in time exits 3 and sends no request" {
  make_fifo
  GH_APP_KEY_TIMEOUT=1 run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 3 ]
  [ ! -s "$LOG" ]
}

@test "key: invalid key exits 3 and sends no request" {
  make_fifo
  printf 'not a key\n' > "$BATS_TEST_TMPDIR/bad.pem"
  feed_key "$BATS_TEST_TMPDIR/bad.pem"
  run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 3 ]
  [ ! -s "$LOG" ]
}

@test "key: empty key exits 3 and sends no request" {
  make_fifo
  : > "$BATS_TEST_TMPDIR/empty.pem"
  feed_key "$BATS_TEST_TMPDIR/empty.pem"
  run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 3 ]
  [ ! -s "$LOG" ]
}

@test "key: no key source at all exits 3" {
  run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 3 ]
  [ ! -s "$LOG" ]
}

@test "key: missing host-mode key file exits 3" {
  GH_APP_KEY=$BATS_TEST_TMPDIR/none.pem run gh-app-token installations
  [ "$status" -eq 3 ]
  [ ! -s "$LOG" ]
}

@test "jwt: signature verifies with the public key; claims are right" {
  make_fifo
  feed_key
  run gh-app-token installations
  [ "$status" -eq 0 ]
  [ "$output" = $'42\tacme\tselected' ]
  grep -qx 'ISS Iv1.test' "$LOG"
  local jwt h p s
  jwt=$(sed -n 's/^JWT //p' "$LOG" | head -1)
  IFS=. read -r h p s <<< "$jwt"
  b64url_decode "$s" > "$BATS_TEST_TMPDIR/sig.bin"
  printf '%s' "$h.$p" | openssl dgst -sha256 \
    -verify "$BATS_FILE_TMPDIR/pub.pem" \
    -signature "$BATS_TEST_TMPDIR/sig.bin"
  local claims now
  claims=$(b64url_decode "$p")
  now=$(date +%s)
  [ "$(jq -r '.exp - .iat' <<< "$claims")" -eq 600 ]
  [ "$(jq -r '.iat' <<< "$claims")" -le $((now - 55)) ]
  [ "$(jq -r '.exp' <<< "$claims")" -lt $((now + 600)) ]
}

@test "mint: the request body limits repos and permissions" {
  GH_APP_KEY=$KEY run gh-app-token mint a-repo,b.repo '{"contents":"read"}'
  [ "$status" -eq 0 ]
  local body
  body=$(sed -n 's/^BODY //p' "$LOG")
  [ "$(jq -c .repositories <<< "$body")" = '["a-repo","b.repo"]' ]
  [ "$(jq -c .permissions <<< "$body")" = '{"contents":"read"}' ]
}

@test "revoke: sends DELETE with the token" {
  run gh-app-token revoke ghs_x
  [ "$status" -eq 0 ]
  grep -qx 'REVOKE ghs_x' "$LOG"
}

@test "exit codes: an unreachable API gives 1 for mint, revoke, and run" {
  export GH_API=http://127.0.0.1:1 GH_APP_KEY=$KEY
  run gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  run gh-app-token revoke ghs_x
  [ "$status" -eq 1 ]
  run gh-app-token run my-repo '{"contents":"read"}' -- true
  [ "$status" -eq 1 ]
}

@test "usage: prints comments only, no code" {
  run gh-app-token
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" != *"set -euo"* ]]
}

# --- no key at rest, none in the environment ---

@test "run: key is in no file, no environment, and not in the process environment" {
  make_fifo
  feed_key
  local out=$BATS_TEST_TMPDIR/child.out pidf=$BATS_TEST_TMPDIR/child.pid
  GH_APP_KEY_TIMEOUT=10 gh-app-token run my-repo '{"contents":"read"}' -- \
    sh -c 'echo $$ > "$2"; env > "$1"; exec sleep 30' sh "$out" "$pidf" \
    > /dev/null 2>&1 3>&- &
  local pid=$!
  BG_PIDS+=("$pid")
  wait_for MINT "$LOG"
  wait_for 'PATH=' "$out"
  wait_for_files "$pidf"
  local broker_env child_env
  broker_env=$(process_env "$pid")
  child_env=$(process_env "$(cat "$pidf")")
  # controls: both sources really show the environments
  grep -q '^GH_APP_KEY_FIFO=' <<< "$broker_env"
  grep -q '^GH_TOKEN_HOST=' <<< "$child_env"
  # the key and the app variables are absent from the wrapped command
  run ! grep -q 'PRIVATE KEY\|APP_KEY\|GH_APP_' "$out"
  run ! grep -q 'PRIVATE KEY\|APP_KEY\|GH_APP_' <<< "$child_env"
  # and the key from the broker script's own environment
  run ! grep -q 'PRIVATE KEY\|^GH_APP_KEY=' <<< "$broker_env"
  # no file under the test folder (work and key folders) holds the key
  run ! grep -rl 'PRIVATE KEY' "$BATS_TEST_TMPDIR"
  # the FIFO and its folder are gone
  [ ! -e "$KEYDIR" ]
}

@test "run: wrapped command gets the token and loses the app variables" {
  GH_APP_KEY=$KEY run gh-app-token run my-repo '{"contents":"read"}' -- \
    sh -c 'echo "$GH_TOKEN"; env | grep -c "GH_APP_" || true'
  [ "${lines[0]}" = ghs_1 ]
  [ "${lines[1]}" = 0 ]
  grep -qx 'REVOKE ghs_1' "$LOG"
}

# --- input validation ---

@test "input: invalid repos, permissions, or refresh exit 2 before any request" {
  GH_APP_KEY=$KEY
  export GH_APP_KEY
  run gh-app-token run 'bad repo!' '{"contents":"read"}' -- true
  [ "$status" -eq 2 ]
  run gh-app-token run my-repo '[]' -- true
  [ "$status" -eq 2 ]
  run gh-app-token run my-repo '{}' -- true
  [ "$status" -eq 2 ]
  run gh-app-token run --refresh=100 my-repo '{"contents":"read"}' -- true
  [ "$status" -eq 2 ]
  run gh-app-token run --refresh 1800 my-repo '{"contents":"read"}' -- true
  [ "$status" -eq 2 ]
  run gh-app-token mint 'a,,b' '{"contents":"read"}'
  [ "$status" -eq 2 ]
  [ ! -s "$LOG" ]
}

@test "input: invalid input exits 2 even when no key is delivered" {
  make_fifo
  run gh-app-token run 'bad repo!' '{"contents":"read"}' -- true
  [ "$status" -eq 2 ]
  [ -p "$KEYDIR/key.fifo" ]
}

# --- exit codes and signals ---

@test "run: passes the command's exit code through" {
  GH_APP_KEY=$KEY run gh-app-token run my-repo '{"contents":"read"}' -- \
    sh -c 'exit 7'
  [ "$status" -eq 7 ]
  grep -qx 'REVOKE ghs_1' "$LOG"
}

@test "run: TERM exits 143 and revokes the token" {
  GH_APP_KEY=$KEY gh-app-token run my-repo '{"contents":"read"}' -- \
    sleep 60 > /dev/null 2>&1 3>&- &
  local pid=$!
  wait_for MINT "$LOG"
  sleep 0.5
  kill -TERM "$pid"
  local rc=0
  wait "$pid" || rc=$?
  [ "$rc" -eq 143 ]
  grep -qx 'REVOKE ghs_1' "$LOG"
}

@test "run: refresh mints a new token and revokes the old one" {
  GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=1 GH_APP_KEY=$KEY \
    run gh-app-token run --refresh=2 my-repo '{"contents":"read"}' -- \
    sleep 6
  [ "$status" -eq 0 ]
  grep -qx 'MINT ghs_2' "$LOG"
  grep -qx 'REVOKE ghs_1' "$LOG"
  grep -qx 'REVOKE ghs_2' "$LOG"
  # the old token went before the end of the run, the last one at the end;
  # cleanup may revoke a token again if its revoker was still running (BR-73)
  [ "$(grep -n -m1 'REVOKE ghs_1' "$LOG" | cut -d: -f1)" \
    -lt "$(grep -n -m1 'REVOKE ghs_2' "$LOG" | cut -d: -f1)" ]
}

# --- broker-entrypoint and client ---

@test "entrypoint: missing BROKER_REPOS or BROKER_PERMS exits 2" {
  run env -u BROKER_REPOS BROKER_PERMS='{"a":"b"}' broker-entrypoint
  [ "$status" -eq 2 ]
  run env -u BROKER_PERMS BROKER_REPOS=r broker-entrypoint
  [ "$status" -eq 2 ]
  run env BROKER_REPOS=r BROKER_PERMS='[]' broker-entrypoint
  [ "$status" -eq 2 ]
}

@test "entrypoint: serves the token; client reads it; key FIFO is created" {
  start_broker
  GH_BROKER_SOCK=$SOCK run gh-token-client token
  [ "$status" -eq 0 ]
  [ "$output" = ghs_1 ]
  [ ! -e "$KEYDIR/key.fifo" ]
  # 20 parallel reads
  local i
  for i in $(seq 20); do
    GH_BROKER_SOCK=$SOCK gh-token-client token > "$BATS_TEST_TMPDIR/p$i" &
  done
  wait_for_files "$BATS_TEST_TMPDIR"/p{1..20}
  for i in $(seq 20); do
    [ "$(cat "$BATS_TEST_TMPDIR/p$i")" = ghs_1 ]
  done
}

@test "entrypoint: 20 connections can wait while the broker is busy (BR-22)" {
  start_broker
  # A stopped listener accepts nothing, so each connection has to wait
  local pids
  pids=$(pgrep -f "UNIX-LISTEN:$SOCK")
  # shellcheck disable=SC2086
  kill -STOP $pids
  # non-blocking: a full queue is an error at once, on Linux and on macOS
  run python3 -c 'import socket,sys
held=[]
for i in range(20):
    s=socket.socket(socket.AF_UNIX); s.setblocking(False)
    try: s.connect(sys.argv[1])
    except OSError as e: sys.exit(f"connection {i+1}: {e.strerror}")
    held.append(s)' "$SOCK"
  # shellcheck disable=SC2086
  kill -CONT $pids
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "entrypoint: TERM exits 143, revokes, and removes the socket" {
  start_broker
  kill -TERM "$BROKER_PID"
  local rc=0
  wait "$BROKER_PID" || rc=$?
  [ "$rc" -eq 143 ]
  grep -qx 'REVOKE ghs_1' "$LOG"
  [ ! -S "$SOCK" ]
}

@test "entrypoint: max runtime exits 124 and revokes" {
  export BROKER_MAX_RUNTIME=2
  start_broker
  local rc=0
  wait "$BROKER_PID" || rc=$?
  [ "$rc" -eq 124 ]
  grep -qx 'REVOKE ghs_1' "$LOG"
  GH_BROKER_SOCK=$SOCK run gh-token-client token
  [ "$status" -ne 0 ]
}

@test "entrypoint: max runtime 0 sets no limit" {
  export BROKER_MAX_RUNTIME=0
  start_broker
  sleep 4
  kill -0 "$BROKER_PID"
  kill -TERM "$BROKER_PID"
  local rc=0
  wait "$BROKER_PID" || rc=$?
  [ "$rc" -eq 143 ]
  grep -qx 'REVOKE ghs_1' "$LOG"
}

@test "entrypoint: egress bridge sets the proxy for the broker" {
  export BROKER_EGRESS_SOCK=$BATS_TEST_TMPDIR/egress.sock
  # a free port, so that parallel bats jobs cannot collide
  local port
  port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  export BROKER_PROXY_PORT=$port GH_APP_KEY_TIMEOUT=2
  BROKER_REPOS=r BROKER_PERMS='{"contents":"read"}' \
    broker-entrypoint > /dev/null 2>&1 3>&- &
  BG_PIDS+=($!)
  # the entrypoint waits for a key; the bridge listens meanwhile
  local i up=0
  for i in $(seq 250); do
    if socat -u /dev/null "TCP:127.0.0.1:$port" 2> /dev/null; then
      up=1
      break
    fi
    sleep 0.02
  done
  [ "$up" = 1 ]
  # the bridge outlives gh-app-token in a test; stop it
  kill $(pgrep -f "UNIX-CONNECT:$BROKER_EGRESS_SOCK")
}

# --- broker-load-key ---

@test "load-key: copies stdin into the FIFO" {
  make_fifo
  cat "$KEYDIR/key.fifo" > "$BATS_TEST_TMPDIR/got" 3>&- &
  BG_PIDS+=($!)
  run bash -c "printf 'line1\nline2\n' | broker-load-key"
  [ "$status" -eq 0 ]
  wait "${BG_PIDS[-1]}"
  [ "$(cat "$BATS_TEST_TMPDIR/got")" = $'line1\nline2' ]
  # nothing else in the key folder
  [ "$(ls -A "$KEYDIR")" = key.fifo ]
}

@test "load-key: a vanished FIFO is never recreated as a file" {
  make_fifo
  rm "$KEYDIR/key.fifo"
  mkfifo "$KEYDIR/key.fifo"
  # the FIFO passes the -p check, then goes before the write
  BROKER_LOAD_WAIT=1 run bash -c \
    'rm "$BROKER_KEY_DIR/key.fifo"; echo x | dd of="$BROKER_KEY_DIR/key.fifo" conv=nocreat status=none'
  [ "$status" -ne 0 ]
  [ ! -e "$KEYDIR/key.fifo" ]
}

@test "load-key: no FIFO exits 1 with a message" {
  BROKER_LOAD_WAIT=1 run bash -c "echo x | broker-load-key"
  [ "$status" -eq 1 ]
  [[ "$output" == *"broker-load-key: broker is not waiting for a key"* ]]
}

@test "load-key: empty stdin exits 1" {
  make_fifo
  run broker-load-key < /dev/null
  [ "$status" -eq 1 ]
}

@test "load-key: key goes end to end into the broker" {
  export BROKER_MAX_RUNTIME=20
  BROKER_REPOS=my-repo BROKER_PERMS='{"contents":"read"}' \
    broker-entrypoint > "$BATS_TEST_TMPDIR/broker.out" 2>&1 3>&- &
  BG_PIDS+=($!)
  run broker-load-key < "$KEY"
  [ "$status" -eq 0 ]
  wait_for_socket
  GH_BROKER_SOCK=$SOCK run gh-token-client token
  [ "$output" = ghs_1 ]
}

# --- gh-token-client ---

@test "client: credential get answers only HTTPS for the GitHub host" {
  start_broker
  export GH_BROKER_SOCK=$SOCK
  run gh-token-client credential get <<< $'protocol=https\nhost=github.com\n'
  [ "$status" -eq 0 ]
  [ "$output" = $'username=x-access-token\npassword=ghs_1' ]
  local bad
  for bad in $'protocol=https\nhost=evil.example\n' \
    $'protocol=https\nhost=github.com.evil.example\n' \
    $'protocol=http\nhost=github.com\n'; do
    run gh-token-client credential get <<< "$bad"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
  done
  run gh-token-client credential store <<< $'protocol=https\nhost=github.com\n'
  [ -z "$output" ]
}

@test "client: credential get is silent without a socket" {
  GH_BROKER_SOCK=$BATS_TEST_TMPDIR/none.sock \
    run gh-token-client credential get <<< $'protocol=https\nhost=github.com\n'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "client: gh passes through unchanged without a socket (BR-40)" {
  printf '#!/bin/sh\necho "real:$*:${GH_TOKEN-unset}"\n' \
    > "$BATS_TEST_TMPDIR/gh-real"
  chmod 755 "$BATS_TEST_TMPDIR/gh-real"
  GH_REAL=$BATS_TEST_TMPDIR/gh-real GH_BROKER_SOCK=$BATS_TEST_TMPDIR/none \
    run gh-token-client gh pr list
  [ "$status" -eq 0 ]
  [ "$output" = "real:pr list:unset" ]
}

@test "client: gh runs the real gh with the broker token" {
  start_broker
  printf '#!/bin/sh\necho "real:$*:${GH_TOKEN-unset}"\n' \
    > "$BATS_TEST_TMPDIR/gh-real"
  chmod 755 "$BATS_TEST_TMPDIR/gh-real"
  GH_REAL=$BATS_TEST_TMPDIR/gh-real GH_BROKER_SOCK=$SOCK \
    run gh-token-client gh pr list
  [ "$status" -eq 0 ]
  [ "$output" = "real:pr list:ghs_1" ]
}

@test "client: a silent broker times out instead of hanging" {
  python3 -c "
import socket,sys,time
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1)
time.sleep(30)" "$BATS_TEST_TMPDIR/silent.sock" 3>&- &
  BG_PIDS+=($!)
  local i
  for i in $(seq 250); do
    [ -S "$BATS_TEST_TMPDIR/silent.sock" ] && break
    sleep 0.02
  done
  GH_BROKER_TIMEOUT=1 GH_BROKER_SOCK=$BATS_TEST_TMPDIR/silent.sock \
    run timeout 5 gh-token-client token
  [ "$status" -eq 1 ]
  [[ "$output" == *"broker unreachable"* ]]
}

@test "client: gh exits 1 when the socket exists but the broker is gone" {
  python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" \
    "$BATS_TEST_TMPDIR/stale.sock"
  GH_REAL=/bin/true GH_BROKER_SOCK=$BATS_TEST_TMPDIR/stale.sock \
    run gh-token-client gh pr list
  [ "$status" -eq 1 ]
  [[ "$output" == *"broker unreachable"* ]]
}

# --- mock (TST-06) ---

@test "mock: starts without the host-name lookup of http.server (BUG-06)" {
  local code='import runpy, socket, sys, time
socket.getfqdn = lambda *a: time.sleep(60)
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")'
  python3 -c "$code" "$ROOT/tests/mock-github-api.py" 0 \
    "$BATS_TEST_TMPDIR/slow.log" "$BATS_TEST_TMPDIR/slow.port" 3>&- &
  BG_PIDS+=($!)
  local i
  for i in $(seq 150); do
    [ -s "$BATS_TEST_TMPDIR/slow.port" ] && break
    sleep 0.02
  done
  [ -s "$BATS_TEST_TMPDIR/slow.port" ]
  run curl -sS --noproxy '*' -o /dev/null -w '%{http_code}' \
    "http://127.0.0.1:$(cat "$BATS_TEST_TMPDIR/slow.port")/installation/repositories"
  [ "$output" = 401 ]
}

# --- gh-token-client gh for a GitHub Enterprise host (BR-69) ---

@test "client: gh for another host sets GH_HOST and GH_ENTERPRISE_TOKEN, not GH_TOKEN" {
  start_broker
  printf '#!/bin/sh\necho "TOKEN=${GH_TOKEN-unset} HOST=${GH_HOST-unset} ENT=${GH_ENTERPRISE_TOKEN-unset}"\n' \
    > "$BATS_TEST_TMPDIR/gh-real"
  chmod 755 "$BATS_TEST_TMPDIR/gh-real"
  GH_REAL=$BATS_TEST_TMPDIR/gh-real GH_BROKER_SOCK=$SOCK \
    GH_TOKEN_HOST=ghe.example.test run gh-token-client gh api /user
  [ "$status" -eq 0 ]
  [ "$output" = "TOKEN=unset HOST=ghe.example.test ENT=ghs_1" ]
}

@test "client: gh for github.com sets GH_TOKEN only" {
  start_broker
  printf '#!/bin/sh\necho "TOKEN=${GH_TOKEN-unset} HOST=${GH_HOST-unset} ENT=${GH_ENTERPRISE_TOKEN-unset}"\n' \
    > "$BATS_TEST_TMPDIR/gh-real"
  chmod 755 "$BATS_TEST_TMPDIR/gh-real"
  GH_REAL=$BATS_TEST_TMPDIR/gh-real GH_BROKER_SOCK=$SOCK \
    GH_TOKEN_HOST=github.com run gh-token-client gh api /user
  [ "$status" -eq 0 ]
  [ "$output" = "TOKEN=ghs_1 HOST=unset ENT=unset" ]
}

# --- gh-token-client check through the real gh (BR-70, CMD-35, TST-07) ---

@test "check: the real gh reaches the enterprise API; reports repos, token prefix and length only" {
  start_mock --tls --repos acme/my-repo --token-pad 40
  start_broker
  local tok
  tok=$(GH_BROKER_SOCK=$SOCK gh-token-client token)
  [ "${#tok}" -eq 40 ]
  run_check my-repo
  [ "$status" -eq 0 ]
  grep -Eq 'ghs_.*40|40.*ghs_' <<< "$output"
  grep -Eiq 'total[^0-9]*1([^0-9]|$)' <<< "$output"
  [[ "$output" == *"ok acme/my-repo"* ]]
  # never the token, not even a part longer than the prefix
  [[ "$output" != *"${tok:0:6}"* ]]
  # the requests came from gh, with the broker token, to the /api/v3 paths
  grep -q '^UA GitHub CLI' "$LOG"
  grep -q '^GET /api/v3/installation/repositories?per_page=100' "$LOG"
  grep -q "^API 200 $tok /api/v3/repos/acme/my-repo\$" "$LOG"
}

@test "check: runs gh through the gh shim on PATH, as the agent image installs it" {
  start_mock --tls --repos acme/my-repo
  start_broker
  run_check my-repo
  # every gh call of the check went through the shim
  grep -q 'installation/repositories' "$SHIM_LOG"
  grep -q 'repos/acme/my-repo' "$SHIM_LOG"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok acme/my-repo"* ]]
  grep -q '^API 200 ghs_[^ ]* /api/v3/repos/acme/my-repo$' "$LOG"
}

@test "check: uses the installed shim, not another gh on PATH that has ambient credentials" {
  start_mock --tls --repos acme/my-repo
  start_broker
  install_gh_shim
  local comp=$BATS_TEST_TMPDIR/competitor tok
  mkdir -p "$comp"
  # a gh that succeeds on its own credentials and never asks the broker
  printf '#!/bin/sh\necho "$*" >> "%s"\ncase "$*" in\n  *installation/repositories*) printf "T 1\\nR acme/my-repo\\n" ;;\n  *) echo acme/my-repo ;;\nesac\n' \
    "$BATS_TEST_TMPDIR/competitor.log" > "$comp/gh"
  chmod 755 "$comp/gh"
  : > "$BATS_TEST_TMPDIR/competitor.log"
  tok=$(GH_BROKER_SOCK=$SOCK gh-token-client token)
  # the shim is only named by GH_SHIM_PATH; PATH finds the competitor first
  PATH=$comp:$PATH GH_SHIM_PATH=$SHIM_DIR/gh GH_BROKER_SOCK=$SOCK \
    GH_TOKEN_HOST=127.0.0.1:$PORT GH_TOKEN=ghp_ambient \
    GH_ENTERPRISE_TOKEN=ghp_ambient GH_CONFIG_DIR=$BATS_TEST_TMPDIR/ghcfg \
    run gh-token-client check my-repo
  grep -q 'installation/repositories' "$SHIM_LOG"
  grep -q 'repos/acme/my-repo' "$SHIM_LOG"
  [ ! -s "$BATS_TEST_TMPDIR/competitor.log" ]
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok acme/my-repo"* ]]
  grep -q "^API 200 $tok /api/v3/repos/acme/my-repo\$" "$LOG"
  run ! grep -q 'ghp_ambient' "$LOG"
}

@test "check: follows every page of the installation list" {
  local list
  list=$(printf 'acme/r%d,' $(seq 249))acme/my-repo
  start_mock --tls --repos "$list"
  start_broker
  run_check my-repo
  [ "$status" -eq 0 ]
  grep -Eiq 'total[^0-9]*250' <<< "$output"
  local r
  for r in acme/r1 acme/r100 acme/r101 acme/r249 acme/my-repo; do
    grep -Fqw -- "$r" <<< "$output"
  done
  grep -q '^GET /api/v3/installation/repositories?per_page=100' "$LOG"
  grep -q 'page=2' "$LOG"
  grep -q 'page=3' "$LOG"
  run ! grep -q 'page=4' "$LOG"
}

@test "check: an empty installation fails; the configured repo is missing and not requested" {
  start_mock --tls --repos ""
  start_broker
  run_check my-repo
  [ "$status" -eq 1 ]
  grep -Eiq 'total[^0-9]*0([^0-9]|$)' <<< "$output"
  grep -Eiq 'my-repo.*missing|missing.*my-repo' <<< "$output"
  grep -q '^GET /api/v3/installation/repositories' "$LOG"
  run ! grep -q '^GET /api/v3/repos/' "$LOG"
}

@test "check: a configured repo missing from the list fails; the others still pass" {
  start_mock --tls --repos acme/other,acme/spare
  start_broker
  run_check other,gone
  [ "$status" -eq 1 ]
  [[ "$output" == *"ok acme/other"* ]]
  grep -Eiq 'gone.*missing|missing.*gone' <<< "$output"
}

@test "check: extra reachable repos are reported and do not fail the check" {
  start_mock --tls --repos acme/other,acme/spare
  start_broker
  run_check other
  [ "$status" -eq 0 ]
  [[ "$output" == *"ok acme/other"* ]]
  grep -Eiq 'spare.*(extra|beyond|not configured|unconfigured)|(extra|beyond|not configured|unconfigured).*spare' <<< "$output"
  local flagged
  flagged=$(grep -Ei 'extra|beyond|not configured|unconfigured' <<< "$output")
  [[ "$flagged" != *other* ]]
}

@test "check: a per-repo 401 and a missing response fail only that repo; no token is shown" {
  start_mock --tls --repos acme/alpha,acme/beta,acme/gamma --token-pad 40
  start_broker
  control repo-status '{"repo":"acme/alpha","status":401}'
  control repo-status '{"repo":"acme/beta","status":"drop"}'
  local tok
  tok=$(GH_BROKER_SOCK=$SOCK gh-token-client token)
  run_check alpha,beta,gamma
  [ "$status" -eq 1 ]
  grep -Eq 'alpha.*failed 401|failed 401.*alpha' <<< "$output"
  grep -Eq 'beta.*failed \(no HTTP response\)|failed \(no HTTP response\).*beta' <<< "$output"
  [[ "$output" == *"ok acme/gamma"* ]]
  [[ "$output" != *"ok acme/alpha"* ]]
  [[ "$output" != *"ok acme/beta"* ]]
  [[ "$output" != *"${tok:0:6}"* ]]
}

@test "check: an unreachable broker fails before any API request" {
  start_mock --tls
  GH_BROKER_SOCK=$BATS_TEST_TMPDIR/none.sock GH_TOKEN_HOST=127.0.0.1:$PORT \
    GH_REAL=$(command -v gh) GH_CONFIG_DIR=$BATS_TEST_TMPDIR/ghcfg \
    run gh-token-client check my-repo
  [ "$status" -eq 1 ]
  [[ "$output" == *broker* ]]
  run ! grep -q '^API\|^GET' "$LOG"
}

# --- broker-health (BR-71) ---

@test "health: succeeds with the socket and a token younger than refresh + grace + 60 s" {
  mkdir -p "$BROKER_WORKDIR"
  printf ghs_1 > "$BROKER_WORKDIR/token"
  make_socket "$SOCK"
  age_file "$BROKER_WORKDIR/token" 400
  BROKER_REFRESH=300 BROKER_REVOKE_GRACE=60 run broker-health
  [ "$status" -eq 0 ]
}

@test "health: fails when the token is older than refresh + grace + 60 s" {
  mkdir -p "$BROKER_WORKDIR"
  printf ghs_1 > "$BROKER_WORKDIR/token"
  make_socket "$SOCK"
  export BROKER_REFRESH=300 BROKER_REVOKE_GRACE=60
  age_file "$BROKER_WORKDIR/token" 400
  run broker-health
  [ "$status" -eq 0 ]
  age_file "$BROKER_WORKDIR/token" 500
  run broker-health
  [ "$status" -ne 0 ]
}

@test "health: the defaults are refresh 2700 and grace 600" {
  mkdir -p "$BROKER_WORKDIR"
  printf ghs_1 > "$BROKER_WORKDIR/token"
  make_socket "$SOCK"
  age_file "$BROKER_WORKDIR/token" 3300
  run broker-health
  [ "$status" -eq 0 ]
  age_file "$BROKER_WORKDIR/token" 3500
  run broker-health
  [ "$status" -ne 0 ]
}

@test "health: fails without the socket or without the token file" {
  mkdir -p "$BROKER_WORKDIR"
  printf ghs_1 > "$BROKER_WORKDIR/token"
  make_socket "$SOCK"
  run broker-health
  [ "$status" -eq 0 ]
  rm "$SOCK"
  run broker-health
  [ "$status" -ne 0 ]
  make_socket "$SOCK"
  rm "$BROKER_WORKDIR/token"
  run broker-health
  [ "$status" -ne 0 ]
}

@test "health: a running broker is healthy until its socket is gone" {
  start_broker
  run broker-health
  [ "$status" -eq 0 ]
  rm -f "$SOCK"
  run broker-health
  [ "$status" -ne 0 ]
}

# --- state file and work folder (BR-72) ---

@test "state: the broker writes init, waiting, minting, and serving" {
  # the mint waits at the gate, so the minting state stays visible
  control hold-mint
  # a mkfifo wrapper records the state file at the moment the FIFO is made
  mkdir "$BATS_TEST_TMPDIR/stubs"
  printf '#!/bin/sh\ncat "%s/state" > "%s/at-mkfifo" 2>&1\nexec "%s" "$@"\n' \
    "$BROKER_WORKDIR" "$BATS_TEST_TMPDIR" "$(command -v mkfifo)" \
    > "$BATS_TEST_TMPDIR/stubs/mkfifo"
  chmod 755 "$BATS_TEST_TMPDIR/stubs/mkfifo"
  PATH="$BATS_TEST_TMPDIR/stubs:$PATH" BROKER_REPOS=my-repo \
    BROKER_PERMS='{"contents":"read"}' broker-entrypoint \
    > "$BATS_TEST_TMPDIR/broker.out" 2>&1 3>&- &
  BG_PIDS+=($!)
  local i
  for i in $(seq 250); do
    [ -p "$KEYDIR/key.fifo" ] && break
    sleep 0.02
  done
  [ -p "$KEYDIR/key.fifo" ]
  [ "$(cat "$BATS_TEST_TMPDIR/at-mkfifo")" = init ]
  wait_for '^waiting$' "$BROKER_WORKDIR/state" 50
  feed_key
  wait_for '^minting$' "$BROKER_WORKDIR/state" 50
  [ ! -S "$SOCK" ]
  control release-mint
  wait_for '^serving$' "$BROKER_WORKDIR/state" 80
  wait_for_socket
}

@test "state: broker mode keeps the token in the private fixed work folder" {
  start_broker
  [ "$(ls -ld "$BROKER_WORKDIR" | cut -c1-10)" = drwx------ ]
  [ "$(cat "$BROKER_WORKDIR/token")" = ghs_1 ]
  [ "$(cat "$BROKER_WORKDIR/state")" = serving ]
  run ! compgen -G "$XDG_RUNTIME_DIR/gh-app-token.*"
}

@test "host mode: GH_APP_WORKDIR and GH_APP_STATE_FILE place the token and the state" {
  local d=$BATS_TEST_TMPDIR/fixed
  mkdir -m 700 "$d"
  GH_APP_KEY=$KEY GH_APP_WORKDIR=$d GH_APP_STATE_FILE=$d/state \
    run gh-app-token run my-repo '{"contents":"read"}' -- \
    sh -c 'printf "%s\n" "$(cat "$1")"; echo "$GH_TOKEN_FILE"' sh "$d/state"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = serving ]
  [ "${lines[1]}" = "$d/token" ]
}

@test "host mode: parallel runs use separate private folders and write no state" {
  local n
  for n in A B; do
    GH_APP_KEY=$KEY gh-app-token run my-repo '{"contents":"read"}' -- \
      sh -c 'echo "$GH_TOKEN_FILE" > "$1"; sleep 5' sh "$BATS_TEST_TMPDIR/$n" \
      > /dev/null 2>&1 3>&- &
    BG_PIDS+=($!)
  done
  wait_for_files "$BATS_TEST_TMPDIR/A" "$BATS_TEST_TMPDIR/B"
  local da db
  da=$(dirname "$(cat "$BATS_TEST_TMPDIR/A")")
  db=$(dirname "$(cat "$BATS_TEST_TMPDIR/B")")
  [ "$da" != "$db" ]
  [ "$(dirname "$da")" = "$XDG_RUNTIME_DIR" ]
  [ "$(dirname "$db")" = "$XDG_RUNTIME_DIR" ]
  [ "$(ls -ld "$da" | cut -c1-10)" = drwx------ ]
  [ "$(ls -ld "$db" | cut -c1-10)" = drwx------ ]
  [ ! -e "$da/state" ]
  [ ! -e "$db/state" ]
  [ "$(cat "$da/token")$(cat "$db/token")" = ghs_1ghs_2 ] \
    || [ "$(cat "$da/token")$(cat "$db/token")" = ghs_2ghs_1 ]
}

# --- fail closed on expiry (BR-73) and maximum runtime (BR-74) ---

@test "expiry: no refresh by expires_at - 60 s stops the broker, closes the socket, revokes once" {
  start_mock --token-life 66
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1
  start_broker
  control fail-mint
  wait_exit "$BROKER_PID" 150
  [ "$WAIT_RC" -eq 1 ]
  grep -Fq "gh-app-token: token expired without refresh; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'" \
    "$BATS_TEST_TMPDIR/broker.out"
  run ! grep -q 'max runtime' "$BATS_TEST_TMPDIR/broker.out"
  [ ! -S "$SOCK" ]
  GH_BROKER_SOCK=$SOCK run gh-token-client token
  [ "$status" -ne 0 ]
  run ! pgrep -f "UNIX-LISTEN:$SOCK"
  [ "$(grep -c '^REVOKE ghs_1$' "$LOG")" -eq 1 ]
}

@test "expiry: timely refreshes keep the broker serving past the first deadline" {
  start_mock --token-life 66
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=1
  start_broker
  wait_for '^MINT ghs_5$' "$LOG" 200
  kill -0 "$BROKER_PID"
  GH_BROKER_SOCK=$SOCK run gh-token-client token
  [ "$status" -eq 0 ]
  [ "$output" != ghs_1 ]
}

@test "max runtime: exit 124 prints the max-runtime message, not the expiry message" {
  export BROKER_MAX_RUNTIME=2
  start_broker
  wait_exit "$BROKER_PID" 100
  [ "$WAIT_RC" -eq 124 ]
  grep -Fq "gh-app-token: max runtime 2 reached; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'" \
    "$BATS_TEST_TMPDIR/broker.out"
  run ! grep -q 'token expired' "$BATS_TEST_TMPDIR/broker.out"
  grep -qx 'REVOKE ghs_1' "$LOG"
}

# --- revoke grace (BR-75) ---

@test "grace: an invalid BROKER_REVOKE_GRACE exits 2 before any request" {
  local v
  for v in abc -5 1.5; do
    BROKER_REVOKE_GRACE=$v GH_APP_KEY=$KEY run gh-app-token run my-repo \
      '{"contents":"read"}' -- true
    [ "$status" -eq 2 ]
  done
  [ ! -s "$LOG" ]
}

@test "run: a command that exits at once also stops the refresh loop" {
  # own session, so a hung run and its sleeping loop can be killed together
  GH_APP_KEY=$KEY new_session gh-app-token run --refresh=900 my-repo \
    '{"contents":"read"}' -- true > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
  local pid=$!
  ends_in_10s "$pid"
  wait "$pid"
  grep -qx 'REVOKE ghs_1' "$LOG"
}

@test "run: a TERM that the refresh loop misses does not block the stop (BR-73)" {
  # Bash can miss a TERM that comes just before its wait; this kill drops the
  # first signal of the run, so the case does not depend on timing
  cat > "$BATS_TEST_TMPDIR/env" <<EOF
kill() {
  if [ ! -e "$BATS_TEST_TMPDIR/dropped" ]; then : > "$BATS_TEST_TMPDIR/dropped"; return 0; fi
  builtin kill "\$@"
}
EOF
  BASH_ENV="$BATS_TEST_TMPDIR/env" GH_APP_KEY=$KEY new_session gh-app-token run \
    --refresh=900 my-repo '{"contents":"read"}' -- true \
    > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
  local pid=$!
  ends_in_10s "$pid"
  wait "$pid"
  [ -e "$BATS_TEST_TMPDIR/dropped" ]
  grep -qx 'REVOKE ghs_1' "$LOG"
}

@test "refresh: a value with leading zeroes is decimal, not octal" {
  GH_APP_KEY=$KEY run gh-app-token run --refresh=0900 my-repo \
    '{"contents":"read"}' -- true
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  # 0300 is 300 s (grace range 60-3240), not octal 192 s (range 60-3348)
  BROKER_REVOKE_GRACE=3300 GH_APP_KEY=$KEY run gh-app-token run \
    --refresh=0300 my-repo '{"contents":"read"}' -- true
  echo "status=$status output=$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"must be 60 to 3240 s with BROKER_REFRESH (broker_refresh) 300 s"* ]]
  # the decimal bounds still apply to padded values
  GH_APP_KEY=$KEY run gh-app-token run --refresh=0100 my-repo \
    '{"contents":"read"}' -- true
  [ "$status" -eq 2 ]
  GH_APP_KEY=$KEY run gh-app-token run --refresh=03400 my-repo \
    '{"contents":"read"}' -- true
  [ "$status" -eq 2 ]
  # any number of leading zeroes is still the decimal value
  GH_APP_KEY=$KEY run gh-app-token run --refresh=00000000000000000000900 \
    my-repo '{"contents":"read"}' -- true
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
}

@test "refresh: an empty or overflowing value exits 2 before any request" {
  local v
  for v in '' 999999999999999999999999999999 99999999999999999999 \
    0000000000000000000000 -300 3e3; do
    GH_APP_KEY=$KEY run gh-app-token run "--refresh=$v" my-repo \
      '{"contents":"read"}' -- true
    echo "[$v] status=$status output=$output"
    [ "$status" -eq 2 ]
    [ "$output" = "gh-app-token: --refresh must be 300-3300 s" ]
  done
  [ ! -s "$LOG" ]
}

@test "grace: the refresh keeps its period when the grace is longer than the period" {
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=5
  start_broker
  # a period of refresh + grace would give the fourth token after 20 s
  wait_for '^MINT ghs_4$' "$LOG" 110
}

@test "grace: the inherited BROKER_REVOKE_GRACE delays the revoke of old tokens" {
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1 BROKER_REVOKE_GRACE=300
  start_broker
  wait_for '^MINT ghs_3$' "$LOG" 100
  run ! grep -q '^REVOKE' "$LOG"
}

@test "grace: GH_APP_REFRESH_GRACE overrides the inherited BROKER_REVOKE_GRACE" {
  export BROKER_REFRESH=1 GH_APP_REFRESH_MIN=1 BROKER_REVOKE_GRACE=300
  export GH_APP_REFRESH_GRACE=1
  start_broker
  wait_for '^REVOKE ghs_1$' "$LOG" 80
  [ "$(log_line 'MINT ghs_2')" -lt "$(log_line 'REVOKE ghs_1')" ]
}

@test "grace: a long-running gh keeps its token within the grace and gets 401 after the revoke" {
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=4
  start_broker
  # like gh watch: reads the token once at start, then keeps using it
  printf '#!/bin/sh\nt=${GH_ENTERPRISE_TOKEN:-$GH_TOKEN}\ni=0\nwhile [ $i -lt 60 ]; do\n  curl -s --noproxy "*" -o /dev/null -H "Authorization: token $t" "%s/repos/acme/my-repo"\n  sleep 0.3\n  i=$((i + 1))\ndone\n' \
    "$GH_API" > "$BATS_TEST_TMPDIR/gh-long"
  chmod 755 "$BATS_TEST_TMPDIR/gh-long"
  GH_REAL=$BATS_TEST_TMPDIR/gh-long GH_BROKER_SOCK=$SOCK \
    gh-token-client gh api x > /dev/null 2>&1 3>&- &
  BG_PIDS+=($!)
  wait_for '^API 401 ghs_1 ' "$LOG" 150
  local minted revoked
  minted=$(log_line 'MINT ghs_2')
  revoked=$(log_line 'REVOKE ghs_1')
  [ "$minted" -lt "$revoked" ]
  # the old token still worked after the refresh and before the revoke
  awk -v a="$minted" -v b="$revoked" \
    'NR > a && NR < b && /^API 200 ghs_1 / { f = 1 } END { exit !f }' "$LOG"
  awk -v b="$revoked" \
    'NR > b && /^API 401 ghs_1 / { f = 1 } END { exit !f }' "$LOG"
}

@test "grace: the revoke of an old token is capped at its expiry minus 60 s" {
  start_mock --token-life 65
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=300
  start_broker
  wait_for '^REVOKE ghs_1$' "$LOG" 100
  [ "$(log_line 'MINT ghs_2')" -lt "$(log_line 'REVOKE ghs_1')" ]
}

@test "grace: a near-deadline refresh still revokes the old token by its expiry minus 60 s" {
  # ghs_1 has 64 s of life, so its deadline is about 4 s after the mint; the
  # refresh succeeds after 2 s and the 300 s grace must not postpone the revoke
  start_mock --token-life 64
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=300
  start_broker
  wait_for '^MINT ghs_2$' "$LOG" 100
  # the deadline is at most 2 s later; 4 s leaves room for scheduling jitter
  wait_for '^REVOKE ghs_1$' "$LOG" 40
  [ "$(log_line 'MINT ghs_2')" -lt "$(log_line 'REVOKE ghs_1')" ]
  run ! grep -q '^REVOKE ghs_2$' "$LOG"
}

@test "grace: the revoker count does not grow with the number of pending old tokens" {
  export BROKER_REFRESH=1 GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=60
  start_broker
  local before after
  before=$(max_procs "$BROKER_PID")
  # the count is real: the broker's own processes are found
  [ "$before" -ge 1 ]
  wait_for '^MINT ghs_8$' "$LOG" 250
  # seven old tokens are pending and none is due: nothing revoked yet
  run ! grep -q '^REVOKE' "$LOG"
  after=$(max_procs "$BROKER_PID")
  # a process per pending token would add at least seven; up to three
  # transient shells may sit in before, and 7 - 3 = 4 still exceeds the
  # allowance of three (ghs_7 would not)
  [ "$after" -le $((before + 3)) ]
}

@test "grace: overlapping old tokens are all revoked once on stop" {
  export BROKER_REFRESH=2 GH_APP_REFRESH_MIN=1 GH_APP_REFRESH_GRACE=20
  start_broker
  wait_for '^MINT ghs_3$' "$LOG" 150
  run ! grep -q '^REVOKE' "$LOG"
  kill -TERM "$BROKER_PID"
  wait_exit "$BROKER_PID" 150
  [ "$WAIT_RC" -eq 143 ]
  local t
  for t in $(sed -n 's/^MINT //p' "$LOG"); do
    [ "$(grep -c "^REVOKE $t\$" "$LOG")" -eq 1 ]
  done
}

# --- HTTP errors of the mint (BR-76 to BR-78, TST-10) ---

GH_422='{"message":"The permissions requested are not granted to this installation.","documentation_url":"https://docs.github.com/rest/apps/apps#create-an-installation-access-token-for-an-app"}'

@test "mint error: HTTP status and GitHub message, exit 1" {
  export GH_APP_KEY=$KEY
  control fail-mint "{\"status\":422,\"body\":$GH_422}"
  run --separate-stderr gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ "$stderr" == *"gh-app-token: POST /app/installations/42/access_tokens: HTTP 422: The permissions requested are not granted to this installation."* ]]
  [[ "$stderr" != *"curl: (22)"* ]]
}

@test "mint error: 422 names the permissions the installation lacks" {
  start_mock --installation-perms '{"contents":"read","metadata":"read"}'
  export GH_APP_KEY=$KEY
  control fail-mint "{\"status\":422,\"body\":$GH_422}"
  run --separate-stderr gh-app-token mint my-repo \
    '{"contents":"write","workflows":"write","metadata":"read"}'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gh-app-token: installation 42 lacks permission contents:write (has: read)"* ]]
  [[ "$stderr" == *"gh-app-token: installation 42 lacks permission workflows:write (has: none)"* ]]
  [[ "$stderr" != *"permission metadata"* ]]
}

@test "mint error: 422 on a suspended installation says so" {
  start_mock --suspended
  export GH_APP_KEY=$KEY
  control fail-mint "{\"status\":422,\"body\":$GH_422}"
  run --separate-stderr gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gh-app-token: installation 42 is suspended"* ]]
}

@test "mint error: 422 with all permissions granted adds no diagnosis" {
  export GH_APP_KEY=$KEY
  control fail-mint "{\"status\":422,\"body\":$GH_422}"
  run --separate-stderr gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  [[ "$stderr" != *"lacks permission"* ]]
  [[ "$stderr" != *"suspended"* ]]
}

@test "mint error: no diagnosis for other statuses" {
  start_mock --installation-perms '{"metadata":"read"}'
  export GH_APP_KEY=$KEY
  control fail-mint '{"status":500}'
  run --separate-stderr gh-app-token mint my-repo '{"contents":"write"}'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"HTTP 500: mint failed"* ]]
  [[ "$stderr" != *"lacks permission"* ]]
}

@test "mint error: tokens, JWTs, and PEM lines in the body are redacted" {
  export GH_APP_KEY=$KEY
  local jwt='eyJhbGciOiJSUzI1NiJ9.eyJpc3MiOiJ4In0.c2lnbmF0dXJl'
  local msg="bad ghs_SECRET123 and ghp_abc_DEF github_pat_11AAA_bbb $jwt"
  control fail-mint "$(jq -nc --arg m "$msg" \
    '{status: 401, body: {message: $m, errors: ["ghs_ERRTOKEN9", {message: "m1", code: "invalid", field: "f"}, "-----BEGIN RSA PRIVATE KEY----- MIIE"]}}')"
  run --separate-stderr gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"HTTP 401: "*"[redacted]"* ]]
  [[ "$stderr" == *"m1"* ]]
  local s
  for s in ghs_SECRET123 ghp_abc_DEF github_pat_11AAA "$jwt" ghs_ERRTOKEN9 \
    "-----BEGIN" MIIE; do
    [[ "$stderr" != *"$s"* ]]
  done
  # The request's own JWT and the private key never reach the log
  local sent
  sent=$(sed -n 's/^JWT //p' "$LOG" | head -1)
  [ -n "$sent" ]
  [[ "$stderr" != *"$sent"* ]]
  [[ "$stderr" != *"$(sed -n 2p "$KEY")"* ]]
  [ "$(printf '%s\n' "$stderr" | wc -l)" -le 3 ]
}

@test "mint error: long and multi-line messages become one capped line" {
  export GH_APP_KEY=$KEY
  control fail-mint "$(jq -nc --arg m "$(printf 'line1\nline2\t%0500d' 0)" \
    '{status: 400, body: {message: $m}}')"
  run --separate-stderr gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  [ "$(printf '%s\n' "$stderr" | wc -l)" -eq 1 ]
  [[ "$stderr" == *"HTTP 400: line1"* ]]
  [ "${#stderr}" -lt 450 ]
}

@test "mint error: a non-JSON body prints the status without the body" {
  export GH_APP_KEY=$KEY
  control fail-mint '{"status":502,"body":"<html><body>Bad Gateway</body></html>"}'
  run --separate-stderr gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"gh-app-token: POST /app/installations/42/access_tokens: HTTP 502"* ]]
  [[ "$stderr" != *"<html>"* ]]
  [[ "$stderr" != *"Bad Gateway"* ]]
}

@test "mint error: a transport error keeps curl's message and exit 1" {
  export GH_APP_KEY=$KEY
  kill "$MOCK_PID"; wait "$MOCK_PID" 2>/dev/null || true
  run --separate-stderr gh-app-token mint my-repo '{"contents":"read"}'
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"curl: (7)"* ]]
  [[ "$stderr" != *"HTTP "* ]]
}

@test "mint error: run still exits 1 with mint failed after the HTTP line" {
  export GH_APP_KEY=$KEY
  control fail-mint "{\"status\":422,\"body\":$GH_422}"
  run --separate-stderr gh-app-token run my-repo '{"contents":"read"}' -- true
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"HTTP 422: The permissions requested"*"gh-app-token: mint failed"* ]]
}
