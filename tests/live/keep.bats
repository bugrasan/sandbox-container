#!/usr/bin/env bats
# Tests of `sbxctr keep` with a real Podman and real containers; rule IDs (KP)
# come from docs/spec-cli.md. Nothing is faked, and a missing Podman fails the
# run instead of skipping it. Not part of `bats tests`; run: bats tests/live
# KEEP_IMAGE: image with bash, default debian:trixie-slim

# shellcheck disable=SC2016,SC2088
bats_require_minimum_version 1.5.0

setup_file() {
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC
  # SBXCTR_BIN as sbxctr.sh, the name in the messages
  export SBXCTR=$BATS_FILE_TMPDIR/bin/sbxctr.sh
  mkdir "$BATS_FILE_TMPDIR/bin"
  cp "${SBXCTR_BIN:-$SRC/target/bats/sbxctr}" "$SBXCTR"
  export IMAGE=${KEEP_IMAGE:-docker.io/library/debian:trixie-slim}
  # root could read and remove every file, so the tests of modes would not test
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  # an unsupported Podman proves nothing; the minimum comes from the source
  local min have
  min=$(sed -n 's/^pub const PODMAN_MIN: &str = "\(.*\)";$/\1/p' "$SRC/src/images.rs")
  have=$(podman info --format '{{.Version.Version}}')
  if [ -z "$min" ] || [ "$(printf '%s\n' "$min" "$have" | sort -V | head -n 1)" != "$min" ]; then
    echo "Podman '$have' is not supported; the live tests need '$min' or later" >&2
    return 1
  fi
  podman image exists "$IMAGE" || podman pull -q "$IMAGE"
  # A project as init makes it from this checkout. init also locks the images
  # of the sandbox, which the tests do not use, so only that part may fail
  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  "$SBXCTR" init --here --name keeplive --base-repo "$SRC" \
    --base-ref "$(git -C "$SRC" rev-parse HEAD)" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
  [ -f sbx-base/MANIFEST ]
}

# sbx-base/ is read-only, which would keep bats from removing it
teardown_file() { chmod -R u+rwx "$BATS_FILE_TMPDIR" || true; }

# One project per test; the tests start the containers that they need
setup() {
  NAME=keeplive$$x$BATS_TEST_NUMBER
  cp -R "$BATS_FILE_TMPDIR/project" "$BATS_TEST_TMPDIR/project"
  # the folder without symlinks, as sbxctr prints it (macOS links /var)
  DIR=$(cd "$BATS_TEST_TMPDIR/project" && pwd -P)
  sed -i.bak "s/^name = .*/name = \"$NAME\"/" "$DIR/sbxctr.toml"
  grep -qx "name = \"$NAME\"" "$DIR/sbxctr.toml"
  mkdir "$DIR/mnt-home/.claude"
  echo mounted >"$DIR/mnt-home/.claude/file"
  cd "$DIR" || return
}

teardown() {
  # the storage that a KP-07 test made for itself
  if [ -d "$BATS_TEST_TMPDIR/store" ]; then
    CONTAINERS_STORAGE_CONF=$BATS_TEST_TMPDIR/store/with.conf podman rm -f "$NAME.agent" >/dev/null || true
    podman unshare rm -rf "$BATS_TEST_TMPDIR/store"
  fi
  local c
  # one by one: a missing container must not keep the others
  for c in agent proxy broker other; do
    podman rm -f -t 0 -v "$NAME.$c" >/dev/null 2>&1 || true
  done
  podman volume rm -f "$NAME-vol" >/dev/null 2>&1 || true
  chmod -R u+rwx "$BATS_TEST_TMPDIR" || true
}

# --- helpers ---

# Starts a new agent container with the user, home folder, and ID mapping of
# compose.yaml and compose.podman.yaml, without a service; $@ are more options
agent_with() {
  podman rm -f -t 0 "$NAME.agent" >/dev/null 2>&1 || true
  podman run -d --name "$NAME.agent" --network none --cap-drop ALL \
    --userns keep-id:uid=1000,gid=1000 --user 1000:1000 -e HOME=/home/vscode \
    "$@" "$IMAGE" sleep 600 >/dev/null
  podman exec -u 0 --privileged "$NAME.agent" \
    sh -c 'mkdir -p /home/vscode && chown 1000:1000 /home/vscode'
}

# The agent of most tests, with one mounted host folder and one volume
start_agent() {
  agent_with -v "$DIR/mnt-home/.claude:/home/vscode/.claude" -v "$NAME-vol:/run/vol"
}

