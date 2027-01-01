#!/usr/bin/env bats
# A project from `init` to `down` with the images of this checkout, a real Podman, and
# the acceptance tests (acceptance.sh); it needs the internet. Not part of `bats tests`;
# run: bats tests/live/acceptance.bats
# SBX_LIVE_PROXY: proxy image to use, default a build of images/proxy/Dockerfile
# SBX_LIVE_AGENT: agent image to use, default a build of images/agent/Dockerfile

bats_require_minimum_version 1.5.0

setup_file() {
  # settings of sbxctr, which would replace the images of these tests
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC SBXCTR=${SBXCTR_BIN:-$SRC/target/bats/sbxctr} ID=sbxacc$$
  export PROXY_IMAGE=${SBX_LIVE_PROXY:-localhost/$ID:test} AGENT_IMAGE=${SBX_LIVE_AGENT:-localhost/$ID-agent:test}
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  [ -n "${SBX_LIVE_PROXY:-}" ] ||
    podman build -q -t "$PROXY_IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  [ -n "${SBX_LIVE_AGENT:-}" ] ||
    podman build -q -t "$AGENT_IMAGE" -f "$SRC/images/agent/Dockerfile" "$SRC"
  # Podman copies the image once for the user of the agent, which can take longer than
  # one test may
  podman run --rm --network none --userns keep-id:uid=1000,gid=1000 "$AGENT_IMAGE" true
}

teardown_file() {
  [ -n "${SBX_LIVE_PROXY:-}" ] || podman rmi "$PROXY_IMAGE" >/dev/null || true
  [ -n "${SBX_LIVE_AGENT:-}" ] || podman rmi "$AGENT_IMAGE" >/dev/null || true
}

setup() {
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  # the folder without symlinks (macOS links /var)
  T=$(cd "$BATS_TEST_TMPDIR" && pwd -P)
  # the tests run at the same time
  NAME=${ID}x$BATS_TEST_NUMBER
}

teardown() {
  # shown only when the test failed
  podman logs "$NAME.proxy" 2>&1 | tail -n 20 || true
  podman rm -f -t 0 "$NAME.agent" "$NAME.proxy" >/dev/null 2>&1 || true
  podman network rm "$NAME.agent" "$NAME.proxy" >/dev/null 2>&1 || true
}

# A new project with a repo, which runs
start() {
  git init -q "$T/repo"
  git -C "$T/repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  # init also locks the images, which this test does not use: only that may fail
  "$SBXCTR" init --name "$NAME" --repo "$T/repo" --code-dir "$T/code" </dev/null >"$T/init.log" 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' "$T/init.log" || { cat "$T/init.log" >&2; return 1; }
  cd "$T/code/$NAME" || return
  # no host is open by default (AD-104), and AT-01 needs this one
  sed -i.bak -e "/^\[agent\]/a image = \"$AGENT_IMAGE\"" \
    -e "/^\[proxy\]/a mode = \"dedicated\"\\nimage = \"$PROXY_IMAGE\"\\nallowed_hosts = [\"api.github.com\"]" \
    sbxctr.toml
  mkdir mnt-home/.claude
  "$SBXCTR" config mounts
  "$SBXCTR" up
}

@test "a new project with a repo starts and passes the acceptance tests" {
  start
  run env SBXI_NAME="$NAME" SBXI_ROOT="$PWD" SBXI_PROXY="$NAME.proxy" \
    SBXI_MOUNT_TARGETS=/home/vscode/.claude SBX_WORKING_DIR=/workspaces/repo \
    bash "$SRC/tests/live/acceptance.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ $output == *'PASS AT-L1-cwd'*'PASS AT-L4 /home/vscode/.claude'* ]]
}

@test "a new project runs a command, keeps a file, and ends without a rest" {
  start
  "$SBXCTR" exec sh -c 'echo kept >~/.note'
  "$SBXCTR" keep .note
  [ "$(cat sbx-keep/agent.*/home/vscode/.note)" = kept ]
  "$SBXCTR" down --now
  [ -z "$(podman ps -aq --filter "label=sbxctr.project=$NAME")" ]
}
