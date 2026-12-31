#!/usr/bin/env bats
# Tests of the tokens (AD-102; TK in docs/spec-cli.md): [tokens], the definitions
# of the services, config tokens, and the way into the proxy, with stubbed podman
# and age. tests/live/tokens.bats has the real ones
# shellcheck disable=SC2016,SC2030,SC2031,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

SECRET=sk-ant-oat01-SECRET

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  AGE=$XDG_CONFIG_HOME/sbxctr/tokens.age SERVICES=$XDG_CONFIG_HOME/sbxctr/services
  VOLUME=$STUB_LOG.ctr/vol.demo.tokens
  mkdir -p "$SERVICES"
  seal '[claude]' "token = \"$SECRET\""
  write_proj '[tokens]' 'use = ["claude"]'
  cd "$DEMO" || return 1
}

teardown() {
  teardown_fixture
}

# seal <line>...: writes the age file, as the stub of age reads it
seal() { printf '%s\n' 'sealed for passphrase' "$@" >"$AGE"; }

# own <name> <host> [line]...: a definition of the user; the lines come first
own() {
  local name=$1 host=$2
  shift 2
  { [ $# -eq 0 ] || printf '%s\n' "$@"
    printf '[[inject]]\nhost = "%s"\nheader = "Authorization"\nformat = "Bearer {token}"\n' "$host"; } >"$SERVICES/$name.toml"
}

# The number of calls of age that decrypt
asked() { grep -c '^age -d' "$STUB_LOG" || true; }

# refused <text of the error>: config validate shows it, and up, start, and
# proxy-restart end with it before any change
refused() {
  local cmd
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ] || { echo "validate: $status $output" >&2; return 1; }
  [[ $output == *"Error $1"* ]] || { echo "validate: $output" >&2; return 1; }
  for cmd in up start proxy-restart; do
    : >"$STUB_LOG"
    run --separate-stderr "$SCRIPT" "$cmd"
    [ "$status" -eq 1 ] || { echo "$cmd: $status" >&2; return 1; }
    [[ $stderr == *"error: $1"*$'\nhint: '* ]] || { echo "$cmd: $stderr" >&2; return 1; }
    no_change
    [ "$(asked)" = 0 ]
  done
}

# --- up, start, and proxy-restart ---

@test "TK-01 without a service, nothing asks for a token" {
  write_proj
  rm "$AGE"
  "$SCRIPT" up
  [ "$(asked)" = 0 ]
  [ ! -e "$VOLUME" ]
  run ! grep -E 'token-hosts|podman volume create|exec -i' "$STUB_LOG"
  run ! grep TOKEN <<<"$(created_opt agent env)"
}

@test "TK-04 age asks before any change, and the proxy gets the header after it runs, before the agent starts" {
  run -0 --separate-stderr "$SCRIPT" up
  [ "$(cat "$VOLUME/files/tokens")" = "api.anthropic.com Authorization: Bearer $SECRET"$'\nend' ]
  assert_order '^podman volume create ' "^age -d $AGE\$" '^podman create --name=demo.proxy.new ' \
    '^podman start demo.proxy$' '^proxy-health: healthy' '^podman volume import demo.tokens -$' '^podman start demo.agent$'
  output_has_line 'demo.tokens Loaded claude'
  [[ $(cat "$STUB_LOG") != *"$SECRET"* && $output$stderr != *"$SECRET"* ]]
}

@test "TK-05 the proxy alone mounts the volume, and the agent has only the dummy" {
  "$SCRIPT" up
  [ "$(created_opt proxy mount | grep volume)" = type=volume,source=demo.tokens,target=/run/tokens,ro ]
  created_opt proxy mount | grep -qx "type=bind,source=$DEMO/sbx-local/token-hosts,target=/config/token-hosts,ro"
  [ "$(grep -v '^#' sbx-local/token-hosts)" = api.anthropic.com ]
  [ "$(created_opt agent mount | grep -c volume)" = 0 ]
  created_opt agent env | grep -qx CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-sbxctr-dummy
  grep -q -- '--opt=type=tmpfs --opt=device=tmpfs --opt=o=size=1m,mode=0700,uid=13,gid=13 ' "$VOLUME/args"
}

