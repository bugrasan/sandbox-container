#!/usr/bin/env bash
# Acceptance tests of the handover (section 12) that run against a started CFG-01-compose project.
# Covers AT-01 to AT-06, AT-09, AT-10, AT-16, AT-20, and the layout checks AT-L1 to AT-L6.
# With SBXI_BROKER=on (set by `sbxctr test`) it also runs AT-B01 to AT-B08.
# Base file in sbx-base/, or shadowed in sbx-local/; `sbxctr test` runs it
# with bash and sets COMPOSE_FILE, SBXI_NAME, SBXI_MOUNT_TARGETS,
# SBX_WORKING_DIR (empty when [agent] working_dir is unset), and COMPOSE (the
# compose command).
set -uo pipefail

if [ $# -gt 0 ] || [ -z "${COMPOSE_FILE:-}" ] || [ -z "${SBXI_NAME:-}" ]; then
  echo "acceptance.sh: run through 'sbxctr test'" >&2
  exit 2
fi
# The project root is the parent of sbx-base/ or sbx-local/
project=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
engine=${ENGINE:-podman}
working_dir=${SBX_WORKING_DIR:-}
read -ra compose <<< "${COMPOSE:-docker-compose}"
dc() { "${compose[@]}" "$@"; }
agent() { dc exec -T agent "$@"; }

fail=0
check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}
c() { agent curl -s -o /dev/null -w '%{http_code}/%{http_connect}' --connect-timeout 6 --max-time 15 "$@"; }

ip=$(getent hosts api.github.com | awk '{print $1; exit}')

