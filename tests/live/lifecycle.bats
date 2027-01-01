#!/usr/bin/env bats
# Tests of the life cycle with a real Podman and real containers (AD-97): up, ps,
# stop, start, down, exec, and keep without docker-compose, the walls of the
# containers, and the way out through the proxy (AD-100), which needs the
# internet. Not part of `bats tests`; run: bats tests/live/lifecycle.bats
# SBX_LIVE_PROXY: proxy image to use, default a build of images/proxy/Dockerfile
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

AGENT_IMAGE=docker.io/library/debian:trixie-slim

setup_file() {
  # settings of sbxctr, which would replace the images of these tests
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC SBXCTR=$BATS_FILE_TMPDIR/bin/sbxctr PROXY_IMAGE=${SBX_LIVE_PROXY:-localhost/sbxlife$$:test}
  export NAME=sbxlife$$
  mkdir "$BATS_FILE_TMPDIR/bin"
  cp "${SBXCTR_BIN:-$SRC/target/bats/sbxctr}" "$SBXCTR"
  # every call of docker-compose fails the test that makes it
  printf '#!/bin/sh\necho "docker-compose was called: $*" >&2\nexit 99\n' >"$BATS_FILE_TMPDIR/bin/docker-compose"
  chmod +x "$BATS_FILE_TMPDIR/bin/docker-compose"
  export PATH=$BATS_FILE_TMPDIR/bin:$PATH
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  [ -n "${SBX_LIVE_PROXY:-}" ] ||
    podman build -q -t "$PROXY_IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  podman image exists "$AGENT_IMAGE" || podman pull -q "$AGENT_IMAGE"
  # the rules of the image, but Squid does not wait 15 s at its end; for tests that
  # make the proxy new several times, as one test may take 60 s
  podman run --rm --network none "$PROXY_IMAGE" cat /config/squid.conf |
    sed 's/^shutdown_lifetime .*/shutdown_lifetime 2 seconds/' >"$BATS_FILE_TMPDIR/squid.conf"
  grep -q '^shutdown_lifetime 2 seconds$' "$BATS_FILE_TMPDIR/squid.conf"
  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  # init also locks the images, which these tests do not use: only that may fail
  "$SBXCTR" init --here --name "$NAME" --base-repo "$SRC" \
    --base-ref "$(git -C "$SRC" rev-parse HEAD)" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
}

teardown_file() {
  [ -n "${SBX_LIVE_PROXY:-}" ] || podman rmi "$PROXY_IMAGE" >/dev/null || true
  # sbx-base/ is read-only, which would keep bats from removing it
  chmod -R u+rwx "$BATS_FILE_TMPDIR" || true
}

setup() {
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  P=${NAME}x$BATS_TEST_NUMBER
  cp -R "$BATS_FILE_TMPDIR/project" "$BATS_TEST_TMPDIR/project"
  # the folder without symlinks (macOS links /var)
  DIR=$(cd "$BATS_TEST_TMPDIR/project" && pwd -P)
  cd "$DIR" || return
  mkdir mnt-home/.claude
  echo mounted >mnt-home/.claude/file
  printf '[project]\nname = "%s"\n[agent]\nimage = "%s"\nmounts = [\n  ".claude:/home/vscode/.claude:ro",\n]\n[proxy]\nmode = "dedicated"\nimage = "%s"\nallowed_hosts = ["github.com"]\n' \
    "$P" "$AGENT_IMAGE" "$PROXY_IMAGE" >sbxctr.toml
}

teardown() {
  # shown only when the test failed
  podman ps -a --filter "label=sbxctr.project=$P" || true
  podman logs "$P.proxy" 2>&1 | tail -n 20 || true
  "$SBXCTR" down --now >/dev/null 2>&1 || podman rm -f -t 0 "$P.agent" "$P.proxy" >/dev/null || true
  chmod -R u+rwx "$BATS_TEST_TMPDIR" || true
}

# The state of container $1: running, exited, or nothing
state() { podman ps -a --filter "name=^$P\.$1\$" --format '{{.State}}'; }

# Field $2 (a Go template) of podman inspect of container $1
field() { podman inspect --format "$2" "$P.$1"; }

