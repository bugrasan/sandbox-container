#!/usr/bin/env bats
# Tests of the rules of the proxy image (images/proxy/squid.conf and
# allowed-hosts, AD-99) with a real Podman. The servers are stubs with a
# throwaway CA; no real credential, no internet except for the images. Not part of
# `bats tests`; run:
#   bats tests/live/squid-conf.bats
# SBX_PROXY_IMAGE: test the files of this checkout in this image; default a
# build of images/proxy/Dockerfile
# shellcheck disable=SC2016,SC2030,SC2031

bats_require_minimum_version 1.5.0

STUB_IMAGE=docker.io/library/python:3-alpine
NAMES=(ok.test sub.ok.test wide.test sub.wide.test notwide.test denied.test forged.test lan.test)

# certificate <name> <CA>: a server certificate for all names of the stubs
certificate() {
  local names
  names=$(printf ',DNS:%s' "${NAMES[@]}")
  printf 'subjectAltName=%s\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' \
    "${names#,}" >"$CERTS/$1.ext"
  openssl req -new -newkey rsa:2048 -nodes -keyout "$CERTS/$1.key" \
    -out "$CERTS/$1.csr" -subj "/CN=stub" -config "$CERTS/ca.cnf" 2>/dev/null
  openssl x509 -req -in "$CERTS/$1.csr" -CA "$CERTS/$2.pem" -CAkey "$CERTS/$2.key" \
    -CAcreateserial -out "$CERTS/$1.pem" -days 2 -extfile "$CERTS/$1.ext" 2>/dev/null
}

# stub <name> <network> <certificate> <host name>...: a server on the ports 443
# and 8443; Podman's DNS gives its address for the host names
stub() {
  local name=$1 net=$2 cert=$3 aliases=() h
  shift 3
  for h in "$@"; do aliases+=(--network-alias "$h"); done
  podman run -d --name "$ID.$name" --network "$net" "${aliases[@]}" -v "$CERTS:/certs:ro" \
    -v "$SRC/tests/tls-stub.py:/stub.py:ro" "$STUB_IMAGE" python3 /stub.py \
    "443:/certs/$cert.pem:/certs/$cert.key" "8443:/certs/$cert.pem:/certs/$cert.key" >/dev/null
  wait_log "$ID.$name" '^ready$'
}