# Starts container $1 as compose does for proxy and broker: read-only, with
# /tmp in memory
service() {
  podman run -d --name "$NAME.$1" --network none --cap-drop ALL --read-only \
    --tmpfs /tmp "$IMAGE" sleep 600 >/dev/null
}

stop() { podman stop -t 0 "$NAME.$1" >/dev/null; }

broker_on() {
  sed -i.bak 's/^\[broker\]$/&\
enabled = "on"/' sbxctr.toml
}

# The mode of file $1; GNU stat on Linux, BSD stat on macOS
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

in_agent() { podman exec "$NAME.agent" bash -c "$1"; }

# Runs keep with the arguments $@, without the copies of an earlier call
keep() {
  [ -L sbx-keep ] || [ ! -d sbx-keep ] || { chmod -R u+rwx sbx-keep; rm -rf sbx-keep; }
  run --separate-stderr "$SBXCTR" keep "$@"
}

# Fails unless keep succeeded; sets COPY to its new folder, and CHOME to the
# copy of the agent's home folder in it
kept() {
  [ "$status" -eq 0 ] || { echo "status $status: $output $stderr" >&2; return 1; }
  COPY=$(ls -d sbx-keep/*)
  [ "$(wc -l <<<"$COPY")" -eq 1 ] || { echo "folders: $COPY" >&2; return 1; }
  CHOME=$COPY/home/vscode
}

nothing_left() {
  [ -z "$(ls -A sbx-keep 2>/dev/null)" ] || { echo "left: $(ls -A sbx-keep)" >&2; return 1; }
  [ ! -e sbx-local/.lifecycle.lock ] || { echo 'the lock is left' >&2; return 1; }
}

# Fails unless keep failed with status $1 and text $2 in its messages, and
# left no copy and no lock
failed() {
  [ "$status" -eq "$1" ] || { echo "status $status: $output $stderr" >&2; return 1; }
  [[ $stderr == *"$2"* ]] || { echo "stderr: $stderr" >&2; return 1; }
  nothing_left
}
refused() { failed 1 "$1"; }
usage() { failed 2 "$1"; }

warnings() { grep -c 'warning:' <<<"$stderr" || true; }

# The next steps block of $output, without its title
steps() { sed -n '/^Next steps:$/,$p' <<<"$output" | tail -n +2; }

# Fails if a line of the next steps matches the regular expression $1
steps_lack() {
  if steps | grep -E -- "$1" >&2; then return 1; fi
}

# Starts keep with the arguments $@ in a process group of its own, as for a
# command in a terminal; sets PID. A job in the background ignores INT, so
# python sets its default action again
keep_bg() {
  rm -rf sbx-keep
  python3 -c 'import os, signal, sys
os.setsid()
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])' "$SBXCTR" keep "$@" >bg.out 2>&1 3>&- &
  PID=$!
}

# Waits until the copy of $1 has data in the staging folder
copy_started() {
  local i
  for ((i = 0; i < 400; i++)); do
    [ -z "$(find sbx-keep -path "*/.partial.*/$1" -size +0 2>/dev/null)" ] || return 0
    sleep 0.05
  done
  echo "no copy: $(cat bg.out)" >&2
  return 1
}

# Waits for keep_bg and fails unless its status is $1
bg_ended() {
  local rc=0
  wait "$PID" || rc=$?
  [ "$rc" -eq "$1" ] || { echo "status $rc: $(cat bg.out)" >&2; return 1; }
}

# A file whose copy takes long enough to act during it
big_file() { in_agent 'head -c 1500000000 /dev/zero >~/big'; }

@test "KP-09 KP-12 a running agent: the copy has the same content, modes, and names" {
  start_agent
  in_agent 'mkdir -p ~/.copilot/sub; echo hist >~/.copilot/h; echo s >~/.copilot/sub/s; chmod 600 ~/.copilot/h'
  keep .copilot
  kept
  [ "$(cat "$CHOME/.copilot/h")" = hist ]
  [ "$(cat "$CHOME/.copilot/sub/s")" = s ]
  [ "$(mode "$CHOME/.copilot/h")" = 600 ]
  [ "$(mode sbx-keep)" = 700 ]
  [[ $stderr == *"$NAME.agent is running"* ]]
  [ "$(podman inspect --format '{{.State.Running}}' "$NAME.agent")" = true ]
}

@test "KP-10 the copy belongs to the user who runs keep" {
  start_agent
  in_agent 'mkdir ~/d; echo 1 >~/d/f'
  keep d
  kept
  [ -z "$(find "$COPY" ! -uid "$(id -u)")" ]
}

