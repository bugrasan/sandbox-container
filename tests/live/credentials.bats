#!/usr/bin/env bats
# Tests of the credentials (AD-102) with a real Podman, age, and claude: from the age
# file through sbxctr into the proxy, and from there to the server. The server is a
# stub that plays api.anthropic.com, with a throwaway CA; the secret is a dummy, and
# age uses a throwaway key. Not part of `bats tests`; run:
#   bats tests/live/credentials.bats
# SBX_PROXY_IMAGE: image to test, default a build of images/proxy/Dockerfile
# SBX_AGENT_IMAGE: image to test, default a build of images/agent/Dockerfile
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

STUB_IMAGE=docker.io/library/python:3-alpine
API=api.anthropic.com
# what the server plays
NAMES=("$API" github.com {api,uploads,codeload}.github.com api.githubcopilot.com)

setup_file() {
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC NAME=sbxcred$$ SBXCTR=$BATS_FILE_TMPDIR/bin/sbxctr
  export AGENT_IMAGE=${SBX_AGENT_IMAGE:-localhost/$NAME-agent:test}
  export PROXY_IMAGE=localhost/$NAME:test CERTS=$BATS_FILE_TMPDIR/certs
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  mkdir "$BATS_FILE_TMPDIR/bin" "$CERTS"
  cp "${SBXCTR_BIN:-$SRC/target/bats/sbxctr}" "$SBXCTR"
  # age of the host, with a line per call
  printf '#!/bin/sh\necho "$1" >>"$AGE_LOG"\nexec "%s" "$@"\n' "$(command -v age)" >"$BATS_FILE_TMPDIR/bin/age"
  chmod +x "$BATS_FILE_TMPDIR/bin/age"
  [ -n "${SBX_AGENT_IMAGE:-}" ] ||
    podman build -q -t "$AGENT_IMAGE" -f "$SRC/images/agent/Dockerfile" "$SRC"
  local i
  for i in "$AGENT_IMAGE" "$STUB_IMAGE"; do
    podman image exists "$i" || podman pull -q "$i" || { sleep 10; podman pull -q "$i"; }
  done
  # Podman copies the image once for the user of the agent, which can take longer than
  # one test may
  podman run --rm --network none --userns keep-id:uid=1000,gid=1000 "$AGENT_IMAGE" true

  printf '[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=stub\n[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\nsubjectKeyIdentifier=hash\n' \
    >"$CERTS/ca.cnf"
  printf 'basicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\nauthorityKeyIdentifier=keyid\nsubjectAltName=%s\n' \
    "$(printf 'DNS:%s\n' "${NAMES[@]}" | paste -sd,)" >"$CERTS/stub.ext"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$CERTS/ca.key" -out "$CERTS/ca.pem" \
    -days 2 -config "$CERTS/ca.cnf" -extensions ca 2>/dev/null
  openssl req -new -newkey rsa:2048 -nodes -keyout "$CERTS/stub.key" \
    -out "$CERTS/stub.csr" -subj "/CN=$API" -config "$CERTS/ca.cnf" 2>/dev/null
  openssl x509 -req -in "$CERTS/stub.csr" -CA "$CERTS/ca.pem" -CAkey "$CERTS/ca.key" \
    -CAcreateserial -out "$CERTS/stub.pem" -days 2 -extfile "$CERTS/stub.ext" 2>/dev/null
  chmod 644 "$CERTS"/*

  # the image with changes for the stub: its CA, its private address, and no wait
  # for open connections at a stop, which lifecycle.bats has
  local base=$PROXY_IMAGE-base
  if [ -n "${SBX_PROXY_IMAGE:-}" ]; then
    podman tag "$SBX_PROXY_IMAGE" "$base"
  else
    podman build -q -t "$base" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  fi
  printf 'FROM %s\nUSER 0\nCOPY ca.pem /etc/ssl/certs/%s.0\nRUN sed -i -e "/^http_access deny private$/d" -e "s/^shutdown_lifetime .*/shutdown_lifetime 1 seconds/" /config/squid.conf\nUSER 13:13\n' \
    "$base" "$(openssl x509 -noout -hash -in "$CERTS/ca.pem")" >"$CERTS/Dockerfile"
  podman build -q -t "$PROXY_IMAGE" -f "$CERTS/Dockerfile" "$CERTS"

  # sbxctr reads them too, and would use these images instead of those of the tests
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  # init also locks the images, which these tests do not use: only that may fail
  "$SBXCTR" init --here --name "$NAME" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
  # it names the published images, so up would warn about those of the tests
  rm -f sbx-local/IMAGES.lock
}