setup_file() {
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC ID=sbxsquid$$ CERTS=$BATS_FILE_TMPDIR/certs
  # root in the container is root on the host then, which proves nothing
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  if [ -n "${SBX_PROXY_IMAGE:-}" ]; then
    export IMAGE=$SBX_PROXY_IMAGE
  else
    export IMAGE=localhost/$ID:test
    podman build -q -t "$IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  fi
  podman image exists "$STUB_IMAGE" || podman pull -q "$STUB_IMAGE"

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
  cat "$CERTS/proxy.key" "$CERTS/proxy.pem" >"$CERTS/ca-key.pem"
  chmod 0644 "$CERTS"/*
  certificate good known
  certificate forged unknown
  chmod 0644 "$CERTS"/*

  # A range for documentation: the rule against private addresses has no reason
  # to name it, so these stubs count as servers on the internet
  podman network create --subnet 203.0.113.0/24 "$ID" >/dev/null
  podman network create "$ID.lan" >/dev/null
  stub ok "$ID" good ok.test wide.test sub.wide.test
  stub other "$ID" good denied.test sub.ok.test notwide.test
  stub forged "$ID" forged forged.test
  stub lan "$ID.lan" good lan.test
}

teardown_file() {
  podman rm -f -t 0 "$ID.ok" "$ID.other" "$ID.forged" "$ID.lan" >/dev/null || true
  podman network rm "$ID" "$ID.lan" >/dev/null || true
  [ -n "${SBX_PROXY_IMAGE:-}" ] || podman rmi "$IMAGE" >/dev/null || true
}

setup() {
  PROXY=$ID.$BATS_TEST_NUMBER
  CONF=$BATS_TEST_TMPDIR/squid.conf
  HOSTS=$BATS_TEST_TMPDIR/allowed-hosts
  printf '%s\n' ok.test .wide.test forged.test lan.test >"$HOSTS"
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

# start_proxy [podman option]...: with the rights and the user mapping of the
# sandbox. It mounts $CONF and $HOSTS when they exist, as sbxctr does
start_proxy() {
  local mounts=() conf=$CONF hosts=$HOSTS
  if [ -n "${SBX_PROXY_IMAGE:-}" ]; then
    [ -e "$conf" ] || conf=$SRC/images/proxy/squid.conf
    [ -e "$hosts" ] || hosts=$SRC/images/proxy/allowed-hosts
    mounts+=(-v "$SRC/images/proxy/ERR_SBX_NO_CREDENTIAL:/usr/share/squid/errors/templates/ERR_SBX_NO_CREDENTIAL:ro")
    [[ $* == */config/mode.conf* ]] || mounts+=(-v "$SRC/images/proxy/mode.conf:/config/mode.conf:ro")
    # a test with credentials mounts its own list
    [[ $* == */config/credential-hosts* ]] ||
      mounts+=(-v "$SRC/images/proxy/credential-hosts:/config/credential-hosts:ro")
  fi
  [ ! -e "$conf" ] || mounts+=(-v "$conf:/config/squid.conf:ro")
  [ ! -e "$hosts" ] || mounts+=(-v "$hosts:/config/allowed-hosts:ro")
  # the CA of the stubs joins the public CAs, by the name that OpenSSL looks up
  local hash
  hash=$(openssl x509 -noout -hash -in "$CERTS/known.pem")
  podman run -d --name "$PROXY" --network "$ID" --network "$ID.lan" \
    --user 13:13 -p 127.0.0.1::3128 \
    --read-only --read-only-tmpfs=false --tmpfs /tmp --tmpfs /tmp/log:size=1m \
    --tmpfs /dev/shm:size=64m --cap-drop=all --security-opt=no-new-privileges \
    -v "$CERTS/ca-key.pem:/ca/ca-key.pem:ro" \
    -v "$CERTS/known.pem:/etc/ssl/certs/$hash.0:ro" \
    "${mounts[@]}" "$@" "$IMAGE" >/dev/null
  wait_log "$PROXY" 'Accepting .*bumped HTTP Socket connections'
  ADDRESS=$(podman port "$PROXY" 3128/tcp)
}

# get <url> [curl option]...: through the proxy; prints headers and body. The
# answer to a CONNECT is not shown
get() {
  local url=$1
  shift
  curl -sS -i --suppress-connect-headers --max-time 20 --noproxy '' \
    --cacert "$CERTS/proxy.pem" -x "http://$ADDRESS" "$@" "$url"
}

# got <stub> <path>: the requests with this path that reached the stub
got() {
  podman logs "$ID.$1" 2>/dev/null | grep -F "\"path\": \"$2\"" || true
}

reached() {
  run -0 get "https://$1/$PROXY"
  [[ $output == *' 200 '*'stub answer'* ]]
}

# refused <url> [curl option]...: by the rules of Squid, with 403
refused() {
  run get "$@"
  [[ $output == *' 403'* && $output != *'stub answer'* ]] || {
    echo "not refused: $*" >&2
    return 1
  }
}

# websocket <host> <path> [header] [name of the protocol]: asks for a WebSocket
# through the proxy, then sends a line; prints everything that comes back. Without
# -no_ign_eof, an open connection lasts until the timeout
websocket() {
  local out=$BATS_TEST_TMPDIR/websocket
  : >"$out"
  {
    printf 'GET %s HTTP/1.1\r\nHost: %s\r\nConnection: Upgrade\r\nUpgrade: %s\r\n' "$2" "$1" "${4:-websocket}"
    printf 'Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: eA==\r\n%s\r\n' "${3:+$3$'\r\n'}"
    came ' 101 | 403 '
    echo secret-frame
    came 'echo secret-frame| 403 '
  } | timeout 20 openssl s_client -quiet -no_ign_eof -verify_quiet -verify_return_error \
    -CAfile "$CERTS/proxy.pem" -proxy "$ADDRESS" -connect "$1:443" -servername "$1" >"$out" 2>&1
  cat "$out"
}