@test "KP-12 a stopped agent: the copy is complete, without a warning" {
  start_agent
  in_agent 'mkdir ~/d; echo 1 >~/d/f'
  stop agent
  keep d
  kept
  [ "$(cat "$CHOME/d/f")" = 1 ]
  [ -z "$stderr" ]
}

@test "KP-09 several paths, relative and absolute, are in one folder" {
  start_agent
  in_agent 'echo 1 >~/a; mkdir -p ~/.config/foo; echo 2 >~/.config/foo/b; echo 3 >/var/tmp/c'
  keep a "$HOME/.config/foo" /var/tmp/c
  kept
  [ "$(cat "$CHOME/a" "$CHOME/.config/foo/b" "$COPY/var/tmp/c")" = $'1\n2\n3' ]
}

@test "KP-10 names with blanks, ':', '\$', and glob characters copy only the named folder" {
  local n
  start_agent
  in_agent 'for n in "[id]" i "q?z" qaz "b\\s" "a:b \$c"; do mkdir ~/"$n"; echo "$n" >~/"$n/f"; done'
  keep '[id]' 'q?z' 'b\s' 'a:b $c'
  kept
  for n in '[id]' 'q?z' 'b\s' 'a:b $c'; do
    [ "$(cat "$CHOME/$n/f")" = "$n" ]
  done
  [ "$(find "$CHOME" -mindepth 1 -maxdepth 1 | wc -l)" -eq 4 ]
}

@test "KP-10 a symlink as the path gives its target; symlinks inside stay symlinks" {
  start_agent
  in_agent 'mkdir ~/d; echo 1 >~/d/f; ln -s /etc/shadow ~/d/abs; ln -s d ~/link'
  keep link
  kept
  [ ! -L "$CHOME/link" ]
  [ "$(cat "$CHOME/link/f")" = 1 ]
  [ "$(readlink "$CHOME/link/abs")" = /etc/shadow ]
}

@test "KP-10 a symlink to a file that only the host has copies nothing" {
  start_agent
  echo secret >"$BATS_TEST_TMPDIR/host-only"
  in_agent "ln -s '$BATS_TEST_TMPDIR/host-only' ~/link"
  keep link
  refused 'cannot copy /home/vscode/link'
}

@test "KP-10 a missing path, a FIFO, and a symlink to /proc fail and leave nothing" {
  start_agent
  in_agent 'mkfifo ~/pipe; ln -s /proc ~/pr; echo 1 >~/ok'
  local p
  for p in nope pipe pr; do
    keep ok "$p"
    refused "cannot copy /home/vscode/$p"
  done
}

@test "KP-08 a mounted folder, a path in it, and a path above it are refused" {
  start_agent
  local p
  for p in .claude .claude/file /run/vol; do
    keep "$p"
    refused 'overlaps the mounts of'
  done
  keep --force '~'
  refused '/home/vscode/.claude'
}

@test "KP-11 folders that you cannot read are copied, and a failed run removes them" {
  start_agent
  in_agent 'mkdir ~/locked; echo 1 >~/locked/f; chmod 000 ~/locked'
  keep locked nope
  refused 'cannot copy /home/vscode/nope'
  stop agent
  keep locked
  kept
  chmod u+rwx "$CHOME/locked"
  [ "$(cat "$CHOME/locked/f")" = 1 ]
}

@test "KP-10 /tmp of the proxy is copied while it runs, and refused when it is stopped" {
  service proxy
  podman exec "$NAME.proxy" sh -c 'echo log >/tmp/log'
  keep --service proxy /tmp/log
  kept
  [ "$(cat "$COPY/tmp/log")" = log ]
  stop proxy
  keep --service proxy /tmp
  refused 'its files in /tmp are gone'
}

@test "KP-12 the broker is copied with the warning about a live token" {
  broker_on
  service broker
  podman exec "$NAME.broker" sh -c 'mkdir -m 700 /tmp/broker; echo token >/tmp/broker/token'
  keep --service broker /tmp/broker
  kept
  [ "$(cat "$COPY/tmp/broker/token")" = token ]
  [[ $stderr == *'live GitHub token'* ]]
}

@test "KP-07 a removed container is an error" {
  start_agent
  podman rm -f -t 0 "$NAME.agent" >/dev/null
  keep .copilot
  refused "container $NAME.agent does not exist"
}

# --- syntax and help (KP-01 to KP-03) ---

