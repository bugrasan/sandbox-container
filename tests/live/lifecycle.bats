#!/usr/bin/env bats
# Tests of the life cycle with a real Podman and real containers (AD-97): up, ps,
# stop, start, down, exec, and keep without docker-compose, and the walls of the
# containers. Not part of `bats tests`; run: bats tests/live/lifecycle.bats
# SBX_LIVE_PROXY: proxy image to use, default a build of images/proxy/Dockerfile
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

AGENT_IMAGE=docker.io/library/debian:trixie-slim

setup_file() {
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
  P=${NAME}x$BATS_TEST_NUMBER
  cp -R "$BATS_FILE_TMPDIR/project" "$BATS_TEST_TMPDIR/project"
  # the folder without symlinks (macOS links /var)
  DIR=$(cd "$BATS_TEST_TMPDIR/project" && pwd -P)
  cd "$DIR" || return
  mkdir mnt-home/.claude
  echo mounted >mnt-home/.claude/file
  printf '[project]\nname = "%s"\n[agent]\nimage = "%s"\nmounts = [\n  ".claude:/home/vscode/.claude:ro",\n]\n[proxy]\nimage = "%s"\n' \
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

# The IDs of both containers
ids() { podman inspect --format '{{.Id}}' "$P.agent" "$P.proxy"; }

@test "up, ps, stop, start, exec, and down work without docker-compose" {
  run -0 "$SBXCTR" up
  [ "$(state proxy) $(state agent)" = 'running running' ]
  run -0 "$SBXCTR" ps
  [[ $output == *"$P.proxy"*"$P.agent"* || $output == *"$P.agent"*"$P.proxy"* ]]
  run -0 "$SBXCTR" exec sh -c 'echo "$HOME $(cat ~/.claude/file)"; echo x >/workspaces/new'
  [ "$output" = '/home/vscode mounted' ]
  # the file of the agent belongs to you
  [ -O mnt-workspaces/new ]
  run -0 "$SBXCTR" stop
  [ "$(state proxy) $(state agent)" = 'exited exited' ]
  run -0 "$SBXCTR" start
  [ "$(state proxy) $(state agent)" = 'running running' ]
  run -0 "$SBXCTR" down
  [ -z "$(state proxy)$(state agent)" ]
  run -1 podman network exists "$P.proxy"
}

@test "keep copies a file of the agent" {
  "$SBXCTR" up
  "$SBXCTR" exec sh -c 'echo kept >/tmp/note'
  run -0 "$SBXCTR" keep /tmp/note
  [ "$(cat sbx-keep/agent.*/tmp/note)" = kept ]
}

# The values that docker-compose gave with sbxctr 10.0.0, recorded 2026-12-31.
# On purpose, the socket volume and the proxy variables are gone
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
  [ "$(field agent '{{.Config.User}} {{.HostConfig.NetworkMode}} {{.HostConfig.ReadonlyRootfs}} {{.Config.StopTimeout}}')" = '1000:1000 none false 10' ]
  [ "$(field proxy '{{.Config.User}} {{.HostConfig.NetworkMode}} {{.HostConfig.ReadonlyRootfs}} {{.Config.StopTimeout}}')" = '13:13 bridge true 45' ]
  # keep-id only for the agent: the proxy is an unprivileged user on the host
  [ "$(field agent '{{.HostConfig.UsernsMode}}')" = private ]
  [ -z "$(field proxy '{{.HostConfig.UsernsMode}}')" ]
  local mounts='{{range .Mounts}}{{.Destination}} {{.RW}}{{"\n"}}{{end}}'
  [ "$(field agent "$mounts" | grep . | LC_ALL=C sort)" = $'/etc/ssl/certs/ca-certificates.crt false\n/home/vscode/.claude false\n/workspaces true' ]
  [ "$(field proxy "$mounts" | grep . | LC_ALL=C sort)" = $'/ca/ca-key.pem false\n/config/squid.conf false' ]
}

@test "the walls hold inside the containers" {
  "$SBXCTR" up
  run -0 "$SBXCTR" exec sh -c 'grep -E "^(CapEff|CapBnd|NoNewPrivs)" /proc/self/status | tr -d "\t"; ls /sys/class/net; id -u'
  [ "$output" = $'CapEff:0000000000000000\nCapBnd:0000000000000000\nNoNewPrivs:1\nlo\n1000' ]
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

@test "proxy-restart checks squid.conf first, and leaves the agent alone" {
  "$SBXCTR" up
  local before
  before=$(ids)
  "$SBXCTR" shadow squid.conf
  echo 'no_such_directive on' >>sbx-local/squid.conf
  run -1 "$SBXCTR" proxy-restart
  [[ $output == *'sbx-local/squid.conf check failed; proxy not restarted'* ]]
  [ "$(ids)" = "$before" ]
  sed -i.bak '$d' sbx-local/squid.conf
  run -0 "$SBXCTR" proxy-restart
  [ "$(ids | head -n 1)" = "$(head -n 1 <<<"$before")" ]
  [ "$(ids | tail -n 1)" != "$(tail -n 1 <<<"$before")" ]
  [ "$(state proxy)" = running ]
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
