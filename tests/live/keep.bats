#!/usr/bin/env bats
# Tests of `sbxctr keep` with a real Podman and real containers (KP). Nothing
# is faked, and a missing Podman fails the run instead of skipping it. Not part
# of `bats tests`; run it with: bats tests/live
# KEEP_IMAGE: image with bash, default debian:trixie-slim

# shellcheck disable=SC2016
bats_require_minimum_version 1.5.0

setup_file() {
  export SBXCTR=$BATS_TEST_DIRNAME/../../sbxctr.sh
  export IMAGE=${KEEP_IMAGE:-docker.io/library/debian:trixie-slim}
  podman info >/dev/null
  podman image exists "$IMAGE" || podman pull -q "$IMAGE"
}

# One project per test; its containers have the users and mounts that
# compose.yaml gives them, and run no service
setup() {
  NAME=keeplive$$x$BATS_TEST_NUMBER
  DIR=$BATS_TEST_TMPDIR/project
  mkdir -p "$DIR/sbx-local" "$DIR/mnt-home/.claude" "$DIR/sbx-base"
  echo mounted >"$DIR/mnt-home/.claude/file"
  printf '[project]\nname = "%s"\n' "$NAME" >"$DIR/sbxctr.toml"
  cp "$BATS_TEST_DIRNAME/../../sbx-base/compose.mounts.yaml" "$DIR/sbx-base/"
  cd "$DIR" || return
  USERNS=()
  # as compose.podman.yaml: UID 1000 of the agent is the host user
  [ "$(id -u)" -eq 0 ] || USERNS=(--userns "keep-id:uid=1000,gid=1000")
  agent_with -v "$DIR/mnt-home/.claude:/home/vscode/.claude" -v "$NAME-vol:/run/vol"
}

teardown() {
  local c
  # one by one: a missing container must not keep the others
  for c in agent proxy broker; do
    podman rm -f -t 0 -v "$NAME.$c" >/dev/null 2>&1 || true
  done
  podman volume rm -f "$NAME-vol" >/dev/null 2>&1 || true
  chmod -R u+rwx "$BATS_TEST_TMPDIR" || true
}

# Starts a new agent container with the options $@; its home belongs to UID 1000
agent_with() {
  podman rm -f -t 0 "$NAME.agent" >/dev/null 2>&1 || true
  podman run -d --name "$NAME.agent" --network none --cap-drop ALL \
    ${USERNS[@]+"${USERNS[@]}"} --user 1000:1000 -e HOME=/home/vscode \
    "$@" "$IMAGE" sleep 600 >/dev/null
  podman exec -u 0 --privileged "$NAME.agent" \
    sh -c 'mkdir -p /home/vscode && chown 1000:1000 /home/vscode'
}

# Starts container $1 as compose does for proxy and broker: read-only, /tmp in memory
service() {
  podman run -d --name "$NAME.$1" --network none --cap-drop ALL --read-only \
    --tmpfs /tmp "$IMAGE" sleep 600 >/dev/null
}

# The mode of file $1; GNU stat on Linux, BSD stat on macOS
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

in_agent() { podman exec "$NAME.agent" bash -c "$1"; }
keep() { run --separate-stderr "$SBXCTR" keep "$@"; }