@test "KP-01 keep without a path prints its help, also outside a project" {
  local want words
  want=$("$SBXCTR" help keep)
  [ "$want" = 'Usage: sbxctr.sh keep [--service agent|proxy|broker] [--force] <path>...

Copy files and folders of a container to a new folder in sbx-keep/.
A path is absolute, or relative to the home folder of the agent.
A copy can hold credentials.

Options:
  --service <name>          service: agent (default), proxy, or broker
  --force                   allow folders that also hold files of the image
  --console <form>          output form: auto, tty, or plain
  -h, --help                show this help

Exit codes: 0 ok, 1 error, 2 usage' ]
  mkdir "$BATS_TEST_TMPDIR/plain"
  cd "$BATS_TEST_TMPDIR/plain"
  for words in "" "--force" "--service proxy" "--" "-h" "x --help"; do
    # shellcheck disable=SC2086
    keep $words
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ]
    [ -z "$stderr" ]
  done
  keep .copilot
  refused 'no project root found'
}

@test "KP-01 options can follow the paths, and -- ends them" {
  start_agent
  in_agent 'mkdir ~/d ~/--force'
  keep d --service agent
  kept
  keep -- --force
  kept
  [ -d "$CHOME/--force" ]
}

@test "KP-01 KP-02 KP-03 unknown services, pm keep, and the runtime docker fail" {
  keep --service socket /tmp/x
  usage "unknown service 'socket'"
  keep --service= /tmp/x
  usage "unknown service ''"
  run "$SBXCTR" pm keep x
  [ "$status" -eq 2 ]
  sed -i.bak 's/^\[project\]$/&\
runtime = "docker"/' sbxctr.toml
  keep .copilot
  refused 'dk (Docker) is not implemented yet'
}

@test "KP-02 the broker is refused while it is off, as in exec" {
  local want
  run --separate-stderr "$SBXCTR" exec --service broker true
  want=$stderr
  keep --service broker /tmp/broker
  [ "$stderr" = "$want" ]
  refused broker
}

@test "KP-03 keep needs no sbx-base/" {
  start_agent
  in_agent 'mkdir ~/d'
  chmod -R u+w sbx-base
  rm -rf sbx-base
  keep d
  kept
}

# --- paths (KP-04, KP-05) ---

@test "KP-04 every path form of the agent gives the same copy" {
  local p
  start_agent
  in_agent 'mkdir ~/d; echo 1 >~/d/f'
  # a folder of this name in the current folder on the host changes nothing
  mkdir d
  for p in '~/d' d "$HOME/d" /home/vscode/d ./d '~//d/' "$HOME/./d/." //home//vscode/d/; do
    keep "$p"
    kept
    [ "$(head -n 1 <<<"$output")" = "d Copied $COPY/home/vscode/d" ] || { echo "$p: $output" >&2; return 1; }
    [ "$(cat "$CHOME/d/f")" = 1 ]
  done
}

@test "KP-04 \$HOME counts only as whole components, and not below /home/vscode" {
  # paths that keep refuses show how it reads them, before it calls Podman
  HOME=/home/vscode/x keep /home/vscode/.config
  refused '/home/vscode/.config also holds files of the image'
  HOME=/home keep /home/vscode/.config
  refused '/home/vscode/.config also holds files of the image'
  HOME=/me keep /me/.config
  refused '/home/vscode/.config also holds files of the image'
  HOME=/me/ keep /me/.config
  refused '/home/vscode/.config also holds files of the image'
  local h
  for h in / // '' /pro; do
    HOME=$h keep /proc
    refused 'cannot copy /proc'
  done
}

@test "KP-04 proxy and broker take only absolute paths" {
  local p
  for p in log '~/log' ./tmp ''; do
    keep --service proxy "$p"
    usage "path '$p' is not absolute"
  done
}

@test "KP-04 a '..' component is a usage error, other dots are not" {
  local p
  for p in .. ../x .copilot/.. /tmp/../etc '~/a/../b'; do
    keep "$p"
    usage "path '$p' contains '..'"
  done
  start_agent
  in_agent 'mkdir ~/..a ~/b..'
  keep ..a b..
  kept
}

@test "KP-05 /, /proc, /sys, and /dev are refused, also with --force" {
  local p
  for p in / // /. /proc /proc/1/root /sys /sys/x /dev /dev/shm/; do
    keep "$p"
    refused 'cannot copy /'
    keep --force "$p"
    refused 'cannot copy /'
  done
  keep --service proxy --force /proc
  refused 'cannot copy /proc'
}

