#!/usr/bin/env bash
# Live-engine shutdown test of sbx-base/compose.yaml on Linux with Podman
# (not part of `bats tests/`). Compares the base compose file (OLD_REF,
# default 9fc87fb^, the last commit before the shutdown fix) with the working
# copy: stop duration and exit codes of agent and proxy, with and without the
# broker bridge folder. An OLD_REF without a 'socket' service (9fc87fb^ names
# it socket-owner) cannot run with the broker: that case is INFO, not FAIL.
# Also runs the real CLI (sbxctr.sh down, and down --now with down_now_timeout)
# on a layout v2 project made by 'sbxctr.sh init --here --base-repo <repo>
# --base-ref <HEAD>' with the broker off; the broker is not started, so its
# token revocation is not tested.
# Everything lives in fresh projects, volumes, and images named sbxshut<pid>*; only those are removed.
# Needs podman, a compose provider for `podman compose`, sbxctr.sh version 7
# or later, and network for the first image build; missing setup fails the
# run. No secrets needed.
# PODMAN_COMPOSE_PROVIDER defaults to the docker-compose on PATH, so Podman
# does not pick another one; the run prints the provider and its version.
# The CLI needs a Podman socket under $XDG_RUNTIME_DIR that already answers; the test neither
# starts nor stops it, so a missing or unresponsive socket fails the run as a setup failure.
# Optional: COMPOSE (default "podman compose"), OLD_REF, SBX_PROXY_IMAGE
# (prebuilt proxy image), SBX_AGENT_IMAGE (agent image; default: the proxy
# image, which has bash and socat). An OLD_REF of layout v2 whose compose
# file still needs SBX_WORKING_DIR reads it from the environment of the call.
# shellcheck disable=SC2317
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
read -ra compose <<< "${COMPOSE:-podman compose}"
old_ref=${OLD_REF:-9fc87fb^}
# Project names are $id plus at most 17 characters: with a PID of up to 7
# digits they stay within the 31 characters of WS-07
id=sbxshut$$
orig_path=$PATH
# Outside the repo: SY-02 refuses a local base_repo ($here) that contains a
# project's mnt-workspaces/; mktemp -d makes the folder with mode 700
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sbxshut.XXXXXX") || { echo "FAIL cannot create a temp folder" >&2; exit 1; }
chmod 700 "$tmp" || { echo "FAIL cannot set the mode of $tmp" >&2; rm -rf "$tmp"; exit 1; }
built=
fail=0
projects=()

check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
# Fails the run when a condition does not hold: name, then a command
assert() { local n=$1; shift; if "$@"; then echo "PASS $n"; else echo "FAIL $n"; fail=1; fi; }

# The compose file of a project: sbx-base/compose.yaml (layout v2), or the
# v6 file sandbox/cfg-01-compose.yaml when OLD_REF predates layout v2
compose_file() { # project
  if [ -f "$tmp/$1/sandbox/cfg-01-compose.yaml" ]; then echo "$tmp/$1/sandbox/cfg-01-compose.yaml"
  else echo "$tmp/$1/sbx-base/compose.yaml"; fi
}
# Compose for one project; sets the variables of both layouts (the v6 file
# reads SQUID_IMAGE and AGENT_IMAGE, v2 the SBX_* variables): project, args...
dc() {
  local p=$1; shift
  COMPOSE_PROJECT_NAME=$p SBXI_NAME=$p \
    SBX_SQUID_CONF="$tmp/$p/sbx-base/squid.conf" SQUID_IMAGE=$image AGENT_IMAGE=$agent_image \
    "${compose[@]}" -f "$(compose_file "$p")" -f "$tmp/$p/override.yaml" "$@"
}

