#!/usr/bin/env bats
# Tests of the GitHub token broker options of sbxctr.sh (spec sections 6 to
# 10): keys, defaults, COMPOSE_FILE, command sequences, macOS; stubbed tools
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup() {
  setup_fixture
}

# --- keys, scope, and precedence (CFG-01) ---

@test "broker config: all keys are listed by uc keys" {
  run "$SCRIPT" uc keys
  [ "$status" -eq 0 ]
  local k
  for k in SBXCTR_GH_BROKER SBXCTR_GH_REPOS SBXCTR_GH_PERMS SBXCTR_GH_REFRESH \
    SBXCTR_GH_MAX_RUNTIME SBXCTR_GIT_AUTHOR SBXCTR_GH_CLIENT_ID \
    SBXCTR_GH_INSTALLATION_ID SBXCTR_GH_KEY_FILE SBXCTR_GH_AGE_IDENTITY \
    SBXCTR_GH_KEY_TIMEOUT SBXCTR_GIT_APP_NAME SBXCTR_GIT_APP_EMAIL; do
    output_has_line "$k" || { echo "missing $k" >&2; return 1; }
  done
}

@test "broker config: .sbxctr accepts the project keys only" {
  printf '%s\n' SBXCTR_GH_BROKER=off SBXCTR_GH_REPOS=a SBXCTR_GH_PERMS=contents:read \
    SBXCTR_GH_REFRESH=600 SBXCTR_GH_MAX_RUNTIME=1h SBXCTR_GIT_AUTHOR=host \
    SBXCTR_GH_CLIENT_ID=x >"$DEMO/.sbxctr"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [[ "$output" == *"'SBXCTR_GH_CLIENT_ID' is a user setting"* ]]
  [[ "$output" != *"SBXCTR_GH_BROKER"* ]]
  [[ "$output" != *"SBXCTR_GH_REPOS"* ]]
  [[ "$output" != *"SBXCTR_GIT_AUTHOR"* ]]
}

@test "broker config: the marker template lists the project keys, not the user keys" {
  mkdir -p "$TMP/_other/sandbox"
  run "$SCRIPT" mark --force "$TMP/_other"
  [ "$status" -eq 0 ]
  file_has_line "$TMP/_other/.sbxctr" '# SBXCTR_GH_BROKER=off'
  file_has_line "$TMP/_other/.sbxctr" '# SBXCTR_GH_REFRESH=2700'
  file_lacks "$TMP/_other/.sbxctr" SBXCTR_GH_CLIENT_ID
}

@test "broker config: env beats .sbxctr beats user config; empty counts as unset" {
  broker_fixture
  write_conf 'SBXCTR_GH_CLIENT_ID=Iv1.abc' 'SBXCTR_GH_INSTALLATION_ID=12345' \
    'SBXCTR_GH_REFRESH=1000'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  grep -q 'REFRESH=1000' <(env_of_compose)
  printf 'SBXCTR_GH_REFRESH=1500\n' >>"$DEMO/.sbxctr"
  run "$SCRIPT" pm start
  grep -q 'REFRESH=1500' <(env_of_compose)
  SBXCTR_GH_REFRESH=2000 run "$SCRIPT" pm start
  grep -q 'REFRESH=2000' <(env_of_compose)
  SBXCTR_GH_REFRESH= run "$SCRIPT" pm start
  grep -q 'REFRESH=1500' <(env_of_compose)
}

# --- compose environment (CFG-20, BR-60, BR-62, BR-66) ---

# The variables exported to the last compose call, from the stub's log
env_of_compose() {
  cat "$STUB_LOG.env"
  echo
}

@test "broker off: COMPOSE_FILE and the environment stay as in version 5" {
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [ "$(compose_var COMPOSE_FILE)" = "$SBX/cfg-01-compose.yaml:$SBX/cfg-01-compose-podman.yaml:$SBX/local/compose.mounts.yaml" ]
  run ! grep -q 'SBXCTR_GH_' "$STUB_LOG.env"
  log_lacks age
}

