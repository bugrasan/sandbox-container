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

@test "broker config: a broker key in [general] warns and is skipped" {
  broker_fixture
  write_proj '[general]' 'broker = "on"' 'broker_refresh = "600"'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [[ "$output" == *"$PROJFILE:3: key 'broker_refresh' is not allowed in [general]; allowed: container.broker"* ]]
  [[ $(env_of_compose) == *$'\nSBXI_BROKER_REFRESH=2700\n'* ]]
}

@test "broker config: the project file may hold the app keys in [container.broker] (D6)" {
  broker_fixture
  write_conf '[container.broker]' 'gh_apps_installation_id = "12345"'
  write_proj '[general]' 'broker = "on"' '[container.broker]' 'gh_apps_client_id = "Iv1.proj"'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* ]]
  [[ $(env_of_compose) == *$'\nSBXI_GH_APPS_CLIENT_ID=Iv1.proj\n'* ]]
}

@test "broker config: config show reads keys from container sections, project before user" {
  write_conf '[container.broker]' 'broker_refresh = "900"' 'gh_apps_client_id = "Iv1.user"' \
    '[container.agent]' 'git_app_name = "bot"'
  write_proj '[general]' 'broker = "on"' '[container.broker]' 'gh_apps_client_id = "Iv1.proj"' \
    '[container]' 'git_author = "app"'
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^gh_apps_client_id +Iv1\.proj +project$' <<<"$output"
  grep -Eq '^broker_refresh +900 +user$' <<<"$output"
  grep -Eq '^git_app_name +bot +user$' <<<"$output"
  grep -Eq '^git_author +app +project$' <<<"$output"
  grep -Eq '^broker +on +project$' <<<"$output"
  grep -Eq '^broker_max_runtime +4h +default$' <<<"$output"
}

@test "broker config: the marker template lists the broker keys commented out" {
  cd "$DEMO"
  run "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  output_has_line '# broker = "off"'
  output_has_line '# broker_refresh = "2700"'
}

@test "broker config: env beats project file beats user file; empty counts as unset" {
  broker_fixture
  write_conf '[container.broker]' 'gh_apps_client_id = "Iv1.abc"' \
    'gh_apps_installation_id = "12345"' 'broker_refresh = "1000"'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  grep -q 'REFRESH=1000' <(env_of_compose)
  write_proj '[general]' 'broker = "on"' '[container.broker]' 'broker_refresh = "1500"'
  run "$SCRIPT" pm start
  grep -q 'REFRESH=1500' <(env_of_compose)
  SBXCTR_BROKER_REFRESH=2000 run "$SCRIPT" pm start
  grep -q 'REFRESH=2000' <(env_of_compose)
  SBXCTR_BROKER_REFRESH= run "$SCRIPT" pm start
  grep -q 'REFRESH=1500' <(env_of_compose)
}

@test "broker config: [container.agent] beats [general] for git_author" {
  broker_fixture
  write_conf '[general]' 'git_author = "host"' 'git_app_name = "bot[bot]"' \
    'git_app_email = "bot@example.com"' '[container.agent]' 'git_author = "app"' \
    '[container.broker]' 'gh_apps_client_id = "Iv1.abc"' 'gh_apps_installation_id = "12345"'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [[ $(env_of_compose) == *$'\nSBXI_GIT_NAME=bot[bot]\n'* ]]
}

# --- compose environment (CFG-20, BR-60, BR-62, BR-66) ---

# The variables exported to the last compose call, from the stub's log; the
# trailing sentinel keeps the last variable's newline from being stripped
env_of_compose() {
  cat "$STUB_LOG.env"
  echo end
}

@test "broker off: COMPOSE_FILE and the environment stay as in version 5" {
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [ "$(compose_var COMPOSE_FILE)" = "$SBX/cfg-01-compose.yaml:$SBX/cfg-01-compose-podman.yaml:$SBX/local/compose.mounts.yaml" ]
  run ! grep -Eq 'SBXI_(G|BROKER)' "$STUB_LOG.env"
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
  [[ $e == *$'\nSBXI_GH_APPS_CLIENT_ID=Iv1.abc\n'* ]]
  [[ $e == *$'\nSBXI_GH_APPS_INSTALLATION_ID=12345\n'* ]]
  [[ $e == *$'\nSBXI_GH_APPS_TOKEN_REPOS=widgets\n'* ]]
  [[ $e == *$'\nSBXI_BROKER_REFRESH=2700\n'* ]]
  [[ $e == *$'\nSBXI_BROKER_MAX_RUNTIME=4h\n'* ]]
  [[ $e == *$'\nSBXI_BROKER_KEY_TIMEOUT=120\n'* ]]
  [[ $e == *$'\nSBXI_GIT_NAME=Test User\n'* ]]
  [[ $e == *$'\nSBXI_GIT_EMAIL=test@example.com\n'* ]]
  [[ $e == *$'\nSBXI_GH_APPS_TOKEN_PERMS_JSON={"contents":"write","pull_requests":"write","issues":"write","actions":"read","checks":"read","statuses":"read"}\n'* ]]
}

