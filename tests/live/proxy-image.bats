#!/usr/bin/env bats
# Tests of the proxy image (images/proxy/, AD-95) with a real Podman: Squid
# intercepts TLS, checks the certificate of the server, and runs without
# rights. The servers are stubs with a throwaway CA; no real credential, no
# internet except for the images. Not part of `bats tests`; run:
#   bats tests/live/proxy-image.bats
# SBX_PROXY_IMAGE: image to test, default a build of images/proxy/Dockerfile
# shellcheck disable=SC2016,SC2030,SC2031

bats_require_minimum_version 1.5.0

STUB_IMAGE=docker.io/library/python:3-alpine

# certificate <name> <CA> <host name>: a server certificate in $CERTS
certificate() {
  printf 'subjectAltName=DNS:%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' \
    "$3" >"$CERTS/$1.ext"
  openssl req -new -newkey rsa:2048 -nodes -keyout "$CERTS/$1.key" \
    -out "$CERTS/$1.csr" -subj "/CN=$3" -config "$CERTS/ca.cnf" 2>/dev/null
  openssl x509 -req -in "$CERTS/$1.csr" -CA "$CERTS/$2.pem" -CAkey "$CERTS/$2.key" \
    -CAcreateserial -out "$CERTS/$1.pem" -days 2 -extfile "$CERTS/$1.ext" 2>/dev/null
}

setup_file() {
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC ID=sbxproxy$$ CERTS=$BATS_FILE_TMPDIR/certs
  # root in the container is root on the host then, which proves nothing
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  if [ -n "${SBX_PROXY_IMAGE:-}" ]; then
    export IMAGE=$SBX_PROXY_IMAGE
  else
    export IMAGE=localhost/$ID:test
    podman build -q -t "$IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  fi
  # another test file can pull the same image, which makes one of the two fail
  podman image exists "$STUB_IMAGE" || podman pull -q "$STUB_IMAGE" ||
    { sleep 10; podman pull -q "$STUB_IMAGE"; }

  # proxy: the CA of Squid; known, unknown: CAs of servers
  mkdir "$CERTS"
  printf '[req]\ndistinguished_name=dn\nprompt=no\n[dn]\nCN=test\n[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n' \
    >"$CERTS/ca.cnf"
  local ca
  for ca in proxy known unknown; do
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$CERTS/$ca.key" \
      -out "$CERTS/$ca.pem" -days 2 -subj "/CN=sbxctr test $ca" \
      -config "$CERTS/ca.cnf" -extensions ca 2>/dev/null
  done
  certificate good known good.test
  certificate forged unknown good.test
  certificate wrongname known other.test
  # the proxy is another user on the host
  chmod 644 "$CERTS/proxy.key"

  podman network create "$ID" >/dev/null
  podman run -d --name "$ID.stub" --network "$ID" -v "$CERTS:/certs:ro" \
    -v "$SRC/tests/tls-stub.py:/stub.py:ro" "$STUB_IMAGE" python3 /stub.py \
    8441:/certs/good.pem:/certs/good.key \
    8442:/certs/forged.pem:/certs/forged.key \
    8443:/certs/wrongname.pem:/certs/wrongname.key >/dev/null
  wait_log "$ID.stub" '^ready$'
  STUB_IP=$(podman inspect -f "{{(index .NetworkSettings.Networks \"$ID\").IPAddress}}" "$ID.stub")
  export STUB_IP
}

teardown_file() {
  podman rm -f -t 0 "$ID.stub" >/dev/null || true
  podman network rm "$ID" >/dev/null || true
  [ -n "${SBX_PROXY_IMAGE:-}" ] || podman rmi "$IMAGE" >/dev/null || true
}

setup() {
  PROXY=$ID.$BATS_TEST_NUMBER
  CONF=$BATS_TEST_TMPDIR/squid.conf
  squid_conf >"$CONF"
}

teardown() {
  # shown only when the test failed
  podman logs "$PROXY" 2>&1 | tail -n 40 || true
  podman rm -f -t 0 "$PROXY" >/dev/null || true
  podman volume rm -f "$PROXY" >/dev/null || true
}

# wait_log <container> <pattern>: waits up to 20 s for a line in its log
wait_log() {
  local i
  for ((i = 0; i < 200; i++)); do
    ! podman logs "$1" 2>&1 | grep -qE "$2" || return 0
    sleep 0.1
  done
  echo "no line '$2' in the log of $1" >&2
  return 1
}

