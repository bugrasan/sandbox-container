#!/usr/bin/env bash
# run.sh <socket|net|times|compose|squid-limit>: run one part of the scenarios and report
# all results; a scenario that fails does not
# stop the others, because a failure is a finding here
set -uo pipefail
kata=io.containerd.kata.v2
cd "$(mktemp -d)"
p() { sudo timeout -k 5 "${LIMIT:-240}" /tmp/sbxproto "$@"; }

scenario() { # <title> <up flags...>
  local title=$1; shift
  echo "::group::$title"
  echo "## $title"
  if p up --name t "$@"; then p check --name t; echo "check exit: $?"; else echo "UP FAILED"; fi
  p down --name t
  echo "::endgroup::"
}

case $1 in
  socket)
    scenario "runc, socket" --transport socket
    scenario "kata, socket" --runtime $kata --transport socket
    scenario "kata agent, runc proxy, socket" --runtime $kata --proxy-runtime runc --transport socket
    ;;
  net)
    scenario "runc, net" --transport net
    scenario "kata, net" --runtime $kata --transport net
    scenario "kata agent, runc proxy, net" --runtime $kata --proxy-runtime runc --transport net
    ;;
  times)
    for i in 1 2 3 4 5; do
      for rt in runc $kata; do
        echo "$rt run $i"
        p up --name t --runtime $rt --transport net
        p down --name t
      done
    done
    ;;
  compose)
    f=$GITHUB_WORKSPACE/prototypes/compose.yaml
    for rt in runc $kata; do
      echo "compose $rt"
      sudo SBXPROTO_RUNTIME=$rt timeout 240 /tmp/sbxproto compose-up --file "$f"
      sudo docker ps -aq | xargs -r sudo docker inspect -f '{{.Name}} {{.HostConfig.Runtime}} {{.State.Status}}'
      sudo SBXPROTO_RUNTIME=$rt timeout 120 /tmp/sbxproto compose-down --file "$f"
    done
    ;;
  squid-limit)
    # Does the open-file limit of a Kata guest alone stop squid?
    for rt in runc $kata; do
      for line in "" "max_filedescriptors 1024"; do
        echo "## $rt, extra line: '$line'"
        sudo docker run --rm --runtime $rt --user 13:13 --tmpfs /tmp ghcr.io/bugrasan/sbx-proxy:1 bash -c '
          echo "nofile soft $(ulimit -Sn) hard $(ulimit -Hn), $(grep MemTotal /proc/meminfo)"
          printf "http_port 3128\npid_filename none\npinger_enable off\ncache_log stdio:/dev/stderr\ncoredump_dir /tmp\n%s\n" "$1" >/tmp/s.conf
          timeout 8 squid -N -f /tmp/s.conf 2>&1 | tail -8; echo "squid exit ${PIPESTATUS[0]} (124: still running)"' _ "$line"
      done
    done
    ;;
esac
echo "## leftovers"; sudo docker ps -aq; sudo docker volume ls -q
