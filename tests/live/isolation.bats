#!/usr/bin/env bats
# Tests of agent and proxy in gVisor (AD-106), in each pair with a normal container,
# with a real Podman and real containers; they need the internet and runsc. Not part
# of `bats tests`; run: bats tests/live/isolation.bats
# Each test has a config folder and a shared proxy of its own (SBX_TEST_SHARED,
# only in a build with test-hooks), so yours stays as it is.
# Without runsc the tests are exempt; only the amd64 cell of gh-test has it.
# SBX_LIVE_PROXY: proxy image to use, default a build of images/proxy/Dockerfile. The
# agent image is the published one: Podman copies each new one for the IDs of the user
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

URL=https://registry.npmjs.org/-/ping
AGENT_IMAGE=ghcr.io/bugrasan/sbx-agent:2

exempt() {
  command -v runsc >/dev/null && return 1
  # there it is installed, so a skip would hide a fault
  [ -z "${GITHUB_ACTIONS-}" ] || [ "$(uname -m)" != x86_64 ]
}

setup_file() {
  ! exempt || return 0
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC SBXCTR=${SBXCTR_BIN:-$SRC/target/bats/sbxctr} ID=sbxiso$$
  export PROXY_IMAGE=${SBX_LIVE_PROXY:-localhost/$ID:test}
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  # without test-hooks, the tests would change the proxy that you use
  ! "$SBXCTR" __check-images 2>&1 | grep -q 'unknown command' ||
    { echo "$SBXCTR has no test-hooks; build it with: cargo build --profile bats --features test-hooks" >&2; return 1; }
  [ -n "${SBX_LIVE_PROXY:-}" ] ||
    podman build -q -t "$PROXY_IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  podman image exists "$AGENT_IMAGE" || podman pull -q "$AGENT_IMAGE"
  # the copy for the IDs can take longer than one test may
  podman run --rm --network none --userns keep-id:uid=1000,gid=1000 "$AGENT_IMAGE" true
  # the rules of the image, but Squid does not wait 15 s at its end
  podman run --rm --network none "$PROXY_IMAGE" cat /config/squid.conf >"$BATS_FILE_TMPDIR/image.conf"
  sed 's/^shutdown_lifetime .*/shutdown_lifetime 2 seconds/' "$BATS_FILE_TMPDIR/image.conf" >"$BATS_FILE_TMPDIR/squid.conf"
  ! cmp -s "$BATS_FILE_TMPDIR/image.conf" "$BATS_FILE_TMPDIR/squid.conf" || return 1
  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  # init also locks the images, which these tests do not use: only that may fail
  XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/none "$SBXCTR" init --here --name "$ID" --base-repo "$SRC" \
    --base-ref "$(git -C "$SRC" rev-parse HEAD)" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
}

teardown_file() {
  [ -n "${ID-}" ] || return 0
  [ -n "${SBX_LIVE_PROXY:-}" ] || podman rmi "$PROXY_IMAGE" >/dev/null || true
  chmod -R u+rwx "$BATS_FILE_TMPDIR" || true
}

setup() {
  ! exempt || skip 'exempt: runsc is not installed here'
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  T=$(cd "$BATS_TEST_TMPDIR" && pwd -P)
  # Podman reads its own settings there, too
  mkdir -p "$T/xdg/sbxctr"
  ln -s "${XDG_CONFIG_HOME:-$HOME/.config}/containers" "$T/xdg/containers"
  export XDG_CONFIG_HOME=$T/xdg SBX_TEST_SHARED=$ID.$BATS_TEST_NUMBER
  SHARED=$SBX_TEST_SHARED.proxy
  A=${ID}x${BATS_TEST_NUMBER}a B=${ID}x${BATS_TEST_NUMBER}b
  LISTENER=''
  project "$A"
  project "$B"
}