# The address of container $1 of this project in its network $2
address() { field "$1" "{{(index .NetworkSettings.Networks \"$P.$2\").IPAddress}}"; }

# The IDs of both containers
ids() { podman inspect --format '{{.Id}}' "$P.agent" "$P.proxy"; }

@test "up, ps, exec, and down work without docker-compose" {
  run -0 "$SBXCTR" up
  [ "$(state proxy) $(state agent)" = 'running running' ]
  run -0 "$SBXCTR" ps
  [[ $output == *"$P.proxy"*"$P.agent"* || $output == *"$P.agent"*"$P.proxy"* ]]
  run -0 "$SBXCTR" exec sh -c 'echo "$HOME $(cat ~/.claude/file)"; echo x >/workspaces/new'
  [ "$output" = '/home/vscode mounted' ]
  # the file of the agent belongs to you
  [ -O mnt-workspaces/new ]
  run -0 "$SBXCTR" down
  [ -z "$(state proxy)$(state agent)" ]
  run -1 podman network exists "$P.proxy"
  run -1 podman network exists "$P.agent"
}

@test "keep copies a file of the agent" {
  "$SBXCTR" up
  "$SBXCTR" exec sh -c 'echo kept >/tmp/note'
  run -0 "$SBXCTR" keep /tmp/note
  [ "$(cat sbx-keep/agent.*/tmp/note)" = kept ]
}

# The values that docker-compose gave with sbxctr 10.0.0, recorded 2026-12-31.
# On purpose, the socket volume is gone, and the agent has a network
@test "podman inspect shows the same hardening as with compose" {
  "$SBXCTR" up
  local c caps='CAP_CHOWN CAP_DAC_OVERRIDE CAP_FOWNER CAP_FSETID CAP_KILL CAP_NET_BIND_SERVICE CAP_SETFCAP CAP_SETGID CAP_SETPCAP CAP_SETUID CAP_SYS_CHROOT'
  for c in agent proxy; do
    [ "$(field $c '{{.HostConfig.CapAdd}} {{.HostConfig.CapDrop}}')" = "[] [$caps]" ]
    [ "$(field $c '{{len .EffectiveCaps}} {{len .BoundingCaps}}')" = '0 0' ]
    [ "$(field $c '{{.HostConfig.SecurityOpt}} {{.HostConfig.Privileged}}')" = '[no-new-privileges] false' ]
    [ "$(field $c '{{.HostConfig.Init}} {{.HostConfig.RestartPolicy.Name}}')" = 'true unless-stopped' ]
    [ "$(field $c '{{.HostConfig.PidMode}} {{.HostConfig.IpcMode}} {{.HostConfig.CgroupMode}}')" = 'private shareable private' ]
    [ "$(field $c '{{.HostConfig.PidsLimit}} {{len .HostConfig.PortBindings}} {{len .HostConfig.Devices}}')" = '2048 0 0' ]
  done
  [ "$(field agent '{{.Config.User}} {{.HostConfig.NetworkMode}} {{.HostConfig.ReadonlyRootfs}} {{.Config.StopTimeout}}')" = '1000:1000 bridge false 10' ]
  [ "$(field proxy '{{.Config.User}} {{.HostConfig.NetworkMode}} {{.HostConfig.ReadonlyRootfs}} {{.Config.StopTimeout}}')" = '13:13 bridge true 45' ]
  # keep-id only for the agent: the proxy is an unprivileged user on the host
  [ "$(field agent '{{.HostConfig.UsernsMode}}')" = private ]
  [ -z "$(field proxy '{{.HostConfig.UsernsMode}}')" ]
  local nets='{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}'
  [ "$(field agent "$nets")" = "$P.agent " ]
  [ "$(field proxy "$nets")" = "$P.agent $P.proxy " ]
  local mounts='{{range .Mounts}}{{.Destination}} {{.RW}}{{"\n"}}{{end}}'
  [ "$(field agent "$mounts" | grep . | LC_ALL=C sort)" = $'/etc/ssl/certs/ca-certificates.crt false\n/home/vscode/.claude false\n/workspaces true' ]
  [ "$(field proxy "$mounts" | grep . | LC_ALL=C sort)" = $'/ca/ca-key.pem false\n/config/allowed-hosts false' ]
}