@test "TK-06 a second up asks nothing; a changed file or definition is sent without a new proxy" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  "$SCRIPT" up
  [ "$(asked)" = 0 ]
  no_change
  seal '[claude]' 'token = "other"'
  "$SCRIPT" up
  [ "$(asked)" = 1 ]
  no_change
  [[ $(cat "$VOLUME/files/tokens") == *'Bearer other'* ]]
  own claude api.anthropic.com 'env = { CLAUDE_CODE_OAUTH_TOKEN = "sk-ant-oat01-sbxctr-dummy" }'
  sed -i.bak 's/Bearer {token}/Token {token}/' "$SERVICES/claude.toml"
  "$SCRIPT" up
  no_change
  [[ $(cat "$VOLUME/files/tokens") == *'Authorization: Token other'* ]]
}

@test "TK-07 start and proxy-restart send the tokens again, and down removes the volume" {
  "$SCRIPT" up
  "$SCRIPT" stop
  [ ! -e "$VOLUME/files/tokens" ]
  "$SCRIPT" start
  [ "$(asked)" = 2 ]
  grep -q "$SECRET" "$VOLUME/files/tokens"
  "$SCRIPT" proxy-restart
  [ "$(asked)" = 3 ]
  grep -q "$SECRET" "$VOLUME/files/tokens"
  run -0 "$SCRIPT" down
  output_has_line 'demo.tokens Removed volume'
  [ ! -e "$VOLUME" ]
}

@test "TK-08 a failure of age stops up before the agent, and nothing is sent" {
  STUB_AGE_FAIL=1 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *'incorrect passphrase'*"error: cannot decrypt $AGE"*'hint: '* ]]
  no_change
  run -0 "$SCRIPT" up
  # a running agent keeps its tokens, also when the proxy would become new
  local before cmd
  before=$(cat "$VOLUME/files/tokens")
  own mine a.example.org
  write_proj '[tokens]' 'use = ["claude", "mine"]'
  for cmd in up proxy-restart; do
    : >"$STUB_LOG"
    run -1 --separate-stderr "$SCRIPT" "$cmd"
    [[ $stderr == *"error: there is no token for mine in $AGE"* ]]
    STUB_AGE_FAIL=1 run -1 "$SCRIPT" "$cmd"
    no_change
    [ "$(cat "$VOLUME/files/tokens")" = "$before" ]
  done
}

@test "TK-08 tokens that do not arrive are an error, as Podman reports none" {
  "$SCRIPT" up
  "$SCRIPT" stop
  # the stub loses them, as Podman does while the proxy does not run
  sed -i.bak 's/^  start)$/  start) [[ $last != *.proxy ]] || exit 0/' "$TMP/stubs/podman"
  run --separate-stderr "$SCRIPT" start
  [ "$status" -eq 1 ]
  [[ $stderr == *'error: the proxy did not get the tokens'* ]]
}

@test "TK-09 an age file without a usable token is an error that shows nothing of it" {
  local row
  for row in "[other]|token = \"$SECRET\"|there is no token for claude in $AGE" \
    "[claude]|token = \"$SECRET x\"|the token for claude is not valid in $AGE" \
    "[claude]|token = $SECRET|line 2 of the decrypted $AGE is not valid" \
    "claude = \"$SECRET\"||line 1 of the decrypted $AGE is not valid"; do
    seal "${row%%|*}" "$(cut -d'|' -f2 <<<"$row")"
    run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    [[ $stderr == *"error: ${row##*|}"* && $output$stderr != *SECRET* ]] || { echo "$stderr" >&2; return 1; }
  done
  log_lacks 'podman volume import'
}

@test "TK-05 a volume of another kind is refused, as it could keep the tokens on the disk" {
  local filter
  for filter in '.[0].Options = {}' '.[0].Labels = {}' '.[0].Options.o = "size=1m"'; do
    STUB_VOLUME=$filter run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    [[ $stderr == *'error: the volume demo.tokens is not one of the sandbox: '* ]]
  done
  log_lacks 'podman create'
}

@test "TK-10 an image or a squid_file without the token rules is refused before any change" {
  STUB_OLD_IMAGE=1 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *'error: the proxy image has no rules for tokens; the proxy is not changed'*"update --images"* ]]
  no_change
  printf 'http_access deny all\n' >my.conf
  write_proj '[proxy]' 'squid_file = "my.conf"' '[tokens]' 'use = ["claude"]'
  STUB_OLD_IMAGE=1 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: squid_file $DEMO/my.conf does not read /config/token-hosts"* ]]
  no_change
}