teardown() {
  [ -n "${A-}" ] || return 0
  [ -z "$LISTENER" ] || kill "$LISTENER" 2>/dev/null || true
  # shown only when the test failed
  podman ps -a --filter "name=$ID" --format '{{.Names}} {{.State}} {{.Networks}}' || true
  podman logs "$SHARED" 2>&1 | tail -n 20 || true
  podman rm -f -t 0 "$A.agent" "$B.agent" "$SHARED" "$SHARED.new" >/dev/null 2>&1 || true
  podman volume rm "$SHARED.credentials" >/dev/null 2>&1 || true
  podman network rm "$A.agent" "$B.agent" "$SHARED" >/dev/null 2>&1 || true
  chmod -R u+rwx "$BATS_TEST_TMPDIR" || true
}

# settings <isolation of the agent> <of the proxy>, with one credential for $URL
settings() {
  local dir=$T/xdg/sbxctr
  SECRET=dummy$RANDOM$RANDOM
  mkdir -p "$dir/credentials.available"
  age-keygen -o "$dir/key.txt" 2>/dev/null
  printf '[agent]\nimage = "%s"\nisolation = "%s"\n[proxy]\nimage = "%s"\nisolation = "%s"\nsquid_file = "%s"\n[proxy.credentials]\nage_identity = "%s"\n' \
    "$AGENT_IMAGE" "$1" "$PROXY_IMAGE" "$2" "$BATS_FILE_TMPDIR/squid.conf" "$dir/key.txt" >"$dir/config.toml"
  printf 'format = 1\n[env]\nX_TOKEN = "nothing"\n[inject]\nhosts = ["registry.npmjs.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' \
    >"$dir/credentials.available/x.toml"
  "$SBXCTR" cred enable --yes x
  "$SBXCTR" cred set x <<<"$SECRET"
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

address() { podman inspect --format "{{(index .NetworkSettings.Networks \"$2\").IPAddress}}" "$1"; }

# The status that the agent of project $1 gets for URL $2
get() { podman exec "$1.agent" curl -sk -o /dev/null -w '%{http_code}' --max-time 20 "${@:2}"; }

# reach <container> <address>/<port>...: open or closed for each, all at the same time
reach() {
  podman exec "$1" bash -c '
    for to in "$@"; do
      { timeout 4 bash -c ": <\"/dev/tcp/$to\"" 2>/dev/null && echo "$to open" || echo "$to closed"; } &
    done | cat >/tmp/reach
    for to in "$@"; do sed -n "s|^$to ||p" /tmp/reach; done' - "${@:2}" | paste -sd' '
}

kernel() { podman exec "$1" cat /proc/sys/kernel/osrelease; }

# A program of the host that takes connections on every address; it serves nothing
listen() {
  python3 -I -c 'import socket, sys
s = socket.create_server(("", 0))
print(s.getsockname()[1], flush=True)
while True: s.accept()[0].close()' >"$T/port" 3>&- 4>&- &
  LISTENER=$!
  until [ -s "$T/port" ]; do sleep 0.1; done
  PORT=$(<"$T/port")
}

# closed_walls <isolation of the agent> <of the proxy>: what the agent reaches and
# what it sees, next to a second agent on the same proxy
closed_walls() {
  local c a_proxy b_proxy b_agent out
  settings "$1" "$2"
  sbx "$A" up
  sbx "$B" up --allow-proxy-restart
  for c in "$A.agent:$1" "$B.agent:$1" "$SHARED:$2"; do
    [[ ${c#*:} = container || $(kernel "${c%:*}") == *gvisor* ]] || { echo "$c: $(kernel "${c%:*}")" >&2; return 1; }
    [[ ${c#*:} = gvisor || $(kernel "${c%:*}") == "$(uname -r)" ]] || { echo "$c: $(kernel "${c%:*}")" >&2; return 1; }
  done
  # both agents, also the one that was there before the other
  [ "$(get "$A" "$URL") $(get "$B" "$URL") $(get "$A" https://example.com/)" = '200 200 403' ]

  a_proxy=$(address "$SHARED" "$A.agent") b_proxy=$(address "$SHARED" "$B.agent")
  b_agent=$(address "$B.agent" "$B.agent") out=$(address "$SHARED" "$SHARED")
  podman exec -d "$B.agent" node -e 'require("net").createServer(s => s.end()).listen(7000, "0.0.0.0")'
  listen
  sleep 1
  # the first two prove that the addresses answer to somebody
  local -a got=(
    "$(podman run --rm --network "$SHARED" "$AGENT_IMAGE" timeout 4 bash -c ': <"/dev/tcp/169.254.1.2/$1"' - "$PORT" && echo open)"
    "$(reach "$B.agent" "$b_proxy/3128" 127.0.0.1/7000)"
    # the own proxy; host, internet, other agent, and the other addresses of the proxy
    "$(reach "$A.agent" "$a_proxy/3128" "169.254.1.2/$PORT" 1.1.1.1/443 "$b_agent/7000" "$b_proxy/3128" "$out/3128")"
  )
  [ "${got[*]}" = 'open open open open closed closed closed closed closed' ] || { echo "${got[*]}" >&2; return 1; }
  run ! podman exec "$A.agent" timeout 4 getent hosts example.com

  # the proxy has the credential, and the agent only the dummy
  [ "$(podman exec "$SHARED" cat /run/credentials/credentials)" = "registry.npmjs.org X-Api-Key: $SECRET"$'\nend' ]
  [ "$(sbx "$A" exec sh -c 'echo "$X_TOKEN"' </dev/null)" = nothing ]
  run ! podman exec "$A.agent" sh -c 'env; cat /proc/1/environ; ls /run/credentials; grep -rs "$1" /etc /run /tmp /workspaces' sh "$SECRET" 2>/dev/null
  [[ $output != *"$SECRET"* ]]
}

@test "AD-106 an agent in gVisor with a proxy in a container is closed in" {
  closed_walls gvisor container
}

@test "AD-106 an agent in a container with a proxy in gVisor is closed in" {
  closed_walls container gvisor
}

@test "AD-106 agent and proxy in gVisor are closed in" {
  closed_walls gvisor gvisor
}

@test "AD-106 in gVisor, stop is quick and clean, files stay, and keep copies them" {
  settings gvisor gvisor
  sbx "$A" up
  sbx "$A" exec sh -c 'echo kept >/home/vscode/f' </dev/null
  run -1 sbx "$A" keep f
  [[ $output == *'while it runs, as it is in gVisor'* ]]
  local start=$SECONDS
  sbx "$A" stop
  [ $((SECONDS - start)) -le 10 ]
  [ "$(podman inspect --format '{{.State.ExitCode}}' "$SHARED")" = 0 ]
  sbx "$A" keep f
  [ "$(cat "$T/$A"/sbx-keep/agent.*/home/vscode/f)" = kept ]
  sbx "$A" start
  [ "$(podman exec "$A.agent" cat /home/vscode/f) $(get "$A" "$URL")" = 'kept 200' ]
}

@test "AD-106 an agent in gVisor reaches a proxy that got a new CA" {
  settings gvisor gvisor
  sbx "$A" up
  [ "$(get "$A" "$URL")" = 200 ]
  # this restarts the proxy, which keeps its credentials
  "$SBXCTR" config ca --replace
  timeout 20 bash -c 'until podman healthcheck run "$1" >/dev/null 2>&1; do sleep 0.5; done' - "$SHARED"
  [ "$(podman exec "$A.agent" curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$URL")" = 200 ]
}

@test "AD-106 the acceptance tests pass in gVisor" {
  settings gvisor gvisor
  sed -i '/^squid_file/a allowed_hosts = ["api.github.com", "github.com"]' "$T/xdg/sbxctr/config.toml"
  sbx "$A" up
  run acceptance "$A"
  # the runners share the limit of api.github.com, so its answer does not count here
  run ! grep '^FAIL' <<<"$(grep -v '^FAIL AT-\(01\|16-request\)' <<<"$output")"
}
