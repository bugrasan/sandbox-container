#!/usr/bin/env bats
# Tests of the tokens (AD-102) with a real Podman, age, and claude: from the age
# file through sbxctr into the proxy, and from there to the server. The server is a
# stub that plays api.anthropic.com, with a throwaway CA; the token is a dummy, and
# age uses a throwaway key. Not part of `bats tests`; run:
#   bats tests/live/tokens.bats
# SBX_PROXY_IMAGE: image to test, default a build of images/proxy/Dockerfile
# SBX_AGENT_IMAGE: image to test, default the published one
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

STUB_IMAGE=docker.io/library/python:3-alpine
API=api.anthropic.com

setup_file() {
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC NAME=sbxtok$$ SBXCTR=$BATS_FILE_TMPDIR/bin/sbxctr
  export AGENT_IMAGE=${SBX_AGENT_IMAGE:-ghcr.io/bugrasan/sbx-agent:1}
  export PROXY_IMAGE=localhost/$NAME:test CERTS=$BATS_FILE_TMPDIR/certs
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  mkdir "$BATS_FILE_TMPDIR/bin" "$CERTS"
  cp "${SBXCTR_BIN:-$SRC/target/bats/sbxctr}" "$SBXCTR"
  # age of the host, with a line per call
  printf '#!/bin/sh\necho "$1" >>"$AGE_LOG"\nexec "%s" "$@"\n' "$(command -v age)" >"$BATS_FILE_TMPDIR/bin/age"
  chmod +x "$BATS_FILE_TMPDIR/bin/age"
  local i
  for i in "$AGENT_IMAGE" "$STUB_IMAGE"; do
    podman image exists "$i" || podman pull -q "$i" || { sleep 10; podman pull -q "$i"; }
  done

  printf '[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=stub\n[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\nsubjectKeyIdentifier=hash\n' \
    >"$CERTS/ca.cnf"
  printf 'basicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\nauthorityKeyIdentifier=keyid\nsubjectAltName=DNS:%s,DNS:github.com\n' \
    "$API" >"$CERTS/stub.ext"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$CERTS/ca.key" -out "$CERTS/ca.pem" \
    -days 2 -config "$CERTS/ca.cnf" -extensions ca 2>/dev/null
  openssl req -new -newkey rsa:2048 -nodes -keyout "$CERTS/stub.key" \
    -out "$CERTS/stub.csr" -subj "/CN=$API" -config "$CERTS/ca.cnf" 2>/dev/null
  openssl x509 -req -in "$CERTS/stub.csr" -CA "$CERTS/ca.pem" -CAkey "$CERTS/ca.key" \
    -CAcreateserial -out "$CERTS/stub.pem" -days 2 -extfile "$CERTS/stub.ext" 2>/dev/null
  chmod 644 "$CERTS"/*

  # the image with two changes for the stub: its CA, and its private address
  local base=$PROXY_IMAGE-base
  if [ -n "${SBX_PROXY_IMAGE:-}" ]; then
    podman tag "$SBX_PROXY_IMAGE" "$base"
  else
    podman build -q -t "$base" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  fi
  printf 'FROM %s\nUSER 0\nCOPY ca.pem /etc/ssl/certs/%s.0\nRUN sed -i "/^http_access deny private$/d" /config/squid.conf\nUSER 13:13\n' \
    "$base" "$(openssl x509 -noout -hash -in "$CERTS/ca.pem")" >"$CERTS/Dockerfile"
  podman build -q -t "$PROXY_IMAGE" -f "$CERTS/Dockerfile" "$CERTS"

  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  # init also locks the images, which these tests do not use: only that may fail
  "$SBXCTR" init --here --name "$NAME" --base-repo "$SRC" \
    --base-ref "$(git -C "$SRC" rev-parse HEAD)" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
}

teardown_file() {
  podman rmi "$PROXY_IMAGE" "$PROXY_IMAGE-base" >/dev/null || true
  # sbx-base/ is read-only, which would keep bats from removing it
  chmod -R u+rwx "$BATS_FILE_TMPDIR" || true
}

setup() {
  P=${NAME}x$BATS_TEST_NUMBER SECRET=sk-ant-oat01-secret$RANDOM$RANDOM
  export AGE_LOG=$BATS_TEST_TMPDIR/age.log PATH=$BATS_FILE_TMPDIR/bin:$PATH
  # Podman reads its own config from there too
  local config=${XDG_CONFIG_HOME:-$HOME/.config}/containers
  export XDG_CONFIG_HOME=$BATS_TEST_TMPDIR/xdg
  : >"$AGE_LOG"
  mkdir -p "$XDG_CONFIG_HOME/sbxctr"
  [ ! -e "$config" ] || ln -s "$config" "$XDG_CONFIG_HOME/containers"
  cp -R "$BATS_FILE_TMPDIR/project" "$BATS_TEST_TMPDIR/project"
  cd "$BATS_TEST_TMPDIR/project" || return
  printf '[project]\nname = "%s"\n[agent]\nimage = "%s"\n[proxy]\nimage = "%s"\n[tokens]\nuse = ["claude"]\nidentity = "%s"\n' \
    "$P" "$AGENT_IMAGE" "$PROXY_IMAGE" "$XDG_CONFIG_HOME/sbxctr/key.txt" >sbxctr.toml
  age-keygen -o "$XDG_CONFIG_HOME/sbxctr/key.txt" 2>/dev/null
  give "$SECRET"
}

teardown() {
  # shown only when the test failed
  podman logs "$P.proxy" 2>&1 | tail -n 20 || true
  podman rm -f -t 0 "$P.stub" >/dev/null || true
  "$SBXCTR" down --now >/dev/null 2>&1 || podman rm -f -t 0 "$P.agent" "$P.proxy" >/dev/null || true
  chmod -R u+rwx "$BATS_TEST_TMPDIR" || true
}

# give <token>: writes the age file
give() { "$SBXCTR" config tokens claude <<<"$1"; }

# The server, in the network behind the proxy, which resolves its names
start_stub() {
  podman run -d --name "$P.stub" --network "$P.proxy" --network-alias "$API" \
    --network-alias github.com -v "$CERTS:/certs:ro" -v "$SRC/tests/tls-stub.py:/stub.py:ro" \
    "$STUB_IMAGE" python3 /stub.py 443:/certs/stub.pem:/certs/stub.key >/dev/null
  local i
  for ((i = 0; i < 100; i++)); do
    ! podman logs "$P.stub" 2>&1 | grep -q '^ready$' || return 0
    sleep 0.1
  done
  return 1
}

# The login headers of the requests with path $1 that reached the server
logins() {
  podman logs "$P.stub" 2>/dev/null | grep -F "\"path\": \"$1" |
    grep -oiE '\["(authorization|x-api-key)", "[^"]*"\]' | sort -u
}

# agent <command>...: in the agent, for at most 60 s
agent() { podman exec "$P.agent" timeout 60 "$@"; }

# The status and the page of a request of the agent to the API
ask() { agent curl -sS -m 20 -w '%{http_code}' -H 'Authorization: Bearer own' "https://$API$1"; }

# The number of times that age was asked for the tokens
asked() { grep -cx -e -d "$AGE_LOG" || true; }

@test "AD-102 claude works with a token that the agent does not have" {
  "$SBXCTR" up
  start_stub
  # the stub is no API, so only the first request counts; claude would try again
  podman exec -d "$P.agent" timeout 50 claude -p hi
  local i
  for ((i = 0; i < 80; i++)); do
    [ -z "$(logins /v1/messages)" ] || break
    sleep 0.5
  done
  [ "$(logins /v1/messages)" = "[\"Authorization\", \"Bearer $SECRET\"]" ]
  # another allowed host gets no login at all
  agent curl -sS -m 20 -H 'Authorization: Bearer own' https://github.com/other >/dev/null
  podman logs "$P.stub" 2>/dev/null | grep -qF '"path": "/other"'
  [ -z "$(logins /other)" ]
}

@test "AD-102 the token is nowhere in the agent, nor on the disk or in a log" {
  "$SBXCTR" up
  run ! grep -r "$SECRET" "$XDG_CONFIG_HOME" .
  # neither in the environment, nor in a command line, nor in a file
  run -0 agent printenv CLAUDE_CODE_OAUTH_TOKEN
  [ "$output" = sk-ant-oat01-sbxctr-dummy ]
  podman exec -d "$P.agent" sleep 300
  run -0 agent sh -c 'cat /proc/[0-9]*/environ /proc/[0-9]*/cmdline 2>/dev/null | tr "\0" "\n"'
  [[ $output == *sbxctr-dummy* && $output != *"$SECRET"* ]]
  # the files of the image are older than the token; the key of the tool is there
  # to show that the search finds something
  local find='find / \( -path /proc -o -path /sys \) -prune -o -type f -mmin -10 -exec grep -lsF -- "$1" {} +'
  run podman exec "$P.agent" sh -c "$find" - hasCompletedOnboarding
  [[ $output == */home/vscode/.claude.json* ]]
  # stdout has the files, stderr the folders that the agent cannot open
  run --separate-stderr podman exec "$P.agent" sh -c "$find" - "$SECRET"
  [ -z "$output" ] || { echo "found in: $output" >&2; return 1; }
  [[ $(podman inspect "$P.agent") != *"$SECRET"* && $(podman inspect "$P.agent") != */run/tokens* ]]
  [[ $(podman inspect "$P.proxy") != *"$SECRET"* ]]
  run ! grep -F "$SECRET" <<<"$(podman logs "$P.proxy" 2>&1)"
}