teardown_file() {
  podman rmi "$PROXY_IMAGE" "$PROXY_IMAGE-base" >/dev/null || true
  # only the own build; setup_file has unset SBX_AGENT_IMAGE
  [ "$AGENT_IMAGE" != "localhost/$NAME-agent:test" ] || podman rmi "$AGENT_IMAGE" >/dev/null || true
}

setup() {
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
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
  printf '[project]\nname = "%s"\n[agent]\nimage = "%s"\n[proxy]\nmode = "dedicated"\nimage = "%s"\nallowed_hosts = ["github.com"]\n[proxy.credentials]\nage_identity = "%s"\n' \
    "$P" "$AGENT_IMAGE" "$PROXY_IMAGE" "$XDG_CONFIG_HOME/sbxctr/key.txt" >sbxctr.toml
  age-keygen -o "$XDG_CONFIG_HOME/sbxctr/key.txt" 2>/dev/null
  mkdir "$XDG_CONFIG_HOME/sbxctr/credentials.available"
  cp "$SRC"/credentials/* "$XDG_CONFIG_HOME/sbxctr/credentials.available/"
  "$SBXCTR" cred enable --yes claude
  give "$SECRET"
}

teardown() {
  # shown only when the test failed
  podman logs "$P.proxy" 2>&1 | tail -n 20 || true
  podman rm -f -t 0 "$P.stub" >/dev/null || true
  "$SBXCTR" down --now >/dev/null 2>&1 || podman rm -f -t 0 "$P.agent" "$P.proxy" >/dev/null || true
}

# give <secret>: writes the age file
give() { "$SBXCTR" cred set claude <<<"$1"; }

# The server, in the network behind the proxy, which resolves its names
start_stub() {
  podman run -d --name "$P.stub" --network "$P.proxy" \
    "${NAMES[@]/#/--network-alias=}" -v "$CERTS:/certs:ro" -v "$SRC/tests/tls-stub.py:/stub.py:ro" \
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

# The number of times that age was asked for the secrets
asked() { grep -cx -e -d "$AGE_LOG" || true; }

@test "AD-102 claude works with a secret that the agent does not have" {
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

# login <name> <secret>: a file of credentials/ instead of claude; an empty
# line takes its user
login() {
  "$SBXCTR" cred disable --yes claude
  case $1 in
    github-git) printf '\n%s\n' "$2" ;;
    *) printf '%s\n' "$2" ;;
  esac | "$SBXCTR" cred set "$1"
  "$SBXCTR" cred enable --yes "$1"
}

@test "AD-104 git and gh each use their own secret, and the agent has only a dummy" {
  login github-git git-secret
  login github-api api-secret
  "$SBXCTR" up
  start_stub
  # the stub is no Git server; only the login counts
  run ! agent env GIT_TERMINAL_PROMPT=0 git ls-remote https://github.com/o/r.git
  [ "$(logins /o/r.git/info/refs)" = "[\"Authorization\", \"Basic $(printf x-access-token:git-secret | base64)\"]" ]
  run agent gh api /from-gh
  [ "$(logins /from-gh)" = '["Authorization", "Bearer api-secret"]' ]
  # uploads to a release go to another host, with the same login
  agent curl -sS -m 20 https://uploads.github.com/up >/dev/null
  [ "$(logins /up)" = '["Authorization", "Bearer api-secret"]' ]
  run -0 agent gh auth token
  [ "$output" = sbxctr-dummy ]
  # no other program stands between them
  [ "$(agent sh -c 'command -v gh')" = /usr/bin/gh ]
  run ! agent git config --get-all credential.helper
}

@test "AD-114 copilot uses its own secret next to that of gh" {
  login github-copilot copilot-secret
  login github-api api-secret
  "$SBXCTR" up
  start_stub
  # the stub is no Copilot server, so the CLI ends after its first requests
  run ! agent copilot -p hi
  [ "$(logins /meta)" = '["Authorization", "Bearer copilot-secret"]' ]
  [ "$(logins /copilot_internal/user)" = '["Authorization", "Bearer api-secret"]' ]
  run -0 agent printenv COPILOT_GITHUB_TOKEN
  [ "$output" = github_pat_sbxctr_dummy ]
}

# status <url>: of the answer; the proxy gives its 403 as the server
# Without an answer, its error is in the output of a failed test
status() {
  agent curl -sS -o /dev/null -m 20 -w '%{http_code}%{stderr}%{url}: %{http_code} after %{time_total} s, connected after %{time_connect} s\n' \
    -H 'Authorization: Bearer own' "$1"
}

@test "AD-104 a file without a login opens its hosts, and no other host is open" {
  "$SBXCTR" up
  start_stub
  [ "$(status https://codeload.github.com/closed)" = 403 ]
  "$SBXCTR" cred enable --yes github-no-cred
  "$SBXCTR" up
  [ "$(status https://codeload.github.com/open)" = 200 ]
  podman logs "$P.stub" 2>/dev/null | grep -qF '"path": "/open"'
  [ -z "$(logins /open)" ]
  [ "$(status https://uploads.github.com/closed)" = 403 ]
  # at once, without up
  "$SBXCTR" cred disable --yes github-no-cred
  [ "$(status https://codeload.github.com/closed)" = 403 ]
  run ! grep -F /closed <<<"$(podman logs "$P.stub" 2>/dev/null)"
}

@test "AD-104 claude works with an API key, and asks nothing about it" {
  login claude-api-key sk-ant-api03-secret
  "$SBXCTR" up
  start_stub
  podman exec -d "$P.agent" timeout 50 claude -p hi
  local i
  for ((i = 0; i < 80; i++)); do
    [ -z "$(logins /v1/messages)" ] || break
    sleep 0.5
  done
  [ "$(logins /v1/messages)" = '["X-Api-Key", "sk-ant-api03-secret"]' ]
  # with a screen; the question about the folder would come before that about the key
  agent sh -c 'f=~/.claude.json; new=$(jq ".projects[\"/tmp\"].hasTrustDialogAccepted = true" $f) && printf "%s" "$new" >$f'
  podman exec -w /tmp -e TERM=xterm "$P.agent" sh -c \
    'timeout 20 script -qfc "stty cols 120 rows 40; claude" /tmp/screen </dev/null >/dev/null 2>&1' || true
  run -0 agent cat /tmp/screen
  [[ $output == *'API Usage Billing'* && $output != *'custom API key'* ]] ||
    { tr -cd '[:print:]\n' <<<"$output" | tail -c 1500 >&2; return 1; }
}

@test "AD-102 the secret is nowhere in the agent, nor on the disk or in a log" {
  "$SBXCTR" up
  run ! grep -r "$SECRET" "$XDG_CONFIG_HOME" .
  # neither in the environment, nor in a command line, nor in a file
  run -0 agent printenv CLAUDE_CODE_OAUTH_TOKEN
  [ "$output" = sk-ant-oat01-sbxctr-dummy ]
  podman exec -d "$P.agent" sleep 300
  run -0 agent sh -c 'cat /proc/[0-9]*/environ /proc/[0-9]*/cmdline 2>/dev/null | tr "\0" "\n"'
  [[ $output == *sbxctr-dummy* && $output != *"$SECRET"* ]]
  # the files that differ from the image, and those in its mounts
  local changed
  changed=$(podman diff --format json "$P.agent" | jq -r '(.added // []) + (.changed // []) | .[]')
  # the search finds something: the file that the script made
  run agent sh -c 'printf "%s\n" "$2" | tr "\n" "\0" | xargs -0 grep -lsF -d skip -- "$1"; grep -rlsF -- "$1" /workspaces' - hasCompletedOnboarding "$changed"
  [[ $output == */home/vscode/.claude.json* ]]
  run agent sh -c 'printf "%s\n" "$2" | tr "\n" "\0" | xargs -0 grep -lsF -d skip -- "$1"; grep -rlsF -- "$1" /workspaces /tmp /run /dev/shm' - "$SECRET" "$changed"
  [ -z "$output" ] || { echo "found in: $output" >&2; return 1; }
  [[ $(podman inspect "$P.agent") != *"$SECRET"* && $(podman inspect "$P.agent") != */run/credentials* ]]
  [[ $(podman inspect "$P.proxy") != *"$SECRET"* ]]
  run ! grep -F "$SECRET" <<<"$(podman logs "$P.proxy" 2>&1)"
}

