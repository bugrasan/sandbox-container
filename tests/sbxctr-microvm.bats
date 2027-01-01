#!/usr/bin/env bats
# Tests of isolation = "microvm" (AD-107), with stubbed container tools: the VM of
# agent and proxy, and what the commands do without exec. tests/live/isolation.bats
# uses real VMs
# shellcheck disable=SC2016,SC2030,SC2031,SC2153,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

SHARED=sbxctr.shared.proxy

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  unset SBXCTR_PROXY_MODE
  cd "$DEMO" || return 1
  export SBXCTR_ROOT=$TMP/root
  mkdir -p "$SBXCTR_ROOT"/{dev,usr/bin,proc/4242/fd}
  : >"$SBXCTR_ROOT/dev/kvm"
  : >"$SBXCTR_ROOT/usr/bin/passt"
  ln -s anon_inode:kvm-vm "$SBXCTR_ROOT/proc/4242/fd/7"
}

teardown() {
  teardown_fixture
}

# Agent and shared proxy in a microVM, with more lines for [agent]
both() { write_conf '[proxy]' 'isolation = "microvm"' '[agent]' 'isolation = "microvm"' "$@"; }

args() { cat "$STUB_LOG.ctr/c/$1/args"; }
runtime() { cat "$STUB_LOG.ctr/c/$1/runtime"; }
running() { [ -e "$STUB_LOG.ctr/c/$1/running" ]; }
has() { args "$1" | grep -qxF -- "$2" || { echo "$1 lacks $2" >&2; args "$1" >&2; return 1; }; }

# The words after the start script: what it sets in the Git config of the agent
git_words() { args demo.agent | sed '1,/^sbxctr$/d' | tail -n +3 | paste -sd'|'; }

@test "both containers are virtual machines with a size, a network card, and their stop signal" {
  both 'vm_memory = "2048"'
  "$SCRIPT" up
  [ "$(runtime demo.agent) $(runtime "$SHARED")" = 'krun krun' ]
  local c
  for c in demo.agent "$SHARED"; do
    has "$c" --annotation=krun.use_passt=1
    has "$c" --restart=unless-stopped
  done
  has demo.agent --annotation=krun.ram_mib=2048
  has demo.agent --annotation=krun.cpus=2
  has demo.agent --stop-signal=KILL
  has demo.agent --tty
  has demo.agent --interactive
  # the terminal is not written to the journal of the host
  has demo.agent --log-driver=none
  has "$SHARED" --annotation=krun.ram_mib=512
  has "$SHARED" --annotation=krun.cpus=1
  has "$SHARED" --stop-signal=INT
  # the user who can open /dev/kvm
  has "$SHARED" --userns=keep-id:uid=13,gid=13
  run ! grep -e --health "$STUB_LOG.ctr/c/$SHARED/args"
  log_lacks 'podman healthcheck'
  log_lacks 'podman exec'
  log_has "podman run --rm --init --network=$SHARED "
  log_has 'podman --runtime=krun run --rm --network=none .*--userns=keep-id:uid=13,gid=13 --annotation=krun.cpus=1 .* squid -k parse'
}

@test "IM-14 stop --now ends both virtual machines within 3 s" {
  both
  "$SCRIPT" up
  : >"$STUB_LOG"
  "$SCRIPT" stop --now
  assert_order 'stop --time=3 demo.agent$' "stop --time=3 $SHARED\$"
  run ! running demo.agent
}

@test "a proxy that does not answer stops up before the agent" {
  both
  STUB_PROBE_RC=124 run -1 --separate-stderr "$SCRIPT" up
  assert_error_hint 'the proxy is not healthy within 60s' "see 'podman logs $SHARED', or raise proxy_timeout"
  run ! running demo.agent
}

@test "a VM joins the network of a new agent while it runs" {
  both
  "$SCRIPT" up
  cp -a "$DEMO" "$TMP/shop"
  cd "$TMP/shop"
  sed -i 's/^name = .*/name = "shop"/' sbxctr.toml
  : >"$STUB_LOG"
  "$SCRIPT" up
  log_has 'podman network connect .* shop.agent '
  run ! grep -E "^podman (--runtime=krun )?(create|start|stop|rm) .*$SHARED( |\$)" "$STUB_LOG"
}

