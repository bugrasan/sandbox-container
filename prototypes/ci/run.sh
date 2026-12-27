#!/usr/bin/env bash
# Run every scenario and report all results; a scenario that fails does not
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

scenario "runc, socket" --transport socket
scenario "runc, net" --transport net
scenario "kata, socket" --runtime $kata --transport socket
scenario "kata agent, runc proxy, socket" --runtime $kata --proxy-runtime runc --transport socket
scenario "kata, net" --runtime $kata --transport net
scenario "kata agent, runc proxy, net" --runtime $kata --proxy-runtime runc --transport net

echo "## start times, 3 more runs each"
for i in 1 2 3; do
  for rt in runc $kata; do
    echo "$rt run $i"; p up --name t --runtime $rt --transport net; p down --name t
  done
done

echo "## compose"
f=$GITHUB_WORKSPACE/prototypes/compose.yaml
for rt in runc $kata; do
  echo "compose $rt"
  sudo SBXPROTO_RUNTIME=$rt timeout 240 /tmp/sbxproto compose-up --file "$f"
  sudo docker inspect -f '{{.Name}} {{.HostConfig.Runtime}} {{.State.Status}}' $(sudo docker ps -aq)
  sudo SBXPROTO_RUNTIME=$rt timeout 120 /tmp/sbxproto compose-down --file "$f"
done
echo "## leftovers"; sudo docker ps -aq; sudo docker volume ls -q
