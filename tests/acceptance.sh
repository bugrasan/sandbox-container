#!/usr/bin/env bash
# Acceptance tests of the handover (section 12) that run against a started CFG-01-compose project.
# Covers AT-01 to AT-06, AT-09, AT-10, AT-16, AT-20, and the layout checks AT-L1 to AT-L6.
# With SBXCTR_GH_BROKER=on (set by `sbxctr.sh pm test`) it also runs AT-B01 to AT-B07.
# Run through `sbxctr.sh pm test`: it sets COMPOSE_FILE, SBXCTR_NAME, and SBXCTR_MOUNT_TARGETS.
# Set COMPOSE to the compose command if it is not `docker-compose`.
set -uo pipefail

if [ $# -gt 0 ] || [ -z "${COMPOSE_FILE:-}" ] || [ -z "${SBXCTR_NAME:-}" ]; then
  echo "acceptance.sh: run through 'sbxctr.sh pm test'" >&2
  exit 2
fi
project=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
read -ra compose <<< "${COMPOSE:-docker-compose}"
dc() { "${compose[@]}" "$@"; }
agent() { dc exec -T agent "$@"; }

fail=0
check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
c() { agent curl -s -o /dev/null -w '%{http_code}/%{http_connect}' --connect-timeout 6 --max-time 15 "$@"; }

ip=$(getent hosts api.github.com | awk '{print $1; exit}')

check AT-01 200 "$(c https://api.github.com | cut -d/ -f2)"
check AT-02 403 "$(c https://example.com | cut -d/ -f2)"
check AT-03 403/000 "$(c http://github.com:22/)"
check AT-04 403 "$(c https://github.com:22/ | cut -d/ -f2)"
check AT-05 403 "$(c https://192.168.1.69/ | cut -d/ -f2)"
check AT-06 000/000 "$(c --noproxy '*' --resolve "api.github.com:443:$ip" https://api.github.com)"

out=$(agent bash -c 'ip addr add 127.0.0.2/8 dev lo 2>&1; grep -E "CapEff|NoNewPrivs" /proc/self/status')
case $out in *"Operation not permitted"*) r=denied ;; *) r="allowed: $out" ;; esac
check AT-09-ip denied "$r"
check AT-09-cap 0000000000000000 "$(grep CapEff <<< "$out" | awk '{print $2}')"
check AT-09-nnp 1 "$(grep NoNewPrivs <<< "$out" | awk '{print $2}')"

env_out=$(agent env)
for v in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy; do
  check "AT-10-$v" "http://127.0.0.1:3128" "$(grep "^$v=" <<< "$env_out" | cut -d= -f2-)"
done
for v in NO_PROXY no_proxy; do
  check "AT-10-$v" "localhost,127.0.0.1,::1" "$(grep "^$v=" <<< "$env_out" | cut -d= -f2-)"
done
check AT-10-all "" "$(grep -E '^(ALL_PROXY|all_proxy|FTP_PROXY|ftp_proxy)=.+' <<< "$env_out")"
check AT-10-node 1 "$(grep '^NODE_USE_ENV_PROXY=' <<< "$env_out" | cut -d= -f2)"

logs=$(dc logs egress-proxy 2>&1)
check AT-16-tunnel yes "$(grep -q 'TCP_TUNNEL/200' <<< "$logs" && echo yes || echo no)"
check AT-16-denied yes "$(grep -q 'TCP_DENIED/403' <<< "$logs" && echo yes || echo no)"

# AT-20: the file must exist with the agent's UID in the container; compare the host owner by hand
f=.acceptance-$$
agent bash -c "id -u; touch /workspaces/$SBXCTR_NAME/$f"
echo "AT-20: inspect $project/$SBXCTR_NAME/$f on the host; it should belong to you (Podman keep-id) or to AGENT_UID (Docker); then delete it"

# Layout: the agent sees the repo, the worktrees, and the home mounts only
check AT-L1 yes "$(agent test -d "/workspaces/$SBXCTR_NAME" && echo yes || echo no)"
check AT-L2 "$(printf '%s\n' "$SBXCTR_NAME" worktrees | LC_ALL=C sort | paste -sd' ')" \
  "$(agent ls -A /workspaces | LC_ALL=C sort | paste -sd' ')"

# AT-L3: worktree .git files hold host paths unless they are relative (Git 2.48)
mapfile -t gitfiles < <(agent find /workspaces/worktrees -maxdepth 4 -name .git -type f)
[ ${#gitfiles[@]} -gt 0 ] || echo "SKIP AT-L3: no worktrees"
for g in "${gitfiles[@]}"; do
  wt=${g%/.git}
  check "AT-L3 $wt" ok "$(agent git -C "$wt" status --porcelain >/dev/null </dev/null && echo ok || echo failed)"
done

mapfile -t targets <<< "${SBXCTR_MOUNT_TARGETS:-}"
for t in "${targets[@]}"; do
  [ -n "$t" ] || continue
  check "AT-L4 $t" yes "$(agent test -e "$t" </dev/null && echo yes || echo no)"
done

git_version=$(agent git --version 2>&1)
if [[ $git_version =~ ([0-9]+)\.([0-9]+) ]] &&
  ((BASH_REMATCH[1] > 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] >= 48))); then
  echo "PASS AT-L5"
else
  echo "WARN AT-L5: '$git_version' in the agent; worktrees with relative paths need Git 2.48 or later"
fi

check AT-L6 /home/vscode "$(grep '^HOME=' <<< "$env_out" | cut -d= -f2-)"

# Broker checks (TST-04): run only when the token broker is on
if [ "${SBXCTR_GH_BROKER:-}" = on ]; then
  broker() { dc exec -T token-broker "$@"; }

  check AT-B01 "" "$(agent bash -c 'ls /run/secrets 2>/dev/null; env | grep "^GH_APP_"')"
  check AT-B02 ghs_ "$(agent gh-token-client token | cut -c1-4)"
  check AT-B03-github ghs_ "$(printf 'protocol=https\nhost=github.com\n\n' |
    agent env GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null |
    sed -n 's/^password=//p' | cut -c1-4)"
  check AT-B03 "" "$(printf 'protocol=https\nhost=example.com\n\n' |
    agent env GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null | grep '^password=')"
  check AT-B04 denied "$(agent touch /run/broker/x >/dev/null 2>&1 && echo allowed || echo denied)"
  check AT-B05 "" "$(grep -E '^(GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN)=' <<< "$env_out")"
  check AT-B06-direct failed "$(broker curl --noproxy '*' -m 5 -s -o /dev/null https://api.github.com >/dev/null 2>&1 && echo ok || echo failed)"
  check AT-B06-proxy 403 "$(broker curl -s -o /dev/null -w '%{http_code}/%{http_connect}' --connect-timeout 6 --max-time 15 https://example.com | cut -d/ -f2)"

  # AT-B07: parallel token reads must all succeed, and the token must still work afterwards
  fails=$(for _ in $(seq 50); do
    agent gh-token-client token >/dev/null 2>&1 </dev/null || echo f &
  done; wait)
  check AT-B07-parallel "" "$fails"
  check AT-B07-token ghs_ "$(agent gh-token-client token | cut -c1-4)"
else
  echo "SKIP AT-B01 to AT-B07: broker off"
fi

exit $fail