@test "what a microVM needs is checked before any change, and by doctor" {
  both
  needs() { # <name> <why>
    : >"$STUB_LOG"
    run -1 --separate-stderr "$SCRIPT" up
    [[ $stderr == *"error: $1, which isolation = \"microvm\" needs, cannot be used: $2"* ]] || { echo "$stderr" >&2; return 1; }
    no_change
    run "$SCRIPT" doctor
    [[ $output == *"$1 Missing needed for isolation = \"microvm\"; $2"* ]] || { echo "$output" >&2; return 1; }
  }
  STUB_NO_RUNTIME=krun needs krun 'podman does not find it'
  STUB_LIBKRUN='' needs krun 'it was built without libkrun'
  STUB_KRUN_VERSION=1.30 needs krun 'crun 1.30 is too old'
  rm "$SBXCTR_ROOT/usr/bin/passt"
  needs /usr/bin/passt 'there is no such file'
  : >"$SBXCTR_ROOT/usr/bin/passt"
  rm "$SBXCTR_ROOT/dev/kvm"
  needs /dev/kvm 'you cannot open it: No such file or directory'
  : >"$SBXCTR_ROOT/dev/kvm"
  run "$SCRIPT" doctor
  [[ $output == *'krun OK 1.32'*'/dev/kvm OK'*'/usr/bin/passt OK'* ]] || { echo "$output" >&2; return 1; }
  # a normal container needs none of them
  write_conf
  rm "$SBXCTR_ROOT/dev/kvm"
  run "$SCRIPT" doctor
  [[ $output != *kvm* ]]
}

@test "a container without a virtual machine is stopped after its start" {
  both
  rm "$SBXCTR_ROOT/proc/4242/fd/7"
  run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"error: $SHARED does not run in microvm; it is stopped"* ]] || { echo "$stderr" >&2; return 1; }
  run ! running "$SHARED"
}

@test "a wrong size stops up and config validate" {
  local line text
  for line in 'vm_memory = "128"|MiB from 256 to 1048576' 'vm_memory = "4g"|MiB from 256 to 1048576' 'vm_cpus = "0"|a number of CPUs from 1 to 64'; do
    both "${line%|*}"
    text="[agent] ${line%% *} '$(cut -d'"' -f2 <<<"$line")' is invalid"
    : >"$STUB_LOG"
    run -1 --separate-stderr "$SCRIPT" up
    assert_error_hint "$text" "use ${line#*|}"
    no_change
    run -1 "$SCRIPT" config validate
    [[ $output == *"$text"* ]]
  done
}

@test "cred disable leaves the old proxy when the microVM cannot run" {
  local dir=$XDG_CONFIG_HOME/sbxctr
  mkdir -p "$dir/credentials.enabled" "$dir/credentials.available"
  printf 'format = 1\n[inject]\nhosts = ["a.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' >"$dir/credentials.available/x.toml"
  ln -s ../credentials.available/x.toml "$dir/credentials.enabled/x.toml"
  printf '%s\n' 'sealed for passphrase' '[x]' 'secret = "s"' >"$dir/credentials.age"
  "$SCRIPT" up
  both
  : >"$STUB_LOG"
  STUB_KRUN_VERSION=1.28 run --separate-stderr "$SCRIPT" cred disable --yes x
  [[ $stderr == *'krun, which isolation = "microvm" needs, cannot be used: crun 1.28 is too old'* ]] || { echo "$stderr" >&2; return 1; }
  no_change
  [ "$(runtime "$SHARED")" = crun ]
  running "$SHARED"
}

# --- the commands without exec ---

@test "exec names attach, and the log for a proxy" {
  both
  "$SCRIPT" up
  run -1 --separate-stderr "$SCRIPT" exec ls </dev/null
  assert_error_hint 'demo.agent runs in a microVM, which has no exec' "run 'sbxctr attach' to open its one terminal; with sshd in the image, exec works too"
  run -1 --separate-stderr "$SCRIPT" exec --service proxy ls </dev/null
  assert_error_hint "$SHARED runs in a microVM, which has no exec" \
    "see 'podman logs $SHARED', or copy its log with 'sbxctr keep --service proxy /tmp/log'"
  log_lacks 'podman exec'
}

@test "attach opens the terminal of a running microVM only" {
  run -1 --separate-stderr "$SCRIPT" attach
  assert_error_hint 'container demo.agent does not run' "run 'sbxctr up'"
  "$SCRIPT" up
  run -1 --separate-stderr "$SCRIPT" attach
  assert_error_hint 'demo.agent does not run in a microVM, so it has no terminal of its own' "run 'sbxctr exec' to open a shell"
  both
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"hint: run 'sbxctr attach' to open the terminal of the agent"* ]] || { echo "$stderr" >&2; return 1; }
  run -1 --separate-stderr "$SCRIPT" attach </dev/null
  assert_error_hint 'attach needs a terminal' 'run it without a pipe or a redirection'
  log_lacks 'podman attach'
  run run_in_tty "'$SCRIPT' attach"
  [[ $output == *'press Ctrl-P, then Ctrl-Q, to leave'* ]] || { echo "$output" >&2; return 1; }
  log_has 'podman attach --detach-keys=ctrl-p,ctrl-q demo.agent$'
}