# Removes only sbxshut<pid> resources; a failed removal is reported and fails the run
cleanup() {
  local rc=$? p
  for p in "${projects[@]}"; do
    # A CLI project whose init failed has no compose file and nothing to stop
    [ -f "$(compose_file "$p")" ] || continue
    case $p in "$id"*)
      dc "$p" down -v --remove-orphans >/dev/null ||
        { echo "FAIL cleanup $p: compose down" >&2; rc=1; } ;;
    esac
  done
  if [ -n "$built" ]; then podman rmi -f "$built" >/dev/null || { echo "FAIL cleanup: podman rmi $built" >&2; rc=1; }; fi
  # init leaves sbx-base/ read-only (LY-06): give write access back to remove it
  chmod -R u+w "$tmp" 2>/dev/null
  rm -rf "$tmp" || { echo "FAIL cleanup: rm $tmp" >&2; rc=1; }
  exit "$rc"
}
trap cleanup EXIT

command -v podman >/dev/null || { echo "FAIL podman is not installed"; exit 1; }
podman info >/dev/null 2>&1 || { echo "FAIL podman does not work"; exit 1; }
# podman compose picks its provider itself; pin the docker-compose on PATH
if [ -z "${PODMAN_COMPOSE_PROVIDER:-}" ] && command -v docker-compose >/dev/null; then
  PODMAN_COMPOSE_PROVIDER=$(command -v docker-compose)
  export PODMAN_COMPOSE_PROVIDER
fi
echo "INFO compose provider: ${PODMAN_COMPOSE_PROVIDER:-unset (Podman picks)}," \
  "docker-compose $(docker-compose version --short 2>/dev/null || echo missing)"
"${compose[@]}" version >/dev/null 2>&1 || { echo "FAIL compose command '${compose[*]}' does not work"; exit 1; }
git -C "$here" rev-parse --verify -q "$old_ref^{commit}" >/dev/null || { echo "FAIL OLD_REF '$old_ref' not found"; exit 1; }
# OLD_REF may predate layout v2: then its compose file is cfg-01-compose.yaml
if git -C "$here" cat-file -e "$old_ref:sbx-base/compose.yaml" 2>/dev/null; then old_file=sbx-base/compose.yaml
elif git -C "$here" cat-file -e "$old_ref:cfg-01-compose.yaml" 2>/dev/null; then old_file=cfg-01-compose.yaml
else echo "FAIL OLD_REF '$old_ref' has neither sbx-base/compose.yaml nor cfg-01-compose.yaml"; exit 1; fi
# The broker override extends a 'socket' service; older files name it otherwise
old_socket=0
grep -q '^  socket:' <(git -C "$here" show "$old_ref:$old_file") && old_socket=1
cli_version=$(sed -n 's/^readonly VERSION=\([0-9][0-9]*\).*/\1/p' "$here/sbxctr.sh" | head -n 1)
[ "${cli_version:-0}" -ge 7 ] || { echo "FAIL sbxctr.sh is version '${cli_version:-?}'; the CLI part needs version 7 (layout v2)"; exit 1; }
[ -n "${XDG_RUNTIME_DIR:-}" ] || { echo "FAIL XDG_RUNTIME_DIR is not set (the sbxctr.sh CLI needs it for the Podman socket)"; exit 1; }
cli_sock=$XDG_RUNTIME_DIR/podman/podman.sock
[ -S "$cli_sock" ] || { echo "FAIL podman socket $cli_sock is missing; start a Podman socket before running this test"; exit 1; }
podman --remote --url "unix://$cli_sock" info >/dev/null 2>&1 || { echo "FAIL podman socket $cli_sock does not answer"; exit 1; }

# The proxy image is built from the repo root as context (RL-04); it also
# serves as the agent image unless SBX_AGENT_IMAGE is set
if [ -n "${SBX_PROXY_IMAGE:-}" ]; then
  image=$SBX_PROXY_IMAGE
else
  image=localhost/$id-proxy:1
  podman build -q -t "$image" -f "$here/images/proxy/Dockerfile" "$here" >/dev/null || { echo "FAIL proxy image build"; exit 1; }
  built=$image
fi
agent_image=${SBX_AGENT_IMAGE:-$image}
# Image variables of layout v2 (IM-01); they win over the compose defaults
# and over IMAGES.lock, also for the CLI (IM-03)
export SBX_PROXY_IMAGE=$image SBX_AGENT_IMAGE=$agent_image

