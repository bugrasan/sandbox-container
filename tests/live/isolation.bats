#!/usr/bin/env bats
# Tests of agent and proxy in gVisor (AD-106) and in a microVM (AD-107), in each pair
# of them with a normal container, with a real Podman; they need the internet, runsc,
# and krun with KVM. Not part of `bats tests`; run: bats tests/live/isolation.bats
# Each test has a config folder and a shared proxy of its own (SBX_TEST_SHARED,
# only in a build with test-hooks), so yours stays as it is.
# Without runsc or krun, their tests are exempt. Of the cells of gh-test, only amd64
# has runsc, and none has krun.
# SBX_LIVE_PROXY: proxy image to use, default a build of images/proxy/Dockerfile. The
# agent image is the published one: Podman copies each new one for the IDs of the user
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

URL=https://registry.npmjs.org/-/ping
AGENT_IMAGE=ghcr.io/bugrasan/sbx-agent:2

# exempt <isolation>...: why the tests with them cannot run here
exempt() {
  if [[ " $* " == *' gvisor '* ]] && ! command -v runsc >/dev/null; then
    # there it is installed, so a skip would hide a fault
    [ -z "${GITHUB_ACTIONS-}" ] || [ "$(uname -m)" != x86_64 ] || return 0
    echo 'exempt: runsc is not installed here'
  fi
  if [[ " $* " == *' microvm '* ]] && ! { command -v krun >/dev/null && [ -w /dev/kvm ] && [ -x /usr/bin/passt ]; }; then
    echo 'exempt: krun, /dev/kvm, or passt is missing here'
  fi
}

setup_file() {
  [ -z "$(exempt gvisor)" ] || [ -z "$(exempt microvm)" ] || return 0
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC SBXCTR=${SBXCTR_BIN:-$SRC/target/bats/sbxctr} ID=sbxiso$$
  export PROXY_IMAGE=${SBX_LIVE_PROXY:-localhost/$ID:test}
  [ "$(id -u)" -ne 0 ] || { echo 'run the live tests as a normal user, not as root' >&2; return 1; }
  # without test-hooks, the tests would change the proxy that you use
  ! "$SBXCTR" __check-images 2>&1 | grep -q 'unknown command' ||
    { echo "$SBXCTR has no test-hooks; build it with: cargo build --profile bats --features test-hooks" >&2; return 1; }
  [ -n "${SBX_LIVE_PROXY:-}" ] ||
    podman build -q -t "$PROXY_IMAGE" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  podman image exists "$AGENT_IMAGE" || podman pull -q "$AGENT_IMAGE"
  # the copy for the IDs can take longer than one test may
  podman run --rm --network none --userns keep-id:uid=1000,gid=1000 "$AGENT_IMAGE" true
  # the rules of the image, but Squid does not wait 15 s at its end
  podman run --rm --network none "$PROXY_IMAGE" cat /config/squid.conf >"$BATS_FILE_TMPDIR/image.conf"
  sed 's/^shutdown_lifetime .*/shutdown_lifetime 2 seconds/' "$BATS_FILE_TMPDIR/image.conf" >"$BATS_FILE_TMPDIR/squid.conf"
  ! cmp -s "$BATS_FILE_TMPDIR/image.conf" "$BATS_FILE_TMPDIR/squid.conf" || return 1
  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  # init also locks the images, which these tests do not use: only that may fail
  XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/none "$SBXCTR" init --here --name "$ID" --base-repo "$SRC" \
    --base-ref "$(git -C "$SRC" rev-parse HEAD)" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
}

teardown_file() {
  [ -n "${ID-}" ] || return 0
  [ -n "${SBX_LIVE_PROXY:-}" ] || podman rmi "$PROXY_IMAGE" >/dev/null || true
  chmod -R u+rwx "$BATS_FILE_TMPDIR" || true
}

