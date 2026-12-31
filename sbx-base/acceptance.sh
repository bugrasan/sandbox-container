#!/usr/bin/env bash
# Acceptance tests of a started sandbox: AT-06, AT-09, AT-20, and the layout
# checks AT-L1 to AT-L6. The checks of allowed and denied hosts come back with the
# network between agent and proxy (Isolation 03 and 14).
# Base file in sbx-base/, or shadowed in sbx-local/; `sbxctr test` runs it
# with bash and sets SBXI_NAME, SBXI_MOUNT_TARGETS, and SBX_WORKING_DIR (empty
# when [agent] working_dir is unset).
set -uo pipefail

if [ $# -gt 0 ] || [ -z "${SBXI_NAME:-}" ]; then
  echo "acceptance.sh: run through 'sbxctr test'" >&2
  exit 2
fi
# The project root is the parent of sbx-base/ or sbx-local/
project=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
working_dir=${SBX_WORKING_DIR:-}
agent() { podman exec "$SBXI_NAME.agent" "$@"; }

fail=0
check() { # name, expected, actual
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}

# No way out: only the loopback device, so not even a name is resolved
check AT-06-devices lo "$(agent ls /sys/class/net | paste -sd' ')"
check AT-06 failed "$(agent curl -s -o /dev/null --noproxy '*' --max-time 5 https://1.1.1.1 && echo ok || echo failed)"

out=$(agent bash -c 'ip addr add 127.0.0.2/8 dev lo 2>&1; grep -E "CapEff|NoNewPrivs" /proc/self/status')
case $out in *"Operation not permitted"*) r=denied ;; *) r="allowed: $out" ;; esac
check AT-09-ip denied "$r"
check AT-09-cap 0000000000000000 "$(grep CapEff <<< "$out" | awk '{print $2}')"
check AT-09-nnp 1 "$(grep NoNewPrivs <<< "$out" | awk '{print $2}')"

env_out=$(agent env)

# AT-20: a file of the agent belongs to you on the host (keep-id), so both sides
# can edit the workspaces
f=${working_dir:-/workspaces}/.acceptance-$$
agent touch "$f"
check AT-20 "$(id -u)" "$(stat -c %u "$project/mnt-workspaces/${f#/workspaces/}" 2>&1)"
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
# Podman's mount source, as field 4 is "/" when mnt-workspaces is its
# own file system
ws_src=$(podman inspect --format '{{range .Mounts}}{{if eq .Destination "/workspaces"}}{{.Source}}{{end}}{{end}}' \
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

exit $fail