# Writes the project's compose override: the broker bridge folder when $2 is on
write_override() { # project, broker (on|off)
  # An empty "services:" is null, which compose rejects; off needs a mapping
  if [ "$2" != on ]; then
    echo "services: {}" >"$tmp/$1/override.yaml"
    return
  fi
  {
    echo "services:"
    printf '  socket:\n    volumes: [egress-broker:/run/egress-broker]\n'
    printf '    command: ["sh", "-c", "chown 13:13 /run/egress /run/egress-broker"]\n'
    printf '  proxy:\n    volumes: [egress-broker:/run/egress-broker]\n'
    printf 'volumes:\n  egress-broker: {}\n'
  } >"$tmp/$1/override.yaml"
}

# Lays out a project with the compose file from $2 (old or new) and the
# working copy's squid.conf: layout v2 (sbx-base/, mnt-workspaces/), or the
# v6 layout (sandbox/, sandbox/local/) for an old file of v6; prints nothing
prepare() { # project, source (old|new), broker (on|off)
  local p=$1 d=$tmp/$1
  if [ "$2" = old ] && [ "$old_file" = cfg-01-compose.yaml ]; then
    mkdir -p "$d/sandbox/local" "$d/$p" "$d/worktrees"
    git -C "$here" show "$old_ref:$old_file" >"$d/sandbox/cfg-01-compose.yaml"
    # The v6 file names Dockerfile.proxy in its build section (no build here)
    cp "$here/images/proxy/Dockerfile" "$d/sandbox/Dockerfile.proxy"
    cp "$here/sbx-base/squid.conf" "$d/sandbox/local/squid.conf"
  else
    mkdir -p "$d/sbx-base" "$d/mnt-workspaces/$p" "$d/mnt-workspaces/worktrees"
    if [ "$2" = old ]; then git -C "$here" show "$old_ref:$old_file" >"$d/sbx-base/compose.yaml"
    else cp "$here/sbx-base/compose.yaml" "$d/sbx-base/compose.yaml"; fi
    cp "$here/sbx-base/squid.conf" "$d/sbx-base/squid.conf"
  fi
  write_override "$p" "$3"
}

now() { date +%s.%N; }
running() { podman inspect -f '{{.State.Running}}' "$1" 2>/dev/null; }
exit_code() { podman inspect -f '{{.State.ExitCode}}' "$1" 2>/dev/null; }
# Whole seconds of a stop: start and end timestamps
secs() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%d", b - a + 0.5 }'; }

# Starts a project, stops it, and sets agent_rc, proxy_rc, and stop_s
run_case() { # source, broker, hold (idle|conn)
  local p=$id$1$2$3 t0 t1 n stop_rc
  projects+=("$p")
  prepare "$p" "$1" "$2"
  dc "$p" up -d --no-build >/dev/null 2>&1 || { echo "FAIL $p: up"; fail=1; return 1; }
  for n in $(seq 60); do
    dc "$p" exec -T proxy test -S /run/egress/http.sock 2>/dev/null &&
      { [ "$2" = off ] || dc "$p" exec -T proxy test -S /run/egress-broker/http.sock 2>/dev/null; } && break
    sleep 1
  done
  [ "$n" -lt 60 ] || { echo "FAIL $p: proxy sockets"; fail=1; return 1; }
  if [ "$3" = conn ]; then
    # An idle client connection through the agent bridge keeps Squid draining
    dc "$p" exec -T -d agent bash -c 'exec 3<>/dev/tcp/127.0.0.1/3128; sleep 120' >/dev/null 2>&1
    sleep 1
  fi
  t0=$(now); dc "$p" stop >/dev/null 2>&1; stop_rc=$?; t1=$(now)
  [ "$stop_rc" -eq 0 ] || { echo "FAIL $p: stop exited $stop_rc"; fail=1; return 1; }
  for n in agent proxy; do
    [ "$(running "$p.$n")" = false ] || { echo "FAIL $p: $n not stopped (running='$(running "$p.$n")')"; fail=1; return 1; }
  done
  stop_s=$(secs "$t0" "$t1")
  agent_rc=$(exit_code "$p.agent"); proxy_rc=$(exit_code "$p.proxy")
  echo "INFO $p: stop ${stop_s}s, agent exit ${agent_rc}, proxy exit ${proxy_rc}"
}