setup() {
  [ -n "${ID-}" ] || skip 'exempt: neither runsc nor krun is installed here'
  unset SBX_PROXY_IMAGE SBX_AGENT_IMAGE
  T=$(cd "$BATS_TEST_TMPDIR" && pwd -P)
  # Podman reads its own settings there, too
  mkdir -p "$T/xdg/sbxctr"
  ln -s "${XDG_CONFIG_HOME:-$HOME/.config}/containers" "$T/xdg/containers"
  export XDG_CONFIG_HOME=$T/xdg SBX_TEST_SHARED=$ID.$BATS_TEST_NUMBER
  SHARED=$SBX_TEST_SHARED.proxy
  A=${ID}x${BATS_TEST_NUMBER}a B=${ID}x${BATS_TEST_NUMBER}b
  LISTENER='' CALLS=0
  project "$A"
  project "$B"
}

teardown() {
  [ -n "${A-}" ] || return 0
  [ -z "$LISTENER" ] || kill "$LISTENER" 2>/dev/null || true
  # shown only when the test failed
  podman ps -a --filter "name=$ID" --format '{{.Names}} {{.State}} {{.Networks}}' || true
  podman logs "$SHARED" 2>&1 | tail -n 20 || true
  podman rm -f -t 0 "$A.agent" "$B.agent" "$SHARED" "$SHARED.new" >/dev/null 2>&1 || true
  podman volume rm "$SHARED.credentials" "$SHARED.credentials-vm" >/dev/null 2>&1 || true
  podman network rm "$A.agent" "$B.agent" "$SHARED" >/dev/null 2>&1 || true
  chmod -R u+rwx "$BATS_TEST_TMPDIR" || true
}

# settings <isolation of the agent> <of the proxy>, with one credential for $URL
settings() {
  local dir=$T/xdg/sbxctr why
  why=$(exempt "$@")
  [ -z "$why" ] || skip "$why"
  AGENT=$1
  SECRET=dummy$RANDOM$RANDOM$RANDOM
  mkdir -p "$dir/credentials.available"
  age-keygen -o "$dir/key.txt" 2>/dev/null
  printf '[agent]\nimage = "%s"\nisolation = "%s"\nvm_memory = "1024"\n[proxy]\nimage = "%s"\nisolation = "%s"\nsquid_file = "%s"\n[proxy.credentials]\nage_identity = "%s"\n' \
    "$AGENT_IMAGE" "$1" "$PROXY_IMAGE" "$2" "$BATS_FILE_TMPDIR/squid.conf" "$dir/key.txt" >"$dir/config.toml"
  printf 'format = 1\n[env]\nX_TOKEN = "nothing"\n[inject]\nhosts = ["registry.npmjs.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' \
    >"$dir/credentials.available/x.toml"
  "$SBXCTR" cred enable --yes x
  "$SBXCTR" cred set x <<<"$SECRET"
}

project() {
  cp -R "$BATS_FILE_TMPDIR/project" "$T/$1"
  printf '[project]\nname = "%s"\n' "$1" >"$T/$1/sbxctr.toml"
}

# sbxctr in project $1
sbx() { (cd "$T/$1" && shift && "$SBXCTR" "$@"); }

address() { podman inspect --format "{{(index .NetworkSettings.Networks \"$2\").IPAddress}}" "$1"; }

# in_agent <project> <script> [<word>]...: runs a Bash script in the agent and prints
# its output. In a microVM, it is typed into the terminal and answers through a file
in_agent() {
  local p=$1 script=$2 dir n i
  shift 2
  [ "$AGENT" = microvm ] || { podman exec "$p.agent" bash -c "$script" - "$@"; return; }
  dir=$T/$p/mnt-workspaces n=.t$((CALLS += 1))$BASHPID
  { printf 'set --'; printf ' %q' "$@"; printf '\n%s\n' "$script"; } >"$dir/$n"
  printf 'bash /workspaces/%s >/workspaces/%s.out 2>/dev/null; echo $? >/workspaces/%s.end\n' "$n" "$n" "$n" |
    timeout 1 podman attach --sig-proxy=false "$p.agent" >/dev/null 2>&1 || true
  for ((i = 0; i < 300; i++)); do [ ! -s "$dir/$n.end" ] || break; sleep 0.1; done
  cat "$dir/$n.out"
  return "$(cat "$dir/$n.end")"
}

