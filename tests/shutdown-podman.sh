#!/usr/bin/env bash
# Live-engine shutdown test of cfg-01-compose.yaml on Linux with Podman (not part of `bats tests/`).
# Compares the base compose file (OLD_REF, default origin/main) with the working copy:
# stop duration and exit codes of agent and proxy, with and without the broker bridge folder.
# Also runs the real CLI (sbxctr.sh down, and down --now with down_now_timeout) on a project copy
# with the broker off; the broker itself is not started, so its token revocation is not tested.
# Everything lives in fresh projects, volumes, and images named sbxshut<pid>*; only those are removed.
# Needs podman, a compose provider for `podman compose`, and network for the first image build;
# missing setup fails the run. No secrets needed; no token broker is started.
# The CLI needs a Podman socket under $XDG_RUNTIME_DIR that already answers; the test neither
# starts nor stops it, so a missing or unresponsive socket fails the run as a setup failure.
# Optional: COMPOSE (default "podman compose"), SQUID_IMAGE (prebuilt proxy image; also used for the agent), OLD_REF.
# shellcheck disable=SC2317
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
read -ra compose <<< "${COMPOSE:-podman compose}"
old_ref=${OLD_REF:-origin/main}
id=sbxshut$$
orig_path=$PATH
tmp=$here/.sbxshut-$$
mkdir -m 700 "$tmp" || { echo "FAIL cannot create $tmp" >&2; exit 1; }
built=
fail=0
projects=()

check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
# Fails the run when a condition does not hold: name, then a command
assert() { local n=$1; shift; if "$@"; then echo "PASS $n"; else echo "FAIL $n"; fail=1; fi; }

# Removes only sbxshut<pid> resources; a failed removal is reported and fails the run
cleanup() {
  local rc=$? p
  for p in "${projects[@]}"; do
    case $p in "$id"*)
      COMPOSE_PROJECT_NAME=$p SBXI_NAME=$p "${compose[@]}" -f "$tmp/$p/sandbox/cfg-01-compose.yaml" -f "$tmp/$p/override.yaml" down -v --remove-orphans >/dev/null ||
        { echo "FAIL cleanup $p: compose down" >&2; rc=1; } ;;
    esac
  done
  if [ -n "$built" ]; then podman rmi -f "$built" >/dev/null || { echo "FAIL cleanup: podman rmi $built" >&2; rc=1; }; fi
  rm -rf "$tmp" || { echo "FAIL cleanup: rm $tmp" >&2; rc=1; }
  exit "$rc"
}
trap cleanup EXIT

command -v podman >/dev/null || { echo "FAIL podman is not installed"; exit 1; }
podman info >/dev/null 2>&1 || { echo "FAIL podman does not work"; exit 1; }
"${compose[@]}" version >/dev/null 2>&1 || { echo "FAIL compose command '${compose[*]}' does not work"; exit 1; }
git -C "$here" rev-parse --verify -q "$old_ref^{commit}" >/dev/null || { echo "FAIL OLD_REF '$old_ref' not found"; exit 1; }
[ -n "${XDG_RUNTIME_DIR:-}" ] || { echo "FAIL XDG_RUNTIME_DIR is not set (the sbxctr.sh CLI needs it for the Podman socket)"; exit 1; }
cli_sock=$XDG_RUNTIME_DIR/podman/podman.sock
[ -S "$cli_sock" ] || { echo "FAIL podman socket $cli_sock is missing; start a Podman socket before running this test"; exit 1; }
podman --remote --url "unix://$cli_sock" info >/dev/null 2>&1 || { echo "FAIL podman socket $cli_sock does not answer"; exit 1; }

if [ -n "${SQUID_IMAGE:-}" ]; then
  image=$SQUID_IMAGE
else
  image=localhost/$id-proxy:1
  podman build -q -t "$image" -f "$here/Dockerfile.proxy" "$here" >/dev/null || { echo "FAIL proxy image build"; exit 1; }
  built=$image
fi

# Lays out a project: sandbox/ with the compose file from $2 (old or new), the
# override, and the config; prints nothing
prepare() { # project, source (old|new), broker (on|off)
  local p=$1 d=$tmp/$1
  mkdir -p "$d/sandbox/local" "$d/$p" "$d/worktrees"
  if [ "$2" = old ]; then git -C "$here" show "$old_ref:cfg-01-compose.yaml" >"$d/sandbox/cfg-01-compose.yaml"
  else cp "$here/cfg-01-compose.yaml" "$d/sandbox/cfg-01-compose.yaml"; fi
  cp "$here/Dockerfile.proxy" "$d/sandbox/"
  cp "$here/templates/squid.conf" "$d/sandbox/local/squid.conf"
  # The proxy image also serves as the agent image: it has bash and socat
  {
    echo "services:"
    if [ "$3" = on ]; then
      printf '  socket-owner:\n    volumes: [egress-broker:/run/egress-broker]\n'
      printf '    command: ["sh", "-c", "chown 13:13 /run/egress /run/egress-broker"]\n'
      printf '  proxy:\n    volumes: [egress-broker:/run/egress-broker]\n'
      printf 'volumes:\n  egress-broker: {}\n'
    fi
  } >"$d/override.yaml"
}
dc() { # project, args...
  local p=$1; shift
  COMPOSE_PROJECT_NAME=$p SBXI_NAME=$p SQUID_IMAGE=$image AGENT_IMAGE=$image \
    "${compose[@]}" -f "$tmp/$p/sandbox/cfg-01-compose.yaml" -f "$tmp/$p/override.yaml" "$@"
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
  if run_case old "$broker" idle; then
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

# The real CLI: a copy of sbxctr.sh runs from each project root with the broker off.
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

# Lays out a project like prepare, plus the CLI, its local/ template, and sbxctr.toml with
# down_now_timeout when $2 is set; prints nothing
prepare_cli() { # project, down_now_timeout (seconds, or empty)
  local p=$1 d=$tmp/$1
  prepare "$p" new off
  cp "$here/sbxctr.sh" "$here/cfg-01-compose-podman.yaml" "$d/sandbox/"
  cp "$here/templates/compose.mounts.yaml" "$d/sandbox/local/"
  mkdir -p "$d/xdg"
  if [ -n "$2" ]; then printf '[general]\ndown_now_timeout = "%s"\n' "$2" >"$d/sbxctr.toml"
  else : >"$d/sbxctr.toml"; fi
}
# Runs the project's CLI from its root: project, args...
cli_run() {
  local p=$1; shift
  (cd "$tmp/$p" && env XDG_CONFIG_HOME="$tmp/$p/xdg" CALLS_LOG="$tmp/$p.calls" PATH="$tmp/bin:$PATH" \
    bash "$tmp/$p/sandbox/sbxctr.sh" "$@")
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
  prepare_cli "$p" "$3"
  env -u COMPOSE_PROJECT_NAME SBXI_NAME="$p" SQUID_IMAGE="$image" AGENT_IMAGE="$image" DOCKER_HOST="unix://$cli_sock" \
    COMPOSE_FILE="$tmp/$p/sandbox/cfg-01-compose.yaml:$tmp/$p/sandbox/cfg-01-compose-podman.yaml:$tmp/$p/sandbox/local/compose.mounts.yaml" \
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
if cli_case cli-now-configured now 20 "down -v --timeout 20"; then
  check "cli-now-configured-proxy-exit" 0 "$proxy_rc"
  assert "cli-now-configured-bounded-stop" test "$stop_s" -le 25
fi

exit "$fail"