@test "the walls hold inside the containers" {
  "$SBXCTR" up
  run -0 "$SBXCTR" exec sh -c 'grep -E "^(CapEff|CapBnd|NoNewPrivs)" /proc/self/status | tr -d "\t"; ls /sys/class/net; id -u'
  [ "$output" = $'CapEff:0000000000000000\nCapBnd:0000000000000000\nNoNewPrivs:1\neth0\nlo\n1000' ]
  run -0 "$SBXCTR" exec sh -c 'touch ~/.claude/x 2>&1 || echo read-only'
  [[ $output == *read-only ]]
  run -0 "$SBXCTR" exec --service proxy sh -c 'id -u; for d in / /usr /var/tmp /config; do ! touch $d/x 2>/dev/null || echo "$d is writable"; done; touch /tmp/x /dev/shm/x && echo ok'
  [ "$output" = $'13\nok' ]
}

@test "a containers.conf that opens a wall is found before the container starts" {
  local conf=$BATS_TEST_TMPDIR/override.conf row
  # keep what the host sets there already
  local base=${CONTAINERS_CONF_OVERRIDE:-}
  for row in 'volumes = ["/etc:/hostetc:ro"]|it mounts /etc at /hostetc' \
    'privileged = true|it is privileged' \
    'ipcns = "host"|it shares the processes or the memory of the host'; do
    { [ -z "$base" ] || cat "$base"; printf '\n[containers]\n%s\n' "${row%%|*}"; } >"$conf"
    CONTAINERS_CONF_OVERRIDE=$conf run -1 "$SBXCTR" up
    [[ $output == *"without the settings of the sandbox: "*"${row#*|}"* ]] || { echo "$row: $output" >&2; return 1; }
    [ -z "$(podman ps -aq --filter "label=sbxctr.project=$P")" ]
  done
}

@test "a second up changes nothing, and a new setting makes only its container new" {
  "$SBXCTR" up
  local before after
  before=$(ids)
  run -0 "$SBXCTR" up
  [ "$(ids)" = "$before" ]
  mkdir mnt-home/new
  "$SBXCTR" config mounts
  run -0 "$SBXCTR" up
  after=$(ids)
  [ "$(head -n 1 <<<"$after")" != "$(head -n 1 <<<"$before")" ]
  [ "$(tail -n 1 <<<"$after")" = "$(tail -n 1 <<<"$before")" ]
  run -0 "$SBXCTR" exec test -d /home/vscode/new
}

@test "proxy-restart checks squid_file first, and leaves the agent alone" {
  podman run --rm "$PROXY_IMAGE" cat /config/squid.conf >my.conf
  echo 'squid_file = "my.conf"' >>sbxctr.toml
  "$SBXCTR" up
  local before ip
  before=$(ids) ip=$(address proxy agent)
  echo 'no_such_directive on' >>my.conf
  run -1 "$SBXCTR" proxy-restart
  [[ $output == *no_such_directive*"Squid cannot use squid_file $DIR/my.conf; the proxy is not changed"* ]]
  [ "$(ids)" = "$before" ]
  sed -i.bak '$d' my.conf
  run -0 "$SBXCTR" proxy-restart
  [ "$(ids | head -n 1)" = "$(head -n 1 <<<"$before")" ]
  [ "$(ids | tail -n 1)" != "$(tail -n 1 <<<"$before")" ]
  [ "$(state proxy)" = running ]
  [ "$(address proxy agent)" = "$ip" ]
}

# s_client <host>:<port> [option]...: a TLS connection from the network of the
# agent through its proxy, which must have a certificate of the CA of sbxctr. The
# test image of the agent has no TLS client, that of the proxy has one
s_client() {
  local to=$1
  shift
  podman run --rm -i --network "container:$P.agent" --user 13:13 \
    -v "${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/ca/ca.pem:/ca.pem:ro" "$PROXY_IMAGE" \
    timeout 20 openssl s_client -verify_return_error -CAfile /ca.pem \
    -proxy "$(address proxy agent):3128" -connect "$to" -servername "${to%:*}" "$@" 2>&1
}