# A small Squid file for these tests; squid-conf.bats tests the one of the image
squid_conf() {
  cat <<'EOF'
http_port 0.0.0.0:3128 ssl-bump tls-cert=/ca/proxy.pem tls-key=/ca/proxy.key generate-host-certificates=on dynamic_cert_mem_cache_size=4MB
sslcrtd_program /usr/lib/squid/security_file_certgen -s /tmp/ssl_db -M 4MB
tls_outgoing_options cafile=/ca/known.pem min-version=1.2
acl step1 at_step SslBump1
acl step2 at_step SslBump2
ssl_bump peek step1
ssl_bump stare step2
ssl_bump bump all
acl CONNECT method CONNECT
acl https proto HTTPS
acl allow dstdomain -n good.test
http_access deny !allow
http_access allow allow
http_access deny all
cache deny all
pid_filename none
pinger_enable off
shutdown_lifetime 1 seconds
cache_log /tmp/log/cache.log
access_log stdio:/tmp/log/access.log on-error=drop
access_log stdio:/dev/stdout on-error=drop
EOF
}

# start_proxy [podman option]...: the image with its own start command, and
# with the rights of the sandbox: none, and only /tmp and /dev/shm writable
start_proxy() {
  podman run -d --name "$PROXY" --network "$ID" --add-host "good.test:$STUB_IP" \
    --user 13:13 -p 127.0.0.1::3128 \
    --read-only --read-only-tmpfs=false --tmpfs /tmp --tmpfs /dev/shm \
    --cap-drop=all --security-opt=no-new-privileges \
    -v "$CONF:/config/squid.conf:ro" \
    -v "$CERTS/proxy.pem:/ca/proxy.pem:ro" -v "$CERTS/proxy.key:/ca/proxy.key:ro" \
    -v "$CERTS/known.pem:/ca/known.pem:ro" "$@" "$IMAGE" >/dev/null
  wait_log "$PROXY" 'Accepting .*bumped HTTP Socket connections'
}

# Adds the credential helper to the Squid file: good.test needs a credential, and the
# login headers of the client never pass. The helper knows only the host, so
# the file must refuse requests without TLS before it asks for a credential
use_credentials() {
  cat >"$CONF.credentials" <<'EOF'
external_acl_type credential ttl=1 negative_ttl=1 children-max=4 children-startup=1 %DST %note{connect_} %ssl::>sni /usr/local/bin/proxy-credential
acl remember_host annotate_client connect_="%>rd"
http_access allow CONNECT allow remember_host
acl has_credential external credential
acl has_auth note sbxauth_
acl has_key note sbxkey_
http_access deny !CONNECT !https
http_access deny !has_credential
request_header_access Authorization deny all
request_header_access X-Api-Key deny all
request_header_add Authorization "%'{sbxauth_}note" has_auth
request_header_add X-Api-Key "%'{sbxkey_}note" has_key
EOF
  # after the names and before the first http_access
  sed -i.bak "/^acl allow /r $CONF.credentials" "$CONF"
  podman volume create --opt type=tmpfs --opt device=tmpfs \
    --opt o=size=1m,mode=0700 "$PROXY" >/dev/null
}

# send_credentials <line>...: through a pipe into the volume of the proxy, as a tar
# archive for user 13. With keep-id, as in krun, it would be user 0
send_credentials() {
  printf '%s\n' "$@" end | python3 -c '
import io, sys, tarfile
data = sys.stdin.buffer.read()
with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as tar:
    info = tarfile.TarInfo("credentials")
    info.size, info.mode, info.uid, info.gid = len(data), 0o600, 13, 13
    tar.addfile(info, io.BytesIO(data))' | podman volume import "$PROXY" -
}

# request <port> <path> [curl option]...: through the proxy to the stub;
# prints headers and body
request() {
  local port=$1 path=$2
  shift 2
  curl -sS -i --max-time 20 --noproxy '' --cacert "$CERTS/proxy.pem" \
    -x "http://$(podman port "$PROXY" 3128/tcp)" "$@" "https://good.test:$port$path"
}

# The requests with path $1 that reached the stub
stub_got() {
  podman logs "$ID.stub" 2>/dev/null | grep -F "\"path\": \"$1\"" || true
}

@test "a server with a certificate of a known CA for its host name is reached" {
  start_proxy
  run -0 request 8441 "/$PROXY"
  [[ $output == *'stub answer'* ]]
  [ -n "$(stub_got "/$PROXY")" ]
}

@test "a server certificate from an unknown CA is refused" {
  start_proxy
  # -k: the client accepts everything, so only the proxy can refuse
  run -0 request 8442 "/$PROXY" -k
  [[ $output == *' 503 '*ERR_SECURE_CONNECT_FAIL* ]]
  [[ $output != *'stub answer'* ]]
  [ -z "$(stub_got "/$PROXY")" ]
  # The page names no reason, so the same server with its CA known is the proof
  podman rm -f -t 0 "$PROXY" >/dev/null
  cat "$CERTS/unknown.pem" "$CERTS/known.pem" >"$BATS_TEST_TMPDIR/both.pem"
  sed -i.bak 's|cafile=/ca/known.pem|cafile=/ca/both.pem|' "$CONF"
  start_proxy -v "$BATS_TEST_TMPDIR/both.pem:/ca/both.pem:ro"
  run -0 request 8442 "/$PROXY"
  [[ $output == *'stub answer'* ]]
}