@test "cred provision says why it cannot run" {
  both
  "$SCRIPT" up
  run -1 --separate-stderr "$SCRIPT" cred provision
  [[ $stderr == *'error: demo.agent runs in a microVM, which has no exec, and its image has no sshd for the scripts'* ]] || { echo "$stderr" >&2; return 1; }
}

@test "the start script sets the Git identity, and another one makes the agent new" {
  both 'git_author = "app"' 'git_app_name = "Me O'\''Neil"' 'git_app_email = "me@example.org"'
  "$SCRIPT" up
  [ "$(git_words)" = "user.name|Me O'Neil|user.email|me@example.org|relative" ] || { git_words >&2; return 1; }
  : >"$STUB_LOG"
  "$SCRIPT" up
  no_change
  both 'git_author = "app"' 'git_app_name = "Other"' 'git_app_email = "me@example.org"'
  "$SCRIPT" up
  log_has 'podman --runtime=krun create --name=demo.agent.new '
  # without an identity
  both
  write_proj '[project]' 'relative_worktrees = "off"'
  "$SCRIPT" up
  [ -z "$(git_words)" ]
}

@test "another Git on the host does not cost the agent its files, and up names the repos" {
  both
  git init -q mnt-workspaces/repo
  fake_git_version 2.47.3
  "$SCRIPT" up
  [ -z "$(git_words)" ]
  PATH=${PATH#"$TMP/fakegit:"}
  "$SCRIPT" stop
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  log_lacks 'podman .*create --name'
  [[ $stderr == *'could not set worktree.useRelativePaths in mnt-workspaces/repo'* ]] || { echo "$stderr" >&2; return 1; }
}

@test "a repo that came after the start of the VM gets a warning with the command" {
  both
  "$SCRIPT" up
  git init -q mnt-workspaces/late
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'could not set worktree.useRelativePaths in mnt-workspaces/late'* ]] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"hint: run 'git -C $DEMO/mnt-workspaces/late config worktree.useRelativePaths true'"* ]]
  log_lacks 'podman exec'
  # after a start, the script has set it
  "$SCRIPT" stop
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr != *useRelativePaths* ]]
}

@test "an old volume that cannot be removed is a warning, and the proxy runs" {
  local dir=$XDG_CONFIG_HOME/sbxctr
  mkdir -p "$dir/credentials.enabled"
  printf 'format = 1\n[inject]\nhosts = ["a.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' >"$dir/credentials.enabled/x.toml"
  printf '%s\n' 'sealed for passphrase' '[x]' 'secret = "s"' >"$dir/credentials.age"
  "$SCRIPT" up
  both
  STUB_FAIL=volume:rm run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"warning: cannot remove the volume $SHARED.credentials"* ]] || { echo "$stderr" >&2; return 1; }
  running "$SHARED"
  running demo.agent
}

@test "the start script runs git config, and then the login shell" {
  both 'git_author = "app"' 'git_app_name = "A  B"' 'git_app_email = "me@example.org"'
  "$SCRIPT" up
  local script
  script=$(args demo.agent | grep '^repos=')
  mkdir "$TMP/vm"
  HOME=$TMP/vm GIT_CONFIG_GLOBAL=$TMP/vm/c git config --global user.email old@example.org
  HOME=$TMP/vm GIT_CONFIG_GLOBAL=$TMP/vm/c run bash -c "$script" sbxctr on '' user.name 'A  B' user.email '' <<<'echo "shell:$(shopt -q login_shell && echo login)"'
  [[ $output == *shell:login* ]] || { echo "$output" >&2; return 1; }
  [ "$(cat "$TMP/vm/c")" = $'[user]\n\tname = A  B' ] || { cat "$TMP/vm/c" >&2; return 1; }
}