@test "broker on: explicit values are exported" {
  broker_fixture
  export SBXCTR_GH_APPS_TOKEN_REPOS=a,b.c SBXCTR_GH_APPS_TOKEN_PERMS=contents:read,workflows:write \
    SBXCTR_BROKER_REFRESH=300 SBXCTR_BROKER_MAX_RUNTIME=90m SBXCTR_BROKER_KEY_TIMEOUT=600
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  local e
  e=$(env_of_compose; echo x)
  [[ $e == *$'\nSBXI_GH_APPS_TOKEN_REPOS=a,b.c\n'* ]]
  [[ $e == *$'\nSBXI_GH_APPS_TOKEN_PERMS_JSON={"contents":"read","workflows":"write"}\n'* ]]
  [[ $e == *$'\nSBXI_BROKER_REFRESH=300\n'* ]]
  [[ $e == *$'\nSBXI_BROKER_MAX_RUNTIME=90m\n'* ]]
  [[ $e == *$'\nSBXI_BROKER_KEY_TIMEOUT=600\n'* ]]
}

@test "broker on: git_author app uses the app name and email" {
  broker_fixture
  export SBXCTR_GIT_AUTHOR=app SBXCTR_GIT_APP_NAME='bot[bot]' SBXCTR_GIT_APP_EMAIL=bot@example.com
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  local e
  e=$(env_of_compose; echo x)
  [[ $e == *$'\nSBXI_GIT_NAME=bot[bot]\n'* ]]
  [[ $e == *$'\nSBXI_GIT_EMAIL=bot@example.com\n'* ]]
}

# --- validation (CFG-10 to CFG-12) ---

# Runs pm start with the broker fixture and one changed variable $1=$2; the
# message names the key of $1 (SBXCTR_GH_APPS_TOKEN_REPOS: gh_apps_token_repos)
expect_config_error() {
  local key=${1#SBXCTR_}
  key=${key,,}
  run env "$1=$2" "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"$key"* ]] || { echo "no $key in: $output" >&2; return 1; }
  no_compose_call
}

@test "broker config: invalid values die before compose runs" {
  broker_fixture
  expect_config_error SBXCTR_BROKER maybe
  expect_config_error SBXCTR_GH_APPS_TOKEN_REPOS 'a b'
  expect_config_error SBXCTR_GH_APPS_TOKEN_REPOS 'a,,b'
  expect_config_error SBXCTR_GH_APPS_TOKEN_REPOS '.'
  expect_config_error SBXCTR_GH_APPS_TOKEN_REPOS 'a,..'
  expect_config_error SBXCTR_BROKER_REFRESH 18446744073709551916
  expect_config_error SBXCTR_BROKER_KEY_TIMEOUT 18446744073709551626
  expect_config_error SBXCTR_BROKER_REFRESH 299
  expect_config_error SBXCTR_BROKER_REFRESH 3301
  expect_config_error SBXCTR_BROKER_REFRESH x
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 0
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 0h
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 4w
  expect_config_error SBXCTR_GIT_AUTHOR bot
  expect_config_error SBXCTR_GH_APPS_INSTALLATION_ID 12a
  expect_config_error SBXCTR_BROKER_KEY_TIMEOUT 9
  expect_config_error SBXCTR_BROKER_KEY_TIMEOUT 601
}

@test "broker config: invalid permissions die (CFG-11)" {
  broker_fixture
  expect_config_error SBXCTR_GH_APPS_TOKEN_PERMS 'contents'
  expect_config_error SBXCTR_GH_APPS_TOKEN_PERMS 'contents:owner'
  expect_config_error SBXCTR_GH_APPS_TOKEN_PERMS 'Contents:read'
  expect_config_error SBXCTR_GH_APPS_TOKEN_PERMS 'contents:read,contents:write'
  expect_config_error SBXCTR_GH_APPS_TOKEN_PERMS 'contents:read,'
  expect_config_error SBXCTR_GH_APPS_TOKEN_PERMS 'a-b:read'
}

@test "broker config: a missing client ID or installation ID dies" {
  broker_fixture
  write_conf '[container.broker]' 'gh_apps_installation_id = "12345"'
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"gh_apps_client_id is not set; set it in [container.broker] of $CONF"* ]]
  write_conf '[container.broker]' 'gh_apps_client_id = "x"'
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"gh_apps_installation_id '' is not a number"* ]]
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
    [[ $(env_of_compose) == *$'\nSBXI_GH_APPS_TOKEN_REPOS=Widgets\n'* ]] || { echo "$url" >&2; return 1; }
  done
}