# came <pattern>: waits up to 10 s until the answer for websocket has it; the end of
# the input would end the connection before
came() {
  local i
  for ((i = 0; i < 100; i++)); do
    ! grep -qE "$1" "$BATS_TEST_TMPDIR/websocket" || return 0
    sleep 0.1
  done
}

@test "the image works without a mount except the CA, and Squid gives no warning" {
  rm "$HOSTS"
  start_proxy
  refused "https://ok.test/$PROXY"
  # no_suid: Squid tries to change its user, which it may not do in the sandbox
  run ! grep -E 'WARNING|ERROR|FATAL' <<<"$(podman logs "$PROXY" 2>&1 | grep -v 'WARNING: no_suid: ')"
  run -0 podman exec "$PROXY" squid -k parse -f /config/squid.conf
  run ! grep -E 'WARNING|ERROR|FATAL' <<<"$output"
}

@test "a listed host is reached, and with a leading dot also its subdomains" {
  start_proxy
  reached ok.test
  reached OK.test
  reached wide.test
  reached sub.wide.test
}

@test "a host that is not listed is refused, also one with a similar name" {
  start_proxy
  local h
  for h in denied.test sub.ok.test notwide.test ok.test.denied.test; do
    refused "https://$h/$PROXY"
  done
  [ -z "$(got other "/$PROXY")" ]
}

@test "an empty list refuses every host" {
  : >"$HOSTS"
  start_proxy
  refused "https://ok.test/$PROXY"
  refused "https://github.com/$PROXY"
}