@test "broker on: COMPOSE_FILE adds cfg-02-broker.yaml before the mounts file" {
  broker_fixture
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [ "$(compose_var COMPOSE_FILE)" = "$SBX/cfg-01-compose.yaml:$SBX/cfg-01-compose-podman.yaml:$SBX/cfg-02-broker.yaml:$SBX/local/compose.mounts.yaml" ]
}

@test "broker on: exports the variables of CFG-20 with the defaults" {
  broker_fixture
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  local e
  e=$(env_of_compose; echo x)
  [[ $e == *$'\nSBXCTR_GH_CLIENT_ID=Iv1.abc\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_INSTALLATION_ID=12345\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_REPOS=widgets\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_REFRESH=2700\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_MAX_RUNTIME=4h\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_KEY_TIMEOUT=120\n'* ]]
  [[ $e == *$'\nSBXCTR_GIT_NAME=Test User\n'* ]]
  [[ $e == *$'\nSBXCTR_GIT_EMAIL=test@example.com\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_PERMS_JSON={"contents":"write","pull_requests":"write","issues":"write","actions":"read","checks":"read","statuses":"read"}\n'* ]]
}

@test "broker on: explicit values are exported" {
  broker_fixture
  export SBXCTR_GH_REPOS=a,b.c SBXCTR_GH_PERMS=contents:read,workflows:write \
    SBXCTR_GH_REFRESH=300 SBXCTR_GH_MAX_RUNTIME=90m SBXCTR_GH_KEY_TIMEOUT=600
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  local e
  e=$(env_of_compose; echo x)
  [[ $e == *$'\nSBXCTR_GH_REPOS=a,b.c\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_PERMS_JSON={"contents":"read","workflows":"write"}\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_REFRESH=300\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_MAX_RUNTIME=90m\n'* ]]
  [[ $e == *$'\nSBXCTR_GH_KEY_TIMEOUT=600\n'* ]]
}

@test "broker on: SBXCTR_GIT_AUTHOR=app uses the app name and email" {
  broker_fixture
  export SBXCTR_GIT_AUTHOR=app SBXCTR_GIT_APP_NAME='bot[bot]' SBXCTR_GIT_APP_EMAIL=bot@example.com
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  local e
  e=$(env_of_compose; echo x)
  [[ $e == *$'\nSBXCTR_GIT_NAME=bot[bot]\n'* ]]
  [[ $e == *$'\nSBXCTR_GIT_EMAIL=bot@example.com\n'* ]]
}

# --- validation (CFG-10 to CFG-12) ---

# Runs pm start with the broker fixture and one changed variable $1=$2
expect_config_error() {
  run env "$1=$2" "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"$1"* ]] || { echo "no $1 in: $output" >&2; return 1; }
  no_compose_call
}

@test "broker config: invalid values die before compose runs" {
  broker_fixture
  expect_config_error SBXCTR_GH_BROKER maybe
  expect_config_error SBXCTR_GH_REPOS 'a b'
  expect_config_error SBXCTR_GH_REPOS 'a,,b'
  expect_config_error SBXCTR_GH_REPOS '.'
  expect_config_error SBXCTR_GH_REPOS 'a,..'
  expect_config_error SBXCTR_GH_REFRESH 18446744073709551916
  expect_config_error SBXCTR_GH_KEY_TIMEOUT 18446744073709551626
  expect_config_error SBXCTR_GH_REFRESH 299
  expect_config_error SBXCTR_GH_REFRESH 3301
  expect_config_error SBXCTR_GH_REFRESH x
  expect_config_error SBXCTR_GH_MAX_RUNTIME 0
  expect_config_error SBXCTR_GH_MAX_RUNTIME 0h
  expect_config_error SBXCTR_GH_MAX_RUNTIME 4w
  expect_config_error SBXCTR_GIT_AUTHOR bot
  expect_config_error SBXCTR_GH_INSTALLATION_ID 12a
  expect_config_error SBXCTR_GH_KEY_TIMEOUT 9
  expect_config_error SBXCTR_GH_KEY_TIMEOUT 601
}

