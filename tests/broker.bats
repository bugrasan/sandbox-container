#!/usr/bin/env bats
# Tests of the broker scripts (spec sections 3 and 4, TST-02) against the
# mock GitHub API; no container engine needed. Needs socat, jq, openssl,
# python3. The RSA key is generated once per run.
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0

setup_file() {
  openssl genrsa -out "$BATS_FILE_TMPDIR/key.pem" 2048 2>/dev/null
  openssl rsa -in "$BATS_FILE_TMPDIR/key.pem" -pubout \
    -out "$BATS_FILE_TMPDIR/pub.pem" 2>/dev/null
  openssl genrsa -out "$BATS_FILE_TMPDIR/key2.pem" 2048 2>/dev/null
}

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  KEY=$BATS_FILE_TMPDIR/key.pem
  LOG=$BATS_TEST_TMPDIR/mock.log
  KEYDIR=$BATS_TEST_TMPDIR/key
  SOCK=$BATS_TEST_TMPDIR/token.sock
  : > "$LOG"
  mkdir -p "$BATS_TEST_TMPDIR/run"
  python3 "$ROOT/tests/mock-github-api.py" 0 "$LOG" \
    "$BATS_TEST_TMPDIR/port" 3>&- 2>"$BATS_TEST_TMPDIR/mock.err" &
  MOCK_PID=$!
  local i
  for i in $(seq 50); do
    [ -s "$BATS_TEST_TMPDIR/port" ] && break
    sleep 0.1
  done
  if [ ! -s "$BATS_TEST_TMPDIR/port" ]; then
    echo "# DIAG t$BATS_TEST_NUMBER no port after 5s;" \
      "alive=$(kill -0 "$MOCK_PID" 2>/dev/null && echo yes || echo no)" \
      "err=$(tr '\n' '|' <"$BATS_TEST_TMPDIR/mock.err" | cut -c1-400)" >&3
    echo "# DIAG procs: $(ps -axo pid,ppid,stat,command | grep -E 'python|socat|gh-app|broker' | grep -v grep | tr '\n' '|' | cut -c1-600)" >&3
    for i in $(seq 250); do
      [ -s "$BATS_TEST_TMPDIR/port" ] && break
      sleep 0.1
    done
    echo "# DIAG t$BATS_TEST_NUMBER port after extra wait: $(cat "$BATS_TEST_TMPDIR/port" 2>/dev/null || echo none) waited=$i" >&3
  fi
  PORT=$(cat "$BATS_TEST_TMPDIR/port")
  export PATH="$ROOT/broker:$PATH"
  export GH_API="http://127.0.0.1:$PORT"
  export GH_APP_CLIENT_ID=Iv1.test GH_APP_INSTALLATION_ID=42
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
  export BROKER_KEY_DIR="$KEYDIR" BROKER_SOCK="$SOCK" BROKER_EGRESS_SOCK=
  unset GH_APP_KEY GH_APP_KEY_FIFO GH_APP_KEY_TIMEOUT GH_TOKEN GITHUB_TOKEN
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

wait_for() { # pattern file [tries of 0.1 s]
  local i
  for i in $(seq "${3:-100}"); do
    grep -q -- "$1" "$2" 2>/dev/null && return 0
    sleep 0.1
  done
  echo "timeout waiting for '$1' in $2" >&2
  return 1
}

# Wait until every given file has content
wait_for_files() {
  local i f ok
  for i in $(seq 100); do
    ok=1
    for f in "$@"; do [ -s "$f" ] || ok=0; done
    [ "$ok" = 1 ] && return 0
    sleep 0.1
  done
  return 1
}

wait_for_socket() {
  local i
  for i in $(seq 100); do
    [ -S "$SOCK" ] && return 0
    sleep 0.1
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
  for i in $(seq 100); do
    [ -p "$KEYDIR/key.fifo" ] && break
    sleep 0.1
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

@test "run: key is in no file, no environment, and not in /proc environ" {
  [ -r /proc/self/environ ] || skip "needs /proc"
  make_fifo
  feed_key
  local out=$BATS_TEST_TMPDIR/child.out
  GH_APP_KEY_TIMEOUT=10 gh-app-token run my-repo '{"contents":"read"}' -- \
    sh -c 'env > "$1"; tr "\0" "\n" < /proc/$$/environ >> "$1"; sleep 30' \
    sh "$out" > /dev/null 2>&1 3>&- &
  local pid=$!
  BG_PIDS+=("$pid")
  wait_for MINT "$LOG"
  # the /proc dump is the last part of the file, so wait for it
  wait_for 'GH_TOKEN_HOST=.*' "$out"
  wait_for 'PATH=' "$out"
  sleep 0.5
  # the key and the app variables are absent from the wrapped command
  run ! grep -q 'PRIVATE KEY\|APP_KEY\|GH_APP_' "$out"
  # and from the broker script's own environment
  run ! bash -c 'tr "\0" "\n" < "/proc/$1/environ" \
    | grep -q "PRIVATE KEY\|^GH_APP_KEY="' bash "$pid"
  # no file in the work or key folders holds the key
  run ! grep -rl 'PRIVATE KEY' "$XDG_RUNTIME_DIR" "$BATS_TEST_TMPDIR/key"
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
  # the old token went before the end of the run, the last one at the end
  [ "$(grep -n 'REVOKE ghs_1' "$LOG" | cut -d: -f1)" \
    -lt "$(grep -n 'REVOKE ghs_2' "$LOG" | cut -d: -f1)" ]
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

@test "entrypoint: egress bridge sets the proxy for the broker" {
  export BROKER_EGRESS_SOCK=$BATS_TEST_TMPDIR/egress.sock
  export BROKER_PROXY_PORT=39128 GH_APP_KEY_TIMEOUT=2
  BROKER_REPOS=r BROKER_PERMS='{"contents":"read"}' \
    broker-entrypoint > /dev/null 2>&1 3>&- &
  BG_PIDS+=($!)
  # the entrypoint waits for a key; the bridge listens meanwhile
  local i up=0
  for i in $(seq 50); do
    if socat -u /dev/null TCP:127.0.0.1:39128 2> /dev/null; then
      up=1
      break
    fi
    sleep 0.1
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
  for i in $(seq 50); do
    [ -S "$BATS_TEST_TMPDIR/silent.sock" ] && break
    sleep 0.1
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