# The status that the agent of project $1 gets for URL $2
get() { in_agent "$1" 'curl -sk -o /dev/null -w "%{http_code}" --max-time 20 "$1"' "$2"; }

# reach <project> <address>/<port>...: open or closed for each, all at the same time
reach() {
  in_agent "$1" '
    for to in "$@"; do
      { timeout 4 bash -c ": <\"/dev/tcp/$to\"" 2>/dev/null && echo "$to open" || echo "$to closed"; } &
    done | cat >/tmp/reach
    for to in "$@"; do sed -n "s|^$to ||p" /tmp/reach; done' "${@:2}" | paste -sd' '
}

# has_isolation <container> <isolation>: from the host, as a microVM has no exec
has_isolation() {
  local proc
  proc=/proc/$(podman inspect --format '{{.State.Pid}}' "$1")
  case $2 in
    container) [ "$(podman exec "$1" uname -r)" = "$(uname -r)" ] ;;
    gvisor) [[ $(podman exec "$1" uname -r) == *gvisor* && $(readlink "$proc/exe") == *gvisor* ]] ;;
    microvm) find "$proc/fd" -lname 'anon_inode:kvm-vm' | grep -q . ;;
  esac || { echo "$1 is not in $2" >&2; return 1; }
}

# A program of the host that takes connections on every address; it serves nothing
listen() {
  python3 -I -c 'import socket, sys
s = socket.create_server(("", 0))
print(s.getsockname()[1], flush=True)
while True: s.accept()[0].close()' >"$T/port" 3>&- 4>&- &
  LISTENER=$!
  until [ -s "$T/port" ]; do sleep 0.1; done
  PORT=$(<"$T/port")
}

# closed_walls <isolation of the agent> <of the proxy>: what the agent reaches and
# what it sees, next to a second agent on the same proxy
closed_walls() {
  local c a_proxy b_proxy b_agent out volume
  settings "$1" "$2"
  sbx "$A" up
  sbx "$B" up --allow-proxy-restart
  for c in "$A.agent $1" "$B.agent $1" "$SHARED $2"; do has_isolation "${c% *}" "${c#* }"; done
  # both agents, also the one that was there before the other
  [ "$(get "$A" "$URL") $(get "$B" "$URL") $(get "$A" https://example.com/)" = '200 200 403' ]

  a_proxy=$(address "$SHARED" "$A.agent") b_proxy=$(address "$SHARED" "$B.agent")
  b_agent=$(address "$B.agent" "$B.agent") out=$(address "$SHARED" "$SHARED")
  in_agent "$B" 'setsid node -e "require(\"net\").createServer(s => s.end()).listen(7000, \"0.0.0.0\")" </dev/null >/dev/null 2>&1 &'
  listen
  sleep 1
  # the first ones prove that the addresses answer to somebody
  local -a got=(
    "$(podman run --rm --network "$SHARED" "$AGENT_IMAGE" timeout 4 bash -c ': <"/dev/tcp/169.254.1.2/$1"' - "$PORT" && echo open)"
    "$(reach "$B" "$b_proxy/3128" 127.0.0.1/7000)"
    # the own proxy; host, internet, other agent, and the other addresses of the proxy
    "$(reach "$A" "$a_proxy/3128" "169.254.1.2/$PORT" 1.1.1.1/443 "$b_agent/7000" "$b_proxy/3128" "$out/3128")"
  )
  [ "${got[*]}" = 'open open open open closed closed closed closed closed' ] || { echo "${got[*]}" >&2; return 1; }
  run ! in_agent "$A" 'timeout 4 getent hosts example.com'

  # the proxy has the credential, and the agent only the dummy
  volume=$SHARED.credentials
  [ "$2" != microvm ] || volume+=-vm
  [ "$(podman volume export "$volume" | tar -xO --wildcards '*credentials')" = "registry.npmjs.org X-Api-Key: $SECRET"$'\nend' ]
  [ "$(in_agent "$A" 'echo "$X_TOKEN"')" = nothing ]
  # in two parts, so that the search does not find itself
  run ! in_agent "$A" '{ env; cat /proc/1/environ; ls /run/credentials; cat $(find /etc /run /tmp -type f -size -100k); } 2>/dev/null | grep -aF "$1$2"' "${SECRET:0:7}" "${SECRET:7}"
}