@test "broker config: invalid permissions die (CFG-11)" {
  broker_fixture
  expect_config_error SBXCTR_GH_PERMS 'contents'
  expect_config_error SBXCTR_GH_PERMS 'contents:owner'
  expect_config_error SBXCTR_GH_PERMS 'Contents:read'
  expect_config_error SBXCTR_GH_PERMS 'contents:read,contents:write'
  expect_config_error SBXCTR_GH_PERMS 'contents:read,'
  expect_config_error SBXCTR_GH_PERMS 'a-b:read'
}

@test "broker config: a missing client ID or installation ID dies" {
  broker_fixture
  write_conf 'SBXCTR_GH_INSTALLATION_ID=12345'
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *SBXCTR_GH_CLIENT_ID* ]]
  write_conf 'SBXCTR_GH_CLIENT_ID=x'
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *SBXCTR_GH_INSTALLATION_ID* ]]
  no_compose_call
}

@test "broker config: the default repo comes from origin (CFG-10)" {
  broker_fixture
  local url
  for url in https://github.com/acme/Widgets.git/ git@github.com:acme/Widgets.git \
    https://github.com/acme/Widgets ssh://git@github.com/acme/Widgets.git/; do
    git -C "$DEMO/demo" remote set-url origin "$url"
    run "$SCRIPT" pm start
    [ "$status" -eq 0 ]
    [[ $(env_of_compose) == *$'\nSBXCTR_GH_REPOS=Widgets\n'* ]] || { echo "$url" >&2; return 1; }
  done
}

@test "broker config: no origin dies with a hint to set SBXCTR_GH_REPOS" {
  broker_fixture
  git -C "$DEMO/demo" remote remove origin
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *SBXCTR_GH_REPOS* ]]
  no_compose_call
  git -C "$DEMO/demo" remote add origin ///
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *SBXCTR_GH_REPOS* ]]
}

@test "broker config: an explicit repo needs no origin" {
  broker_fixture
  git -C "$DEMO/demo" remote remove origin
  SBXCTR_GH_REPOS=x run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
}

@test "broker config: host identity needs user.name and user.email (CFG-12)" {
  broker_fixture
  git -C "$DEMO/demo" config --unset user.email
  HOME=$TMP/nohome GIT_CONFIG_NOSYSTEM=1 run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *user.email* ]]
  no_compose_call
}

@test "broker config: app identity needs a name and an email" {
  broker_fixture
  export SBXCTR_GIT_AUTHOR=app
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *SBXCTR_GIT_APP_NAME* ]]
  SBXCTR_GIT_APP_NAME=bot run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *SBXCTR_GIT_APP_EMAIL* ]]
  no_compose_call
}

# --- checks before up, start, and broker-restart (CFG-21, PRX-07) ---

@test "broker on: up without the broker listener in squid.conf exits 1 (PRX-07)" {
  broker_fixture
  sed -i '/^http_port 127.0.0.1:3129 name=broker/d' "$SQUID_FILE"
  local c
  for c in up start broker-restart; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *"http_port 127.0.0.1:3129 name=broker"* ]]
    [[ "$output" == *"cf local --diff"* ]]
  done
  no_compose_call
  log_lacks age
}

@test "broker on: a missing key file exits 1 before compose" {
  broker_fixture
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  local c
  for c in up start broker-restart; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *gh-app.pem.age* ]]
  done
  no_compose_call
}

@test "broker on: SBXCTR_GH_KEY_FILE and an unreadable identity are checked" {
  broker_fixture
  SBXCTR_GH_KEY_FILE=$TMP/none run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/none"* ]]
  SBXCTR_GH_AGE_IDENTITY=$TMP/noid run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/noid"* ]]
  no_compose_call
}