@test "KP-05 a path with a control character is refused and shown quoted" {
  local p
  for p in $'a\nb' $'/tmp/\e[2J' $'x\t'; do
    keep "$p"
    refused "path $(printf '%q' "$p") contains a control character"
    [[ $stderr != *$'\e'* ]]
  done
}

@test "KP-05 equal and nested paths are refused, names with the same start are not" {
  start_agent
  in_agent 'mkdir -p ~/d/sub ~/d2'
  keep d x '~/d/'
  refused "paths '/home/vscode/d' and '/home/vscode/d' overlap"
  keep d /home/vscode/d/sub
  refused "paths '/home/vscode/d' and '/home/vscode/d/sub' overlap"
  keep d/sub d
  refused "paths '/home/vscode/d/sub' and '/home/vscode/d' overlap"
  keep d d2
  kept
}

@test "KP-05 KP-13 folders with files of the image need --force and get no steps" {
  local p
  agent_with
  in_agent 'mkdir -p ~/.config/foo ~/.local/bin ~/.local/share ~/.cache ~/d'
  for p in '~' /home /home/vscode/ .config .local .local/bin .cache; do
    keep "$p"
    refused 'also holds files of the image'
    keep --force "$p"
    kept
    [ -z "$(steps)" ]
  done
  keep .local/share
  kept
  keep --force .config d
  kept
  steps | grep -q 'cp -a .* mnt-home/d$'
  steps_lack 'mnt-home/\.config'
}

@test "KP-05 a path with '*' is refused, and Podman really cannot copy it" {
  keep 'a*b'
  refused "podman cannot copy a path with '*': /home/vscode/a*b"
  start_agent
  in_agent 'mkdir ~/"a*b"'
  run ! podman cp "$NAME.agent:/home/vscode/a\\*b" out
}

# --- lock and containers (KP-06, KP-07) ---

@test "KP-06 keep holds the project lock during the copy, and a second one stops" {
  start_agent
  big_file
  keep_bg big
  copy_started home/vscode/big
  [ -d sbx-local/.lifecycle.lock ]
  run --separate-stderr "$SBXCTR" keep x
  [ "$status" -eq 1 ]
  [[ $stderr == *'another lifecycle command is running (PID '* ]]
  bg_ended 0
  [ "$(find sbx-keep -name big -size +2900000 | wc -l)" -eq 1 ]
  [ ! -e sbx-local/.lifecycle.lock ]
}

@test "KP-06 the containers of another project folder with the same name are refused" {
  mkdir -p "$BATS_TEST_TMPDIR/other/sbx-base"
  podman create --name "$NAME.other" --label "com.docker.compose.project=$NAME" \
    --label "com.docker.compose.project.working_dir=$BATS_TEST_TMPDIR/other/sbx-base" \
    "$IMAGE" true >/dev/null
  keep .copilot
  refused "the name '$NAME' is in use by $BATS_TEST_TMPDIR/other"
}

@test "KP-07 a container that podman lists but cannot inspect is an error" {
  [ "$(uname)" != Darwin ] || skip 'exempt on macOS: the storage is inside the Podman machine'
  # The image is in an additional image store that is then gone from the
  # settings; a storage of its own keeps the storage of the user as it is
  local s=$BATS_TEST_TMPDIR/store shared driver
  shared=$(podman info --format '{{.Store.GraphRoot}}')
  driver=$(podman info --format '{{.Store.GraphDriverName}}')
  mkdir "$s"
  printf '[engine]\nstatic_dir = "%s"\ntmp_dir = "%s"\n' "$s/libpod" "$s/tmp" >"$s/engine.conf"
  cat >"$s/without.conf" <<CONF
[storage]
driver = "$driver"
graphroot = "$s/root"
runroot = "$s/run"
[storage.options.overlay]
skip_mount_home = "true"
CONF
  { cat "$s/without.conf"; printf '[storage.options]\nadditionalimagestores = ["%s"]\n' "$shared"; } >"$s/with.conf"
  export CONTAINERS_CONF_OVERRIDE=$s/engine.conf CONTAINERS_STORAGE_CONF=$s/with.conf
  [ "$(podman info --format '{{.Store.GraphRoot}}')" = "$s/root" ]
  podman create --name "$NAME.agent" "$IMAGE" true >/dev/null
  podman inspect --type container "$NAME.agent" >/dev/null
  export CONTAINERS_STORAGE_CONF=$s/without.conf
  [ "$(podman ps -a --format '{{.Names}}')" = "$NAME.agent" ]
  run ! podman inspect --type container "$NAME.agent"
  podman container exists "$NAME.agent"
  keep .copilot
  refused "cannot read the state of container $NAME.agent"
}

