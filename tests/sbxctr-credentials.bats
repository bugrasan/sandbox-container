#!/usr/bin/env bats
# Tests of the credentials (AD-102; TK in docs/spec-cli.md): the credential files,
# the commands of cred, and the way into the proxy, with stubbed podman and age.
# tests/live/credentials.bats has the real ones
# shellcheck disable=SC2016,SC2030,SC2031,SC2153,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

SECRET=sk-ant-oat01-SECRET
SHIPPED=$BATS_TEST_DIRNAME/../credentials

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  USERDIR=$XDG_CONFIG_HOME/sbxctr
  # a project with its own proxy has its own credentials (AD-103); those of the
  # shared proxy are in sbxctr-shared.bats
  AGE=$LOCAL/credentials.age AVAILABLE=$USERDIR/credentials.available ENABLED=$LOCAL/credentials
  VOLUME=$STUB_LOG.ctr/vol.demo.proxy.credentials AGENT_ENV=$STUB_LOG.ctr/c/demo.agent/env
  mkdir -p "$AVAILABLE" "$ENABLED"
  cp "$SHIPPED"/claude{,.toml} "$AVAILABLE/"
  chmod a-x "$AVAILABLE/claude"
  enable claude
  seal '[claude]' "secret = \"$SECRET\""
  cd "$DEMO" || return 1
}

teardown() {
  teardown_fixture
}

# seal <line>...: writes the age file, as the stub of age reads it
seal() { printf '%s\n' 'sealed for passphrase' "$@" >"$AGE"; }

# own <name> <host> [line]...: a credential file; the lines come first
own() {
  local name=$1 host=$2
  shift 2
  { printf '%s\n' 'format = 1' "$@"
    printf '[inject]\nhosts = ["%s"]\nheader = "Authorization"\nformat = "Bearer {secret}"\n' "$host"; } >"$AVAILABLE/$name.toml"
}

enable() { ln -sf "$AVAILABLE/$1.toml" "$ENABLED/"; }
disable() { rm "$ENABLED/$1.toml"; }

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

@test "TK-01 without an enabled credential, nothing asks for a secret" {
  disable claude
  rm "$AGE"
  "$SCRIPT" up
  [ "$(asked)" = 0 ]
  [ ! -e "$VOLUME" ]
  run ! grep -E 'credential-hosts|podman volume create|podman update|exec -i' "$STUB_LOG"
  # also without the folder
  rmdir "$ENABLED"
  "$SCRIPT" up
}

@test "TK-04 age asks before any change, and the proxy gets the header after it runs, before the agent starts" {
  run -0 --separate-stderr "$SCRIPT" up
  [ "$(cat "$VOLUME/files/credentials")" = "api.anthropic.com Authorization: Bearer $SECRET"$'\nend' ]
  assert_order "^age -d $AGE\$" '^podman volume create ' '^podman create --name=demo.proxy.new ' \
    '^podman start demo.proxy$' '^proxy-health: healthy' '^podman volume import demo.proxy.credentials -$' \
    '^podman start demo.agent$'
  output_has_line 'demo.proxy.credentials Loaded claude'
  [[ $(cat "$STUB_LOG") != *"$SECRET"* && $output$stderr != *"$SECRET"* ]]
}

@test "TK-05 the proxy alone mounts the volume, and the agent has only the dummy" {
  "$SCRIPT" up
  [ "$(created_opt proxy mount | grep volume)" = type=volume,source=demo.proxy.credentials,target=/run/credentials,ro ]
  created_opt proxy mount | grep -qx "type=bind,source=$DEMO/sbx-local/credential-hosts,target=/config/credential-hosts,ro"
  [ "$(grep -v '^#' sbx-local/credential-hosts)" = api.anthropic.com ]
  [ "$(created_opt agent mount | grep -c volume)" = 0 ]
  grep -qx CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-sbxctr-dummy "$AGENT_ENV"
  grep -q -- '--opt=type=tmpfs --opt=device=tmpfs --opt=o=size=1m,mode=0700,uid=13,gid=13 ' "$VOLUME/args"
}

@test "TK-06 a second up asks nothing; a changed secret or header is sent without a new proxy" {
  "$SCRIPT" up
  : >"$STUB_LOG"
  "$SCRIPT" up
  [ "$(asked)" = 0 ]
  no_change
  log_lacks 'podman update'
  seal '[claude]' 'secret = "other"'
  "$SCRIPT" up
  [ "$(asked)" = 1 ]
  no_change
  [[ $(cat "$VOLUME/files/credentials") == *'Bearer other'* ]]
  sed -i.bak 's/Bearer {secret}/Token {secret}/' "$AVAILABLE/claude.toml"
  "$SCRIPT" up
  no_change
  [[ $(cat "$VOLUME/files/credentials") == *'Authorization: Token other'* ]]
}

@test "TK-07 start and proxy-restart send the credentials again, and down removes the volume" {
  "$SCRIPT" up
  "$SCRIPT" stop
  [ ! -e "$VOLUME/files/credentials" ]
  "$SCRIPT" start
  [ "$(asked)" = 2 ]
  grep -q "$SECRET" "$VOLUME/files/credentials"
  "$SCRIPT" proxy-restart
  [ "$(asked)" = 3 ]
  grep -q "$SECRET" "$VOLUME/files/credentials"
  run -0 "$SCRIPT" down
  output_has_line 'demo.proxy.credentials Removed volume'
  [ ! -e "$VOLUME" ]
}

@test "TK-07 start refuses a proxy that was made for other hosts, before age asks" {
  disable claude
  "$SCRIPT" up
  "$SCRIPT" stop
  enable claude
  : >"$STUB_LOG"
  run --separate-stderr "$SCRIPT" start
  [ "$status" -eq 1 ]
  assert_error_hint 'container demo.proxy was made for other enabled credentials' "run 'sbxctr up'"
  no_change
  [ "$(asked)" = 0 ]
  "$SCRIPT" up
  "$SCRIPT" stop
  "$SCRIPT" start
}