@test "other ports, requests without TLS, and IP addresses are refused" {
  start_proxy
  refused "https://ok.test:8443/$PROXY"
  refused "http://ok.test/$PROXY"
  refused "http://ok.test:443/$PROXY"
  refused "https://$(podman inspect -f "{{(index .NetworkSettings.Networks \"$ID\").IPAddress}}" "$ID.ok")/$PROXY" -k
  [ -z "$(got ok "/$PROXY")" ]
}

@test "an allowed name with a private address is refused" {
  start_proxy
  refused "https://lan.test/$PROXY"
  [ -z "$(got lan "/$PROXY")" ]
  # the address is the only reason: without the rule, the proxy gets there
  podman rm -f -t 0 "$PROXY" >/dev/null
  sed '/^http_access deny private$/d' "$SRC/images/proxy/squid.conf" >"$CONF"
  start_proxy
  reached lan.test
}

@test "another name in the TLS connection or in Host does not open a host" {
  start_proxy
  # CONNECT ok.test, then the TLS name and the header denied.test
  run get "https://denied.test/$PROXY/sni" --connect-to denied.test:443:ok.test:443 -k
  [[ $output != *'stub answer'* ]]
  run get "https://ok.test/$PROXY/host" -H 'Host: denied.test'
  [[ $output != *'stub answer'* ]]
  # CONNECT denied.test, then the name of an allowed host
  run get "https://ok.test/$PROXY/connect" --connect-to ok.test:443:denied.test:443 -k
  [[ $output != *'stub answer'* ]]
  local s p
  for s in ok other; do
    for p in sni host connect; do [ -z "$(got "$s" "/$PROXY/$p")" ]; done
  done
}

@test "a WebSocket works to an allowed host only, and the log has its start" {
  start_proxy
  run websocket ok.test "/$PROXY/ws?key=secret-query"
  [[ $output == *'HTTP/1.1 101 '*'echo secret-frame'* ]]
  run websocket ok.test "/$PROXY/capitals" '' WebSocket
  [[ $output == *'HTTP/1.1 101 '*'echo secret-frame'* ]]
  run websocket denied.test "/$PROXY/ws"
  [[ $output == *' 403 '* && $output != *' 101 '* && $output != *echo* ]]
  run websocket lan.test "/$PROXY/ws"
  [[ $output == *' 403 '* && $output != *' 101 '* && $output != *echo* ]]
  [ -z "$(got other "/$PROXY/ws")$(got lan "/$PROXY/ws")" ]
  wait_log "$PROXY" "/101 [0-9]+ GET https://ok.test/$PROXY/ws"
  run ! grep secret <<<"$(podman logs "$PROXY" 2>&1)"
}

@test "AD-102 a second CONNECT inside a tunnel is refused, as it would hide what follows" {
  start_proxy
  {
    printf 'CONNECT ok.test:443 HTTP/1.1\r\nHost: ok.test:443\r\n\r\n'
    sleep 1
    printf 'GET /%s/hidden HTTP/1.1\r\nHost: ok.test\r\nAuthorization: Bearer client\r\n\r\n' "$PROXY"
    sleep 1
  } | timeout 20 openssl s_client -quiet -verify_quiet -CAfile "$CERTS/proxy.pem" \
    -proxy "$ADDRESS" -connect wide.test:443 -servername wide.test >"$BATS_TEST_TMPDIR/answer" 2>&1 || true
  grep -q ' 403 ' "$BATS_TEST_TMPDIR/answer"
  run ! grep 'stub answer' "$BATS_TEST_TMPDIR/answer"
  [ -z "$(got ok "/$PROXY/hidden")" ]
}

@test "a server with a certificate of an unknown CA is refused" {
  start_proxy
  # -k: the client accepts everything, so only the proxy can refuse
  run -0 get "https://forged.test/$PROXY" -k
  [[ $output == *' 503 '*ERR_SECURE_CONNECT_FAIL* ]]
  [ -z "$(got forged "/$PROXY")" ]
}

@test "the certificates for the agent are signed with SHA-384" {
  start_proxy
  run -0 openssl s_client -proxy "$ADDRESS" -connect ok.test:443 -servername ok.test </dev/null
  run -0 openssl x509 -noout -text <<<"$output"
  [[ $output == *'Signature Algorithm: sha384WithRSAEncryption'* ]]
}

@test "the server sees no address of the agent and no proxy" {
  start_proxy
  reached ok.test
  run got ok "/$PROXY"
  [ -n "$output" ]
  run ! grep -iE '"(via|x-forwarded-for|forwarded)"' <<<"$output"
}

@test "both logs have the request, without its headers and query string" {
  start_proxy
  run -0 get "https://ok.test/$PROXY?key=secret-query" -H 'Authorization: Bearer secret-header' \
    -H 'User-Agent: secret-agent' -H 'Referer: https://ok.test/secret-referer'
  refused 'http://secret-user:secret-password@ok.test/x?y=secret-plain'
  # as the health check does
  podman exec "$PROXY" bash -c ': </dev/tcp/127.0.0.1/3128'
  wait_log "$PROXY" "TCP_MISS/200 [0-9]+ GET https://ok.test/$PROXY"
  local file logs
  file=$(podman exec "$PROXY" cat /tmp/log/access.log)
  logs=$(podman logs "$PROXY" 2>&1)
  [[ $file == *"GET https://ok.test/$PROXY?"* && $file == *'TCP_DENIED/403 '*' GET http://ok.test/x?'* ]]
  run ! grep -E 'secret|127\.0\.0\.1' <<<"$file$logs"
  run ! podman exec "$PROXY" grep -r secret /tmp/log
}

@test "a full log folder does not stop the proxy, and stdout goes on" {
  start_proxy
  reached ok.test
  run podman exec "$PROXY" dd if=/dev/zero of=/tmp/log/fill bs=1k
  [[ $output == *'No space left'* ]]
  local i
  # more than one buffer of Squid (4 KB) of lines
  for ((i = 0; i < 80; i++)); do get "https://ok.test/$PROXY/full/$i" >/dev/null; done
  # a host without a certificate in the store yet
  reached sub.wide.test
  wait_log "$PROXY" "GET https://ok.test/$PROXY/full/79"
  [ "$(podman inspect -f '{{.State.Running}} {{.RestartCount}}' "$PROXY")" = 'true 0' ]
}

# use_credentials <host>...: the hosts that need a credential. No credential is there yet; the
# credentials of this file are dummies
use_credentials() {
  CREDENTIALS=$BATS_TEST_TMPDIR/credentials
  mkdir "$CREDENTIALS"
  printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/credential-hosts"
  start_proxy -v "$CREDENTIALS:/run/credentials:ro" \
    -v "$BATS_TEST_TMPDIR/credential-hosts:/config/credential-hosts:ro" "${OPEN[@]}"
}

# give_credentials <line>...: in the format of proxy-credential
give_credentials() {
  printf '%s\n' "$@" end >"$CREDENTIALS/credentials"
  # older than the ttl of the last answer
  sleep 4.5
}

LOGINS=(-H 'Authorization: Bearer client' -H 'X-Api-Key: client')
OPEN=()

# open_mode: sets OPEN, the options for an open proxy, with the file that sbxctr
# writes (src/proxy.rs). ok.test is the only host of the list
open_mode() {
  echo ok.test >"$HOSTS"
  echo 'acl open any-of all' >"$BATS_TEST_TMPDIR/mode.conf"
  OPEN=(-v "$BATS_TEST_TMPDIR/mode.conf:/config/mode.conf:ro")
}

@test "AD-102 without a credential, the request ends in the proxy, with a clear message" {
  use_credentials ok.test
  refused "https://ok.test/$PROXY/none" "${LOGINS[@]}"
  [[ $output == *'has no credential for ok.test, '*'run "sbxctr up" '* ]]
  # a file that is not complete, and one for another host
  printf 'ok.test Authorization: Bearer dummy\n' >"$CREDENTIALS/credentials"
  sleep 1.5
  refused "https://ok.test/$PROXY/none" "${LOGINS[@]}"
  give_credentials 'wide.test Authorization: Bearer dummy'
  refused "https://ok.test/$PROXY/none" "${LOGINS[@]}"
  [ -z "$(got ok "/$PROXY/none")" ]
}

@test "AD-102 a credential host gets the login of the user, and no host that of the agent" {
  use_credentials ok.test wide.test
  give_credentials 'ok.test Authorization: Bearer dummy' 'wide.test X-Api-Key: dummy-key' \
    'sub.wide.test Authorization: Bearer dummy-unused'
  run -0 get "https://ok.test/$PROXY/credential" "${LOGINS[@]}"
  [[ $output == *'stub answer'* ]]
  run got ok "/$PROXY/credential"
  [[ $output == *'["Authorization", "Bearer dummy"]'* && $output != *client* && $output != *X-Api-Key* ]]
  run -0 get "https://wide.test/$PROXY/key" "${LOGINS[@]}"
  run got ok "/$PROXY/key"
  [[ $output == *'["X-Api-Key", "dummy-key"]'* && $output != *client* && $output != *Authorization* ]]
  # the case of the name does not matter
  run -0 get "https://OK.test/$PROXY/capitals"
  [[ $(got ok "/$PROXY/capitals") == *'"Bearer dummy"'* ]]
  # not in the list of the hosts with a credential, although the file has one
  run -0 get "https://sub.wide.test/$PROXY/other" "${LOGINS[@]}"
  run got ok "/$PROXY/other"
  [[ -n $output && $output != *Authorization* && $output != *X-Api-Key* && $output != *dummy* ]]
  # a WebSocket gets the same treatment
  run websocket ok.test "/$PROXY/ws" 'Authorization: Bearer client'
  [[ $output == *'echo secret-frame'* ]]
  run got ok "/$PROXY/ws"
  [[ $output == *'["Authorization", "Bearer dummy"]'* && $output != *client* ]]
  # a server could send the headers back
  refused "https://ok.test/$PROXY/trace" -X TRACE
  # never without TLS
  refused "http://ok.test/$PROXY/plain" "${LOGINS[@]}"
  refused "http://ok.test:443/$PROXY/plain" "${LOGINS[@]}"
  [ -z "$(got ok "/$PROXY/plain")" ]
  run ! grep -E 'dummy|client' <<<"$(podman logs "$PROXY" 2>&1; podman exec "$PROXY" cat /tmp/log/access.log)"
}

@test "AD-102 no name in CONNECT, TLS, Host, or the URL sends the credential to another allowed host" {
  # denied.test is another server here, which is allowed. The certificates of the
  # stubs have all names, so that only the rules of the proxy can help
  echo denied.test >>"$HOSTS"
  use_credentials ok.test
  give_credentials 'ok.test Authorization: Bearer dummy'
  reached denied.test
  local other=https://denied.test/$PROXY credential=https://ok.test/$PROXY
  local to_other=(--connect-to ok.test:443:denied.test:443) to_credential=(--connect-to denied.test:443:ok.test:443)
  # the tunnel leads to the other server
  get "$other/host" -k -H 'Host: ok.test' || true
  get "$credential/connect" -k "${to_other[@]}" || true
  get "$credential/connect-host" -k "${to_other[@]}" -H 'Host: denied.test' || true
  get "$other/url" -k --request-target "$credential/url" || true
  get "$other/url-host" -k --request-target "$credential/url-host" -H 'Host: ok.test' || true
  # the tunnel leads to the server of the credential
  get "$credential/host" -k -H 'Host: denied.test' || true
  get "$other/connect" -k "${to_credential[@]}" || true
  get "$other/connect-host" -k "${to_credential[@]}" -H 'Host: ok.test' || true
  get "$credential/url" -k --request-target "$other/url" || true
  # two requests in one tunnel, first to the host with the credential
  get "$credential/first" -k "$other/second" || true
  curl -sS -k --max-time 20 --noproxy '' -x "http://$ADDRESS" \
    "$credential/one" --next -sS -k --max-time 20 --noproxy '' -x "http://$ADDRESS" -H 'Host: denied.test' "$credential/two" || true
  [[ $(got ok "/$PROXY/one") == *'Bearer dummy'* ]]
  run ! grep -F dummy <<<"$(podman logs "$ID.other" 2>&1)"
}

# raw <url>: asks the proxy for a URL without CONNECT, which curl never does for https
raw() {
  timeout 10 bash -c 'exec 3<>"/dev/tcp/${1%:*}/${1##*:}"
    printf "GET %s HTTP/1.1\r\nHost: x.test\r\nConnection: close\r\n\r\n" "$2" >&3; cat <&3' - "$ADDRESS" "$1"
}

@test "AD-112 an open proxy reaches all public hosts on all ports, with HTTPS only" {
  open_mode
  start_proxy "${OPEN[@]}"
  run ! grep -E 'WARNING|ERROR|FATAL' <<<"$(podman logs "$PROXY" 2>&1 | grep -v 'WARNING: no_suid: ')"
  reached ok.test
  reached denied.test
  run -0 get "https://denied.test:8443/$PROXY/port"
  [[ $(got other "/$PROXY/port") == *'"port": 8443'* ]]
  refused "http://denied.test/$PROXY/plain"
  refused "http://denied.test:443/$PROXY/plain"
  # without TLS in a tunnel; the server is there, and answers the other stub
  podman exec -d "$ID.other" python3 -m http.server -d /certs 8080
  local i
  for ((i = 0; i < 50; i++)); do
    ! podman exec "$ID.ok" wget -q -O /dev/null http://denied.test:8080/ 2>/dev/null || break
    sleep 0.1
  done
  ((i < 50))
  refused "http://denied.test:8080/"
  run get "http://denied.test:8080/" --proxytunnel
  [[ $output != *'Directory listing'* && $output != *' 200 '* ]] || { echo "$output" >&2; return 1; }
  # a server with a wrong certificate
  run -0 get "https://forged.test/$PROXY" -k
  [[ $output == *' 503 '*ERR_SECURE_CONNECT_FAIL* ]]
  [ -z "$(got other "/$PROXY/plain")$(got forged "/$PROXY")" ]
  # the log has every request
  wait_log "$PROXY" "GET https://denied.test/$PROXY"
  wait_log "$PROXY" "GET https://denied.test:8443/$PROXY/port"
  wait_log "$PROXY" 'TCP_DENIED/403 .* GET http://denied.test:8080/'
  wait_log "$PROXY" 'CONNECT denied.test:8080'
}

@test "AD-112 an open proxy still refuses private addresses, TRACE, a second CONNECT, and its own pages" {
  open_mode
  start_proxy "${OPEN[@]}"
  local lan h name
  lan=$(podman inspect -f "{{(index .NetworkSettings.Networks \"$ID.lan\").IPAddress}}" "$ID.lan")
  for h in lan.test lan.test:8443 "$lan" "[::ffff:$lan]" 127.0.0.1:3128 2130706433 0x7f.1 '[::1]' \
    169.254.169.254 169.254.1.2 192.168.1.1; do
    refused "https://$h/$PROXY/private" -k
  done
  [ -z "$(got lan "/$PROXY/private")" ]
  refused "https://denied.test/$PROXY/trace" -X TRACE
  {
    printf 'CONNECT denied.test:443 HTTP/1.1\r\nHost: denied.test:443\r\n\r\n'
    sleep 1
  } | timeout 20 openssl s_client -quiet -verify_quiet -CAfile "$CERTS/proxy.pem" \
    -proxy "$ADDRESS" -connect wide.test:443 -servername wide.test >"$BATS_TEST_TMPDIR/answer" 2>&1 || true
  grep -q ' 403 ' "$BATS_TEST_TMPDIR/answer"
  # the lists of Squid name the requests of the other projects
  name=$(podman exec "$PROXY" cat /etc/hostname)
  for h in "$name" 127.0.0.1 localhost denied.test; do
    run raw "https://$h:3128/squid-internal-mgr/active_requests"
    [[ $output == *'HTTP/1.1 403 '* ]] || { echo "$h: $output" >&2; return 1; }
  done
  refused "https://denied.test:3128/squid-internal-mgr/active_requests" --connect-to denied.test:3128:denied.test:443
}

@test "AD-112 in an open proxy, a login of the agent passes, except to a host with a credential" {
  open_mode
  use_credentials ok.test
  local credential=https://ok.test/$PROXY other=https://denied.test/$PROXY
  refused "$credential/none" "${LOGINS[@]}"
  give_credentials 'ok.test Authorization: Bearer dummy'
  run -0 get "$other/own" "${LOGINS[@]}"
  run got other "/$PROXY/own"
  [[ $output == *'["Authorization", "Bearer client"]'* && $output == *'["X-Api-Key", "client"]'* ]]
  for h in ok.test ok.test.; do
    get "https://$h/$PROXY/user" -k "${LOGINS[@]}"
  done
  run got ok "/$PROXY/user"
  [[ $output == *'["Authorization", "Bearer dummy"]'* && $output != *client* ]]
  # no login on another port, whichever of the two names it
  local to_8443=(--connect-to ok.test:443:ok.test:8443) to_443=(--connect-to ok.test:8443:ok.test:443)
  run -0 get "https://ok.test:8443/$PROXY/port" "${LOGINS[@]}"
  [[ $output == *'stub answer'* ]]
  get "$credential/port" "${to_8443[@]}" "${LOGINS[@]}"
  get "https://ok.test:8443/$PROXY/port" "${to_443[@]}" "${LOGINS[@]}"
  # the tunnel leads to the host with the credential, and the request names another
  get "$credential/host" -H 'Host: denied.test' "${LOGINS[@]}"
  get "$other/host" -k --connect-to denied.test:443:ok.test:443 "${LOGINS[@]}"
  run got ok "/$PROXY/port"
  [ -n "$output" ]
  run ! grep -E 'client|dummy' <<<"$output$(got ok "/$PROXY/host")"
}

@test "AD-112 in an open proxy, no name sends the credential to another host" {
  open_mode
  use_credentials ok.test
  give_credentials 'ok.test Authorization: Bearer dummy'
  local other=https://denied.test/$PROXY credential=https://ok.test/$PROXY
  local to_other=(--connect-to ok.test:443:denied.test:443)
  reached denied.test
  get "$other/host" -k -H 'Host: ok.test' || true
  get "$credential/connect" -k "${to_other[@]}" || true
  get "$credential/connect-host" -k "${to_other[@]}" -H 'Host: denied.test' || true
  get "$other/url" -k --request-target "$credential/url" || true
  get "$other/first" -k "$credential/second" || true
  get "http://ok.test/$PROXY/plain" || true
  get "http://ok.test/$PROXY/plain" --proxytunnel || true
  # no tunnel at all: the proxy makes the TLS connection itself
  run raw "https://ok.test/$PROXY/no-tunnel"
  [[ $output == *'HTTP/1.1 403 '* ]]
  [[ $(got ok "/$PROXY/second") == *'Bearer dummy'* ]]
  [ -z "$(got ok "/$PROXY/no-tunnel")$(got ok "/$PROXY/plain")" ]
  run ! grep -F dummy <<<"$(podman logs "$ID.other" 2>&1)"
}
