#!/usr/bin/env bash
# Acceptance tests of a started sandbox: AT-01 to AT-06, AT-09, AT-10, AT-16,
# AT-20 to AT-23, and the layout checks AT-L1 to AT-L6. The live tests run it on the
# host, with Bash 4 or later and GNU find. Variables:
# SBXI_NAME, SBXI_ROOT: the name and the folder of the project
# SBXI_PROXY: the container of the proxy, which other projects can share
# SBXI_MOUNT_TARGETS: the home mounts in the agent, one path per line
# SBX_WORKING_DIR: [agent] working_dir; empty when it is unset
set -uo pipefail

if [ $# -gt 0 ] || [ -z "${SBXI_NAME:-}" ] || [ -z "${SBXI_PROXY:-}" ] || [ ! -d "${SBXI_ROOT:-}" ]; then
  echo "acceptance.sh: set SBXI_NAME, SBXI_PROXY, and SBXI_ROOT" >&2
  exit 2
fi
project=$SBXI_ROOT
working_dir=${SBX_WORKING_DIR:-}
agent() { podman exec "$SBXI_NAME.agent" "$@"; }
# A microVM (AD-107) has no exec: these tests need it in the agent, and take other
# ways to the proxy
in_vm() { [ "$(podman inspect --format '{{.OCIRuntime}}' "$1" 2>/dev/null)" = krun ]; }
if in_vm "$SBXI_NAME.agent"; then
  echo "acceptance.sh: $SBXI_NAME.agent runs in a microVM, which has no exec for the tests" >&2
  exit 1
fi
proxy_exec=yes
! in_vm "$SBXI_PROXY" || proxy_exec=no
# The open hosts and the log of the proxy. In a microVM, Squid cannot write its log
# to the output of the container, only to the file
open_hosts() {
  if [ "$proxy_exec" = yes ]; then podman exec "$SBXI_PROXY" cat /config/allowed-hosts
  else podman cp "$SBXI_PROXY:/config/allowed-hosts" - | tar -xO; fi
}
proxy_log() {
  if [ "$proxy_exec" = yes ]; then podman logs "$SBXI_PROXY"
  else podman cp "$SBXI_PROXY:/tmp/log/access.log" - | tar -xO; fi
}

fail=0
check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}

# Status codes: of the answer, and of the CONNECT. The proxy decrypts: it answers
# the CONNECT to a refused host with 200, and then gives its 403 as the server
c() { agent curl -s -o /dev/null -w '%{http_code}/%{http_connect}' --connect-timeout 6 --max-time 15 "$@"; }

refused() { case $(c "$@") in 403/* | */403) echo yes ;; *) echo no ;; esac; }

# AT-01 and AT-16 need an open host; without this one, nothing else is asked (AD-104)
open=no at01='' way=''
if open_hosts 2>/dev/null | grep -qxE '(api)?\.github\.com'; then
  open=yes
  headers=$(agent curl -s -o /dev/null -D - --suppress-connect-headers --connect-timeout 6 --max-time 15 https://api.github.com | tr -d '\r')
  at01=$(awk '/^HTTP\// { s = $2 } END { print s }' <<< "$headers")
  # GitHub refuses an address with too many requests, and its header shows that the
  # answer is not one of the proxy
  way=$at01
  case $at01 in 403 | 429) ! grep -qix 'x-ratelimit-remaining: 0' <<< "$headers" || way=200 ;; esac
  check AT-01 200 "$way"
else
  echo "SKIP AT-01: api.github.com is not open; enable github-api, or add it to allowed_hosts"
fi
# The certificate comes from the CA of sbxctr, so the proxy decrypts
check AT-01-issuer "sbxctr CA" "$(agent curl -sv -o /dev/null --max-time 15 https://api.github.com 2>&1 | sed -n 's/^\*  *issuer: .*CN *= *//p')"
# squid.conf refuses an allowed name that resolves to a private address, so a
# failure shows the addresses the proxy gets and what it logged
if [ "$open" = yes ] && [ "$way" != 200 ]; then
  [ "$proxy_exec" = no ] || echo "INFO AT-01: api.github.com in the proxy: $(podman exec "$SBXI_PROXY" getent ahosts api.github.com 2>&1 | awk '!s[$1]++ { printf "%s%s", d, $1; d = " " }')"
  proxy_log 2>&1 | grep -F 'api.github.com' | tail -n 6 | sed 's/^/INFO AT-01: proxy log: /'
fi
check AT-02 yes "$(refused https://example.com)"
check AT-03 403/000 "$(c http://github.com:22/)"
check AT-04 yes "$(refused https://github.com:22/)"
# -k: no certificate has this address, and curl would not show the answer
check AT-05 yes "$(refused -k https://192.168.1.69/)"
# No way out past the proxy, and no names
check AT-06-names failed "$(agent getent hosts api.github.com >/dev/null && echo ok || echo failed)"
check AT-06 failed "$(agent curl -s -o /dev/null --noproxy '*' --max-time 5 https://1.1.1.1 && echo ok || echo failed)"