@test "TK-08 a failure of age, or a missing secret, changes nothing" {
  STUB_AGE_FAIL=1 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *'incorrect passphrase'*"error: cannot decrypt $AGE"*'hint: '* ]]
  no_change
  run -0 "$SCRIPT" up
  # a running agent keeps its credentials, also when the proxy would become new
  local before cmd
  before=$(cat "$VOLUME/files/credentials")
  own mine a.example.org
  enable mine
  for cmd in up proxy-restart; do
    : >"$STUB_LOG"
    run -1 --separate-stderr "$SCRIPT" "$cmd"
    [[ $stderr == *"error: there is no credential for mine in $AGE"*"run 'sbxctr cred set mine', or 'sbxctr cred disable mine'"* ]]
    STUB_AGE_FAIL=1 run -1 "$SCRIPT" "$cmd"
    no_change
    [ "$(cat "$VOLUME/files/credentials")" = "$before" ]
  done
}

@test "TK-08 credentials that do not arrive are an error, as Podman reports none" {
  "$SCRIPT" up
  "$SCRIPT" stop
  # the stub loses them, as Podman does while the proxy does not run
  sed -i.bak 's/^  start)$/  start) [[ $last != *.proxy ]] || exit 0/' "$TMP/stubs/podman"
  run --separate-stderr "$SCRIPT" start
  [ "$status" -eq 1 ]
  [[ $stderr == *'error: the proxy did not get the credentials'* ]]
}

@test "TK-09 an age file without a usable secret is an error that shows nothing of it" {
  local row
  for row in "[other]|secret = \"$SECRET\"|there is no credential for claude in $AGE" \
    "[claude]|secret = \" $SECRET\"|the secret of claude is not valid in $AGE" \
    "[claude]|secret = $SECRET|line 2 of the decrypted $AGE is not valid" \
    "claude = \"$SECRET\"||line 1 of the decrypted $AGE is not valid"; do
    seal "${row%%|*}" "$(cut -d'|' -f2 <<<"$row")"
    run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    [[ $stderr == *"error: ${row##*|}"* && $output$stderr != *SECRET* ]] || { echo "$stderr" >&2; return 1; }
  done
  log_lacks 'podman volume import'
}

@test "TK-05 a volume of another kind is refused, as it could keep the secrets on the disk" {
  local filter
  for filter in '.[0].Options = {}' '.[0].Labels = {}' '.[0].Options.o = "size=1m"'; do
    STUB_VOLUME=$filter run --separate-stderr "$SCRIPT" up
    [ "$status" -eq 1 ]
    [[ $stderr == *'error: the volume demo.proxy.credentials is not one of the sandbox: '* ]]
  done
  log_lacks 'podman create'
}

@test "TK-10 an image or a squid_file without the credential rules is refused before any change" {
  STUB_OLD_IMAGE=1 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *'error: the proxy image has no rules for credentials; the proxy is not changed'*"update"* ]]
  no_change
  printf 'http_access deny all\n' >my.conf
  write_proj '[proxy]' 'squid_file = "my.conf"'
  STUB_OLD_IMAGE=1 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: squid_file $DEMO/my.conf does not read /config/credential-hosts"* ]]
  no_change
}

# --- the agent: variables and scripts ---

@test "TK-11 variables come first, then the script, after each up and start" {
  "$SCRIPT" up
  cmp "$STUB_LOG.script" "$AVAILABLE/claude"
  assert_order '^podman start demo.agent$' '^podman update --env=CLAUDE_CODE_OAUTH_TOKEN=' '^podman exec -i demo.agent sh -c '
  "$SCRIPT" stop
  rm "$STUB_LOG.script"
  "$SCRIPT" start
  [ -e "$STUB_LOG.script" ]
}

@test "TK-11 enable and disable change the variables, and the agent stays the same container" {
  own mine a.example.org '[env]' 'MINE_A = "a b"' 'MINE_B = "2"'
  seal '[claude]' 'secret = "a"' '[mine]' 'secret = "b"'
  "$SCRIPT" up
  enable mine
  "$SCRIPT" up
  : >"$STUB_LOG"
  [ "$(grep -v ^SBXCTR "$AGENT_ENV" | sort)" = $'CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-sbxctr-dummy\nMINE_A=a b\nMINE_B=2' ]
  disable mine
  "$SCRIPT" up
  [ "$(grep -v ^SBXCTR "$AGENT_ENV")" = CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-sbxctr-dummy ]
  disable claude
  "$SCRIPT" up
  [ ! -s "$AGENT_ENV" ]
  log_lacks 'podman create --name=demo.agent'
  log_lacks 'podman stop demo.agent'
}

@test "TK-11 a script that fails is only a warning, without its control characters" {
  STUB_SCRIPT_ERR=$'first\nno \e[31mjq' run -0 --separate-stderr "$SCRIPT" up
  [[ $stderr == *'warning: the script of the credential claude failed in the agent: no ?[31mjq'* ]]
}

@test "TK-11 a script that does not end is only a warning, as the agent can hold it up" {
  export STUB_SCRIPT_HANG=1 SBXCTR_TEST_SCRIPT_TIME=1
  local start=$SECONDS
  run -0 --separate-stderr "$SCRIPT" up
  [ $((SECONDS - start)) -lt 20 ]
  [[ $stderr == *'warning: the script of the credential claude did not end in the agent within 1s'* ]]
  run -0 --separate-stderr "$SCRIPT" cred provision
}