# Fails unless keep succeeded; sets COPY to its new folder
kept() {
  [ "$status" -eq 0 ] || { echo "status $status: $output $stderr" >&2; return 1; }
  COPY=$(ls -d sbx-keep/*)
  [ "$(wc -l <<<"$COPY")" -eq 1 ]
}

# Fails unless keep failed with text $1 and left no copy and no lock
refused() {
  [ "$status" -ne 0 ]
  [[ $stderr == *"$1"* ]] || { echo "stderr: $stderr" >&2; return 1; }
  [ -z "$(ls -A sbx-keep 2>/dev/null)" ]
  [ ! -e sbx-local/.lifecycle.lock ]
}

@test "a running agent: the copy has the same content, modes, and names" {
  in_agent 'mkdir -p ~/.copilot/sub; echo hist >~/.copilot/h; echo s >~/.copilot/sub/s; chmod 600 ~/.copilot/h'
  keep .copilot
  kept
  [ "$(cat "$COPY/home/vscode/.copilot/h")" = hist ]
  [ "$(cat "$COPY/home/vscode/.copilot/sub/s")" = s ]
  [ "$(mode "$COPY/home/vscode/.copilot/h")" = 600 ]
  [ "$(mode sbx-keep)" = 700 ]
  [[ $stderr == *"$NAME.agent is running"* ]]
  [ "$(podman inspect --format '{{.State.Running}}' "$NAME.agent")" = true ]
}

@test "the copy belongs to the user who runs keep" {
  in_agent 'mkdir ~/d; echo 1 >~/d/f'
  keep d
  kept
  [ -z "$(find "$COPY" ! -uid "$(id -u)")" ]
}

@test "a stopped agent: the copy is complete, without a warning" {
  in_agent 'mkdir ~/d; echo 1 >~/d/f'
  podman stop -t 0 "$NAME.agent" >/dev/null
  keep d
  kept
  [ "$(cat "$COPY/home/vscode/d/f")" = 1 ]
  [ -z "$stderr" ]
}

@test "several paths, relative and absolute, are in one folder" {
  in_agent 'echo 1 >~/a; mkdir -p ~/.config/foo; echo 2 >~/.config/foo/b; echo 3 >/var/tmp/c'
  keep a "$HOME/.config/foo" /var/tmp/c
  kept
  [ "$(cat "$COPY/home/vscode/a" "$COPY/home/vscode/.config/foo/b" "$COPY/var/tmp/c")" = $'1\n2\n3' ]
}

@test "names with blanks, ':', '\$', and glob characters copy only the named folder" {
  local n
  in_agent 'for n in "[id]" i "q?z" qaz "b\\s" "a:b \$c"; do mkdir ~/"$n"; echo "$n" >~/"$n/f"; done'
  keep '[id]' 'q?z' 'b\s' 'a:b $c'
  kept
  for n in '[id]' 'q?z' 'b\s' 'a:b $c'; do
    [ "$(cat "$COPY/home/vscode/$n/f")" = "$n" ]
  done
  [ "$(find "$COPY/home/vscode" -mindepth 1 -maxdepth 1 | wc -l)" -eq 4 ]
}

@test "a symlink as the path gives its target; symlinks inside stay symlinks" {
  in_agent 'mkdir ~/d; echo 1 >~/d/f; ln -s /etc/shadow ~/d/abs; ln -s d ~/link'
  keep link
  kept
  [ ! -L "$COPY/home/vscode/link" ]
  [ "$(cat "$COPY/home/vscode/link/f")" = 1 ]
  [ "$(readlink "$COPY/home/vscode/link/abs")" = /etc/shadow ]
}

@test "a symlink to a file that only the host has copies nothing" {
  echo secret >"$BATS_TEST_TMPDIR/host-only"
  in_agent "ln -s '$BATS_TEST_TMPDIR/host-only' ~/link"
  keep link
  refused 'cannot copy /home/vscode/link'
}

@test "a missing path, a FIFO, and a symlink to /proc fail and leave nothing" {
  in_agent 'mkfifo ~/pipe; ln -s /proc ~/pr; echo 1 >~/ok'
  local p
  for p in nope pipe pr; do
    keep ok "$p"
    refused "cannot copy /home/vscode/$p"
  done
}

@test "a mounted folder, a path in it, and a path above it are refused" {
  local p
  for p in .claude .claude/file /run/vol; do
    keep "$p"
    refused 'overlaps the mounts of'
  done
  keep --force '~'
  refused '/home/vscode/.claude'
}

@test "folders that you cannot read are copied, and a failed run removes them" {
  in_agent 'mkdir ~/locked; echo 1 >~/locked/f; chmod 000 ~/locked'
  keep locked nope
  refused 'cannot copy /home/vscode/nope'
  podman stop -t 0 "$NAME.agent" >/dev/null
  keep locked
  kept
  chmod u+rwx "$COPY/home/vscode/locked"
  [ "$(cat "$COPY/home/vscode/locked/f")" = 1 ]
}

@test "INT and TERM during a copy leave no copy and no lock" {
  in_agent 'head -c 1500000000 /dev/zero >~/big'
  local sig pid i rc
  for sig in INT TERM; do
    # a process group of its own, as for a command in a terminal; a job in the
    # background ignores INT, so python sets its default action again
    python3 -c 'import os, signal, sys
os.setsid()
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])' "$SBXCTR" keep big >/dev/null 2>&1 3>&- &
    pid=$!
    for ((i = 0; i < 200; i++)); do
      [ -z "$(find sbx-keep -name big -size +0 2>/dev/null)" ] || break
      sleep 0.05
    done
    [ "$i" -lt 200 ]
    kill -"$sig" -- "-$pid"
    rc=0
    wait "$pid" || rc=$?
    if [ "$sig" = INT ]; then [ "$rc" -eq 130 ]; else [ "$rc" -eq 143 ]; fi
    [ -z "$(ls -A sbx-keep)" ]
    [ ! -e sbx-local/.lifecycle.lock ]
  done
}

@test "/tmp of the proxy is copied while it runs, and refused when it is stopped" {
  service proxy
  podman exec "$NAME.proxy" sh -c 'echo log >/tmp/log'
  keep --service proxy /tmp/log
  kept
  [ "$(cat "$COPY/tmp/log")" = log ]
  rm -rf sbx-keep
  podman stop -t 0 "$NAME.proxy" >/dev/null
  keep --service proxy /tmp
  refused 'its files in /tmp are gone'
}

@test "the broker is copied with the warning about a live token" {
  printf '\n[broker]\nenabled = "on"\n' >>sbxctr.toml
  service broker
  podman exec "$NAME.broker" sh -c 'mkdir -m 700 /tmp/broker; echo token >/tmp/broker/token'
  keep --service broker /tmp/broker
  kept
  [ "$(cat "$COPY/tmp/broker/token")" = token ]
  [[ $stderr == *'live GitHub token'* ]]
}

@test "a removed container is an error" {
  podman rm -f -t 0 "$NAME.agent" >/dev/null
  keep .copilot
  refused "container $NAME.agent does not exist"
}

@test "after the printed steps, a new agent container reads and writes the kept files" {
  in_agent 'mkdir -p ~/.copilot ~/.config/foo; echo hist >~/.copilot/h; echo conf >~/.config/foo/c'
  keep .copilot .config/foo
  kept
  # the user copies the files by hand; the test runs the printed cp lines
  grep -E '^  (mkdir|cp) ' <<<"$output" | bash -e
  grep -qF '"../mnt-home/.config/foo:/home/vscode/.config/foo"' <<<"$output"
  agent_with -v "$DIR/mnt-home/.copilot:/home/vscode/.copilot" \
    -v "$DIR/mnt-home/.config/foo:/home/vscode/.config/foo"
  if [ "$(id -u)" -eq 0 ]; then
    # as root there is no keep-id, so UID 1000 gets the files by hand
    chown -R 1000:1000 mnt-home/.copilot mnt-home/.config
  fi
  [ "$(in_agent 'cat ~/.copilot/h ~/.config/foo/c')" = $'hist\nconf' ]
  in_agent 'echo new >~/.copilot/h'
  [ "$(cat mnt-home/.copilot/h)" = new ]
}