@test "the credentials get a volume for the user of the VM, and the old one goes" {
  local dir=$XDG_CONFIG_HOME/sbxctr
  mkdir -p "$dir/credentials.enabled"
  printf 'format = 1\nprovision = true\n[env]\nX_TOKEN = "one"\n[inject]\nhosts = ["a.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' >"$dir/credentials.enabled/x.toml"
  printf '#!/bin/sh\n' >"$dir/credentials.enabled/x"
  printf '%s\n' 'sealed for passphrase' '[x]' 'secret = "s"' >"$dir/credentials.age"
  "$SCRIPT" up
  [ -d "$STUB_LOG.ctr/vol.$SHARED.credentials" ]
  both
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'warning: the script of the credential x cannot run in the agent, as a microVM has no exec, and its image no sshd'* ]] || { echo "$stderr" >&2; return 1; }
  log_has "podman volume create .*--opt=o=size=1m,mode=0700,uid=0,gid=0 $SHARED.credentials-vm\$"
  [ ! -e "$STUB_LOG.ctr/vol.$SHARED.credentials" ]
  grep -qx 'a.org X-Api-Key: s' "$STUB_LOG.ctr/vol.$SHARED.credentials-vm/files/credentials"
  has demo.agent --env=X_TOKEN=one
  log_lacks 'podman update'
  "$SCRIPT" down
  [ ! -e "$STUB_LOG.ctr/vol.$SHARED.credentials-vm" ]
}

# --- exec over SSH, when the image has sshd (AD-110) ---

KEYS=sbx-local/.ssh

# An agent image with sshd, and the programs of the host, which macOS does not have all
with_sshd() {
  export STUB_SSHD=1
  local p
  for p in ssh nsenter; do
    printf '#!/bin/sh\n' >"$TMP/stubs/$p"
    chmod +x "$TMP/stubs/$p"
  done
  both
}

@test "up makes a login key for the project, and the agent gets only its public half" {
  with_sshd
  run -0 "$SCRIPT" up
  [[ $output == *"$KEYS/id_ed25519 Created"*'demo.agent Ready for exec, over SSH'* ]] || { echo "$output" >&2; return 1; }
  [ "$(mode "$KEYS") $(mode "$KEYS/id_ed25519")" = '700 600' ]
  ssh-keygen -l -f "$KEYS/id_ed25519" | grep -q 'sbxctr demo (ED25519)'
  has demo.agent "--mount=type=bind,source=$DEMO/$KEYS/id_ed25519.pub,target=/etc/sbxctr/authorized_keys,ro"
  [ "$(args demo.agent | grep -c "$KEYS")" = 1 ]
  # sshd starts from the command of sbxctr, with keys only and without forwarding
  local option
  for option in AuthenticationMethods=publickey PasswordAuthentication=no DisableForwarding=yes UsePAM=no '-f /dev/null'; do
    args demo.agent | grep -q -- "sshd .*$option" || { echo "$option" >&2; return 1; }
  done
  # the key stays, and so does the agent
  cp "$KEYS/id_ed25519" "$TMP/key"
  : >"$STUB_LOG"
  "$SCRIPT" up
  cmp "$KEYS/id_ed25519" "$TMP/key"
  no_change
  # the public half comes from the private one, in the file that a running agent has, and
  # both have modes that ssh and sshd accept
  cp "$KEYS/id_ed25519.pub" "$TMP/pub"
  local file
  file=$(ls -i "$KEYS/id_ed25519.pub")
  : >"$KEYS/id_ed25519.pub"
  chmod 664 "$KEYS"/id_ed25519*
  "$SCRIPT" up
  cmp "$KEYS/id_ed25519" "$TMP/key"
  cmp "$KEYS/id_ed25519.pub" "$TMP/pub"
  [ "$(ls -i "$KEYS/id_ed25519.pub")" = "$file" ]
  [ "$(mode "$KEYS/id_ed25519") $(mode "$KEYS/id_ed25519.pub")" = '600 644' ]
  # a file that is no key is replaced
  : >"$KEYS/id_ed25519"
  "$SCRIPT" up
  ssh-keygen -y -P '' -f "$KEYS/id_ed25519" | cmp - "$KEYS/id_ed25519.pub"
  # start repairs it, too
  "$SCRIPT" stop
  chmod 644 "$KEYS/id_ed25519"
  "$SCRIPT" start
  [ "$(mode "$KEYS/id_ed25519")" = 600 ]
}

# The mode of a file, also on macOS
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