@test "TK-11 the script for claude sets one key, and keeps all others" {
  local script=$AVAILABLE/claude file=$HOME/.claude.json
  sh "$script"
  [ "$(jq -c . "$file")" = '{"hasCompletedOnboarding":true}' ]
  printf '%s\n' '{"a": {"b": "\\n"}, "hasCompletedOnboarding": false}' >"$file"
  sh "$script"
  [ "$(jq -c . "$file")" = '{"a":{"b":"\\n"},"hasCompletedOnboarding":true}' ]
  # a file that is not JSON stays
  echo '{broken' >"$file"
  run ! sh "$script"
  [ "$(cat "$file")" = '{broken' ]
}

@test "TK-11 the script for the API key approves the dummy, and keeps all other settings" {
  local script=$SHIPPED/claude-api-key file=$HOME/.claude.json
  export ANTHROPIC_API_KEY=sk-ant-api03-sbxctr-dummy
  sh "$script"
  [ "$(jq -cS . "$file")" = '{"customApiKeyResponses":{"approved":["t-api03-sbxctr-dummy"],"rejected":[]},"hasCompletedOnboarding":true}' ]
  # a second run writes nothing
  chmod a-w "$file"
  sh "$script"
  chmod u+w "$file"
  # the user said no before, and has another key
  echo '{"a": 1, "customApiKeyResponses": {"approved": ["mine"], "rejected": ["t-api03-sbxctr-dummy", "x"]}}' >"$file"
  sh "$script"
  [ "$(jq -cS . "$file")" = '{"a":1,"customApiKeyResponses":{"approved":["mine","t-api03-sbxctr-dummy"],"rejected":["x"]},"hasCompletedOnboarding":true}' ]
  echo '{broken' >"$file"
  run ! sh "$script"
  [ "$(cat "$file")" = '{broken' ]
}

@test "TK-11 a script must exist, and must not be executable on the host" {
  disable claude
  own mine a.example.org 'provision = true'
  enable mine
  refused "the script $AVAILABLE/mine is not a file"
  echo '#!/bin/sh' >"$AVAILABLE/mine"
  chmod +x "$AVAILABLE/mine"
  refused "the script $AVAILABLE/mine is executable, but it must run in the agent only"
}

@test "TK-11 cred provision sets the variables and runs one script or all, in a running agent" {
  run -1 --separate-stderr "$SCRIPT" cred provision
  [[ $stderr == *'error: container demo.agent does not run'*"run 'sbxctr up'"* ]]
  own mine a.example.org 'provision = true'
  echo 'echo mine' >"$AVAILABLE/mine"
  enable mine
  seal '[claude]' 'secret = "a"' '[mine]' 'secret = "b"'
  "$SCRIPT" up
  : >"$STUB_LOG"
  rm "$AGENT_ENV"
  run -0 "$SCRIPT" cred provision claude
  output_has_line 'claude Provisioned'
  cmp "$STUB_LOG.script" "$AVAILABLE/claude"
  grep -q ^CLAUDE_CODE_OAUTH_TOKEN= "$AGENT_ENV"
  run -0 "$SCRIPT" cred provision
  [ "$(grep -c Provisioned <<<"$output")" = 2 ]
  no_change
  [ "$(asked)" = 0 ]
  disable mine
  run -1 --separate-stderr "$SCRIPT" cred provision mine
  [[ $stderr == *'error: the credential mine is not enabled'* ]]
}

# --- settings and credential files ---

@test "TK-02 the settings are checked before any change" {
  write_proj '[proxy.credentials]' 'age_identity = "none.txt"'
  refused "age_identity $DEMO/none.txt is not a file"
  write_proj '[proxy.credentials]' 'age_file = "mnt-home/t.age"'
  refused "age_file $DEMO/mnt-home/t.age is in a folder of the agent"
  write_proj '[proxy.credentials]' 'folder = "none"'
  refused "folder $DEMO/none for [proxy.credentials] is missing"
  write_proj
  rm "$AGE"
  refused "there is no credential for claude: $AGE is missing"
}

@test "TK-02 a project can name its own folder and age file" {
  mkdir own
  cp "$AVAILABLE"/claude* own/
  sed -i.bak 's/api.anthropic.com/a.example.org/' own/claude.toml
  mv "$AGE" own/my.age
  write_proj '[proxy]' 'credentials = { folder = "own", age_file = "own/my.age" }'
  "$SCRIPT" up
  grep -q '^a.example.org Authorization: ' "$VOLUME/files/credentials"
  run -0 "$SCRIPT" config show
  grep -Eq "^proxy\.credentials\.folder +$DEMO/own +project$" <<<"$output"
}

@test "TK-02 a wrong value of a key stops up" {
  write_proj '[proxy.credentials]' 'folder = ["a"]'
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: folder for [proxy.credentials] in $PROJFILE cannot be used"* ]]
  write_proj '[proxy]' 'age_file = "x"'
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"'age_file' is not a key of [proxy]"*'move it to [proxy.credentials]'* ]]
  no_change
}

@test "TK-02 a relative path of a variable starts where the command was called" {
  SBXCTR_CREDENTIALS_AGE_FILE=mnt-home/t.age run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: age_file $DEMO/mnt-home/t.age is in a folder of the agent"* ]]
  mkdir sub
  cd sub
  SBXCTR_CREDENTIALS_AGE_FILE=t.age "$SCRIPT" cred set claude <<<new
  [ -e "$DEMO/sub/t.age" ]
  SBXCTR_CREDENTIALS_AGE_FILE=t.age "$SCRIPT" up
  grep -q 'Bearer new' "$VOLUME/files/credentials"
}