@test "AD-106 an agent in gVisor with a proxy in a container is closed in" {
  closed_walls gvisor container
}

@test "AD-106 an agent in a container with a proxy in gVisor is closed in" {
  closed_walls container gvisor
}

@test "AD-106 agent and proxy in gVisor are closed in" {
  closed_walls gvisor gvisor
}

@test "AD-106 in gVisor, stop is quick and clean, files stay, and keep copies them" {
  settings gvisor gvisor
  sbx "$A" up
  in_agent "$A" 'echo kept >/home/vscode/f'
  run -1 sbx "$A" keep f
  [[ $output == *'while it runs, as it is in gVisor'* ]]
  local start=$SECONDS
  sbx "$A" stop
  [ $((SECONDS - start)) -le 10 ]
  [ "$(podman inspect --format '{{.State.ExitCode}}' "$SHARED")" = 0 ]
  sbx "$A" keep f
  [ "$(cat "$T/$A"/sbx-keep/agent.*/home/vscode/f)" = kept ]
  sbx "$A" start
  [ "$(podman exec "$A.agent" cat /home/vscode/f) $(get "$A" "$URL")" = 'kept 200' ]
}

@test "AD-106 an agent in gVisor reaches a proxy that got a new CA" {
  settings gvisor gvisor
  sbx "$A" up
  [ "$(get "$A" "$URL")" = 200 ]
  # this restarts the proxy, which keeps its credentials
  "$SBXCTR" config ca --replace
  timeout 20 bash -c 'until podman healthcheck run "$1" >/dev/null 2>&1; do sleep 0.5; done' - "$SHARED"
  [ "$(podman exec "$A.agent" curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$URL")" = 200 ]
}

@test "AD-106 the acceptance test passes in gVisor" {
  settings gvisor gvisor
  sed -i '/^squid_file/a allowed_hosts = ["api.github.com", "github.com"]' "$T/xdg/sbxctr/config.toml"
  sbx "$A" up
  run sbx "$A" test
  # the runners share the limit of api.github.com, so its answer does not count here
  run ! grep '^FAIL' <<<"$(grep -v '^FAIL AT-\(01\|16-request\)' <<<"$output")"
}

# --- the microVM ---

@test "AD-107 an agent in a microVM with a proxy in a container is closed in" {
  closed_walls microvm container
}

@test "AD-107 an agent in a container with a proxy in a microVM is closed in" {
  closed_walls container microvm
}

@test "AD-107 agent and proxy in a microVM are closed in" {
  closed_walls microvm microvm
}

@test "AD-107 an agent in gVisor with a proxy in a microVM is closed in" {
  closed_walls gvisor microvm
}

@test "AD-107 an agent in a microVM with a proxy in gVisor is closed in" {
  closed_walls microvm gvisor
}