@test "exec runs ssh in the network of the agent, with the words as they are" {
  with_sshd
  "$SCRIPT" up
  : >"$STUB_LOG"
  run -0 "$SCRIPT" exec printf '%s|' "a'b" '' '$HOME;x' 'two  blanks' $'tab\t' 'of=~/x' $'\xff' </dev/null
  [ "$output" = "a'b||\$HOME;x|two  blanks|"$'tab\t|of=~/x|\xff|' ] || { echo "$output" >&2; return 1; }
  run -7 "$SCRIPT" exec sh -c 'exit 7' </dev/null
  # a signal, as podman exec reports it
  run -137 "$SCRIPT" exec sh -c 'kill -9 $$' </dev/null
  [ "$("$SCRIPT" exec cat <<<piped)" = piped ]
  log_lacks 'podman exec'
  log_has 'podman unshare nsenter --net --target 4242 -- ssh -F none -p 2222 '
  # nothing of the user goes to the other side, which the agent controls
  local option
  for option in IdentitiesOnly=yes IdentityAgent=none BatchMode=yes StrictHostKeyChecking=yes HostKeyAlias=demo.agent \
    UpdateHostKeys=no ForwardAgent=no ClearAllForwardings=yes GlobalKnownHostsFile=/dev/null; do
    grep -q -- "unshare .* -o $option .* -T vscode@10.89.0.3 -- cd '/' && { " "$STUB_LOG" || { echo "$option" >&2; return 1; }
  done
  [ "$(cat "$KEYS/known_hosts")" = "demo.agent ssh-ed25519 $(printf 'A%.0s' {1..68})" ]
  # Linux takes no longer argument, and all words are one for ssh
  run -1 --separate-stderr "$SCRIPT" exec echo "$(printf 'x%.0s' {1..70000})" "$(printf 'x%.0s' {1..70000})" </dev/null
  assert_error_hint 'the command is too long for an agent in a microVM: at most 128 KiB with its quotes' \
    'put it into a script in mnt-workspaces/, or pass the data through a pipe'
}

@test "a host key that is none never gets into known_hosts" {
  with_sshd
  "$SCRIPT" up
  cp "$KEYS/known_hosts" "$TMP/known"
  local key
  for key in '' 'x' $'* ssh-ed25519 AAAA\nx' "@cert-authority * ssh-ed25519 $(printf 'A%.0s' {1..68})"; do
    STUB_HOST_KEY=$key run -1 --separate-stderr "$SCRIPT" exec true </dev/null
    [[ $stderr == *'error: the host key of demo.agent is not valid'* ]] || { echo "$stderr" >&2; return 1; }
    cmp "$KEYS/known_hosts" "$TMP/known"
  done
}

@test "without an answer over SSH, up warns, and the agent runs" {
  with_sshd
  STUB_SSH_RC=255 run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"warning: demo.agent does not answer over SSH within 20s, so 'exec' fails"* ]] || { echo "$stderr" >&2; return 1; }
  running demo.agent
}

@test "a missing program stops up before any change, and doctor lists all three" {
  with_sshd
  hide_command nsenter
  run -1 --separate-stderr "$SCRIPT" up
  [[ $stderr == *"error: nsenter not found, which 'exec' needs for an agent in a microVM"* ]] || { echo "$stderr" >&2; return 1; }
  no_change
  run "$SCRIPT" doctor
  [[ $output == *'ssh OK'*'ssh-keygen OK'*'nsenter Skipped optional, not found'* ]] || { echo "$output" >&2; return 1; }
  # without sshd in the image, nothing needs it
  STUB_SSHD='' run -0 "$SCRIPT" up
}

@test "the scripts of credentials run over SSH, in up and in cred provision" {
  local dir=$XDG_CONFIG_HOME/sbxctr
  mkdir -p "$dir/credentials.enabled"
  printf 'format = 1\nprovision = true\n[inject]\nhosts = ["a.org"]\nheader = "X-Api-Key"\nformat = "{secret}"\n' >"$dir/credentials.enabled/x.toml"
  printf '#!/bin/sh\necho run >>"%s/ran"\n' "$TMP" >"$dir/credentials.enabled/x"
  printf '%s\n' 'sealed for passphrase' '[x]' 'secret = "s"' >"$dir/credentials.age"
  with_sshd
  run -0 --separate-stderr "$SCRIPT" up
  [[ $output == *'x Provisioned'* && $stderr != *'cannot run'* ]] || { echo "$output$stderr" >&2; return 1; }
  "$SCRIPT" cred provision
  [ "$(cat "$TMP/ran")" = $'run\nrun' ]
  log_lacks 'podman exec'
}

@test "an image with sshd changes nothing for a container" {
  with_sshd
  write_conf
  "$SCRIPT" up
  args demo.agent | grep -qx infinity
  run ! grep -e authorized_keys -e sshd "$STUB_LOG.ctr/c/demo.agent/args"
  [ ! -e "$KEYS" ]
}