@test "TK-02 without age, up stops, and doctor reports it" {
  hide_command age
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *'error: age not found'* ]]
  no_change
  run --separate-stderr "$SCRIPT" doctor
  [[ $output == *'age Missing'* ]]
  disable claude
  run --separate-stderr "$SCRIPT" doctor
  [[ $output == *'age Skipped'* ]]
  # a file without a login needs no age
  ship npm-no-cred
  run -0 --separate-stderr "$SCRIPT" up
  run --separate-stderr "$SCRIPT" doctor
  [[ $output == *'age Skipped'* ]]
}

@test "TK-02 a credential file or a script that the agent can write is refused, also behind a link" {
  disable claude
  own mine a.example.org 'provision = true'
  enable mine
  echo '#!/bin/sh' >mnt-home/script
  ln -s "$DEMO/mnt-home/script" "$AVAILABLE/mine"
  refused "$AVAILABLE/mine is writable by the agent"
  # the agent makes a link to a file of the host
  ln -sf "$AGE" mnt-home/script
  refused "$AVAILABLE/mine is writable by the agent"
  mv "$AVAILABLE/mine.toml" mnt-home/
  ln -s "$DEMO/mnt-home/mine.toml" "$AVAILABLE/mine.toml"
  refused "$ENABLED/mine.toml is writable by the agent"
}

@test "TK-03 wrong files, a newer format, and a dead link are named" {
  own claude .example.org
  refused "$ENABLED/claude.toml: host '.example.org' has a leading dot"
  printf 'format = 2\nnew = true\n' >"$AVAILABLE/claude.toml"
  refused "$ENABLED/claude.toml: format 2 is newer than this program"
  rm "$AVAILABLE/claude.toml"
  refused "$ENABLED/claude.toml is a link that leads to nothing"
  # other files do not count
  disable claude
  touch "$ENABLED/README" "$ENABLED/claude.toml.bak" "$ENABLED/.x.toml"
  "$SCRIPT" up
}

@test "TK-03 two enabled files with one host, and a variable of sbxctr, are refused" {
  own other api.anthropic.com
  enable other
  refused 'the credentials claude and other both name api.anthropic.com'
  own other b.example.org '[env]' 'HTTPS_PROXY = "x"'
  refused 'the credential other sets the variable HTTPS_PROXY of sbxctr'
}

# --- the files of credentials/ ---

# ship <name>...: enables files of the repository
ship() {
  local n
  for n in "$@"; do
    cp "$SHIPPED/$n.toml" "$AVAILABLE/"
    [ ! -f "$SHIPPED/$n" ] || cp "$SHIPPED/$n" "$AVAILABLE/"
    enable "$n"
  done
}

@test "AD-104 git and gh get logins of their own, and the agent has only the dummy for gh" {
  disable claude
  ship github-git github-api
  seal '[github-git]' 'secret = "git-SECRET"' '[github-api]' 'secret = "api-SECRET"'
  "$SCRIPT" up
  [ "$(sort "$VOLUME/files/credentials")" = "$(printf '%s\n' \
    'api.github.com Authorization: Bearer api-SECRET' end \
    "github.com Authorization: Basic $(printf x-access-token:git-SECRET | base64)" \
    'uploads.github.com Authorization: Bearer api-SECRET')" ]
  grep -qx GH_TOKEN=sbxctr-dummy "$AGENT_ENV"
  run ! grep SECRET "$AGENT_ENV"
}

@test "AD-104 the API key of Claude goes into X-Api-Key, and not together with the subscription" {
  ship claude-api-key
  refused 'the credentials claude-api-key and claude both name api.anthropic.com'
  disable claude
  seal '[claude-api-key]' 'secret = "sk-ant-api03-SECRET"'
  "$SCRIPT" up
  [ "$(cat "$VOLUME/files/credentials")" = $'api.anthropic.com X-Api-Key: sk-ant-api03-SECRET\nend' ]
  grep -qx ANTHROPIC_API_KEY=sk-ant-api03-sbxctr-dummy "$AGENT_ENV"
}

@test "AD-114 Copilot has a token of its own next to git and gh, and OpenRouter a key" {
  disable claude
  ship github-git github-api github-copilot openrouter
  seal '[github-git]' 'secret = "git-SECRET"' '[github-api]' 'secret = "api-SECRET"' \
    '[github-copilot]' 'secret = "copilot-SECRET"' '[openrouter]' 'secret = "router-SECRET"'
  "$SCRIPT" up
  [ "$(grep -v '^github.com ' "$VOLUME/files/credentials" | sort)" = "$(printf '%s\n' \
    'api.business.githubcopilot.com Authorization: Bearer copilot-SECRET' \
    'api.enterprise.githubcopilot.com Authorization: Bearer copilot-SECRET' \
    'api.github.com Authorization: Bearer api-SECRET' \
    'api.githubcopilot.com Authorization: Bearer copilot-SECRET' \
    'api.individual.githubcopilot.com Authorization: Bearer copilot-SECRET' end \
    'openrouter.ai Authorization: Bearer router-SECRET' \
    'uploads.github.com Authorization: Bearer api-SECRET')" ]
  grep -qx GH_TOKEN=sbxctr-dummy "$AGENT_ENV"
  grep -qx COPILOT_GITHUB_TOKEN=github_pat_sbxctr_dummy "$AGENT_ENV"
  grep -qx COPILOT_API_URL=https://api.githubcopilot.com "$AGENT_ENV"
  grep -qx OPENROUTER_API_KEY=sk-or-v1-sbxctr-dummy "$AGENT_ENV"
  run ! grep SECRET "$AGENT_ENV"
}