@test "AD-102 the tool of claude keeps the settings, and claude asks for no login" {
  "$SBXCTR" up
  run -0 agent jq -r '.hasCompletedOnboarding, .installMethod' /home/vscode/.claude.json
  [ "$output" = $'true\nnative' ]
  # a file of the user in mnt-home/, and a second run
  echo '{"mine": 1, "hasCompletedOnboarding": false}' >mnt-home/.claude.json
  "$SBXCTR" config mounts
  "$SBXCTR" up
  [ "$(jq -c . mnt-home/.claude.json)" = '{"mine":1,"hasCompletedOnboarding":true}' ]
  local before
  before=$(cat mnt-home/.claude.json)
  run -0 "$SBXCTR" up
  [[ $output != *warning* ]]
  [ "$(cat mnt-home/.claude.json)" = "$before" ]
  run -0 agent sh -c 'ls /tmp/tmp.* 2>/dev/null | wc -l'
  [ "$output" = 0 ]
}

# The proxy waits up to 15 s for open connections when it stops, so these tests
# have few requests before a stop, and one stop each

@test "AD-102 the tokens stay over a restart of the proxy" {
  "$SBXCTR" up
  [ "$(asked)" = 1 ]
  "$SBXCTR" up
  [ "$(asked)" = 1 ]
  podman restart "$P.proxy" >/dev/null
  timeout 30 bash -c 'until podman healthcheck run "$1" >/dev/null 2>&1; do sleep 0.5; done' - "$P.proxy"
  start_stub
  [[ $(ask /restart) == *200 ]]
  [ "$(logins /)" = "[\"Authorization\", \"Bearer $SECRET\"]" ]
  "$SBXCTR" up
  [ "$(asked)" = 1 ]
}

