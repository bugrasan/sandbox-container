#!/usr/bin/env bats
# Tests of the proxy that several projects share (AD-103), with a real Podman and
# real containers; they need the internet. Not part of `bats tests`; run:
# bats tests/live/shared-proxy.bats
# Each test has a config folder and a shared proxy of its own (SBX_TEST_SHARED,
# only in a build with test-hooks), so yours stays as it is.
# SBX_LIVE_PROXY: proxy image to use, default a build of images/proxy/Dockerfile
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

# not api.github.com, which limits the requests without a login
URL=https://registry.npmjs.org/-/ping

setup_file() {
  # settings of sbxctr, which would replace the images of these tests
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC SBXCTR=${SBXCTR_BIN:-$SRC/target/bats/sbxctr} ID=sbxshare$$
  export PROXY_IMAGE=${SBX_LIVE_PROXY:-localhost/$ID:test} AGENT_IMAGE=localhost/$ID-agent:test
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  # without test-hooks, the tests would change the proxy that you use
  ! "$SBXCTR" __check-images 2>&1 | grep -q 'unknown command' ||
    { echo "$SBXCTR has no test-hooks; build it with: cargo build --profile bats --features test-hooks" >&2; return 1; }
  [ -n "${SBX_LIVE_PROXY:-}" ] ||
    podman build -q -t "$PROXY_IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  podman build -q -t "$AGENT_IMAGE" -f "$SRC/images/agent/Dockerfile" "$SRC"
  # Podman copies the image once for the user of the agent, which can take longer than
  # one test may
  podman run --rm --network none --userns keep-id:uid=1000,gid=1000 "$AGENT_IMAGE" true
  # the rules of the image, but Squid does not wait 15 s at its end: one test may
  # take 60 s
  podman run --rm --network none "$PROXY_IMAGE" cat /config/squid.conf >"$BATS_FILE_TMPDIR/image.conf"
  sed 's/^shutdown_lifetime .*/shutdown_lifetime 2 seconds/' "$BATS_FILE_TMPDIR/image.conf" >"$BATS_FILE_TMPDIR/squid.conf"
  ! cmp -s "$BATS_FILE_TMPDIR/image.conf" "$BATS_FILE_TMPDIR/squid.conf" || return 1
  # the same inside an image, for a proxy without squid_file
  export FAST_IMAGE=localhost/$ID-fast:test
  mkdir "$BATS_FILE_TMPDIR/fast"
  cp "$BATS_FILE_TMPDIR/squid.conf" "$BATS_FILE_TMPDIR/fast/"
  printf 'FROM %s\nCOPY --chmod=0644 squid.conf /config/\n' "$PROXY_IMAGE" >"$BATS_FILE_TMPDIR/fast/Dockerfile"
  podman build -q --pull=never -t "$FAST_IMAGE" "$BATS_FILE_TMPDIR/fast"
  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  # init also locks the images, which these tests do not use: only that may fail
  XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/none "$SBXCTR" init --here --name "$ID" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
}

teardown_file() {
  podman rmi "$FAST_IMAGE" >/dev/null || true
  [ -n "${SBX_LIVE_PROXY:-}" ] || podman rmi "$PROXY_IMAGE" >/dev/null || true
  podman rmi "$AGENT_IMAGE" >/dev/null || true
}

setup() {
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  T=$(cd "$BATS_TEST_TMPDIR" && pwd -P)
  # Podman reads its own settings there, too
  mkdir -p "$T/xdg/sbxctr"
  ln -s "${XDG_CONFIG_HOME:-$HOME/.config}/containers" "$T/xdg/containers"
  export XDG_CONFIG_HOME=$T/xdg SBX_TEST_SHARED=$ID.$BATS_TEST_NUMBER
  SHARED=$SBX_TEST_SHARED.proxy
  settings
  A=${ID}x${BATS_TEST_NUMBER}a B=${ID}x${BATS_TEST_NUMBER}b
  project "$A"
  project "$B"
}