# --- the tool of a service ---

@test "TK-11 the tool of claude goes through a pipe into the agent, after each up" {
  "$SCRIPT" up
  cmp "$STUB_LOG.tool" "$BATS_TEST_DIRNAME/../src/services/claude"
  assert_order '^podman start demo.agent$' '^podman exec -i demo.agent sh -c '
}

@test "TK-11 a tool that fails is only a warning, without its control characters" {
  STUB_TOOL_ERR=$'first\nno \e[31mjq' run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'warning: the tool of the service claude failed in the agent: no ?[31mjq'* ]]
}

@test "TK-11 the tool of claude sets one key, and keeps all others" {
  local tool=$BATS_TEST_DIRNAME/../src/services/claude file=$HOME/.claude.json
  sh "$tool"
  [ "$(jq -c . "$file")" = '{"hasCompletedOnboarding":true}' ]
  printf '%s\n' '{"a": {"b": "\\n"}, "hasCompletedOnboarding": false}' >"$file"
  sh "$tool"
  [ "$(jq -c . "$file")" = '{"a":{"b":"\\n"},"hasCompletedOnboarding":true}' ]
  # a file that is not JSON stays
  echo '{broken' >"$file"
  run ! sh "$tool"
  [ "$(cat "$file")" = '{broken' ]
}

@test "TK-11 an own tool must exist, and must not be executable on the host" {
  own mine a.example.org 'tool = true'
  write_proj '[tokens]' 'use = ["mine"]'
  refused "the tool $SERVICES/mine is not a file"
  echo '#!/bin/sh' >"$SERVICES/mine"
  chmod +x "$SERVICES/mine"
  refused "the tool $SERVICES/mine is executable, but it must run in the agent only"
  chmod -x "$SERVICES/mine"
  seal '[mine]' 'token = "t"'
  run -0 "$SCRIPT" up
  cmp "$STUB_LOG.tool" "$SERVICES/mine"
}

# --- settings and definitions ---

@test "TK-02 the settings are checked before any change" {
  write_proj '[tokens]' 'use = ["nobody"]'
  refused "unknown service 'nobody'"
  write_proj '[tokens]' 'use = ["../x"]'
  refused "unknown service '../x'"
  write_proj '[tokens]' 'use = ["claude"]' 'identity = "none.txt"'
  refused "[tokens] identity $DEMO/none.txt is not a file"
  write_proj '[tokens]' 'use = ["claude"]' 'file = "mnt-home/t.age"'
  refused "[tokens] file $DEMO/mnt-home/t.age is in a folder of the agent"
  write_proj '[tokens]' 'use = ["claude"]'
  rm "$AGE"
  refused "[tokens] file $AGE is missing"
}

@test "TK-02 a wrong value of use stops up" {
  write_proj '[tokens]' 'use = "claude"'
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: use for [tokens] in $PROJFILE cannot be used"* ]]
  no_change
}