@test "AD-104 a file without a login opens its hosts, and asks for nothing" {
  disable claude
  rm "$AGE"
  ship github-no-cred vscode-no-cred
  "$SCRIPT" up
  [ "$(asked)" = 0 ]
  [ ! -e "$VOLUME" ]
  [ "$(open)" = '.gallery.vsassets.io .gallerycdn.vsassets.io .vscode-cdn.net codeload.github.com marketplace.visualstudio.com release-assets.githubusercontent.com' ]
  created_opt proxy mount | grep -q target=/config/allowed-hosts
  run ! grep -E 'credential-hosts|cred_env|podman update' "$STUB_LOG"
  run -0 "$SCRIPT" cred list --check
  output_has_line 'github-no-cred Enabled release-assets.githubusercontent.com, codeload.github.com; no login'
}

# open: the hosts that Squid allows
open() { grep -v '^#' sbx-local/allowed-hosts | sort | paste -sd' '; }

@test "AD-104 the open hosts are allowed_hosts and those of the enabled files, until disable and up" {
  ship npm-no-cred
  write_proj '[proxy]' 'allowed_hosts = [".example.org"]'
  "$SCRIPT" up
  [ "$(open)" = '.example.org api.anthropic.com registry.npmjs.org' ]
  # only the one with a login gets it
  [ "$(grep -v '^#' sbx-local/credential-hosts)" = api.anthropic.com ]
  "$SCRIPT" cred disable npm-no-cred
  "$SCRIPT" cred disable claude
  "$SCRIPT" up
  [ "$(open)" = .example.org ]
  log_lacks 'podman stop demo.agent'
  # the secret stays for the next time
  grep -q "$SECRET" "$AGE"
  # the config file of the user stays as it is
  run ! grep -r anthropic "$PROJFILE"
}

@test "AD-104 a host with and without a login is no conflict, and gets the login" {
  own other x.example.org
  printf 'format = 1\n[allow]\nhosts = [".anthropic.com"]\n' >"$AVAILABLE/other.toml"
  enable other
  write_proj '[proxy]' 'allowed_hosts = ["api.anthropic.com"]'
  "$SCRIPT" up
  [ "$(open)" = .anthropic.com ]
  [ "$(cat "$VOLUME/files/credentials")" = "api.anthropic.com Authorization: Bearer $SECRET"$'\nend' ]
}

@test "AD-104 start refuses a proxy that was made for other hosts without a login" {
  disable claude
  "$SCRIPT" up
  ship npm-no-cred
  "$SCRIPT" stop
  run --separate-stderr "$SCRIPT" start
  [ "$status" -eq 1 ]
  [[ $stderr == *"sbxctr up"* ]]
}

@test "AD-104 a file with a part for a login, or with neither part, is refused" {
  disable claude
  printf 'format = 1\n[env]\nA = "b"\n[allow]\nhosts = ["a.org"]\n' >"$AVAILABLE/mine.toml"
  enable mine
  refused "$ENABLED/mine.toml: user, provision, and [env] need a login"
  echo 'format = 1' >"$AVAILABLE/mine.toml"
  refused "$ENABLED/mine.toml: needs either [inject] or [allow]"
}

@test "AD-104 cred set and cred provision refuse a file without a login" {
  cp "$SHIPPED/npm-no-cred.toml" "$AVAILABLE/"
  run --separate-stderr "$SCRIPT" cred set npm-no-cred <<<x
  [ "$status" -eq 1 ]
  assert_error_hint 'npm-no-cred only opens hosts and has no login' "run 'sbxctr cred enable npm-no-cred', then 'sbxctr up'"
  [ "$(asked)" = 0 ]
  run -0 --separate-stderr "$SCRIPT" cred enable --yes npm-no-cred
  [ "$output" = 'npm-no-cred Enabled for this project; opens registry.npmjs.org' ]
  [[ $stderr != *'cred set'* ]]
  "$SCRIPT" up
  run --separate-stderr "$SCRIPT" cred provision npm-no-cred
  [ "$status" -eq 1 ]
  assert_error_hint 'npm-no-cred only opens hosts and has no login' 'it changes nothing in the agent'
}

# --- cred ---

@test "TK-15 cred enable and disable change only a link" {
  own mine a.example.org
  run -0 --separate-stderr "$SCRIPT" cred enable --yes mine
  [ "$output" = 'mine Enabled for this project; opens a.example.org' ]
  [[ $stderr == *"hint: run 'sbxctr up' to apply it"* ]]
  [ "$(readlink "$ENABLED/mine.toml")" = "$AVAILABLE/mine.toml" ]
  run -0 "$SCRIPT" credential enable --yes mine
  run -0 --separate-stderr "$SCRIPT" cred disable mine
  [ "$output" = 'mine Disabled for this project' ]
  [ ! -e "$ENABLED/mine.toml" ]
  [ -e "$AVAILABLE/mine.toml" ]
  run -0 "$SCRIPT" cred disable mine
  [[ $output == *'it was not enabled'* ]]
  no_change
  # one of the folders is a link, as with a folder of dotfiles
  mkdir "$TMP/dotfiles"
  mv "$AVAILABLE" "$TMP/dotfiles/files"
  ln -s "$TMP/dotfiles/files" "$AVAILABLE"
  run -0 "$SCRIPT" cred enable --yes mine
  [ -e "$ENABLED/mine.toml" ]
}