out=$(agent bash -c 'ip addr add 127.0.0.2/8 dev lo 2>&1; grep -E "CapEff|NoNewPrivs" /proc/self/status')
case $out in *"Operation not permitted"*) r=denied ;; *) r="allowed: $out" ;; esac
check AT-09-ip denied "$r"
check AT-09-cap 0000000000000000 "$(grep CapEff <<< "$out" | awk '{print $2}')"
check AT-09-nnp 1 "$(grep NoNewPrivs <<< "$out" | awk '{print $2}')"

env_out=$(agent env)
address() { podman inspect --format "{{(index .NetworkSettings.Networks \"$2\").IPAddress}}" "$1" 2>&1; }
proxy_ip=$(address "$SBXI_PROXY" "$SBXI_NAME.agent")
for v in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy; do
  check "AT-10-$v" "http://$proxy_ip:3128" "$(grep "^$v=" <<< "$env_out" | cut -d= -f2-)"
done
for v in NO_PROXY no_proxy; do
  check "AT-10-$v" "localhost,127.0.0.1,::1" "$(grep "^$v=" <<< "$env_out" | cut -d= -f2-)"
done
check AT-10-all "" "$(grep -E '^(ALL_PROXY|all_proxy|FTP_PROXY|ftp_proxy)=.+' <<< "$env_out")"
check AT-10-node 1 "$(grep '^NODE_USE_ENV_PROXY=' <<< "$env_out" | cut -d= -f2)"

# Only the lines of this agent
logs=$(proxy_log 2>&1 | grep -F " $(address "$SBXI_NAME.agent" "$SBXI_NAME.agent") ")
[ "$open" = no ] || check AT-16-request yes "$(grep -q "/$at01 .* GET https://api.github.com/" <<< "$logs" && echo yes || echo no)"
check AT-16-denied yes "$(grep -q '/403 .* GET https://example.com/' <<< "$logs" && echo yes || echo no)"

# AT-20: a file of the agent belongs to you on the host (keep-id), so both sides
# can edit the workspaces
f=${working_dir:-/workspaces}/.acceptance-$$
agent touch "$f"
check AT-20 "$(id -u)" "$(stat -c %u "$project/mnt-workspaces/${f#/workspaces/}" 2>&1)"
agent rm -f "$f"

# AT-21, AT-22: Squid shows the agent no requests of others, and the proxy passes
# no packets from one network to another
check AT-21 403 "$(c --noproxy '*' "http://$proxy_ip:3128/squid-internal-mgr/active_requests" | cut -d/ -f1)"
if [ "$proxy_exec" = yes ]; then
  check AT-22 0 "$(podman exec "$SBXI_PROXY" cat /proc/sys/net/ipv4/ip_forward 2>&1)"
else
  echo "SKIP AT-22: the proxy runs in a microVM, which has no exec"
fi
# AT-23: the agent reaches no other project on its proxy, neither directly nor
# through Squid
others=0
while read -r net ip; do
  case $net in "" | "$SBXI_NAME.agent" | "$SBXI_PROXY") continue ;; esac
  others=1
  check "AT-23 $net" closed "$(agent timeout 5 bash -c ': <"/dev/tcp/$1/3128"' - "$ip" 2>/dev/null && echo open || echo closed)"
  for to in "$ip:3128" "${ip%.*}.$((${ip##*.} + 1))"; do
    check "AT-23 $net $to" yes "$(refused -k "https://$to/")"
  done
done < <(podman inspect --format '{{range $n, $v := .NetworkSettings.Networks}}{{$n}} {{$v.IPAddress}}{{"\n"}}{{end}}' "$SBXI_PROXY")
[ "$others" = 1 ] || echo "SKIP AT-23: no other project uses this proxy"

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
# Podman's mount source, as field 4 is "/" when mnt-workspaces is its
# own file system
ws_src=$(podman inspect --format '{{range .Mounts}}{{if eq .Destination "/workspaces"}}{{.Source}}{{end}}{{end}}' \
  "$SBXI_NAME.agent" 2>&1) || ws_src="inspect failed: $ws_src"
[ ! -d "$ws_src" ] || ws_src=$(cd "$ws_src" && pwd -P)
check AT-L2-source "$(cd "$project/mnt-workspaces" && pwd -P)" "$ws_src"
# Seeing sbx-local/ or sbxctr.toml, the agent could rewrite its
# own policy
check AT-L2-hidden "" "$(awk '{ print $4 }' <<< "$mounts" | grep -E '/(sbx-local|sbxctr\.toml)(/|$)')"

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

exit $fail