@test "broker config: no origin dies with a hint to set gh_apps_token_repos" {
  broker_fixture
  git -C "$DEMO/demo" remote remove origin
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"set gh_apps_token_repos in [container.broker]"* ]]
  no_compose_call
  git -C "$DEMO/demo" remote add origin ///
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"set gh_apps_token_repos in [container.broker]"* ]]
}

@test "broker config: an explicit repo needs no origin" {
  broker_fixture
  git -C "$DEMO/demo" remote remove origin
  SBXCTR_GH_APPS_TOKEN_REPOS=x run "$SCRIPT" pm start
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
  [[ "$output" == *'git_app_name is not set; git_author = "app" needs it'* ]]
  SBXCTR_GIT_APP_NAME=bot run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *'git_app_email is not set; git_author = "app" needs it'* ]]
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
    [[ "$output" == *"config policy --diff"* ]]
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

@test "broker on: gh_apps_key_file and an unreadable identity are checked" {
  broker_fixture
  SBXCTR_GH_APPS_KEY_FILE=$TMP/none run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/none"*"set gh_apps_key_file in [container.broker]"* ]]
  SBXCTR_AGE_IDENTITY=$TMP/noid run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/noid"*"check age_identity in [container.broker]"* ]]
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
  write_conf '[container.broker]' 'gh_apps_installation_id = "bad"'
  git -C "$DEMO/demo" config --unset user.name
  local c
  for c in stop down ps build proxy-restart; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 0 ] || { echo "$c: $output" >&2; return 1; }
    [[ "$(compose_var COMPOSE_FILE)" == *cfg-02-broker.yaml* ]]
  done
}

@test "broker on: an invalid broker dies for ps, but stop and down treat it as on" {
  broker_fixture
  SBXCTR_BROKER=maybe run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"broker is 'maybe'; use \"on\" or \"off\""* ]]
  no_compose_call
  SBXCTR_BROKER=maybe run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [[ "$(compose_var COMPOSE_FILE)" == *cfg-02-broker.yaml* ]]
  SBXCTR_BROKER=maybe run "$SCRIPT" pm down
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "down -v" ]
}

@test "broker on: an age identity for a YubiKey needs age-plugin-yubikey on PATH" {
  broker_fixture
  printf '# AGE-PLUGIN-YUBIKEY-1ABC\n' >"$TMP/id.txt"
  SBXCTR_AGE_IDENTITY=$TMP/id.txt run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *age-plugin-yubikey* ]]
  no_compose_call
  printf '#!/usr/bin/env bash\n' >"$TMP/stubs/age-plugin-yubikey"
  chmod +x "$TMP/stubs/age-plugin-yubikey"
  SBXCTR_AGE_IDENTITY=$TMP/id.txt run "$SCRIPT" pm up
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
  SBXCTR_AGE_IDENTITY=$TMP/id.txt run "$SCRIPT" pm up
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
  [ "${lines[1]}" = "docker-compose start proxy token-broker" ]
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