@test "TK-19 cred enable takes several files with one question, all or none" {
  disable claude
  own mine a.example.org
  own other b.example.org 'provision = true'
  echo '#!/bin/sh' >"$AVAILABLE/other"
  cp "$SHIPPED/npm-no-cred.toml" "$AVAILABLE/"
  # a file that does not fit to the others, one that is missing, and a secret
  own same a.example.org
  local bad
  for bad in same nobody gho_SECRET; do
    run --separate-stderr "$SCRIPT" cred enable --yes mine "$bad"
    [ "$status" -ne 0 ]
    [[ $output$stderr != *SECRET* ]]
    [ -z "$(ls "$ENABLED")" ]
  done
  run -1 --separate-stderr "$SCRIPT" cred enable mine other </dev/null
  assert_error_hint 'no terminal for the question; nothing was changed' "run 'sbxctr cred enable --yes mine other'"
  [ -z "$(ls "$ENABLED")" ]
  answer n cred enable mine npm-no-cred
  [[ $output == *'mine New opens a.example.org'*'npm-no-cred New opens registry.npmjs.org'*'Enable? [y/N]'* ]] || { echo "$output" >&2; return 1; }
  [ -z "$(ls "$ENABLED")" ]
  answer y cred enable mine other npm-no-cred mine
  [[ $output == *'opens b.example.org; runs its script in the agent'* ]]
  [ "$(ls "$ENABLED" | paste -sd' ')" = 'mine.toml npm-no-cred.toml other.toml' ]
  [[ $output == *"after 'sbxctr cred set mine' and 'sbxctr cred set other'"* ]]
  # nothing new, so no question
  run -0 --separate-stderr "$SCRIPT" cred enable mine other </dev/null
  [[ $output == *'mine Enabled it was already'* ]]
}

@test "TK-20 cred disable with an own proxy makes this one new at once, without age" {
  ship npm-no-cred
  "$SCRIPT" up
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" cred disable --yes claude npm-no-cred
  [ "$(asked)" = 0 ]
  grep -q '^podman create --name=demo.proxy.new ' "$STUB_LOG"
  log_lacks 'podman stop demo.agent'
  [ -z "$(open)" ]
  [ ! -s "$VOLUME/files/credentials" ]
  grep -q "$SECRET" "$AGE"
  # no proxy, nothing to do
  enable claude
  "$SCRIPT" down
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" cred disable claude </dev/null
  [[ $stderr != *warning* ]]
  no_change
}

@test "TK-15 cred enable refuses a file that does not fit, and disable a file that is no link" {
  own other api.anthropic.com
  run -1 --separate-stderr "$SCRIPT" cred enable --yes other
  [[ $stderr == *'error: the credentials other and claude both name api.anthropic.com'* ]]
  [ ! -e "$ENABLED/other.toml" ]
  run -1 --separate-stderr "$SCRIPT" cred enable --yes nobody
  [[ $stderr == *"error: there is no credential with this name"*"run 'sbxctr cred list'"* ]]
  # a path does not lead out of the folder
  ln -s nowhere "$USERDIR/x.toml"
  run -2 --separate-stderr "$SCRIPT" cred disable ../x
  [[ $stderr == *'error: cred disable: this is not the name of a credential'* ]]
  [ -L "$USERDIR/x.toml" ]
  own mine a.example.org
  cp "$AVAILABLE/mine.toml" "$ENABLED/"
  run -1 --separate-stderr "$SCRIPT" cred disable mine
  [[ $stderr == *"error: $ENABLED/mine.toml is a file, not a link"* ]]
  [ -e "$ENABLED/mine.toml" ]
  # a dead link can go
  rm "$AVAILABLE/claude.toml"
  run -0 "$SCRIPT" cred disable claude
}

@test "TK-25 cred cleanup removes dead links, and secrets without a file, after one question" {
  own mine a.example.org
  ln -s "$AVAILABLE/old.toml" "$AVAILABLE/lost.toml" "$ENABLED/"
  # a file of yours that only the folder of the enabled ones has
  cp "$AVAILABLE/mine.toml" "$ENABLED/local.toml"
  seal '[claude]' 'secret = "one"' '[mine]' 'secret = "two"' '[local]' 'secret = "three"' \
    '[old]' 'secret = "old-SECRET"' '[other]' 'user = "me"' 'secret = "other-SECRET"'
  local before
  before=$(cat "$AGE"; ls "$ENABLED")
  run -1 --separate-stderr "$SCRIPT" cred cleanup </dev/null
  [[ $stderr == *'error: no terminal for the question; nothing was changed'*"hint: run 'sbxctr cred cleanup --force'" ]]
  [ "$(cat "$AGE"; ls "$ENABLED")" = "$before" ]
  : >"$STUB_LOG"
  answer n cred cleanup
  [[ $output == *'lost Remove its dead link'*'old Remove its dead link, its secret'*'other Remove its secret'* ]] || { echo "$output" >&2; return 1; }
  [[ $output != *SECRET* && $output != *'claude Remove'* && $output != *'mine Remove'* && $output != *'local Remove'* ]]
  [ "$(asked)" = 1 ]
  [ "$(cat "$AGE"; ls "$ENABLED")" = "$before" ]
  : >"$STUB_LOG"
  answer y cred cleanup
  [ "$(grep -o 'y/N' <<<"$output" | wc -l)" -eq 1 ]
  [ "$(asked)" = 1 ]
  [ "$(ls "$ENABLED" | paste -sd' ')" = 'claude.toml local.toml' ]
  [ "$(grep -o '^\[.*\]' "$AGE" | paste -sd' ')" = '[claude] [mine] [local]' ]
  no_change
  run -0 --separate-stderr "$SCRIPT" cred cleanup </dev/null
  [ "$output" = 'credentials Unchanged nothing to remove' ]
}

@test "TK-25 cred cleanup changes nothing while a folder is away, and leaves a link to another place" {
  ln -s "$TMP/disk/work.toml" "$ENABLED/"
  seal '[claude]' "secret = \"$SECRET\"" '[work]' 'secret = "two"'
  run -0 --separate-stderr "$SCRIPT" cred cleanup --force
  [[ $output == *'nothing to remove'* ]]
  [ -L "$ENABLED/work.toml" ]
  mv "$AVAILABLE" "$TMP/away"
  local i
  for i in 1 2; do
    run -1 --separate-stderr "$SCRIPT" cred cleanup --force
    assert_error_hint "$AVAILABLE is not there; nothing was changed" 'bring the folder back, or create it: without it, secrets look unused'
    [ -L "$ENABLED/claude.toml" ]
    # now a link to a disk that is not mounted
    ln -sfn "$TMP/nowhere" "$AVAILABLE"
  done
  grep -q "$SECRET" "$AGE"
}