# terminal <project> <line> <text>: types a line after attach, waits for the text, and
# leaves with Ctrl-P Ctrl-Q; fails when the text does not come
terminal() {
  (cd "$T/$1" && python3 -I - "$SBXCTR" "$2" "$3" 3>&- <<'PY'
import fcntl, os, pty, select, struct, sys, termios, time
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], [sys.argv[1], "attach"])
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 133, 0, 0))
screen = ""
def read(seconds, text=None):
    global screen
    end = time.time() + seconds
    while time.time() < end and not (text and text in screen):
        if select.select([fd], [], [], 0.1)[0]:
            try:
                screen += os.read(fd, 65536).decode(errors="replace")
            except OSError:
                return
read(1)
os.write(fd, sys.argv[2].encode() + b"\r")
read(20, sys.argv[3])
if sys.argv[3] not in screen:
    os.kill(pid, 9)
    sys.exit("not on the screen: " + sys.argv[3] + "\n" + ascii(screen))
# one key after the other, as Podman reads them
for key in b"\x10", b"\x11":
    os.write(fd, key)
    read(0.3)
end = time.time() + 5
while time.time() < end:
    done, status = os.waitpid(pid, os.WNOHANG)
    if done:
        sys.exit(os.waitstatus_to_exitcode(status))
    time.sleep(0.1)
os.kill(pid, 9)
sys.exit("attach did not end")
PY
  )
}

@test "AD-107 the terminal of a microVM can be left and opened again, and stop is quick" {
  settings microvm microvm
  sed -i '/^vm_memory/a git_author = "app"\ngit_app_name = "Me"\ngit_app_email = "me@example.org"' "$T/xdg/sbxctr/config.toml"
  git init -q "$T/$A/mnt-workspaces/repo"
  sbx "$A" up
  terminal "$A" 'V=kept; echo "$(git config --global user.name) $(stty size)"' 'Me 40 133'
  terminal "$A" 'echo "still $V"' 'still kept'
  [ "$(git -C "$T/$A/mnt-workspaces/repo" config worktree.useRelativePaths)" = true ]
  run podman logs "$A.agent"
  [[ $output != *'still kept'* ]]
  in_agent "$A" 'echo kept >~/f'
  # a server on a random port, as test runners use it
  [ "$(in_agent "$A" 'node -e "const s=require(\"net\").createServer(c=>c.end(\"hi\")).listen(0,\"127.0.0.1\",()=>require(\"net\").connect(s.address().port,\"127.0.0.1\").on(\"data\",d=>{console.log(String(d));process.exit()}))"')" = hi ]
  sbx "$A" keep f
  [ "$(cat "$T/$A"/sbx-keep/agent.*/home/vscode/f)" = kept ]
  run -1 sbx "$A" test
  [[ $output == *'runs in a microVM, which has no exec for the tests'* ]]
  # the log of Squid is only in its file
  [ "$(get "$A" "$URL")" = 200 ]
  sbx "$A" keep --service proxy /tmp/log
  grep -q 'GET https://registry.npmjs.org/' "$T/$A"/sbx-keep/proxy.*/tmp/log/access.log
  local start=$SECONDS
  sbx "$A" stop
  [ $((SECONDS - start)) -le 8 ]
  [ "$(podman inspect --format '{{.State.ExitCode}}' "$SHARED")" = 0 ]
  sbx "$A" start
  [ "$(in_agent "$A" 'cat ~/f') $(get "$A" "$URL")" = 'kept 200' ]
  sbx "$A" down
  [ -z "$(podman ps -aq --filter "name=$A")" ]
}

@test "AD-107 the acceptance test passes with a proxy in a microVM" {
  settings container microvm
  sed -i '/^squid_file/a allowed_hosts = ["api.github.com", "github.com"]' "$T/xdg/sbxctr/config.toml"
  sbx "$A" up
  run sbx "$A" test
  [[ $output == *'PASS AT-16-denied'*'SKIP AT-22'* ]] || { echo "$output" >&2; return 1; }
  run ! grep '^FAIL' <<<"$(grep -v '^FAIL AT-\(01\|16-request\)' <<<"$output")"
}
