#!/usr/bin/env bats
# Tests of the CA of `sbxctr config ca` (AD-98) with a real Podman: the proxy
# reads its key as user 13 without keep-id, and the tools of the unchanged agent
# image accept the certificates that it makes. The servers are a stub with a
# throwaway CA; no real token, no internet except for the images. Not part of
# `bats tests`; run: bats tests/live/ca.bats
# SBX_PROXY_IMAGE: image to test, default a build of images/proxy/Dockerfile
# SBX_AGENT_IMAGE: image to test, default a build of images/agent/Dockerfile
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

PYTHON_IMAGE=docker.io/library/python:3-alpine
# its tools read other paths than those of Debian
REDHAT_IMAGE=registry.access.redhat.com/ubi9/ubi:latest
HOSTS=(good.test github.com api.github.com api.anthropic.com)
CERT=/etc/ssl/certs/ca-certificates.crt

setup_file() {
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC ID=sbxca$$ CERTS=$BATS_FILE_TMPDIR/certs CONF=$BATS_FILE_TMPDIR/squid.conf
  export SBXCTR=${SBXCTR_BIN:-$SRC/target/bats/sbxctr}
  export PROXY_IMAGE=${SBX_PROXY_IMAGE:-localhost/$ID:test}
  export AGENT_IMAGE=${SBX_AGENT_IMAGE:-localhost/$ID-agent:test}
  # root in the container is root on the host then, which proves nothing
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  local i
  [ -n "${SBX_PROXY_IMAGE:-}" ] ||
    podman build -q -t "$PROXY_IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  [ -n "${SBX_AGENT_IMAGE:-}" ] ||
    podman build -q -t "$AGENT_IMAGE" -f "$SRC/images/agent/Dockerfile" "$SRC"
  for i in "$PROXY_IMAGE" "$AGENT_IMAGE" "$PYTHON_IMAGE" "$REDHAT_IMAGE"; do
    # another test file can pull the same image, which makes one of the two fail
    podman image exists "$i" || podman pull -q "$i" || { sleep 10; podman pull -q "$i"; }
  done

  # the CA of the stub, and its certificate. Squid copies the key identifier of
  # the server, and Python 3.13 needs one; real servers have it
  mkdir "$CERTS"
  printf '[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=stub\n[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign\nsubjectKeyIdentifier=hash\n' \
    >"$CERTS/ca.cnf"
  { printf 'basicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\nauthorityKeyIdentifier=keyid\nsubjectAltName='
    printf 'DNS:%s,' "${HOSTS[@]}" | sed 's/,$//'; } >"$CERTS/stub.ext"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$CERTS/ca.key" -out "$CERTS/ca.pem" \
    -days 2 -config "$CERTS/ca.cnf" -extensions ca 2>/dev/null
  openssl req -new -newkey rsa:2048 -nodes -keyout "$CERTS/stub.key" \
    -out "$CERTS/stub.csr" -subj /CN=good.test -config "$CERTS/ca.cnf" 2>/dev/null
  openssl x509 -req -in "$CERTS/stub.csr" -CA "$CERTS/ca.pem" -CAkey "$CERTS/ca.key" \
    -CAcreateserial -out "$CERTS/stub.pem" -days 2 -extfile "$CERTS/stub.ext" 2>/dev/null
  chmod 644 "$CERTS"/*
  squid_conf >"$CONF"

  # no way out, as the network of an agent; the addresses must outlive a restart
  podman network create --internal --disable-dns "$ID" >/dev/null
  NET=$(podman network inspect -f '{{(index .Subnets 0).Subnet}}' "$ID")
  export NET=${NET%.*}
  podman run -d --name "$ID.stub" --network "$ID:ip=$NET.10" -v "$CERTS:/certs:ro" \
    -v "$SRC/tests/tls-stub.py:/stub.py:ro" "$PYTHON_IMAGE" \
    python3 /stub.py 443:/certs/stub.pem:/certs/stub.key >/dev/null
  wait_log "$ID.stub" '^ready$' 1

  export CA=$BATS_FILE_TMPDIR/xdg/sbxctr/ca
  XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/xdg "$SBXCTR" config ca
  start_proxy proxy 11 "$CA"
  # user and rights as in the sandbox
  start_client agent 11 "$CA" "$AGENT_IMAGE" --user 1000:1000 \
    --userns keep-id:uid=1000,gid=1000 --cap-drop=all --security-opt=no-new-privileges
}

teardown_file() {
  local c
  for c in $(podman ps -aq --filter "name=^$ID\."); do
    podman rm -f -t 0 "$c" >/dev/null || true
  done
  podman network rm "$ID" >/dev/null || true
  [ -n "${SBX_PROXY_IMAGE:-}" ] || podman rmi "$PROXY_IMAGE" >/dev/null || true
  [ -n "${SBX_AGENT_IMAGE:-}" ] || podman rmi "$AGENT_IMAGE" >/dev/null || true
}

teardown() {
  # shown only when the test failed
  podman exec "$ID.proxy" tail -n 20 /tmp/log/cache.log || true
  if [ -n "${UP:-}" ]; then
    (cd "$BATS_TEST_TMPDIR/project" && "$SBXCTR" down --now) >/dev/null 2>&1 ||
      podman rm -f -t 0 "$UP.agent" "$UP.proxy" >/dev/null || true
    # sbx-base/ is read-only, which would keep bats from removing it
    chmod -R u+rwx "$BATS_TEST_TMPDIR"
  fi
}

# wait_log <container> <pattern> <n>: waits up to 20 s for the nth such line
wait_log() {
  local i
  for ((i = 0; i < 200; i++)); do
    [ "$(podman logs "$1" 2>&1 | grep -cE "$2")" -lt "$3" ] || return 0
    sleep 0.1
  done
  echo "no line '$2' in the log of $1" >&2
  return 1
}

# A Squid file that intercepts TLS; Isolation 05 brings the one for users.
# sslproxy_cert_sign_hash: Go can refuse SHA-256 together with a P-384 key
squid_conf() {
  cat <<'CONF'
http_port 0.0.0.0:3128 ssl-bump tls-cert=/ca/ca-key.pem generate-host-certificates=on dynamic_cert_mem_cache_size=4MB
sslcrtd_program /usr/lib/squid/security_file_certgen -s /tmp/ssl_db -M 4MB
sslproxy_cert_sign_hash sha384
tls_outgoing_options cafile=/stub-ca.pem min-version=1.2
acl step1 at_step SslBump1
acl step2 at_step SslBump2
ssl_bump peek step1
ssl_bump stare step2
ssl_bump bump all
http_access allow all
cache deny all
pid_filename none
pinger_enable off
shutdown_lifetime 1 seconds
cache_log /tmp/log/cache.log
access_log none
CONF
}

READY='Accepting .*bumped HTTP Socket connections'

# start_proxy <name> <address> <folder of the CA>: as sbxctr starts it, as
# user 13 without keep-id
start_proxy() {
  local h hosts=()
  for h in "${HOSTS[@]}"; do hosts+=(--add-host "$h:$NET.10"); done
  podman run -d --name "$ID.$1" --network "$ID:ip=$NET.$2" "${hosts[@]}" --user 13:13 \
    --read-only --read-only-tmpfs=false --tmpfs /tmp --tmpfs /dev/shm \
    --cap-drop=all --security-opt=no-new-privileges \
    -v "$CONF:/config/squid.conf:ro" -v "$CERTS/ca.pem:/stub-ca.pem:ro" \
    -v "$3/ca-key.pem:/ca/ca-key.pem:ro" "$PROXY_IMAGE" >/dev/null
  wait_log "$ID.$1" "$READY" 1
}

# start_client <name> <address of the proxy> <folder of the CA> <image> [option]...
start_client() {
  local name=$1 proxy=http://$NET.$2:3128 ca=$3 image=$4
  shift 4
  podman run -d --init --name "$ID.$name" --network "$ID" -v "$ca/ca.pem:$CERT:ro" \
    -e HTTPS_PROXY="$proxy" -e https_proxy="$proxy" -e NODE_USE_ENV_PROXY=1 \
    -e SSL_CERT_FILE="$CERT" -e NODE_EXTRA_CA_CERTS="$CERT" \
    -e GIT_SSL_CAINFO="$CERT" -e REQUESTS_CA_BUNDLE="$CERT" \
    "$@" "$image" sleep infinity >/dev/null
}

# client <name> <command>...: runs a command in a client for at most 60 s
client() {
  local name=$1
  shift
  timeout 60 podman exec "$ID.$name" "$@"
}

# Fails unless a request whose path starts with $1 reached the stub
stub_got() {
  podman logs "$ID.stub" 2>/dev/null | grep -qF "\"path\": \"$1" ||
    { echo "the stub got no $1" >&2; return 1; }
}

GET='import sys, urllib.request; print(urllib.request.urlopen(sys.argv[1], timeout=20).read())'

@test "AD-98 the proxy reads the key as user 13 without keep-id, and cannot write it" {
  [ "$(stat -c %a "$CA" 2>/dev/null || stat -f %Lp "$CA")" = 700 ]
  run -0 podman exec "$ID.proxy" sh -c 'id -u; grep -c "PRIVATE KEY" /ca/ca-key.pem'
  [ "$output" = $'13\n2' ]
  run ! podman exec "$ID.proxy" sh -c 'echo x >>/ca/ca-key.pem'
}

@test "AD-98 curl, Python, and Node of the agent image accept the CA" {
  run -0 client agent curl -sS https://good.test/curl
  [ "$output" = 'stub answer' ]
  run -0 client agent python3 -c "$GET" https://good.test/python
  [[ $output == *'stub answer'* ]]
  run -0 client agent node -e \
    'fetch("https://good.test/node").then((r) => r.text()).then(console.log)'
  [[ $output == *'stub answer'* ]]
}

@test "AD-98 git of the agent image accepts the CA" {
  # the stub is no Git server, so only the request counts
  run ! client agent git ls-remote https://github.com/x/live.git
  stub_got '/x/live.git/info/refs'
}

@test "AD-98 gh of the agent image accepts the CA, also with the strict setting of Go" {
  run -0 client agent env GH_TOKEN=dummy gh api /gh-default
  [ "$output" = 'stub answer' ]
  # refuses P-256, and SHA-256 with a P-384 key; a Go without it ignores it
  run -0 client agent env GH_TOKEN=dummy GODEBUG=tlsauth=no256ecc gh api /gh-strict
  [ "$output" = 'stub answer' ]
}

@test "AD-98 claude of the agent image accepts the CA" {
  # the stub is no API, so only the request counts
  run client agent env HOME=/tmp ANTHROPIC_API_KEY=sk-ant-dummy claude -p hi
  stub_got /v1/messages
}

@test "AD-98 curl and Python of an image that is not based on Debian accept the CA" {
  start_client redhat 11 "$CA" "$REDHAT_IMAGE"
  run -0 client redhat curl -sS https://good.test/redhat
  [ "$output" = 'stub answer' ]
  run -0 client redhat python3 -c "$GET" https://good.test/redhat
  [[ $output == *'stub answer'* ]]
}

@test "AD-98 a replaced CA needs a restart of the proxy, and none of the agent" {
  local xdg=$BATS_TEST_TMPDIR/xdg
  local ca=$xdg/sbxctr/ca
  XDG_CONFIG_HOME=$xdg "$SBXCTR" config ca
  start_proxy proxy2 12 "$ca"
  start_client python 12 "$ca" "$PYTHON_IMAGE"
  run -0 client python python3 -c "$GET" https://good.test/first
  # requests has a list of its own, and pip carries a copy of requests
  run -0 client python python3 -c \
    'from pip._vendor import requests; print(requests.get("https://good.test/requests", timeout=20).text)'
  [[ $output == *'stub answer'* ]]

  XDG_CONFIG_HOME=$xdg "$SBXCTR" config ca --replace
  # the client sees the new CA at once, the proxy still has the old key
  run client python cat "$CERT"
  [ "$output" = "$(cat "$ca/ca.pem")" ]
  run ! client python python3 -c "$GET" https://good.test/between
  [[ $output == *CERTIFICATE_VERIFY_FAILED* ]]
  podman restart "$ID.proxy2" >/dev/null
  wait_log "$ID.proxy2" "$READY" 2
  run -0 client python python3 -c "$GET" https://good.test/second
}

@test "AD-98 up gives the agent only the certificate, and --replace keeps the containers" {
  local dir=$BATS_TEST_TMPDIR/project
  # Podman reads its own settings there, too
  mkdir "$BATS_TEST_TMPDIR/xdg"
  ln -s "${XDG_CONFIG_HOME:-$HOME/.config}/containers" "$BATS_TEST_TMPDIR/xdg/containers"
  export XDG_CONFIG_HOME=$BATS_TEST_TMPDIR/xdg UP=${ID}up
  # sbxctr reads them too
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  local ca=$XDG_CONFIG_HOME/sbxctr/ca
  mkdir "$dir"
  cd "$dir"
  # init also locks the images, which this test does not use: only that may fail
  "$SBXCTR" init --here --name "$UP" --base-repo "$SRC" \
    --base-ref "$(git -C "$SRC" rev-parse HEAD)" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
  printf '[project]\nname = "%s"\n[agent]\nimage = "%s"\n[proxy]\nmode = "dedicated"\nimage = "%s"\n' \
    "$UP" "$PYTHON_IMAGE" "$PROXY_IMAGE" >sbxctr.toml
  # this agent has no Git, which is only a warning
  "$SBXCTR" up

  # a line of the key: the proxy has it, and the agent has it nowhere
  local key
  key=$(sed -n 2p "$ca/ca-key.pem")
  [ "${#key}" -eq 64 ]
  podman exec "$UP.proxy" grep -qF "$key" /ca/ca-key.pem
  podman exec "$UP.agent" cat "$CERT" | cmp - "$ca/ca.pem"
  run podman exec "$UP.agent" sh -c \
    'grep -rlF "$1" /etc /home /root /run /tmp /var /workspaces /proc/1/environ 2>/dev/null; grep ca-key /proc/self/mountinfo; ls -d /ca' sh "$key"
  [ "$output" = 'ls: /ca: No such file or directory' ]
  run ! podman exec "$UP.agent" sh -c 'echo x >>"$1"' sh "$CERT"

  local ids='{{.Id}}' start='{{.State.StartedAt}}' id agent proxy
  id=$(podman inspect --format "$ids" "$UP.agent" "$UP.proxy")
  agent=$(podman inspect --format "$start" "$UP.agent")
  proxy=$(podman inspect --format "$start" "$UP.proxy")
  run -0 "$SBXCTR" config ca --replace
  [[ $output == *"$UP.proxy Restarted"* ]]
  # of all proxies on this host, only the one with this CA
  [ "$(grep -c Restarted <<<"$output")" -eq 1 ]
  podman exec "$UP.agent" cat "$CERT" | cmp - "$ca/ca.pem"
  podman exec "$UP.proxy" cat /ca/ca-key.pem | cmp - "$ca/ca-key.pem"
  [ "$(podman inspect --format "$ids" "$UP.agent" "$UP.proxy")" = "$id" ]
  [ "$(podman inspect --format "$start" "$UP.agent")" = "$agent" ]
  [ "$(podman inspect --format "$start" "$UP.proxy")" != "$proxy" ]
}