at01=$(c https://api.github.com | cut -d/ -f2)
check AT-01 200 "$at01"
# squid.conf refuses an allowed name that resolves to a private address, so a
# failure shows the addresses the proxy gets and what it logged
if [ "$at01" != 200 ]; then
  echo "INFO AT-01: api.github.com in the proxy: $(dc exec -T proxy getent ahosts api.github.com 2>&1 | awk '!s[$1]++ { printf "%s%s", d, $1; d = " " }')"
  dc logs proxy 2>&1 | grep -F 'api.github.com:443' | tail -n 3 | sed 's/^/INFO AT-01: proxy log: /'
fi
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

logs=$(dc logs proxy 2>&1)
check AT-16-tunnel yes "$(grep -q 'TCP_TUNNEL/200' <<< "$logs" && echo yes || echo no)"
check AT-16-denied yes "$(grep -q 'TCP_DENIED/403' <<< "$logs" && echo yes || echo no)"

# AT-20: a file of the agent belongs to you on the host (Podman keep-id), or
# to AGENT_UID (Docker), so both sides can edit the workspaces
f=${working_dir:-/workspaces}/.acceptance-$$
if [ "$engine" = docker ]; then owner=${AGENT_UID:-1000}; else owner=$(id -u); fi
agent touch "$f"
check AT-20 "$owner" "$(stat -c %u "$project/mnt-workspaces/${f#/workspaces/}" 2>&1)"
agent rm -f "$f"

# Layout: the agent sees mnt-workspaces/ at /workspaces and the home mounts
# only (WS-01, RS-07, LY-05)
if [ -z "$working_dir" ]; then echo "SKIP AT-L1: [agent] working_dir is not set"
else
  check AT-L1-dir yes "$(agent test -d "$working_dir" && echo yes || echo no)"
  check AT-L1-cwd "$working_dir" "$(agent pwd)"
fi
# AT-L2: /workspaces is one bind mount of mnt-workspaces/: same entries
check AT-L2 "$(find "$project/mnt-workspaces" -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort | paste -sd' ')" \
  "$(agent ls -A /workspaces | LC_ALL=C sort | paste -sd' ')"
# mountinfo: field 4 is the source path in its file system, 5 the mount point
mounts=$(agent cat /proc/self/mountinfo)
check AT-L2-mount /workspaces "$(awk '$5 == "/workspaces" || index($5, "/workspaces/") == 1 { print $5 }' <<< "$mounts" | paste -sd' ')"
# The engine's mount source, as field 4 is "/" when mnt-workspaces is its
# own file system
ws_src=$("$engine" inspect --format '{{range .Mounts}}{{if eq .Destination "/workspaces"}}{{.Source}}{{end}}{{end}}' \
  "$SBXI_NAME.agent" 2>&1) || ws_src="inspect failed: $ws_src"
[ ! -d "$ws_src" ] || ws_src=$(cd "$ws_src" && pwd -P)
check AT-L2-source "$(cd "$project/mnt-workspaces" && pwd -P)" "$ws_src"
# Seeing the base, the shadows, or the config, the agent could rewrite its
# own policy
check AT-L2-hidden "" "$(awk '{ print $4 }' <<< "$mounts" | grep -E '/(sbx-base|sbx-local|sbxctr\.toml)(/|$)')"

# AT-L3: worktree .git files hold host paths unless they are relative (Git 2.48)
mapfile -t gitfiles < <(agent find /workspaces/worktrees -maxdepth 4 -name .git -type f)
[ ${#gitfiles[@]} -gt 0 ] || echo "SKIP AT-L3: no worktrees"
for g in "${gitfiles[@]}"; do
  wt=${g%/.git}
  check "AT-L3 $wt" ok "$(agent git -C "$wt" status --porcelain >/dev/null </dev/null && echo ok || echo failed)"
done

mapfile -t targets <<< "${SBXI_MOUNT_TARGETS:-}"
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
if [ "${SBXI_BROKER:-}" = on ]; then
  broker() { dc exec -T broker "$@"; }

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

  # AT-B08: a fresh volume chowned to 10015 by the socket image must stay owned by 10015
  # and writable once the broker image mounts it; Podman copies the owner of the image
  # directory onto a new volume, so the first mount must use the socket image, which
  # has no /run/broker (the broker image would set the state first and mask the regression)
  owner_image=$("$engine" inspect --format '{{.ImageName}}' "$SBXI_NAME.socket" 2>&1) ||
    owner_image="inspect failed: $owner_image"
  # The image the broker service runs (IM-03); SBX_BROKER_IMAGE wins if set
  broker_image=${SBX_BROKER_IMAGE:-}
  [ -n "$broker_image" ] ||
    broker_image=$("$engine" inspect --format '{{.ImageName}}' "$SBXI_NAME.broker" 2>/dev/null) ||
    broker_image=ghcr.io/bugrasan/sbx-broker:1
  vol="at-b08-$$-$RANDOM"
  # runs inside the container
  # shellcheck disable=SC2016
  b08_script='
          o=$(stat -c %u:%g /run/broker) || exit 1
          [ "$o" = 10015:10015 ] || { echo "owner $o"; exit 1; }
          touch /run/broker/x && rm /run/broker/x || { echo "not writable"; exit 1; }
          echo writable'
  b08=
  if ! "$engine" volume create "$vol" >/dev/null 2>&1; then
    b08="volume create failed"
  else
    if ! out=$("$engine" run --rm --network none --user 0 --cap-drop ALL --cap-add CHOWN \
        --entrypoint chown -v "$vol:/run/broker" "$owner_image" 10015:10015 /run/broker 2>&1); then
      b08="owner step failed: $out"
    elif ! out=$("$engine" run --rm --network none --user 10015:10015 --entrypoint sh \
        -v "$vol:/run/broker" "$broker_image" -c "$b08_script" 2>&1); then
      b08="broker step failed: $out"
    else
      b08=$out
    fi
    "$engine" volume rm "$vol" >/dev/null 2>&1 || b08="$b08; cleanup of $vol failed"
  fi
  check AT-B08 writable "$b08"
else
  echo "SKIP AT-B01 to AT-B08: broker off"
fi

exit $fail