teardown() {
  # shown only when the test failed
  podman ps -a --filter "name=$ID" --format '{{.Names}} {{.State}} {{.Networks}}' || true
  podman logs "$SHARED" 2>&1 | tail -n 20 || true
  podman rm -f -t 0 "$A.agent" "$B.agent" "$A.proxy" "$B.proxy" "$SHARED" "$SHARED.new" >/dev/null 2>&1 || true
  podman network rm "$A.agent" "$B.agent" "$A.proxy" "$B.proxy" "$SHARED" >/dev/null 2>&1 || true
}

# Writes the user file with more lines for [proxy]; the hosts of HOSTS are open
HOSTS='"registry.npmjs.org", "github.com", "codeload.github.com"'
settings() {
  printf '[agent]\nimage = "%s"\n[proxy]\nimage = "%s"\nsquid_file = "%s"\nallowed_hosts = [%s]\n' \
    "$AGENT_IMAGE" "$PROXY_IMAGE" "$BATS_FILE_TMPDIR/squid.conf" "$HOSTS" >"$T/xdg/sbxctr/config.toml"
  [ $# -eq 0 ] || printf '%s\n' "$@" >>"$T/xdg/sbxctr/config.toml"
}

project() {
  cp -R "$BATS_FILE_TMPDIR/project" "$T/$1"
  printf '[project]\nname = "%s"\n' "$1" >"$T/$1/sbxctr.toml"
}

# sbxctr in project $1
sbx() { (cd "$T/$1" && shift && "$SBXCTR" "$@"); }

# The acceptance tests of project $1
acceptance() {
  SBXI_NAME=$1 SBXI_ROOT=$T/$1 SBXI_PROXY=$SHARED bash "$SRC/tests/live/acceptance.sh"
}

state() { podman ps -a --filter "name=^$1\$" --format '{{.State}}'; }

# The ID and the start time of container $1: the same when nobody touched it
life() { podman inspect --format '{{.Id}} {{.State.StartedAt}}' "$1"; }

# The address of container $1 in network $2
address() { podman inspect --format "{{(index .NetworkSettings.Networks \"$2\").IPAddress}}" "$1"; }

# The status that the agent of project $1 gets for URL $2
get() { podman exec "$1.agent" curl -sk -o /dev/null -w '%{http_code}' --max-time 20 "${@:2}"; }

# open or closed: whether container $1 connects to address $2, port $3
reach() {
  podman exec "$1" timeout 5 bash -c ': <"/dev/tcp/$1/$2"' - "$2" "$3" 2>/dev/null && echo open || echo closed
}

@test "AD-103 a second project comes and goes, and the first one keeps its open connection" {
  sbx "$A" up
  local proxy agent
  proxy=$(life "$SHARED") agent=$(life "$A.agent")
  [ "$(get "$A" "$URL")" = 200 ]
  # about 11 MB in 25 s
  podman exec -d "$A.agent" sh -c 'curl -sSkL --limit-rate 450k -o /tmp/file https://github.com/git/git/archive/refs/tags/v2.47.0.tar.gz >/tmp/log 2>&1; echo "$?" >/tmp/done'
  sbx "$B" up
  [ "$(get "$B" "$URL")" = 200 ]
  sbx "$B" stop
  sbx "$B" start
  [ "$(get "$B" "$URL")" = 200 ]
  run -0 sbx "$B" down
  [[ $output == *"$SHARED Kept used by $A"* ]]
  run ! podman exec "$A.agent" test -e /tmp/done
  [ "$(life "$SHARED")" = "$proxy" ]
  [ "$(life "$A.agent")" = "$agent" ]
  timeout 60 podman exec "$A.agent" sh -c 'until [ -e /tmp/done ]; do sleep 1; done'
  [ "$(podman exec "$A.agent" cat /tmp/done /tmp/log)" = 0 ]
  podman exec "$A.agent" gzip -t /tmp/file
  run -1 podman network exists "$B.agent"
}

@test "AD-103 the last stop ends the proxy, and the last down removes it" {
  sbx "$A" up
  sbx "$B" up
  sbx "$A" stop
  [ "$(state "$SHARED")" = running ]
  sbx "$B" stop
  [ "$(state "$SHARED")" = exited ]
  [ "$(podman inspect --format '{{.State.ExitCode}}' "$SHARED")" = 0 ]
  # a stopped proxy can be left, too
  sbx "$A" down
  [ "$(state "$SHARED")" = exited ]
  sbx "$B" start
  [ "$(get "$B" "$URL")" = 200 ]
  sbx "$B" down
  [ -z "$(state "$SHARED")" ]
  run -1 podman network exists "$SHARED"
}

@test "AD-103 two agents on one proxy do not reach each other" {
  sbx "$A" up
  sbx "$B" up
  local a_proxy b_proxy b_agent out host to
  a_proxy=$(address "$SHARED" "$A.agent") b_proxy=$(address "$SHARED" "$B.agent")
  b_agent=$(address "$B.agent" "$B.agent") out=$(address "$SHARED" "$SHARED")
  podman exec -d "$B.agent" node -e \
    'require("net").createServer(s => { require("fs").appendFileSync("/tmp/seen", "x"); s.end() }).listen(7000, "0.0.0.0")'
  sleep 1
  local -a got=(
    # these prove that the addresses answer to somebody
    "$(reach "$SHARED" "$b_agent" 7000)" "$(reach "$B.agent" "$b_proxy" 3128)" "$(reach "$A.agent" "$a_proxy" 3128)"
    "$(reach "$A.agent" "$b_agent" 7000)" "$(reach "$A.agent" "$b_proxy" 3128)" "$(reach "$A.agent" "$out" 3128)"
  )
  [ "${got[*]}" = 'open open open closed closed closed' ] || { echo "${got[*]}" >&2; return 1; }
  # through Squid: the connection of the check above is the only one that B saw
  for to in "$b_agent:7000" "$b_agent" "$b_proxy:3128"; do
    [ "$(get "$A" "https://$to/")" = 403 ] || { echo "$to: $(get "$A" "https://$to/")" >&2; return 1; }
  done
  [ "$(podman exec "$B.agent" cat /tmp/seen)" = x ]
  # with the rights that an agent does not have, the proxy still passes no packets
  run ! podman exec "$A.agent" ip route add "$b_agent" via "$a_proxy"
  host=$(podman run --rm --cap-add NET_ADMIN --user 0 --network "$A.agent" "$AGENT_IMAGE" bash -c \
    'ip route add "$1" via "$2" && ip route get "$1" && { timeout 5 bash -c ": <\"/dev/tcp/$1/7000\"" 2>/dev/null && echo open || echo closed; }' - "$b_agent" "$a_proxy")
  [[ $host == *"via $a_proxy "*$'\n'closed ]] || { echo "$host" >&2; return 1; }
  # and the acceptance tests of a project look at the other one
  run acceptance "$A"
  [[ $output == *"PASS AT-21"*"PASS AT-22"*"PASS AT-23 $B.agent"* ]] || { echo "$output" >&2; return 1; }
  [ "$(grep -c "^PASS AT-23 $B.agent" <<<"$output")" = 3 ]
  # the others ask api.github.com
  run ! grep -E '^FAIL AT-(0[2-9]|10|2)' <<<"$output"
}

@test "AD-103 new hosts wait for proxy-restart while another agent runs" {
  sbx "$A" up
  sbx "$B" up
  local before a b hardware='{{range .NetworkSettings.Networks}}{{.MacAddress}} {{end}}' old
  before=$(life "$SHARED") a=$(address "$SHARED" "$A.agent") b=$(address "$SHARED" "$B.agent")
  old=$(podman inspect --format "$hardware" "$SHARED" | tr ' ' '\n' | grep '^02:42:' | sort)
  [ "$(wc -l <<<"$old")" = 2 ]
  HOSTS='"example.com"' settings
  run -0 sbx "$B" up
  [[ $output == *"agents of other projects run: $A"* ]]
  [ "$(life "$SHARED")" = "$before" ]
  [ "$(get "$A" https://example.com/) $(get "$B" "$URL")" = '403 200' ]
  run -0 sbx "$B" proxy-restart
  [ "$(address "$SHARED" "$A.agent") $(address "$SHARED" "$B.agent")" = "$a $b" ]
  # also the hardware address, or the agents send to the old proxy for a while
  [ "$(podman inspect --format "$hardware" "$SHARED" | tr ' ' '\n' | grep '^02:42:' | sort)" = "$old" ]
  local p
  for p in "$A" "$B"; do [ "$(get "$p" https://example.com/) $(get "$p" "$URL")" = '200 403' ]; done
}

@test "AD-103 a project can leave the shared proxy for its own, and the user file can ask for that" {
  sbx "$A" up
  sbx "$B" up
  local agent
  agent=$(life "$B.agent")
  settings 'mode = "dedicated"'
  sbx "$B" up
  [ "$(state "$B.proxy") $(state "$SHARED")" = 'running running' ]
  [ "$(get "$A" "$URL") $(get "$B" "$URL")" = '200 200' ]
  [ "$(life "$B.agent")" = "$agent" ]
  sbx "$A" up
  [ "$(state "$A.proxy") $(state "$SHARED")" = 'running ' ]
}

@test "AD-103 a project can change from its own proxy to the shared one" {
  sbx "$A" up
  SBXCTR_PROXY_MODE=dedicated sbx "$B" up
  [ "$(state "$B.proxy") $(state "$SHARED")" = 'running running' ]
  sbx "$B" up
  [ "$(state "$B.proxy") $(state "$SHARED")" = ' running' ]
  [ "$(get "$A" "$URL") $(get "$B" "$URL")" = '200 200' ]
}

@test "AD-103 commands at the same time leave one proxy that works" {
  local first
  sbx "$A" up >"$T/a" 2>&1 3>&- &
  first=$!
  sbx "$B" up
  wait "$first" || { cat "$T/a" >&2; return 1; }
  [ "$(get "$A" "$URL") $(get "$B" "$URL")" = '200 200' ]
  sbx "$A" down --now
  sbx "$A" up >"$T/a" 2>&1 3>&- &
  first=$!
  sbx "$B" down --now
  wait "$first" || { cat "$T/a" >&2; return 1; }
  [ "$(get "$A" "$URL")" = 200 ]
}

@test "AD-103 config ca --replace works for both agents without a new container" {
  sbx "$A" up
  sbx "$B" up
  local agents p
  agents="$(life "$A.agent") $(life "$B.agent")"
  run -0 "$SBXCTR" config ca --replace
  [ "$(grep -c "$SHARED Restarted" <<<"$output")" = 1 ]
  podman exec "$A.agent" true
  timeout 20 bash -c 'until podman healthcheck run "$1" >/dev/null 2>&1; do sleep 0.5; done' - "$SHARED"
  for p in "$A" "$B"; do
    # without -k: the agent accepts the new CA
    run -0 podman exec "$p.agent" curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$URL"
    [ "$output" = 200 ]
  done
  [ "$(life "$A.agent") $(life "$B.agent")" = "$agents" ]
}

# Both projects run with one credential for $URL. Sets SECRET; age.log has the calls of age
credential() {
  local dir=$T/xdg/sbxctr
  SECRET=dummy$RANDOM$RANDOM
  mkdir "$T/bin" "$dir/credentials.available"
  printf '#!/bin/sh\necho "$1" >>"%s"\nexec "%s" "$@"\n' "$T/age.log" "$(command -v age)" >"$T/bin/age"
  chmod +x "$T/bin/age"
  PATH=$T/bin:$PATH
  age-keygen -o "$dir/key.txt" 2>/dev/null
  settings '[proxy.credentials]' "age_identity = \"$dir/key.txt\""
  printf 'format = 1\n[env]\nX_TOKEN = "nothing"\n[inject]\nhosts = ["registry.npmjs.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' \
    >"$dir/credentials.available/x.toml"
  "$SBXCTR" cred enable --yes x
  "$SBXCTR" cred set x <<<"$SECRET"
  : >"$T/age.log"
  sbx "$A" up
  [ "$(held)" = "registry.npmjs.org X-Api-Key: $SECRET"$'\nend' ]
  sbx "$B" up
}

# What the shared proxy has as credentials
held() { podman exec "$SHARED" cat /run/credentials/credentials 2>/dev/null || true; }

@test "AD-103 both projects use one credential, which age is asked for once" {
  local p before
  credential
  [ "$(grep -c '^-d' "$T/age.log")" = 1 ]
  for p in "$A" "$B"; do
    run -0 sbx "$p" exec sh -c 'echo "$X_TOKEN"' </dev/null
    [ "$output" = nothing ]
    # the server ignores this header; the proxy would refuse the host without it
    [ "$(get "$p" "$URL")" = 200 ]
    # not in /home: it holds only the image, and 3 GB of it take half of the time limit
    run ! podman exec "$p.agent" sh -c 'env; cat /proc/1/environ; ls /run/credentials; grep -rs "$1" /etc /run /tmp /workspaces' sh "$SECRET" 2>/dev/null
    [[ $output != *"$SECRET"* ]]
  done

  # a new secret interrupts nobody
  before="$(life "$SHARED") $(life "$A.agent")"
  "$SBXCTR" cred set x <<<"new$SECRET"
  sbx "$B" up
  [ "$(held)" = "registry.npmjs.org X-Api-Key: new$SECRET"$'\nend' ]
  [ "$(life "$SHARED") $(life "$A.agent")" = "$before" ]
}

@test "AD-103 disable takes a credential from both projects, and the last agent ends its copy" {
  local p before
  credential
  # from both agents at once, and enable and proxy-restart bring it back
  before="$(life "$A.agent") $(life "$B.agent")"
  "$SBXCTR" cred disable --yes x
  for p in "$A" "$B"; do [ "$(get "$p" "$URL")" = 200 ]; done
  [ -z "$(held)" ]
  [ "$(life "$A.agent") $(life "$B.agent")" = "$before" ]
  "$SBXCTR" cred enable --yes x
  sbx "$A" proxy-restart

  # the project that ends does not take it along, and the last agent does
  sbx "$A" down --now
  [ "$(get "$B" "$URL")" = 200 ]
  sbx "$B" stop
  run ! grep -rlsF "$SECRET" "$(podman volume inspect -f '{{.Mountpoint}}' "$SHARED.credentials")"
  sbx "$B" start
  [ "$(held)" = "registry.npmjs.org X-Api-Key: $SECRET"$'\nend' ]
  sbx "$B" down --now
  run ! podman volume exists "$SHARED.credentials"
}

@test "AD-112 proxy-restart --allow-all-hosts opens the proxy for all projects, until the next restart" {
  local proxy other=https://example.com/
  printf '[agent]\nimage = "%s"\n[proxy]\nimage = "%s"\nallowed_hosts = ["registry.npmjs.org"]\n' \
    "$AGENT_IMAGE" "$FAST_IMAGE" >"$T/xdg/sbxctr/config.toml"
  sbx "$A" up
  [ "$(get "$A" "$other")" = 403 ]
  run -0 sbx "$A" proxy-restart --allow-all-hosts
  [[ $output == *'the shared proxy is open: the agents of all projects reach all public hosts'* ]]
  [ "$(get "$A" "$other") $(get "$A" http://example.com/) $(get "$A" https://169.254.1.2/)" = '200 403 403' ]
  proxy=$(life "$SHARED")
  run -0 sbx "$B" up
  [[ $output == *'the shared proxy is open'* ]]
  [ "$(life "$SHARED")" = "$proxy" ]
  [ "$(get "$B" "$other")" = 200 ]
  run -0 sbx "$B" proxy-restart
  [[ $output != *'proxy is open'* ]]
  [ "$(get "$A" "$other") $(get "$B" "$other") $(get "$B" "$URL")" = '403 403 200' ]
}