# --- the folder of the copies (KP-09) ---

@test "KP-09 the folder has the local time of the host" {
  local a b
  start_agent
  in_agent 'mkdir ~/d'
  export TZ=Asia/Tokyo
  a=$(date +%Y%m%d-%H%M%S)
  keep d
  b=$(date +%Y%m%d-%H%M%S)
  kept
  [[ ! ${COPY#*/agent.} < $a && ! ${COPY#*/agent.} > $b ]]
}

@test "KP-09 a folder name that exists gets a number, and the old copy stays" {
  local i t
  start_agent
  in_agent 'mkdir ~/d; echo new >~/d/f'
  mkdir sbx-keep
  # taken names for the next 20 seconds; a dangling symlink counts too
  for ((i = 0; i < 20; i++)); do
    printf -v t '%(%Y%m%d-%H%M%S)T' $((EPOCHSECONDS + i))
    mkdir "sbx-keep/agent.$t"
    ln -s nowhere "sbx-keep/agent.$t-1"
  done
  run "$SBXCTR" keep d
  [ "$status" -eq 0 ]
  [ "$(cat sbx-keep/agent.*-2/home/vscode/d/f)" = new ]
  [ -z "$(find sbx-keep -path '*agent.*' -name f ! -path '*-2/*')" ]
}

@test "KP-09 sbx-keep that is a symlink or no folder is an error" {
  start_agent
  mkdir "$BATS_TEST_TMPDIR/elsewhere"
  chmod 0755 "$BATS_TEST_TMPDIR/elsewhere"
  local to
  for to in "$BATS_TEST_TMPDIR/elsewhere" nowhere; do
    ln -s "$to" sbx-keep
    keep d
    [ "$status" -eq 1 ]
    [[ $stderr == *"sbx-keep is a symlink"* ]]
    rm sbx-keep
  done
  [ "$(mode "$BATS_TEST_TMPDIR/elsewhere")" = 755 ]
  [ -z "$(ls -A "$BATS_TEST_TMPDIR/elsewhere")" ]
  echo x >sbx-keep
  keep d
  [ "$status" -eq 1 ]
  [[ $stderr == *"sbx-keep is not a folder"* ]]
  [ "$(cat sbx-keep)" = x ]
  [ ! -e sbx-local/.lifecycle.lock ]
}

@test "KP-09 KP-11 an existing sbx-keep gets mode 0700 and loses leftovers" {
  start_agent
  in_agent 'mkdir ~/d'
  mkdir -p sbx-keep/.partial.abc/home "$BATS_TEST_TMPDIR/outside"
  chmod 0755 sbx-keep
  chmod 0500 "$BATS_TEST_TMPDIR/outside"
  ln -s "$BATS_TEST_TMPDIR/outside" sbx-keep/.partial.link
  run --separate-stderr "$SBXCTR" keep d
  kept
  [ "$(mode sbx-keep)" = 700 ]
  [ -z "$(find sbx-keep -name '.partial.*')" ]
  [ "$(mode "$BATS_TEST_TMPDIR/outside")" = 500 ]
}

# --- failures during a copy (KP-11) ---

@test "KP-11 a failed run removes folders of the modes 0000, 0500, and 0600" {
  start_agent
  in_agent 'for m in 0000 0500 0600; do mkdir -p ~/d/$m/x; echo 1 >~/d/$m/f; chmod $m ~/d/$m; done'
  keep d nope
  refused 'cannot copy /home/vscode/nope'
  [ "$(warnings)" -eq 0 ]
}

@test "KP-11 INT and TERM during a copy leave no copy and no lock" {
  start_agent
  big_file
  keep_bg big
  copy_started home/vscode/big
  kill -INT -- "-$PID"
  bg_ended 130
  nothing_left
  keep_bg big
  copy_started home/vscode/big
  kill -TERM -- "-$PID"
  bg_ended 143
  nothing_left
}

@test "KP-11 more signals do not stop the cleanup" {
  local n=0
  start_agent
  in_agent 'mkdir ~/many; cd ~/many; for ((i = 0; i < 30000; i++)); do echo 1 >f$i; done'
  keep_bg many
  copy_started 'home/vscode/many/f*'
  kill -INT -- "-$PID"
  while kill -TERM -- "-$PID" 2>/dev/null && ((n++ < 1000)); do sleep 0.01; done
  # at least one signal must have reached the cleanup
  [ "$n" -gt 0 ]
  bg_ended 130
  nothing_left
}

@test "KP-11 a cleanup that fails warns, releases the lock, and the next keep does it" {
  start_agent
  big_file
  in_agent 'mkdir ~/d'
  keep_bg big
  copy_started home/vscode/big
  # without write permission in sbx-keep/ the staging folder cannot be removed
  chmod 0500 sbx-keep
  kill -TERM -- "-$PID"
  bg_ended 143
  grep -q "warning: cannot remove $DIR/sbx-keep/\.partial\." bg.out
  [ ! -e sbx-local/.lifecycle.lock ]
  run --separate-stderr "$SBXCTR" keep d
  kept
  [ -z "$(find sbx-keep -name '.partial.*')" ]
}

# --- output (KP-12) ---

@test "KP-12 the messages for a running and a stopped proxy, and a stopped broker" {
  service proxy
  keep --service proxy /etc/apt
  kept
  [ "$output" = "/etc/apt Copied $COPY/etc/apt" ]
  [[ $COPY == sbx-keep/proxy.* ]]
  [ "$(warnings)" -eq 1 ]
  [[ $stderr == *"$NAME.proxy is running; files that changed during the copy can be inconsistent"* ]]
  [[ $stderr == *'do not stop the container for a copy of /tmp; stopping deletes its files'* ]]
  stop proxy
  keep --service proxy /etc/apt
  kept
  [ -z "$stderr" ]
  broker_on
  service broker
  stop broker
  keep --service broker /etc/apt
  kept
  [ "$(warnings)" -eq 1 ]
  [[ $stderr == *'the copy can hold a live GitHub token'* ]]
  keep --service broker /tmp
  refused 'its files in /tmp are gone'
}

@test "KP-05 KP-13 the home folder rules of the agent do not count for the proxy" {
  podman run -d --name "$NAME.proxy" --network none "$IMAGE" sleep 600 >/dev/null
  podman exec "$NAME.proxy" mkdir -p /home/vscode/x
  keep --service proxy /home
  kept
  keep --service proxy /home/vscode/x
  kept
  [ "$output" = "/home/vscode/x Copied $CHOME/x" ]
}

@test "KP-10 /tmp of a stopped agent is copied, as it is not in memory" {
  start_agent
  in_agent 'mkdir /tmp/x; echo 1 >/tmp/x/f'
  stop agent
  keep /tmp/x
  kept
  [ "$(cat "$COPY/tmp/x/f")" = 1 ]
}

@test "KP-12 the tty form lines up its columns" {
  start_agent
  in_agent 'mkdir -p ~/d ~/a-longer-name'
  keep --console tty d a-longer-name
  kept
  [ "$(grep -c Copied <<<"$output")" -eq 2 ]
  [ "$(grep Copied <<<"$output" | sed 's/Copied.*//' | awk '{ print length($0) }' | sort -u | wc -l)" -eq 1 ]
}

# --- next steps (KP-13) ---

@test "KP-13 the output and the next steps, word for word" {
  start_agent
  in_agent 'mkdir -p ~/d ~/.config/foo'
  stop agent
  keep d .config/foo /etc/apt
  kept
  diff -u - <(printf '%s\n' "$output") <<WANT
d Copied $CHOME/d
.config/foo Copied $CHOME/.config/foo
/etc/apt Copied $COPY/etc/apt

Next steps:
  # to mount the copies, copy them to mnt-home/:
  cp -a $CHOME/d mnt-home/d
  mkdir -p mnt-home/.config
  cp -a $CHOME/.config/foo mnt-home/.config/foo
  sbxctr.sh shadow compose.mounts.yaml
  # add these lines to sbx-local/compose.mounts.yaml:
  #   - "../mnt-home/.config/foo:/home/vscode/.config/foo"
  sbxctr.sh config mounts
  sbxctr.sh up
WANT
  keep /etc/apt
  kept
  [ -z "$(steps)" ]
}

@test "KP-13 a cd line outside the root, no shadow with a mounts file, one mkdir per folder" {
  start_agent
  in_agent 'mkdir -p ~/.config/foo ~/.local/share/a ~/.local/share/b'
  cp sbx-base/compose.mounts.yaml sbx-local/
  mkdir -p mnt-home/.config
  run --separate-stderr bash -c 'cd mnt-workspaces && "$SBXCTR" keep .config/foo .local/share/a .local/share/b'
  kept
  [ "$(steps | head -n 1)" = "  cd $DIR" ]
  [ "$(steps | grep mkdir)" = '  mkdir -p mnt-home/.local/share' ]
  steps_lack 'shadow|config mounts'
}

@test "KP-13 no cp for an entry that exists or has a symlink above it in mnt-home/" {
  local p
  start_agent
  in_agent 'mkdir -p ~/d ~/.config/foo ~/.local/share/foo; echo 1 >~/note'
  mkdir mnt-home/d mnt-home/.local
  ln -s "$BATS_TEST_TMPDIR/victim" mnt-home/note
  ln -s "$BATS_TEST_TMPDIR" mnt-home/.config
  echo x >mnt-home/.local/share
  keep d note .config/foo .local/share/foo
  kept
  steps_lack '^ *(#.*)?(cp|mkdir) '
  for p in 'd exists' 'note exists' '.config is a symlink' '.local/share is not a folder'; do
    steps | grep -qF "# mnt-home/$p; move it away first" || { echo "$p: $output" >&2; return 1; }
  done
  rm -rf mnt-home
  mkdir "$BATS_TEST_TMPDIR/home2"
  ln -s "$BATS_TEST_TMPDIR/home2" mnt-home
  keep .local/share/foo
  kept
  steps_lack ' cp '
  steps | grep -q '# mnt-home is a symlink; move it away first'
}

@test "KP-13 a name that a mount line cannot hold gets a comment instead" {
  local n
  start_agent
  in_agent 'mkdir -p ~/"a:b" ~/"a\"b" ~/"a\\b" ~/"a\$b" ~/".config/a:b"'
  for n in 'a:b' 'a"b' 'a\b' 'a$b' '.config/a:b'; do
    keep "$n"
    kept
    steps | grep -q '^  # .* a mount line cannot hold' || { echo "$n: $output" >&2; return 1; }
    steps_lack '^  [^#]'
  done
}

@test "KP-13 names are quoted, so that the lines can be pasted" {
  start_agent
  in_agent 'mkdir ~/"a b; touch x"'
  keep 'a b; touch x'
  kept
  eval "$(steps | grep 'cp -a')"
  [ -d 'mnt-home/a b; touch x' ]
  [ ! -e x ]
}

@test "KP-13 after the printed steps, a new agent container uses the kept files" {
  local l
  local -a mounts=()
  start_agent
  in_agent 'mkdir -p ~/d ~/.config/foo; echo hist >~/d/h; echo conf >~/.config/foo/c'
  keep d .config/foo
  kept
  # every printed command but up; the comments are lines that the user adds
  steps >all
  { grep -E '^  (mkdir|cp|sbxctr\.sh shadow) ' all; echo 'sed -n "s/^  #   - /      - /p" all >>sbx-local/compose.mounts.yaml'
    grep -E '^  sbxctr\.sh config mounts$' all; } >run
  PATH=$SRC:$PATH bash -e run
  while read -r l; do
    mounts+=(-v "$DIR/${l#../}")
  done < <(sed -n 's/^ *- "\(\.\.\/mnt-home\/[^"]*\)".*/\1/p' sbx-local/compose.mounts.yaml)
  printf '%s\n' "${mounts[@]}" | grep -qx "$DIR/mnt-home/d:/home/vscode/d"
  printf '%s\n' "${mounts[@]}" | grep -qx "$DIR/mnt-home/.config/foo:/home/vscode/.config/foo"
  agent_with "${mounts[@]}"
  [ "$(in_agent 'cat ~/d/h ~/.config/foo/c')" = $'hist\nconf' ]
  in_agent 'echo new >~/d/h'
  [ "$(cat mnt-home/d/h)" = new ]
}

# --- no other effect (KP-14) ---

@test "KP-14 the container, mnt-home/, and the mounts file stay the same" {
  local f='{{.Id}} {{.State.Status}} {{.State.Pid}} {{.State.StartedAt}} {{.RestartCount}}' before files
  sum() { find mnt-home sbx-local sbxctr.toml -type f -exec cksum {} + | sort; }
  start_agent
  in_agent 'mkdir -p ~/d ~/.config/foo'
  mkdir mnt-home/d
  cp sbx-base/compose.mounts.yaml sbx-local/
  before=$(podman inspect --format "$f" "$NAME.agent")
  files=$(sum)
  keep d .config/foo
  kept
  [ "$(podman inspect --format "$f" "$NAME.agent")" = "$before" ]
  [ "$(sum)" = "$files" ]
}