@test "AD-102 the script for claude keeps the settings, and claude asks for no login" {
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

@test "AD-102 the credentials stay over a restart of the proxy" {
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

@test "AD-102 the credentials come back after stop and start" {
  "$SBXCTR" up
  "$SBXCTR" stop
  "$SBXCTR" start
  [ "$(asked)" = 2 ]
  start_stub
  [[ $(ask /start) == *200 ]]
  [ "$(logins /)" = "[\"Authorization\", \"Bearer $SECRET\"]" ]
}

@test "AD-102 the credentials come back after proxy-restart" {
  "$SBXCTR" up
  "$SBXCTR" proxy-restart
  [ "$(asked)" = 2 ]
  start_stub
  [[ $(ask /new) == *200 ]]
  [ "$(logins /)" = "[\"Authorization\", \"Bearer $SECRET\"]" ]
}

@test "AD-102 a proxy that lost its credentials refuses with a clear message, until up" {
  "$SBXCTR" up
  start_stub
  # as after a reboot
  podman stop "$P.proxy" >/dev/null
  podman start "$P.proxy" >/dev/null
  timeout 30 bash -c 'until podman healthcheck run "$1" >/dev/null 2>&1; do sleep 0.5; done' - "$P.proxy"
  run -0 ask /lost
  [[ $output == *"has no credential for $API"*'run "sbxctr up"'*403 ]]
  run agent claude -p hi
  [[ $output == *'sbxctr up'* ]]
  [ -z "$(podman logs "$P.stub" 2>/dev/null | grep -F '"path"' || true)" ]
  run -0 "$SBXCTR" up
  sleep 1.5
  [[ $(ask /again) == *200 ]]
}

@test "AD-102 a new secret needs no restart, and down removes the volume" {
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
  run ! grep -rlsF "$SECRET" "$(podman volume inspect -f '{{.Mountpoint}}' "$P.proxy.credentials")"
  podman rm -f -t 0 "$P.stub" >/dev/null
  "$SBXCTR" down
  run ! podman volume exists "$P.proxy.credentials"
}

# mine: a second credential, with a variable of its own
mine() {
  printf 'format = 1\n[env]\nMINE = "a b"\n[inject]\nhosts = ["github.com"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' \
    >"$XDG_CONFIG_HOME/sbxctr/credentials.available/mine.toml"
  "$SBXCTR" cred set mine <<<"$SECRET-mine"
  "$SBXCTR" cred enable --yes mine
}

@test "AD-102 enable reaches new sessions of the running agent, which stays the same" {
  "$SBXCTR" up
  local id
  id=$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.agent")
  mine
  "$SBXCTR" up
  [ "$(agent printenv MINE)" = 'a b' ]
  start_stub
  agent curl -sS -m 20 https://github.com/mine >/dev/null
  [ "$(logins /mine)" = "[\"X-Api-Key\", \"$SECRET-mine\"]" ]
  [ "$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.agent")" = "$id" ]
}

@test "AD-102 disable removes the variable from the running agent, which stays the same" {
  mine
  "$SBXCTR" up
  local id
  id=$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.agent")
  "$SBXCTR" cred disable --yes mine
  "$SBXCTR" up
  run ! agent printenv MINE
  run -0 agent printenv CLAUDE_CODE_OAUTH_TOKEN
  [ "$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.agent")" = "$id" ]
}

@test "TK-20 disable takes one login from the proxy at once, and keeps the other without age" {
  mine
  "$SBXCTR" up
  start_stub
  agent curl -sS -m 20 https://github.com/before >/dev/null
  [ "$(logins /before)" = "[\"X-Api-Key\", \"$SECRET-mine\"]" ]
  local id before
  id=$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.agent") before=$(asked)
  "$SBXCTR" cred disable --yes mine
  # github.com stays open, as allowed_hosts names it, and gets no login any more
  [ "$(status https://github.com/after)" = 200 ]
  [ -z "$(logins /after)" ]
  [[ $(ask /after-claude) == *200 ]]
  [ "$(logins /after-claude)" = "[\"Authorization\", \"Bearer $SECRET\"]" ]
  run ! grep -aF "$SECRET-mine" <(podman volume export "$P.proxy.credentials")
  "$SBXCTR" up
  [ "$(asked)" = "$before" ]
  [ "$(podman inspect -f '{{.Id}} {{.State.StartedAt}}' "$P.agent")" = "$id" ]
}

@test "AD-102 without the right key, up stops before the agent, and works again with it" {
  mv "$XDG_CONFIG_HOME/sbxctr/key.txt" "$BATS_TEST_TMPDIR/right"
  age-keygen -o "$XDG_CONFIG_HOME/sbxctr/key.txt" 2>/dev/null
  run -1 "$SBXCTR" up
  [[ $output == *"cannot decrypt $PWD/sbx-local/credentials.age"* ]]
  [ -z "$(podman ps -aq --filter "name=^$P\.agent\$")" ]
  cp "$BATS_TEST_TMPDIR/right" "$XDG_CONFIG_HOME/sbxctr/key.txt"
  run -0 "$SBXCTR" up
}

# term: writes term.py, which runs a command on a terminal
term() {
  cat >"$BATS_TEST_TMPDIR/term.py" <<'PY'
import os, pty, select, sys, time
# answers each question for a passphrase, one for a secret, and with y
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
    for question, answer in (b"not shown", b"tok-new"), (b"assphrase", b"pass"), (b"[y/N]", b"y"):
        if question in out:
            time.sleep(0.3)
            os.write(fd, answer + b"\n")
            out = b""
            break
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
}

@test "AD-102 a file with a passphrase can change to a key" {
  # with a passphrase, as age itself makes it; it asks on a terminal
  local age=$PWD/sbx-local/credentials.age
  printf '[claude]\nsecret = "old"\n' >"$BATS_TEST_TMPDIR/plain"
  term
  python3 -I "$BATS_TEST_TMPDIR/term.py" age -p -o "$age" "$BATS_TEST_TMPDIR/plain"
  grep -aq '^-> scrypt' "$age"
  python3 -I "$BATS_TEST_TMPDIR/term.py" "$SBXCTR" cred set claude
  [ "$(age -d -i "$XDG_CONFIG_HOME/sbxctr/key.txt" "$age")" = $'[claude]\nsecret = "tok-new"' ]
}

@test "AD-108 cred install and remove work on a terminal, with a passphrase" {
  term
  "$SBXCTR" cred disable --yes claude
  rm -f sbx-local/credentials.age
  sed -i.bak '/^age_identity/d' sbxctr.toml
  printf '[proxy.credentials]\nrepo = "%s"\nbranch = "%s"\n' "$SRC" "$(git -C "$SRC" rev-parse HEAD)" >"$XDG_CONFIG_HOME/sbxctr/config.toml"
  rm "$XDG_CONFIG_HOME"/sbxctr/credentials.available/*
  run -0 python3 -I "$BATS_TEST_TMPDIR/term.py" "$SBXCTR" cred install claude npm-no-cred
  [ -L sbx-local/credentials/claude.toml ] && [ -L sbx-local/credentials/npm-no-cred.toml ]
  grep -aq '^-> scrypt' sbx-local/credentials.age
  # enabled without a question: the proxy gets the login, with the passphrase
  run -0 python3 -I "$BATS_TEST_TMPDIR/term.py" "$SBXCTR" up
  [[ $(podman exec "$P.proxy" cat /run/credentials/credentials) == *'Authorization: Bearer tok-new'* ]]
  # one question, and the passphrase for the rest of the file, which is empty here
  run -0 python3 -I "$BATS_TEST_TMPDIR/term.py" "$SBXCTR" cred remove claude npm-no-cred
  [ -z "$(ls sbx-local/credentials)$(ls "$XDG_CONFIG_HOME/sbxctr/credentials.available")" ]
  [ ! -e sbx-local/credentials.age ]
  [ "$(podman inspect -f '{{.State.Status}}' "$P.proxy")" = running ]
  run ! podman exec "$P.proxy" test -s /run/credentials/credentials
}