@test "a server certificate for another host name is refused" {
  start_proxy
  run -0 request 8443 "/$PROXY" -k
  [[ $output == *' 503 '*SQUID_X509_V_ERR_DOMAIN_MISMATCH* ]]
  [[ $output != *'stub answer'* ]]
  [ -z "$(stub_got "/$PROXY")" ]
}

@test "the image runs with a read-only root file system and without capabilities" {
  start_proxy
  [ "$(podman inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$PROXY")" = true ]
  run -0 podman exec "$PROXY" cat /proc/1/comm /proc/1/status
  [ "${lines[0]}" = squid ]
  local set
  for set in CapInh CapPrm CapEff CapBnd CapAmb; do
    grep -qE "^$set:[[:space:]]+0+\$" <<<"$output" || { echo "$set is not empty" >&2; return 1; }
  done
  grep -qE '^NoNewPrivs:[[:space:]]+1$' <<<"$output"
  run ! podman exec "$PROXY" touch /usr/local/x /run/x /var/tmp/x
  run -0 request 8441 "/$PROXY"
}

@test "the proxy starts again after a restart, and TERM ends it with 0" {
  start_proxy
  podman stop -t 15 "$PROXY" >/dev/null
  [ "$(podman inspect -f '{{.State.ExitCode}}' "$PROXY")" = 0 ]
  podman start "$PROXY" >/dev/null
  local i
  for ((i = 0; i < 100; i++)); do
    ! request 8441 "/$PROXY" >/dev/null 2>&1 || break
    sleep 0.1
  done
  run -0 request 8441 "/$PROXY"
}

@test "the access log is in the file and in podman logs" {
  start_proxy
  run -0 request 8441 "/$PROXY"
  run -0 podman exec "$PROXY" cat /tmp/log/access.log
  [[ $output == *"/$PROXY "* ]]
  wait_log "$PROXY" "GET https://good.test:8441/$PROXY "
}

@test "a log that Squid cannot open does not stop the proxy" {
  # as /dev/stdout in krun
  sed -i.bak 's|stdio:/dev/stdout|stdio:/nowhere/log|' "$CONF"
  start_proxy
  run -0 request 8441 "/$PROXY"
  run -0 podman exec "$PROXY" grep -c "/$PROXY " /tmp/log/access.log
}

@test "a credential from the pipe replaces the login of the client, and a new one needs no restart" {
  use_credentials
  start_proxy -v "$PROXY:/run/credentials:ro"
  # the helper needs no Squid warning about reserved names
  run ! grep -i 'reserved' <<<"$(podman logs "$PROXY" 2>&1)"

  # without a credential, the request does not leave the proxy
  run -0 request 8441 "/$PROXY/none" -k -H 'Authorization: Bearer client'
  [[ $output == *' 403 '* ]]
  [ -z "$(stub_got "/$PROXY/none")" ]

  local n got
  for n in 1 2; do
    send_credentials "good.test Authorization: Bearer dummy $n" 'other.test X-Api-Key: dummy-other'
    # older than the ttl of 1 s
    sleep 2.5
    run -0 request 8441 "/$PROXY/$n" -H 'Authorization: Bearer client' -H 'X-Api-Key: client'
    [[ $output == *'stub answer'* ]]
    got=$(stub_got "/$PROXY/$n")
    [[ $got == *"[\"Authorization\", \"Bearer dummy $n\"]"* ]]
    [[ $got != *client* && $got != *dummy-other* && $got != *X-Api-Key* ]]
  done

  send_credentials 'good.test X-Api-Key: dummy-3'
  sleep 2.5
  run -0 request 8441 "/$PROXY/3" -H 'Authorization: Bearer client'
  got=$(stub_got "/$PROXY/3")
  [[ $got == *'["X-Api-Key", "dummy-3"]'* && $got != *Authorization* ]]

  # no credential for a request without TLS; 403 is the proxy, not the stub
  run -0 curl -sS -i --max-time 20 --noproxy '' \
    -x "http://$(podman port "$PROXY" 3128/tcp)" "http://good.test:8441/$PROXY/http"
  [[ $output == *' 403 '* ]]

  # no credential in a log
  run ! grep -E 'dummy|Bearer' <<<"$(podman logs "$PROXY" 2>&1)"
  run ! podman exec "$PROXY" grep -rE 'dummy|Bearer' /tmp/log
}

@test "credentials survive a restart of the proxy, and are gone after a stop" {
  use_credentials
  start_proxy -v "$PROXY:/run/credentials:ro"
  send_credentials 'good.test Authorization: Bearer dummy'
  podman exec "$PROXY" test -f /run/credentials/credentials
  run ! podman exec "$PROXY" touch /run/credentials/x
  podman restart -t 15 "$PROXY" >/dev/null
  podman exec "$PROXY" test -f /run/credentials/credentials
  podman stop -t 15 "$PROXY" >/dev/null
  podman start "$PROXY" >/dev/null
  run ! podman exec "$PROXY" test -f /run/credentials/credentials
}