@test "broker on: pm up with a running, unchanged broker skips the key load (F1)" {
  broker_fixture
  export STUB_BROKER_RUNNING=1
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose up -d token-broker" ]
  [ "${lines[2]}" = "docker-compose up -d" ]
  [ ${#lines[@]} -eq 3 ]
  log_lacks age
  log_lacks key-stdin
}

@test "broker on: pm up loads the key when the broker container was recreated" {
  broker_fixture
  export STUB_BROKER_RUNNING=1 STUB_BROKER_IDS="id1 id2"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  grep -q '^age -d ' "$STUB_LOG"
  grep -q '^key-stdin: FAKE-KEY' "$STUB_LOG"
}

@test "broker on: pm start with a running broker skips the key load (F1)" {
  broker_fixture
  export STUB_BROKER_RUNNING=1
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose start proxy token-broker" ]
  [ "${lines[2]}" = "docker-compose start" ]
  [ ${#lines[@]} -eq 3 ]
  log_lacks age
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
  [[ "$output" == *'broker-restart needs broker = "on"'* ]]
  no_compose_call
}

@test "broker-restart rejects arguments" {
  run --separate-stderr "$SCRIPT" pm broker-restart extra
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"pm broker-restart: unexpected argument 'extra'"* ]]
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

@test "broker on: pm test exports SBXI_BROKER=on to the acceptance script" {
  broker_fixture
  printf '#!/usr/bin/env bash\necho "broker=${SBXI_BROKER-}"\n' >"$SBX/tests/acceptance.sh"
  chmod +x "$SBX/tests/acceptance.sh"
  run "$SCRIPT" pm test
  [ "$status" -eq 0 ]
  output_has_line "broker=on"
  write_proj '[general]' 'broker = "off"'
  run "$SCRIPT" pm test
  output_has_line "broker="
}

@test "broker off: stop and down still remove an existing broker container (F5)" {
  export STUB_BROKER_EXISTS=1
  run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [[ $(compose_call) == *"COMPOSE_FILE="*":$SBX/cfg-02-broker.yaml:"* ]]
  [ "$(compose_args)" = stop ]
  run "$SCRIPT" pm down
  [[ $(compose_call) == *":$SBX/cfg-02-broker.yaml:"* ]]
  [ "$(compose_args)" = "down -v" ]
}

@test "broker off: stop and down keep the version 5 files without a broker container (F5)" {
  run "$SCRIPT" pm stop
  [[ $(compose_call) != *cfg-02-broker.yaml* ]]
  run "$SCRIPT" pm down
  [[ $(compose_call) != *cfg-02-broker.yaml* ]]
}

@test "broker off: up and ps ignore an existing broker container (F5)" {
  export STUB_BROKER_EXISTS=1
  run "$SCRIPT" pm ps
  [[ $(compose_call) != *cfg-02-broker.yaml* ]]
}

# --- exec --service broker (CMD-12) ---

@test "exec: --service broker with the broker off dies with a broker hint (F4)" {
  run "$SCRIPT" exec --service broker true </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *'broker = "on"'* ]]
  log_lacks podman
}

@test "exec: --service broker with the broker on runs in <name>.token-broker (F4)" {
  broker_fixture
  run "$SCRIPT" exec --service broker true </dev/null
  [ "$status" -eq 0 ]
  grep -q '^podman exec -i demo.token-broker true$' "$STUB_LOG"
}

# --- config show scope and validate (F2, F3) ---

@test "config show --user and --project read the most specific section (F2)" {
  write_conf '[general]' 'git_author = "host"' '[container.agent]' 'git_author = "app"'
  run "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  grep -Eq '^git_author +app +user$' <<<"$output"
  write_proj '[general]' 'git_author = "host"' '[container.agent]' 'git_author = "app"'
  run "$SCRIPT" config show --project
  grep -Eq '^git_author +app +project$' <<<"$output"
}

@test "config validate --project sees broker from the user file (F3)" {
  write_conf '[general]' 'broker = "on"'
  mkdir -p "$DEMO/mounts/.config/gh"
  write_mounts_file .config/gh
  run "$SCRIPT" config validate --project
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning"*".config/gh"*"broker"* ]]
}

@test "config validate --project does not count or print user file problems (F3)" {
  write_conf '[general]' 'broker = "on"' 'bogus_key = "x"'
  run "$SCRIPT" config validate --project
  [ "$status" -eq 0 ]
  [[ "$output" != *bogus_key* ]]
}

# --- config validate warning (CMD-20) ---

@test "config validate: the broker on warns about a .config/gh mount" {
  broker_fixture
  local t
  for t in .config .config/gh .config/gh/hosts.yml; do
    mkdir -p "$DEMO/mounts/$t"
    write_mounts_file "$t"
    run "$SCRIPT" config validate
    [ "$status" -eq 0 ]
    [[ "$output" == *"warning"*"$t"*"broker"* ]] || { echo "$t: $output" >&2; return 1; }
    [ "$(grep -c "warning" <<<"$output")" -eq 1 ] || { echo "$t: $output" >&2; return 1; }
  done
}

@test "config validate: no broker warning when the broker is off or the mount is elsewhere" {
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.claude" "$DEMO/mounts/.config/other"
  write_mounts_file .config/gh
  run "$SCRIPT" config validate
  [[ "$output" != *broker* ]]
  broker_fixture
  write_mounts_file .claude .config/other
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *"warning"* ]]
}

# --- version label (CMD-30) ---

@test "version: -v, --version, and usage print the label 5-toml_conf_broker" {
  run "$SCRIPT" -v
  [ "$output" = "sbxctr.sh version 5-toml_conf_broker" ]
  grep -qx 'readonly VERSION=5-toml_conf_broker' "$SCRIPT"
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
  # Load only the real function, then read a tagged and a plain version
  eval "$(sed -n '/^script_version() {$/,/^}$/p' "$SCRIPT")"
  [ "$(script_version "$SCRIPT")" = 5-toml_conf_broker ]
  printf 'readonly VERSION=4\n' >"$TMP/plain.sh"
  [ "$(script_version "$TMP/plain.sh")" = 4 ]
}