@test "AD-102 the tokens come back after stop and start" {
  "$SBXCTR" up
  "$SBXCTR" stop
  "$SBXCTR" start
  [ "$(asked)" = 2 ]
  start_stub
  [[ $(ask /start) == *200 ]]
  [ "$(logins /)" = "[\"Authorization\", \"Bearer $SECRET\"]" ]
}

@test "AD-102 the tokens come back after proxy-restart" {
  "$SBXCTR" up
  "$SBXCTR" proxy-restart
  [ "$(asked)" = 2 ]
  start_stub
  [[ $(ask /new) == *200 ]]
  [ "$(logins /)" = "[\"Authorization\", \"Bearer $SECRET\"]" ]
}

@test "AD-102 a proxy that lost its tokens refuses with a clear message, until up" {
  "$SBXCTR" up
  start_stub
  # as after a reboot
  podman stop "$P.proxy" >/dev/null
  podman start "$P.proxy" >/dev/null
  timeout 30 bash -c 'until podman healthcheck run "$1" >/dev/null 2>&1; do sleep 0.5; done' - "$P.proxy"
  run -0 ask /lost
  [[ $output == *"has no token for $API"*'run "sbxctr up"'*403 ]]
  run agent claude -p hi
  [[ $output == *'sbxctr up'* ]]
  [ -z "$(podman logs "$P.stub" 2>/dev/null | grep -F '"path"' || true)" ]
  run -0 "$SBXCTR" up
  sleep 1.5
  [[ $(ask /again) == *200 ]]
}