for broker in off on; do
  # Baseline: the base file is killed after the engine's default grace
  if [ "$broker" = on ] && [ "$old_socket" = 0 ]; then
    echo "INFO old-on: skipped; OLD_REF '$old_ref' has no 'socket' service, so" \
      "the broker override makes an invalid project"
  elif run_case old "$broker" idle; then
    check "old-$broker-agent-exit" 137 "$agent_rc"
    check "old-$broker-proxy-exit" 137 "$proxy_rc"
    assert "old-$broker-slow-stop" test "$stop_s" -ge 15
  fi
  # Fixed: both services exit 0 on TERM; Squid waits at most its 15 s
  # shutdown_lifetime, so the stop takes at most 15 s plus 5 s of scheduling,
  # still below the 45 s grace period
  if run_case new "$broker" idle; then
    check "new-$broker-agent-exit" 0 "$agent_rc"
    check "new-$broker-proxy-exit" 0 "$proxy_rc"
    assert "new-$broker-bounded-stop" test "$stop_s" -le 20
  fi
  # Fixed with an active connection: Squid may drain, but the engine must not kill it
  if run_case new "$broker" conn; then
    check "new-$broker-conn-agent-exit" 0 "$agent_rc"
    check "new-$broker-conn-proxy-exit" 0 "$proxy_rc"
    assert "new-$broker-conn-within-grace" test "$stop_s" -le 45
  fi
done

# The real CLI: the repo's sbxctr.sh runs from each project root, broker off.
# Shims in $tmp/bin send docker-compose to $COMPOSE, logging each call's arguments, and make
# systemctl a no-op, so the CLI never starts a host unit
mkdir -p "$tmp/bin"
{
  cat <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${CALLS_LOG:-/dev/null}"
EOF
  printf 'export PATH=%q\n' "$orig_path"
  printf 'exec'; printf ' %q' "${compose[@]}"; printf ' "$@"\n'
} >"$tmp/bin/docker-compose"
printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp/bin/systemctl"
chmod +x "$tmp/bin/docker-compose" "$tmp/bin/systemctl"

# Runs the repo's CLI from the project root (a v2 project holds no copy):
# project, args...
cli_run() {
  local p=$1; shift
  (cd "$tmp/$p" && env XDG_CONFIG_HOME="$tmp/$p/xdg" CALLS_LOG="$tmp/$p.calls" PATH="$tmp/bin:$PATH" \
    bash "$here/sbxctr.sh" "$@")
}
# Makes a layout v2 project with 'init --here --name <project> --base-repo
# <repo> --base-ref <HEAD>' (SY-01, SY-02), so sbx-base/ is this checkout's
# last commit and sbxctr.toml holds [project] name (WS-07); with $2 set,
# down_now_timeout goes under [project] too; prints FAIL lines only
prepare_cli() { # project, down_now_timeout (seconds, or empty)
  local p=$1 d=$tmp/$1
  mkdir -p "$d/xdg"
  write_override "$p" off
  cli_run "$p" init --here --name "$p" --base-repo "$here" --base-ref "$(git -C "$here" rev-parse HEAD)" >"$tmp/$p.init" 2>&1 ||
    { echo "FAIL $p: init"; sed 's/^/  /' "$tmp/$p.init"; return 1; }
  [ -f "$d/sbx-base/MANIFEST" ] || { echo "FAIL $p: init wrote no sbx-base/MANIFEST"; return 1; }
  grep -Fqx "name = \"$p\"" "$d/sbxctr.toml" || { echo "FAIL $p: init wrote no [project] name"; return 1; }
  [ -n "$2" ] || return 0
  awk -v v="$2" '
    { print }
    /^\[project\]$/ { print "down_now_timeout = \"" v "\"" }
  ' "$d/sbxctr.toml" >"$d/sbxctr.toml.new" && mv "$d/sbxctr.toml.new" "$d/sbxctr.toml"
}