# Status of a request to <host>:<port> $1 from the agent; a refused CONNECT counts
ask() {
  printf 'GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' "${1%:*}" |
    s_client "$1" -quiet | sed -nE 's/.*(HTTP\/1\.[01]|CONNECT failed:) ([0-9]{3}).*/\2/p' | head -n 1
}

# Prints open or closed: whether container $1 connects to address $2, port $3
reach() {
  podman exec "$1" timeout 5 bash -c ': <"/dev/tcp/$1/$2"' - "$2" "$3" 2>/dev/null && echo open || echo closed
}

@test "AD-100 the agent reaches an allowed host through the proxy, and nothing else" {
  "$SBXCTR" up
  [ "$(ask github.com:443)" = 200 ]
  # the proxy decrypts: it made the certificate that the agent gets
  run -0 s_client github.com:443 </dev/null
  [[ $output == *'issuer=CN = sbxctr CA'* || $output == *'issuer=CN=sbxctr CA'* ]]
  # not allowed, another port, the host, and a private address
  local to
  for to in example.com:443 github.com:22 host.containers.internal:443 169.254.1.2:443 192.168.1.1:443; do
    [ "$(ask $to)" = 403 ] || { echo "$to: $(ask $to)" >&2; return 1; }
  done

  # a second project, and a server on the host
  local first=$P one=$DIR host port=$((20000 + RANDOM % 10000)) server
  cp -R "$DIR" "$BATS_TEST_TMPDIR/second"
  cd "$BATS_TEST_TMPDIR/second"
  P=${first}b
  sed -i.bak "s/name = \"$first\"/name = \"$P\"/" sbxctr.toml
  "$SBXCTR" up
  local b_agent b_proxy b_out
  b_agent=$(address agent agent) b_proxy=$(address proxy agent) b_out=$(address proxy proxy)
  podman exec -d "$P.agent" perl -MIO::Socket::INET -e \
    '$s = IO::Socket::INET->new(LocalPort => 7000, Listen => 5) or die; while ($c = $s->accept) { close $c }'
  python3 -I -m http.server "$port" --directory "$BATS_TEST_TMPDIR/second/mnt-workspaces" >/dev/null 2>&1 3>&- &
  server=$!
  P=$first
  cd "$one"
  host=$(podman exec "$P.proxy" getent hosts host.containers.internal | awk '{ print $1; exit }')
  sleep 1
  local -a got=(
    # these prove that the addresses answer to somebody
    "$(reach "$P.proxy" "$host" "$port")" "$(reach "${first}b.agent" "$b_proxy" 3128)"
    "$(reach "${first}b.proxy" "$b_agent" 7000)" "$(reach "$P.proxy" 1.1.1.1 443)"
    "$(reach "$P.agent" "$host" "$port")" "$(reach "$P.agent" "$b_proxy" 3128)"
    "$(reach "$P.agent" "$b_agent" 7000)" "$(reach "$P.agent" 1.1.1.1 443)"
    "$(reach "$P.agent" "$b_out" 3128)" "$(reach "$P.agent" "$(address proxy proxy)" 3128)"
    # nor does one proxy reach the other project
    "$(reach "$P.proxy" "$b_out" 3128)" "$(reach "$P.proxy" "$b_agent" 7000)"
  )
  kill "$server"
  (cd "$BATS_TEST_TMPDIR/second" && "$SBXCTR" down --now)
  [ "${got[*]}" = 'open open open open closed closed closed closed closed closed closed closed' ] ||
    { echo "${got[*]}" >&2; return 1; }
  run ! "$SBXCTR" exec getent hosts github.com
}

@test "AD-100 other containers of the host do not reach the proxy" {
  "$SBXCTR" up
  local other=${P}other ip
  podman network create "$other" >/dev/null
  podman run -d --init --name "$other" --network podman --network "$other" "$AGENT_IMAGE" sleep 60 >/dev/null
  local -a got=("$(reach "$other" 1.1.1.1 443)")
  for ip in "$(address proxy proxy)" "$(address proxy agent)"; do got+=("$(reach "$other" "$ip" 3128)"); done
  podman rm -f -t 0 "$other" >/dev/null
  podman network rm "$other" >/dev/null
  [ "${got[*]}" = 'open closed closed' ] || { echo "${got[*]}" >&2; return 1; }
}