@test "broker on: without age on PATH, up exits 1 before compose" {
  broker_fixture
  rm "$TMP/stubs/age"
  hide_command age
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *age* ]]
  no_compose_call
}

@test "broker on: stop, down, ps, and build need no key checks" {
  broker_fixture
  sed -i '/^http_port 127.0.0.1:3129 name=broker/d' "$SQUID_FILE"
  rm "$TMP/stubs/age"
  hide_command age
  local c
  for c in stop down ps build; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 0 ]
  done
}

@test "broker on: stop, down, ps, build, and proxy-restart ignore invalid settings (CMD-04)" {
  broker_fixture
  write_conf 'SBXCTR_GH_INSTALLATION_ID=bad'
  git -C "$DEMO/demo" config --unset user.name
  local c
  for c in stop down ps build proxy-restart; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 0 ] || { echo "$c: $output" >&2; return 1; }
    [[ "$(compose_var COMPOSE_FILE)" == *cfg-02-broker.yaml* ]]
  done
}

@test "broker on: an invalid SBXCTR_GH_BROKER dies for ps, but stop and down treat it as on" {
  broker_fixture
  SBXCTR_GH_BROKER=maybe run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"use on or off"* ]]
  no_compose_call
  SBXCTR_GH_BROKER=maybe run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [[ "$(compose_var COMPOSE_FILE)" == *cfg-02-broker.yaml* ]]
  SBXCTR_GH_BROKER=maybe run "$SCRIPT" pm down
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "down -v" ]
}

@test "broker on: an age identity for a YubiKey needs age-plugin-yubikey on PATH" {
  broker_fixture
  printf '# AGE-PLUGIN-YUBIKEY-1ABC\n' >"$TMP/id.txt"
  SBXCTR_GH_AGE_IDENTITY=$TMP/id.txt run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *age-plugin-yubikey* ]]
  no_compose_call
  printf '#!/usr/bin/env bash\n' >"$TMP/stubs/age-plugin-yubikey"
  chmod +x "$TMP/stubs/age-plugin-yubikey"
  SBXCTR_GH_AGE_IDENTITY=$TMP/id.txt run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
}

# --- command sequences (CMD-01 to CMD-04) ---

@test "broker on: pm up starts the broker, loads the key, then starts all" {
  broker_fixture
  run "$SCRIPT" pm up --build
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[0]}" = "systemctl --user start podman.socket" ]
  [ "${lines[1]}" = "docker-compose up -d --build token-broker" ]
  [ "${lines[2]}" = "age -d $HOME/.config/sbxctr/gh-app.pem.age" ]
  [ "${lines[3]}" = "docker-compose exec -T token-broker broker-load-key" ]
  [ "${lines[4]}" = "key-stdin: FAKE-KEY" ]
  [ "${lines[5]}" = "docker-compose up -d --build" ]
  [ ${#lines[@]} -eq 6 ]
  grep -q '^docker-compose exec -T agent git --version ' "$STUB_LOG"
}

@test "broker on: pm up passes the age identity with -i" {
  broker_fixture
  printf 'id\n' >"$TMP/id.txt"
  SBXCTR_GH_AGE_IDENTITY=$TMP/id.txt run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  grep -Fxq "age -d -i $TMP/id.txt $HOME/.config/sbxctr/gh-app.pem.age" "$STUB_LOG"
}

@test "broker on: a key-load failure stops the broker and never starts the agent" {
  broker_fixture
  export STUB_BROKER_RC=1
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"key load failed; the agent was not started"* ]]
  run call_log
  [ "${lines[-1]}" = "docker-compose stop token-broker" ]
  run ! grep -qx 'docker-compose up -d' <(call_log)
}

@test "broker on: a failing age stops the broker and never starts the agent" {
  broker_fixture
  export STUB_AGE_RC=1
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"key load failed; the agent was not started"* ]]
  [ "$(compose_args)" = "stop token-broker" ]
}