# Starts a project with an idle client on the proxy, stops it with the CLI (down, or
# down --now), and sets cli_rc, proxy_rc, agent_rc, and stop_s; the exit codes come from
# Podman's died events, since down removes the containers. The events are read after down
# with a non-streaming query bounded by a --since timestamp taken before down.
cli_case() { # name, plain|now, down_now_timeout (empty: default), expected last compose call
  local p=$id$1 t0 t1 n since cli_rc
  local -a args=(down)
  [ "$2" = now ] && args+=(--now)
  projects+=("$p")
  prepare_cli "$p" "$3" || { fail=1; return 1; }
  # The compose files in the order of RS-04, broker off; images are exported
  env -u COMPOSE_PROJECT_NAME SBXI_NAME="$p" SBX_SQUID_CONF="$tmp/$p/sbx-base/squid.conf" \
    DOCKER_HOST="unix://$cli_sock" \
    COMPOSE_FILE="$tmp/$p/sbx-base/compose.yaml:$tmp/$p/sbx-base/compose.podman.yaml:$tmp/$p/sbx-base/compose.mounts.yaml" \
    "${compose[@]}" up -d --no-build >/dev/null 2>&1 || { echo "FAIL $p: up"; fail=1; return 1; }
  for n in $(seq 60); do
    podman exec "$p.proxy" test -S /run/egress/http.sock 2>/dev/null && break
    sleep 1
  done
  [ "$n" -lt 60 ] || { echo "FAIL $p: proxy socket"; fail=1; return 1; }
  podman exec -d "$p.agent" bash -c 'exec 3<>/dev/tcp/127.0.0.1/3128; sleep 120' >/dev/null 2>&1
  sleep 1
  since=$(date -u +%Y-%m-%dT%H:%M:%S.%NZ)
  t0=$(now); cli_run "$p" "${args[@]}" >"$tmp/$p.out" 2>&1; cli_rc=$?; t1=$(now)
  stop_s=$(secs "$t0" "$t1")
  if ! podman events --stream=false --since "$since" --filter event=died \
      --format '{{.Name}} {{.Status}} {{.ContainerExitCode}}' >"$tmp/$p.events" 2>"$tmp/$p.events.err"; then
    echo "FAIL $p: podman events query failed"; sed 's/^/  /' "$tmp/$p.events.err"; fail=1; return 1
  fi
  if [ "$cli_rc" -ne 0 ]; then
    echo "FAIL $p: CLI exit $cli_rc"; sed 's/^/  /' "$tmp/$p.out"; fail=1; return 1
  fi
  check "$1-compose-call" "$4" "$(tail -n 1 "$tmp/$p.calls" 2>/dev/null)"
  for n in agent proxy; do
    podman container exists "$p.$n" 2>/dev/null && { echo "FAIL $p: $n not removed by down"; fail=1; }
  done
  proxy_rc=$(awk -v n="$p.proxy" '$1 == n && $2 == "died" { c = $3 } END { print c }' "$tmp/$p.events")
  agent_rc=$(awk -v n="$p.agent" '$1 == n && $2 == "died" { c = $3 } END { print c }' "$tmp/$p.events")
  echo "INFO $p: CLI ${args[*]} ${stop_s}s, agent exit ${agent_rc:-none}, proxy exit ${proxy_rc:-none}"
}

# Plain down: the proxy drains its idle client within its 15 s shutdown_lifetime
if cli_case cli-plain plain "" "down -v"; then
  check "cli-plain-agent-exit" 0 "$agent_rc"
  check "cli-plain-proxy-exit" 0 "$proxy_rc"
  assert "cli-plain-bounded-stop" test "$stop_s" -le 20
fi
# down --now with the default down_now_timeout (3 s): the engine kills the draining proxy
if cli_case cli-now-default now "" "down -v --timeout 3"; then
  check "cli-now-default-proxy-exit" 137 "$proxy_rc"
  assert "cli-now-default-fast-stop" test "$stop_s" -le 12
fi
# down_now_timeout = 20 in sbxctr.toml: the proxy finishes its 15 s drain inside the timeout
if cli_case cli-now-config now 20 "down -v --timeout 20"; then
  check "cli-now-config-proxy-exit" 0 "$proxy_rc"
  assert "cli-now-config-bounded-stop" test "$stop_s" -le 25
fi

exit "$fail"