@test "AD-100 the proxy keeps its address over podman restart" {
  "$SBXCTR" up
  local ip agent
  ip=$(address proxy agent) agent=$(field agent '{{.Id}}')
  podman restart --time 1 "$P.proxy" >/dev/null
  # as sbxctr does it: podman wait needs the timers of systemd, which a CI
  # runner does not run
  timeout 20 bash -c 'until podman healthcheck run "$1" >/dev/null 2>&1; do sleep 0.5; done' - "$P.proxy"
  [ "$(address proxy agent)" = "$ip" ]
  [ "$(ask github.com:443)" = 200 ]
  [ "$(field agent '{{.Id}}')" = "$agent" ]
}

@test "AD-100 stop and start work, and the proxy keeps its address" {
  "$SBXCTR" up
  local ip agent
  ip=$(address proxy agent) agent=$(field agent '{{.Id}}')
  run -0 "$SBXCTR" stop
  [ "$(state proxy) $(state agent)" = 'exited exited' ]
  run -0 "$SBXCTR" start
  [ "$(state proxy) $(state agent)" = 'running running' ]
  [ "$(address proxy agent)" = "$ip" ]
  [ "$(ask github.com:443)" = 200 ]
  [ "$(field agent '{{.Id}}')" = "$agent" ]
}

@test "a squid.conf that the agent cannot reach fails at up" {
  podman run --rm "$PROXY_IMAGE" cat /config/squid.conf >my.conf
  echo 'squid_file = "my.conf"' >>sbxctr.toml
  sed -i.bak 's/^http_port 0.0.0.0:3128/http_port 127.0.0.1:3128/' my.conf
  echo 'proxy_timeout = "10"' >timeout
  sed -i.bak '/^\[proxy\]/r timeout' sbxctr.toml
  run -1 "$SBXCTR" up
  [[ $output == *'the proxy is not healthy within 10s'* ]]
  [ -z "$(state agent)" ]
}

@test "TERM ends both containers in time, without a kill" {
  "$SBXCTR" up
  local t0=$SECONDS
  "$SBXCTR" stop
  [ $((SECONDS - t0)) -lt 30 ]
  [ "$(field proxy '{{.State.ExitCode}}')" = 0 ]
  # 143 is TERM, 137 would be a kill
  [ "$(field agent '{{.State.ExitCode}}')" = 143 ]
}

@test "a copied project does not touch the containers of the first one" {
  "$SBXCTR" up
  local before
  before=$(ids)
  cp -R "$DIR" "$BATS_TEST_TMPDIR/copy"
  cd "$BATS_TEST_TMPDIR/copy"
  run -1 "$SBXCTR" down
  [[ $output == *"the name '$P' is in use by $DIR"* ]]
  [ "$(ids)" = "$before" ]
  cd "$DIR"
}

@test "AD-99 allowed_hosts opens and closes a host, and only the proxy becomes new" {
  echo "squid_file = \"$BATS_FILE_TMPDIR/squid.conf\"" >>sbxctr.toml
  "$SBXCTR" up
  local agent
  agent=$(field agent '{{.Id}}')
  [ "$(ask example.com:443)" = 403 ]
  sed -i.bak 's/^allowed_hosts = .*/allowed_hosts = [".example.com"]/' sbxctr.toml
  run -0 "$SBXCTR" up
  [ "$(ask example.com:443)" = 200 ]
  [ "$(ask github.com:443)" = 403 ]
  # without the key, nothing is open (AD-104)
  sed -i.bak '/^allowed_hosts = /d' sbxctr.toml
  run -0 "$SBXCTR" up
  [ "$(ask example.com:443)" = 403 ]
  # a wrong entry leaves the running proxy as it is
  local proxy
  proxy=$(field proxy '{{.Id}}')
  echo 'allowed_hosts = ["https://github.com"]' >>sbxctr.toml
  run -1 "$SBXCTR" up
  [ "$(field proxy '{{.Id}} {{.State.Status}}')" = "$proxy running" ]
  [ "$(field agent '{{.Id}}')" = "$agent" ]
}