@test "broker on: pm start starts the proxy and broker, loads the key, starts all" {
  broker_fixture
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose start egress-proxy token-broker" ]
  [ "${lines[2]}" = "age -d $HOME/.config/sbxctr/gh-app.pem.age" ]
  [ "${lines[5]}" = "docker-compose start" ]
  [ ${#lines[@]} -eq 6 ]
}

@test "broker on: pm start with a key-load failure does not start the agent" {
  broker_fixture
  export STUB_BROKER_RC=1
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [ "$(compose_args)" = "stop token-broker" ]
}

@test "broker on: pm broker-restart recreates the broker and loads the key" {
  broker_fixture
  run "$SCRIPT" pm broker-restart
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose up -d --no-deps --force-recreate token-broker" ]
  [ "${lines[2]}" = "age -d $HOME/.config/sbxctr/gh-app.pem.age" ]
  [ "${lines[3]}" = "docker-compose exec -T token-broker broker-load-key" ]
  [ ${#lines[@]} -eq 5 ]
}

@test "broker on: a key-load failure of broker-restart stops the broker" {
  broker_fixture
  export STUB_BROKER_RC=1
  run "$SCRIPT" pm broker-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *"key load failed; the broker was stopped"* ]]
  [ "$(compose_args)" = "stop token-broker" ]
}

@test "broker on: the top-level broker-restart forwards to pm" {
  broker_fixture
  run "$SCRIPT" broker-restart
  [ "$status" -eq 0 ]
  grep -q '^docker-compose up -d --no-deps --force-recreate token-broker ' "$STUB_LOG"
}

@test "broker off: broker-restart exits 1 and runs nothing" {
  run "$SCRIPT" pm broker-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *SBXCTR_GH_BROKER* ]]
  no_compose_call
}

@test "broker-restart rejects arguments" {
  run "$SCRIPT" pm broker-restart extra
  [ "$status" -eq 2 ]
  assert_usage
}

@test "broker off: up, start, and the other commands run exactly as before" {
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d" ]
  run "$SCRIPT" pm start
  [ "$(compose_args)" = start ]
  log_lacks age
  log_lacks "key-stdin"
}

@test "broker on: stop, down, ps, and build keep their commands" {
  broker_fixture
  run "$SCRIPT" pm stop
  [ "$(compose_args)" = stop ]
  run "$SCRIPT" pm down
  [ "$(compose_args)" = "down -v" ]
  run "$SCRIPT" pm ps
  [ "$(compose_args)" = "ps -a" ]
  run "$SCRIPT" pm build
  [ "$(compose_args)" = build ]
}

@test "broker on: pm test exports SBXCTR_GH_BROKER=on to the acceptance script" {
  broker_fixture
  printf '#!/usr/bin/env bash\necho "broker=${SBXCTR_GH_BROKER-}"\n' >"$SBX/tests/acceptance.sh"
  chmod +x "$SBX/tests/acceptance.sh"
  run "$SCRIPT" pm test
  [ "$status" -eq 0 ]
  output_has_line "broker=on"
  printf 'SBXCTR_GH_BROKER=off\n' >"$DEMO/.sbxctr"
  run "$SCRIPT" pm test
  output_has_line "broker="
}

# --- cf check warning (CMD-20) ---

@test "cf check: the broker on warns about a .config/gh mount" {
  broker_fixture
  local t
  for t in .config .config/gh .config/gh/hosts.yml; do
    mkdir -p "$DEMO/mounts/$t"
    write_mounts_file "$t"
    run "$SCRIPT" cf check
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning"*"$t"*"broker"* ]] || { echo "$t: $output" >&2; return 1; }
  done
}