@test "TK-25 cred cleanup --force takes the login out of the proxy, also when age fails" {
  "$SCRIPT" up
  rm "$AVAILABLE/claude.toml"
  hide_command age
  run -1 --separate-stderr "$SCRIPT" cred cleanup --force
  [[ $stderr == *'age not found'* ]]
  [ ! -L "$ENABLED/claude.toml" ]
  [ ! -s "$VOLUME/files/credentials" ]
  grep -q "$SECRET" "$AGE"
  # without an age file, age is not needed
  rm "$AGE"
  ln -s "$AVAILABLE/old.toml" "$ENABLED/"
  run -0 --separate-stderr "$SCRIPT" cred cleanup --force
  [ -z "$(ls "$ENABLED")" ]
}

@test "TK-25 a file of the user with the same name does not hide a login in the own proxy" {
  "$SCRIPT" up
  mkdir -p "$USERDIR/credentials.enabled"
  cp "$AVAILABLE/claude.toml" "$USERDIR/credentials.enabled/"
  rm "$AVAILABLE/claude.toml"
  run -0 --separate-stderr "$SCRIPT" cred disable claude </dev/null
  [[ $stderr == *"run 'sbxctr cred cleanup --force'"* ]]
  run -0 --separate-stderr "$SCRIPT" cred cleanup --force
  [ ! -s "$VOLUME/files/credentials" ]
  # the secret can be for that file
  grep -q "$SECRET" "$AGE"
}

@test "TK-25 cred cleanup takes the login out of the own proxy" {
  "$SCRIPT" up
  rm "$AVAILABLE/claude.toml"
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" cred cleanup --force </dev/null
  [[ $stderr != *warning* ]]
  grep -q '^podman create --name=demo.proxy.new ' "$STUB_LOG"
  [ ! -s "$VOLUME/files/credentials" ]
  [ -z "$(ls "$ENABLED")" ]
  [ ! -e "$AGE" ]
}

@test "TK-16 cred list shows all files, and --check what is stored" {
  own mine a.example.org
  own bad .example.org
  run -0 --separate-stderr "$SCRIPT" cred list
  output_has_line 'claude Enabled api.anthropic.com'
  output_has_line 'mine Disabled a.example.org'
  [[ $output$stderr == *"bad Error $AVAILABLE/bad.toml: host '.example.org' has a leading dot"* ]]
  [ "$(asked)" = 0 ]
  run -0 --separate-stderr "$SCRIPT" cred list --check
  output_has_line 'claude Enabled api.anthropic.com; stored'
  output_has_line 'mine Disabled a.example.org; not stored'
  [[ $output$stderr != *SECRET* ]]
  rm -r "$AVAILABLE" "$ENABLED"
  run -0 "$SCRIPT" cred list
  [[ $output == *"$AVAILABLE Empty no credential files"* ]]
}

@test "TK-12 cred set writes the age file, which only you can read" {
  rm "$AGE"
  (umask 000; "$SCRIPT" cred set claude <<<"$SECRET") >"$TMP/out" 2>&1
  [ "$(cat "$AGE")" = $'sealed for passphrase\n[claude]\nsecret = "'"$SECRET"'"' ]
  [ "$(stat -c %a "$AGE" 2>/dev/null || stat -f %Lp "$AGE")" = 600 ]
  grep -qx "$AGE Created claude" "$TMP/out"
  grep -q "hint: run 'sbxctr up' to give it to the proxy" "$TMP/out"
  run ! grep -q "$SECRET" "$TMP/out" "$STUB_LOG"
  # no file is left behind
  run ! compgen -G "$USERDIR/.*[a-z]*"
  "$SCRIPT" up
}

@test "TK-12 cred set keeps the others, and unset removes one" {
  own mine a.example.org
  seal '# mine' '[claude]' 'secret = "a"' '' '[old]' 'user = "u"' 'secret = "b"'
  run -0 --separate-stderr "$SCRIPT" cred set mine <<<new
  [ "$(tail -n +2 "$AGE")" = $'# mine\n[claude]\nsecret = "a"\n\n[old]\nuser = "u"\nsecret = "b"\n\n[mine]\nsecret = "new"' ]
  [[ $output$stderr == *"$AGE Updated mine"*"run 'sbxctr cred enable mine', then 'sbxctr up'"* ]]
  run -0 "$SCRIPT" cred set claude <<<again
  [ "$(sed -n 4p "$AGE")" = 'secret = "again"' ]
  # also without its file
  run -0 "$SCRIPT" cred unset old
  run ! grep -q 'old\|"b"' "$AGE"
  run -0 "$SCRIPT" cred unset mine
  run -0 "$SCRIPT" cred unset mine
  [[ $output == *'Unchanged no credential for mine'* ]]
  run -0 --separate-stderr "$SCRIPT" cred unset claude
  [[ $stderr == *"run 'sbxctr cred disable claude'"* ]]
  [ ! -e "$AGE" ]
}

@test "TK-12 cred set encrypts for the key of age_identity" {
  echo KEY >"$TMP/key"
  write_proj '[proxy.credentials]' "age_identity = \"$TMP/key\""
  rm "$AGE"
  "$SCRIPT" cred set claude <<<"$SECRET"
  [ "$(head -n 1 "$AGE")" = 'sealed for KEY' ]
  grep -qx "age -e -i $TMP/key" "$STUB_LOG"
  "$SCRIPT" up
  grep -q "$SECRET" "$VOLUME/files/credentials"
}