@test "TK-02 without age, up stops, and doctor reports it" {
  # a PATH with all tools but age
  local dir=$TMP/path tool
  mkdir "$dir"
  for tool in $(tr ':' '\n' <<<"$PATH" | xargs -I{} find {} -maxdepth 1 -mindepth 1 2>/dev/null); do
    [[ ${tool##*/} == age || -e $dir/${tool##*/} ]] || ln -s "$tool" "$dir/"
  done
  ln -sf "$TMP/stubs/_stublib.bash" "$dir/"
  PATH=$dir run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *'error: age not found'* ]]
  no_change
  PATH=$dir run --separate-stderr "$SCRIPT" doctor
  [[ $output == *'age Missing'* ]]
}

@test "TK-01 the project wins over the user file, and an empty list switches all off" {
  mkdir -p "${CONF%/*}"
  printf '[tokens]\nuse = ["claude"]\n' >"$CONF"
  write_proj
  "$SCRIPT" up
  [ "$(asked)" = 1 ]
  write_proj '[tokens]' 'use = []'
  "$SCRIPT" up
  [ "$(asked)" = 1 ]
  [ "$(created_opt proxy mount | grep -c token)" = 0 ]
}

@test "TK-03 an own definition wins, and two services together must fit" {
  own claude claude.example.org
  own other claude.example.org
  own path b.example.org 'env = { HTTPS_PROXY = "x" }'
  "$SCRIPT" up
  grep -q '^claude.example.org Authorization: ' "$VOLUME/files/tokens"
  write_proj '[tokens]' 'use = ["claude", "other"]'
  refused 'the services claude and other both name claude.example.org'
  write_proj '[tokens]' 'use = ["path"]'
  refused 'the service path sets the variable HTTPS_PROXY of sbxctr'
  own claude .example.org
  write_proj '[tokens]' 'use = ["claude"]'
  refused "$SERVICES/claude.toml: host '.example.org' has a leading dot"
}

@test "TK-02 a definition or a tool that the agent can write is refused, also behind a link" {
  own mine a.example.org 'tool = true'
  write_proj '[tokens]' 'use = ["mine"]'
  echo '#!/bin/sh' >mnt-home/tool
  ln -s "$DEMO/mnt-home/tool" "$SERVICES/mine"
  refused "$SERVICES/mine is writable by the agent"
  # the agent makes a link to a file of the host
  ln -sf "$AGE" mnt-home/tool
  refused "$SERVICES/mine is writable by the agent"
  mv "$SERVICES/mine.toml" mnt-home/
  ln -s "$DEMO/mnt-home/mine.toml" "$SERVICES/mine.toml"
  refused "$SERVICES/mine.toml is writable by the agent"
}

@test "TK-02 a relative path of a variable starts where the command was called" {
  SBXCTR_TOKENS_FILE=mnt-home/t.age run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: [tokens] file $DEMO/mnt-home/t.age is in a folder of the agent"* ]]
  mkdir sub
  cd sub
  SBXCTR_TOKENS_FILE=t.age "$SCRIPT" config tokens claude <<<new
  [ -e "$DEMO/sub/t.age" ]
  SBXCTR_TOKENS_FILE=t.age "$SCRIPT" up
  grep -q 'Bearer new' "$VOLUME/files/tokens"
}

@test "TK-07 start refuses containers that were made for other services, before age asks" {
  write_proj
  "$SCRIPT" up
  "$SCRIPT" stop
  write_proj '[tokens]' 'use = ["claude"]'
  : >"$STUB_LOG"
  run --separate-stderr "$SCRIPT" start
  [ "$status" -eq 1 ]
  assert_error_hint 'container demo.proxy was made for other services of [tokens]' "run 'sbxctr.sh up'"
  no_change
  [ "$(asked)" = 0 ]
  "$SCRIPT" up
  "$SCRIPT" stop
  "$SCRIPT" start
}

# --- config tokens ---

@test "TK-12 config tokens writes the age file, which only you can read" {
  rm "$AGE"
  (umask 000; "$SCRIPT" config tokens claude <<<"$SECRET") >"$TMP/out" 2>&1
  [ "$(cat "$AGE")" = $'sealed for passphrase\n[claude]\ntoken = "'"$SECRET"'"' ]
  [ "$(stat -c %a "$AGE" 2>/dev/null || stat -f %Lp "$AGE")" = 600 ]
  grep -qx "$AGE Created claude" "$TMP/out"
  grep -q "hint: run 'sbxctr.sh up' to give it to the proxy" "$TMP/out"
  run ! grep -q "$SECRET" "$TMP/out" "$STUB_LOG"
  [ "$(ls -A "$XDG_CONFIG_HOME/sbxctr")" = $'services\ntokens.age' ]
  "$SCRIPT" up
}

@test "TK-12 config tokens keeps the other services, and says how to use a new one" {
  own mine a.example.org
  seal '# mine' '[claude]' 'token = "a"' '' '[old]' 'user = "u"' 'token = "b"'
  run -0 --separate-stderr "$SCRIPT" config tokens mine <<<new
  [ "$(tail -n +2 "$AGE")" = $'# mine\n[claude]\ntoken = "a"\n\n[old]\nuser = "u"\ntoken = "b"\n\n[mine]\ntoken = "new"' ]
  [[ $output$stderr == *"$AGE Updated mine"*"$SERVICES/mine.toml"*'add use = ["mine"] under [tokens]'* ]]
  run -0 "$SCRIPT" config tokens claude <<<again
  [ "$(sed -n 4p "$AGE")" = 'token = "again"' ]
}

@test "TK-12 config tokens encrypts for the key of identity" {
  echo KEY >"$TMP/key"
  write_proj '[tokens]' 'use = ["claude"]' "identity = \"$TMP/key\""
  rm "$AGE"
  "$SCRIPT" config tokens claude <<<"$SECRET"
  [ "$(head -n 1 "$AGE")" = 'sealed for KEY' ]
  grep -qx "age -e -i $TMP/key" "$STUB_LOG"
  "$SCRIPT" up
  grep -q "$SECRET" "$VOLUME/files/tokens"
}

@test "TK-13 a service with {basic} needs a user, which the definition can give" {
  own git git.example.org
  sed -i.bak 's/Bearer {token}/Basic {basic}/' "$SERVICES/git.toml"
  write_proj '[tokens]' 'use = ["git"]'
  run -1 --separate-stderr "$SCRIPT" config tokens git <<<$'tok\n'
  [[ $stderr == *'git needs a user'* ]]
  "$SCRIPT" config tokens git <<<$'tok\nme'
  "$SCRIPT" up
  grep -qx "git.example.org Authorization: Basic $(printf me:tok | base64)" "$VOLUME/files/tokens"
  sed -i.bak '1i user = "def"' "$SERVICES/git.toml"
  "$SCRIPT" config tokens git <<<$'tok\n'
  "$SCRIPT" up
  grep -qx "git.example.org Authorization: Basic $(printf def:tok | base64)" "$VOLUME/files/tokens"
}

@test "TK-12 a failure of config tokens keeps the old file" {
  local before
  before=$(cat "$AGE")
  STUB_AGE_FAIL=1 run -1 "$SCRIPT" config tokens claude <<<new
  run -1 --separate-stderr "$SCRIPT" config tokens claude <<<'two words'
  [[ $stderr == *'error: this is not a token'* && $stderr != *'two words'* ]]
  run -1 "$SCRIPT" config tokens claude </dev/null
  run -1 "$SCRIPT" config tokens nobody <<<new
  [ "$(cat "$AGE")" = "$before" ]
  run -2 "$SCRIPT" config tokens
  run -2 "$SCRIPT" config tokens claude "$SECRET"
  [[ $output == *'unexpected argument after the service'* && $output != *SECRET* ]]
}

@test "TK-14 on a terminal, the token is not shown, and Ctrl-C leaves a usable terminal" {
  local py=$TMP/term.py
  cat >"$py" <<'PY'
import fcntl, os, pty, select, signal, subprocess, sys, termios, time
hang, keys = sys.argv[1], sys.argv[2].encode().decode("unicode_escape").encode()
main, term = pty.openpty()
def own_terminal():
    os.setsid()
    # a job in the background, as in CI, ignores INT, and its children too
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)
env = dict(os.environ, **({"STUB_AGE_HANG": "1"} if hang == "hang" else {}))
p = subprocess.Popen([os.environ["SCRIPT"], "config", "tokens", "claude"],
                     stdin=term, stdout=term, stderr=term, env=env, preexec_fn=own_terminal)
out, want, end = b"", b"passphrase:" if hang == "hang" else b"not shown", time.time() + 20
while p.poll() is None and time.time() < end:
    if select.select([main], [], [], 0.1)[0]:
        out += os.read(main, 4096)
    if want and want in out:
        time.sleep(0.3)
        os.write(main, keys)
        want = b""
while select.select([main], [], [], 0.2)[0]:
    out += os.read(main, 4096)
echo = bool(termios.tcgetattr(term)[3] & termios.ECHO)
print(out.decode(errors="replace").replace("\r", ""))
print("exit", p.poll(), "echo", echo)
PY
  run -0 python3 -I "$py" go "$SECRET\\n"
  [[ $output == *'Updated'*'exit 0 echo True' && $output != *SECRET* ]]
  grep -q "$SECRET" "$AGE"
  run -0 python3 -I "$py" go "SECRET\\nSECOND\\n"
  [[ $output == *'the input has more than one line'*'exit 1 echo True' && $output != *SECOND* ]]
  # longer than a line of the terminal can be, with a correction
  local long
  long=$(printf 'a%.0s' {1..6000})
  run -0 python3 -I "$py" go "${long}x\\x7f\\n"
  [[ $output == *'exit 0 echo True' ]]
  grep -qx "token = \"$long\"" "$AGE"
  run -0 python3 -I "$py" go '\x03'
  [[ $output == *'exit 130 echo True' ]]
  run -0 python3 -I "$py" hang '\x03'
  [[ $output == *'exit 130 echo True' ]]
}