@test "cf check: no broker warning when the broker is off or the mount is elsewhere" {
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.claude" "$DEMO/mounts/.config/other"
  write_mounts_file .config/gh
  run "$SCRIPT" cf check
  [[ "$output" != *broker* ]]
  broker_fixture
  write_mounts_file .claude .config/other
  run "$SCRIPT" cf check
  [ "$status" -eq 0 ]
  [[ "$output" != *"warning"* ]]
}

# --- version label (CMD-30) ---

@test "version: -v, --version, and usage print the label 5-broker" {
  run "$SCRIPT" -v
  [ "$output" = "sbxctr.sh version 5-broker" ]
  run "$SCRIPT" -h
  [[ "$output" == *"version 5-broker"* ]]
  grep -qx 'readonly VERSION=5' "$SCRIPT"
  grep -qx 'readonly VERSION_LABEL=5-broker' "$SCRIPT"
}

@test "usage: lists broker-restart and doctor" {
  run "$SCRIPT" -h
  output_has_word broker-restart
  output_has_word doctor
}

# --- macOS (MAC-01 to MAC-04) ---

@test "mac: bash older than 4.3 exits 2 with a Homebrew hint (MAC-01)" {
  sed 's/^readonly BASH_MIN=4.3$/readonly BASH_MIN=99.0/' "$SCRIPT" >"$TMP/old.sh"
  chmod +x "$TMP/old.sh"
  run "$TMP/old.sh" -v
  [ "$status" -eq 2 ]
  [[ "$output" == *"bash 99.0"* ]]
  [[ "$output" == *brew* ]]
}

@test "mac: on Darwin the GNU folders of brew --prefix come first on PATH (MAC-02)" {
  local p=$TMP/brewprefix g
  for g in coreutils findutils gnu-sed; do mkdir -p "$p/opt/$g/libexec/gnubin"; done
  mkdir -p "$p/opt/other/libexec/gnubin"
  printf '#!/usr/bin/env bash\necho "brew $*" >>"$STUB_LOG"\necho %q\n' "$p" >"$TMP/stubs/brew"
  chmod +x "$TMP/stubs/brew"
  export STUB_UNAME=Darwin
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  grep -Fxq 'brew --prefix' "$STUB_LOG"
  local path
  path=$(cat "$STUB_LOG.path")
  for g in coreutils findutils gnu-sed; do
    [[ $path == *"$p/opt/$g/libexec/gnubin"* ]]
  done
  [[ $path != *"$p/opt/other"* ]]
  [[ $path == "$p"/* ]]
}

@test "mac: on Linux PATH stays unchanged and brew is not called" {
  printf '#!/usr/bin/env bash\necho "brew $*" >>"$STUB_LOG"\n' >"$TMP/stubs/brew"
  chmod +x "$TMP/stubs/brew"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  log_lacks brew
  [ "$(cat "$STUB_LOG.path")" = "$PATH" ]
}

@test "mac: on Darwin DOCKER_HOST comes from podman machine inspect (MAC-03)" {
  export STUB_UNAME=Darwin STUB_MACHINE_SOCK=/var/folders/x/podman.sock
  unset XDG_RUNTIME_DIR
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var DOCKER_HOST)" = "unix:///var/folders/x/podman.sock" ]
  grep -Fq "podman machine inspect --format {{.ConnectionInfo.PodmanSocket.Path}}" "$STUB_LOG"
  log_lacks systemctl
}

@test "mac: a stopped or unknown podman machine dies with the start hint" {
  export STUB_UNAME=Darwin
  STUB_MACHINE_STATE=stopped run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"podman machine is not running; run: podman machine start"* ]]
  STUB_MACHINE_SOCK= run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"podman machine is not running; run: podman machine start"* ]]
  no_compose_call
}

@test "mac: script_version reads the version without the GNU sed command T (MAC-04)" {
  run ! grep -q ';T;' "$SCRIPT"
  sed -n '/^readonly VERSION=[0-9][0-9]*$/{s/^readonly VERSION=//p;q;}' "$SCRIPT" | grep -qx 5
}