@test "TK-13 a credential with {basic} needs a user, which the file can give" {
  disable claude
  own git git.example.org
  sed -i.bak 's/Bearer {secret}/Basic {basic}/' "$AVAILABLE/git.toml"
  enable git
  run -1 --separate-stderr "$SCRIPT" cred set git <<<$'\npass'
  [[ $stderr == *'git needs a user'* ]]
  "$SCRIPT" cred set git <<<$'me\npass word'
  "$SCRIPT" up
  grep -qx "git.example.org Authorization: Basic $(printf 'me:pass word' | base64)" "$VOLUME/files/credentials"
  sed -i.bak 's/^format = 1/&\nuser = "def"/' "$AVAILABLE/git.toml"
  "$SCRIPT" cred set git <<<$'\npass'
  "$SCRIPT" up
  grep -qx "git.example.org Authorization: Basic $(printf def:pass | base64)" "$VOLUME/files/credentials"
}

@test "TK-12 a failure of cred set keeps the old file" {
  local before
  before=$(cat "$AGE")
  STUB_AGE_FAIL=1 run -1 "$SCRIPT" cred set claude <<<new
  run -1 --separate-stderr "$SCRIPT" cred set claude <<<$'SECRET\tx'
  [[ $stderr == *'error: this is not a secret'* && $stderr != *SECRET* ]]
  run -1 "$SCRIPT" cred set claude </dev/null
  run -1 "$SCRIPT" cred set nobody <<<new
  [ "$(cat "$AGE")" = "$before" ]
  run -2 "$SCRIPT" cred set
  run -2 "$SCRIPT" cred set claude "$SECRET"
  [[ $output == *'unexpected argument after the credential'* && $output != *SECRET* ]]
}

@test "TK-12 no error shows the secret when the name is forgotten" {
  local cmd secret
  # one that looks like a token, and one that looks like a name
  for secret in "$SECRET" abcdef0123456789; do
    for cmd in set unset enable disable provision remove; do
      run "$SCRIPT" cred "$cmd" "$secret" </dev/null
      [ "$status" -ne 0 ] || { echo "$cmd: $status" >&2; return 1; }
      [[ $output != *"$secret"* ]] || { echo "$cmd shows it: $output" >&2; return 1; }
    done
  done
}

@test "TK-12 cred set follows a link whose file is missing, as cred unset leaves it" {
  mkdir "$TMP/dotfiles"
  mv "$AGE" "$TMP/dotfiles/c.age"
  ln -s "$TMP/dotfiles/c.age" "$AGE"
  run -0 "$SCRIPT" cred unset claude
  [ ! -e "$TMP/dotfiles/c.age" ]
  run -0 "$SCRIPT" cred set claude <<<new
  [[ $output == *"$AGE Created claude"* ]]
  [ -L "$AGE" ]
  grep -q '"new"' "$TMP/dotfiles/c.age"
}

# on_terminal go|hang <keys>: cred set claude on a terminal of its own; the keys
# answer the question for the secret, or that of an age that hangs. Prints what the
# terminal shows, the exit status, and whether the terminal shows input after it
on_terminal() {
  # the shell keeps the terminal, as macOS closes it with its first program; a
  # trap, so that Ctrl-C ends only the command
  cat >"$TMP/term.sh" <<'SH'
trap : INT
[ "$1" != hang ] || export STUB_AGE_HANG=1
"$SCRIPT" cred set claude
echo "exit $?"
case " $(stty -a | tr '\n;' '  ') " in
  *' -echo '*) echo 'echo off' ;;
  *) echo 'echo on' ;;
esac
SH
  cat >"$TMP/term.py" <<'PY'
import os, pty, select, signal, sys, time
script, mode = sys.argv[1], sys.argv[2]
keys = sys.argv[3].encode().decode("unicode_escape").encode()
pid, fd = pty.fork()
if pid == 0:
    # a job in the background, as in CI, ignores INT, and its children too
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    os.execvp("bash", ["bash", script, mode])
want = b"passphrase:" if mode == "hang" else b"not shown"
out, end = b"", time.time() + 20
while time.time() < end and b"echo o" not in out:
    if select.select([fd], [], [], 0.1)[0]:
        try:
            got = os.read(fd, 4096)
        except OSError:
            break
        if not got:
            break
        out += got
    if want and want in out:
        time.sleep(0.3)
        os.write(fd, keys)
        want = b""
os.kill(pid, signal.SIGKILL)
print(out.decode(errors="replace").replace("\r", ""))
PY
  run -0 timeout 30 python3 -I "$TMP/term.py" "$TMP/term.sh" "$@"
}

@test "TK-14 on a terminal, the secret is not shown, and several lines are refused" {
  on_terminal go "$SECRET\\n"
  [[ $output == *'Updated'*$'exit 0\necho on'* && $output != *SECRET* ]]
  grep -q "$SECRET" "$AGE"
  on_terminal go "SECRET\\nSECOND\\n"
  [[ $output == *'the input has more than one line'*$'exit 1\necho on'* && $output != *SECOND* ]]
}

@test "TK-14 a secret longer than a line of the terminal is not cut, and can be corrected" {
  local long
  long=$(printf 'a%.0s' {1..6000})
  on_terminal go "${long}x\\x7f\\n"
  [[ $output == *$'exit 0\necho on'* ]]
  grep -qx "secret = \"$long\"" "$AGE"
}

@test "TK-14 Ctrl-C at the question for the secret ends the command" {
  on_terminal go '\x03'
  [[ $output == *$'exit 130\necho on'* ]]
}

@test "TK-14 Ctrl-C while age asks ends both, and the terminal shows input again" {
  on_terminal hang '\x03'
  [[ $output == *$'exit 130\necho on'* ]]
}