@test "AD-102 a new token needs no restart, and down removes the volume" {
  "$SBXCTR" up
  start_stub
  local id
  id=$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.proxy" "$P.agent")
  give "${SECRET}new"
  "$SBXCTR" up
  [ "$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.proxy" "$P.agent")" = "$id" ]
  sleep 4
  [[ $(ask /new) == *200 ]]
  [ "$(logins /new)" = "[\"Authorization\", \"Bearer ${SECRET}new\"]" ]
  # only in memory: nothing on the disk of the host
  run ! grep -rlsF "$SECRET" "$(podman volume inspect -f '{{.Mountpoint}}' "$P.tokens")"
  podman rm -f -t 0 "$P.stub" >/dev/null
  "$SBXCTR" down
  run ! podman volume exists "$P.tokens"
}

@test "AD-102 without the right key, up stops before the agent, and works again with it" {
  mv "$XDG_CONFIG_HOME/sbxctr/key.txt" "$BATS_TEST_TMPDIR/right"
  age-keygen -o "$XDG_CONFIG_HOME/sbxctr/key.txt" 2>/dev/null
  run -1 "$SBXCTR" up
  [[ $output == *"cannot decrypt $XDG_CONFIG_HOME/sbxctr/tokens.age"* ]]
  [ -z "$(podman ps -aq --filter "name=^$P\.agent\$")" ]
  cp "$BATS_TEST_TMPDIR/right" "$XDG_CONFIG_HOME/sbxctr/key.txt"
  run -0 "$SBXCTR" up
}

@test "AD-102 a file with a passphrase can change to a key" {
  # with a passphrase, as age itself makes it; it asks on a terminal
  local age=$XDG_CONFIG_HOME/sbxctr/tokens.age
  printf '[claude]\ntoken = "old"\n' >"$BATS_TEST_TMPDIR/plain"
  cat >"$BATS_TEST_TMPDIR/term.py" <<'PY'
import os, pty, select, sys, time
# answers each question for a passphrase, and one for a token
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
out, end = b"", time.time() + 30
while time.time() < end:
    try:
        if select.select([fd], [], [], 0.2)[0]:
            out += os.read(fd, 4096)
    except OSError:
        break
    if b"assphrase" in out or b"not shown" in out:
        time.sleep(0.3)
        os.write(fd, b"tok-new\n" if b"not shown" in out else b"pass\n")
        out = b""
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
  python3 -I "$BATS_TEST_TMPDIR/term.py" age -p -o "$age" "$BATS_TEST_TMPDIR/plain"
  grep -aq '^-> scrypt' "$age"
  python3 -I "$BATS_TEST_TMPDIR/term.py" "$SBXCTR" config tokens claude
  [ "$(age -d -i "$XDG_CONFIG_HOME/sbxctr/key.txt" "$age")" = $'[claude]\ntoken = "tok-new"' ]
}
