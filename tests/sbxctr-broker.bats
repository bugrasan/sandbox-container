#!/usr/bin/env bats
# Tests of the GitHub token broker options of sbxctr.sh (spec sections 6 to
# 10): keys, defaults, COMPOSE_FILE, command sequences, macOS; stubbed tools.
# Layout v2 (version 8): gh_apps_token_repos is required in the project file
# (CFG-10), the listener check reads the effective squid.conf (RS-02), build
# needs a build key (BI-04), and the keys live in [broker] and [proxy] (S13)
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
}

teardown() {
  cleanup_held
  teardown_fixture
}

# A custom agent Dockerfile and [agent] build (BI-01), so build and up
# --build have a service to build
custom_image() {
  mkdir -p "$LOCAL/images/agent"
  printf 'FROM scratch\n' >"$LOCAL/images/agent/Dockerfile"
  set_key agent build sbx-local/images/agent
}

# --- keys, scope, and precedence (CFG-01) ---

@test "broker config: S13.1 a broker key in [project] warns and is skipped" {
  broker_fixture
  write_broker_proj '[project]' 'broker_refresh = "600"'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [[ "$output" == *"$PROJFILE:5: 'broker_refresh' is not a key of [project]"$'\nhint: move it to [broker]'* ]]
  [[ $(env_of_compose) == *$'\nSBXI_BROKER_REFRESH=2700\n'* ]]
}

@test "broker config: the project file may hold the app keys in [broker] (D6)" {
  broker_fixture
  write_conf '[broker]' 'gh_apps_installation_id = "12345"'
  write_broker_proj 'gh_apps_client_id = "Iv1.proj"'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* ]]
  [[ $(env_of_compose) == *$'\nSBXI_GH_APPS_CLIENT_ID=Iv1.proj\n'* ]]
}

@test "broker config: S13 config show reads [broker] and [agent], project before user" {
  write_conf '[broker]' 'broker_refresh = "900"' 'gh_apps_client_id = "Iv1.user"' \
    '[agent]' 'git_app_name = "bot"'
  write_proj '[broker]' 'enabled = "on"' 'gh_apps_client_id = "Iv1.proj"' \
    '[agent]' 'git_author = "app"'
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^broker\.gh_apps_client_id +Iv1\.proj +project$' <<<"$output"
  grep -Eq '^broker\.broker_refresh +900 +user$' <<<"$output"
  grep -Eq '^agent\.git_app_name +bot +user$' <<<"$output"
  grep -Eq '^agent\.git_author +app +project$' <<<"$output"
  grep -Eq '^broker\.enabled +on +project$' <<<"$output"
  grep -Eq '^broker\.broker_max_runtime +4h +default$' <<<"$output"
}

@test "broker config: the marker template lists the broker keys commented out" {
  cd "$DEMO"
  run "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  output_has_line '#enabled = "off"'
  output_has_line '#broker_refresh = "2700"'
}

@test "broker config: env beats project file beats user file; empty counts as unset" {
  broker_fixture
  write_conf '[broker]' 'gh_apps_client_id = "Iv1.abc"' \
    'gh_apps_installation_id = "12345"' 'broker_refresh = "1000"'
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  grep -q 'REFRESH=1000' <(env_of_compose)
  write_broker_proj 'broker_refresh = "1500"'
  run "$SCRIPT" pm start
  grep -q 'REFRESH=1500' <(env_of_compose)
  SBXCTR_BROKER_REFRESH=2000 run "$SCRIPT" pm start
  grep -q 'REFRESH=2000' <(env_of_compose)
  SBXCTR_BROKER_REFRESH= run "$SCRIPT" pm start
  grep -q 'REFRESH=1500' <(env_of_compose)
}

# --- compose environment (CFG-20, BR-60, BR-62, BR-66) ---

# The variables exported to the last compose call, from the stub's log; the
# trailing sentinel keeps the last variable's newline from being stripped
env_of_compose() {
  cat "$STUB_LOG.env"
  echo end
}

@test "broker off: COMPOSE_FILE has no broker file and the environment no broker variables" {
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  # RS-04: the generated image override is always last, outside sbx-base/
  local cf
  cf=$(compose_var COMPOSE_FILE)
  [ "${cf%:*}" = "$BASE/compose.yaml:$BASE/compose.podman.yaml:$BASE/compose.mounts.yaml" ]
  [[ ${cf##*:} != "$BASE"/* ]]
  run ! grep -Eq 'SBXI_(G|BROKER)' "$STUB_LOG.env"
  log_lacks age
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
  [[ $e == *$'\nSBXI_BROKER_REVOKE_GRACE=600\n'* ]]
  # BR-66: the git identity does not depend on the broker (WS-08)
  [[ $e != *SBXI_GIT_* ]]
  [[ $e == *$'\nSBXI_GH_APPS_TOKEN_PERMS_JSON={"contents":"write","pull_requests":"write","issues":"write","actions":"read","checks":"read","statuses":"read"}\n'* ]]
}

@test "broker on: explicit values are exported" {
  broker_fixture
  set_key broker gh_apps_token_repos a,b.c
  export SBXCTR_GH_APPS_TOKEN_PERMS=contents:read,workflows:write \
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

# --- validation (CFG-10 to CFG-12) ---

# Runs pm start with the broker fixture and one changed variable $1=$2; the
# message names the key of $1 (SBXCTR_BROKER_REFRESH: broker_refresh)
expect_config_error() {
  local key=${1#SBXCTR_}
  key=${key,,}
  # [broker] enabled messages name the key without its section prefix
  [ "$key" = broker_enabled ] && key=enabled
  run env "$1=$2" "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"$key"* ]] || { echo "no $key in: $output" >&2; return 1; }
  no_compose_call
}

@test "broker config: invalid values die before compose runs" {
  broker_fixture
  expect_config_error SBXCTR_BROKER_ENABLED maybe
  expect_config_error SBXCTR_BROKER_REFRESH 18446744073709551916
  expect_config_error SBXCTR_BROKER_KEY_TIMEOUT 18446744073709551626
  expect_config_error SBXCTR_BROKER_REFRESH 299
  expect_config_error SBXCTR_BROKER_REFRESH 3301
  expect_config_error SBXCTR_BROKER_REFRESH x
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 0h
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 00
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 0s
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 0d
  expect_config_error SBXCTR_BROKER_MAX_RUNTIME 4w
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
  write_conf '[broker]' 'gh_apps_installation_id = "12345"'
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"gh_apps_client_id is not set"$'\n'"hint: set it in [broker] of $CONF"* ]]
  write_conf '[broker]' 'gh_apps_client_id = "x"'
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"gh_apps_installation_id '' is not a number"* ]]
  no_compose_call
}

@test "broker config: invalid gh_apps_token_repos die before compose runs (CFG-10)" {
  broker_fixture
  local v
  for v in 'a b' 'a,,b' '.' 'a,..'; do
    set_key broker gh_apps_token_repos "$v"
    run "$SCRIPT" pm start
    [ "$status" -eq 1 ] || { echo "$v: status $status" >&2; return 1; }
    [[ "$output" == *"gh_apps_token_repos '$v' is invalid"* ]] || { echo "$v: $output" >&2; return 1; }
  done
  no_compose_call
}

# CFG-10: the error of a missing gh_apps_token_repos and its hint
REPOS_UNSET='[broker] gh_apps_token_repos is not set'
REPOS_HINT='list the repos the token may use, for example gh_apps_token_repos = "repo1,repo2" under [broker] in sbxctr.toml'

@test "broker config: CFG-10 AD-80 without gh_apps_token_repos every checking command exits 1" {
  broker_fixture
  # the origin of the working_dir repo is no default (WS-05)
  write_proj '[broker]' 'enabled = "on"' '[agent]' 'working_dir = "/workspaces/demo"'
  local c
  for c in up start broker-restart broker-check; do
    run --separate-stderr "$SCRIPT" "$c"
    assert_error_hint "$REPOS_UNSET" "$REPOS_HINT" || { echo "$c" >&2; return 1; }
  done
  no_compose_call
}

@test "broker config: CFG-10 the broker on in the user file needs gh_apps_token_repos too" {
  broker_fixture
  write_proj '# no broker keys'
  set_user_key broker enabled on
  run --separate-stderr "$SCRIPT" pm start
  assert_error_hint "$REPOS_UNSET" "$REPOS_HINT"
}

@test "broker config: CFG-10 gh_apps_token_repos in the user file warns and is skipped" {
  broker_fixture
  write_proj '[broker]' 'enabled = "on"'
  write_conf '[broker]' 'gh_apps_token_repos = "x"' 'gh_apps_client_id = "Iv1.abc"' \
    'gh_apps_installation_id = "12345"'
  run --separate-stderr "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  warned "$CONF:2: 'gh_apps_token_repos' is a project setting" \
    "put it in the sbxctr.toml of the project"
  stderr_has_line "sbxctr.sh: error: $REPOS_UNSET"
  no_compose_call
}

@test "broker config: CFG-10 RV-12 gh_apps_token_repos has no environment variable" {
  broker_fixture
  export SBXCTR_GH_APPS_TOKEN_REPOS=x SBXCTR_BROKER_GH_APPS_TOKEN_REPOS=x none=x
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  [[ $(env_of_compose) == *$'\nSBXI_GH_APPS_TOKEN_REPOS=widgets\n'* ]]
  write_proj '[broker]' 'enabled = "on"'
  run --separate-stderr "$SCRIPT" pm start
  assert_error_hint "$REPOS_UNSET" "$REPOS_HINT"
}

@test "broker config: CFG-10 stop, down, and ps work without gh_apps_token_repos" {
  broker_fixture
  write_proj '[broker]' 'enabled = "on"'
  local c
  for c in stop down ps; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 0 ] || { echo "$c: $output" >&2; return 1; }
    [[ "$(compose_var COMPOSE_FILE)" == *compose.broker.yaml* ]]
  done
}

# --- checks before up, start, and broker-restart (CFG-21, PRX-07) ---

@test "broker on: up without the broker listener in squid.conf exits 1 (PRX-07)" {
  broker_fixture
  make_shadow squid.conf
  sed -i '/^http_port 127.0.0.1:3129 name=broker/d' "$LOCAL/squid.conf"
  local c
  for c in up start broker-restart; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *"sbx-local/squid.conf has no broker listener (http_port 127.0.0.1:3129 name=broker)"$'\n'"hint: add the listener of the base file; see 'sbxctr.sh diff squid.conf'"* ]] ||
      { echo "$c: $output" >&2; return 1; }
  done
  no_compose_call
  log_lacks age
}

@test "RS-02 broker on: a base squid.conf without the listener names update (PRX-07)" {
  broker_fixture
  base_unlock
  sed -i '/^http_port 127.0.0.1:3129 name=broker/d' "$BASE/squid.conf"
  base_lock
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbx-base/squid.conf has no broker listener (http_port 127.0.0.1:3129 name=broker)"$'\n'"hint: run 'sbxctr.sh update --base'"* ]]
  no_compose_call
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
  [[ "$output" == *"$TMP/none"*"set gh_apps_key_file in [broker]"* ]]
  SBXCTR_AGE_IDENTITY=$TMP/noid run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/noid"*"check age_identity in [broker]"* ]]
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
  custom_image
  make_shadow squid.conf
  sed -i '/^http_port 127.0.0.1:3129 name=broker/d' "$LOCAL/squid.conf"
  rm "$TMP/stubs/age"
  hide_command age
  local c
  for c in stop down ps build; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 0 ] || { echo "$c: $output" >&2; return 1; }
  done
}

@test "broker on: stop, down, ps, build, and proxy-restart ignore invalid settings (CMD-04)" {
  broker_fixture
  custom_image
  write_conf '[broker]' 'gh_apps_installation_id = "bad"'
  set_key broker gh_apps_token_repos 'a b'
  local c
  for c in stop down ps proxy-restart; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 0 ] || { echo "$c: $output" >&2; return 1; }
    [[ "$(compose_var COMPOSE_FILE)" == *compose.broker.yaml* ]]
  done
  run "$SCRIPT" pm build
  [ "$status" -eq 0 ] || { echo "build: $output" >&2; return 1; }
}

@test "broker on: an invalid broker dies for ps, but stop and down treat it as on" {
  broker_fixture
  SBXCTR_BROKER_ENABLED=maybe run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"'maybe'"* && "$output" == *$'\nhint: '* ]]
  no_compose_call
  SBXCTR_BROKER_ENABLED=maybe run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [[ "$(compose_var COMPOSE_FILE)" == *compose.broker.yaml* ]]
  SBXCTR_BROKER_ENABLED=maybe run "$SCRIPT" pm down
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
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[0]}" = "systemctl --user start podman.socket" ]
  [ "${lines[1]}" = "docker-compose up -d proxy" ]
  [ "${lines[2]}" = "docker-compose up -d --no-deps broker" ]
  [ "${lines[3]}" = "age -d $HOME/.config/sbxctr/gh-app.pem.age" ]
  [ "${lines[4]}" = "docker-compose exec -T broker broker-load-key" ]
  [ "${lines[5]}" = "key-stdin: FAKE-KEY" ]
  [ "${lines[6]}" = "docker-compose up -d" ]
  [ ${#lines[@]} -eq 7 ]
  [[ $(probe_states) == "waiting serving"* ]]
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
  [ "${lines[-1]}" = "docker-compose stop broker" ]
  run ! grep -qx 'docker-compose up -d' <(call_log)
}

@test "broker on: a failing age stops the broker and never starts the agent" {
  broker_fixture
  export STUB_AGE_RC=1
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"key load failed; the agent was not started"* ]]
  [ "$(compose_args)" = "stop broker" ]
}

@test "broker on: pm start starts the proxy, then the broker, loads the key, starts all" {
  broker_fixture
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose start proxy" ]
  [[ "${lines[2]}" == "docker-compose start "*broker ]]
  [ "${lines[3]}" = "age -d $HOME/.config/sbxctr/gh-app.pem.age" ]
  [ "${lines[4]}" = "docker-compose exec -T broker broker-load-key" ]
  [ "${lines[5]}" = "key-stdin: FAKE-KEY" ]
  [ "${lines[6]}" = "docker-compose start" ]
  [ ${#lines[@]} -eq 7 ]
}

@test "broker on: pm start with a key-load failure does not start the agent" {
  broker_fixture
  export STUB_BROKER_RC=1
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [ "$(compose_args)" = "stop broker" ]
}

@test "broker on: pm up with a running, unchanged broker skips the key load (F1)" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose up -d proxy" ]
  [ "${lines[2]}" = "docker-compose up -d --no-deps broker" ]
  [ "${lines[3]}" = "docker-compose up -d" ]
  [ ${#lines[@]} -eq 4 ]
  log_lacks age
  log_lacks key-stdin
}

@test "broker on: pm up loads the key when the broker container was recreated" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_BROKER_UP_RECREATES=1
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  grep -q '^age -d ' "$STUB_LOG"
  grep -q '^key-stdin: FAKE-KEY' "$STUB_LOG"
}

@test "broker on: pm start with a running broker skips the key load (F1)" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  run "$SCRIPT" pm start
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose start proxy" ]
  [ "${lines[2]}" = "docker-compose start" ]
  [ ${#lines[@]} -eq 3 ]
  log_lacks age
}

@test "broker on: pm broker-restart recreates the broker and loads the key" {
  broker_fixture
  run "$SCRIPT" pm broker-restart
  [ "$status" -eq 0 ]
  run call_log
  [ "${lines[1]}" = "docker-compose up -d --no-deps --force-recreate broker" ]
  [ "${lines[2]}" = "age -d $HOME/.config/sbxctr/gh-app.pem.age" ]
  [ "${lines[3]}" = "docker-compose exec -T broker broker-load-key" ]
  [ ${#lines[@]} -eq 5 ]
}

@test "broker on: a key-load failure of broker-restart stops the broker" {
  broker_fixture
  export STUB_BROKER_RC=1
  run "$SCRIPT" pm broker-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *"key load failed; the broker was stopped"* ]]
  [ "$(compose_args)" = "stop broker" ]
}

@test "broker on: the top-level broker-restart forwards to pm" {
  broker_fixture
  run "$SCRIPT" broker-restart
  [ "$status" -eq 0 ]
  grep -q '^docker-compose up -d --no-deps --force-recreate broker ' "$STUB_LOG"
}

@test "broker off: broker-restart exits 1 and runs nothing" {
  run "$SCRIPT" pm broker-restart
  [ "$status" -eq 1 ]
  [ "$output" = 'sbxctr.sh: error: the broker is off
hint: set [broker] enabled = "on" in sbxctr.toml or config.toml' ] || { echo "$output" >&2; return 1; }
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
  custom_image
  run "$SCRIPT" pm stop
  [ "$(compose_args)" = stop ]
  run "$SCRIPT" pm down
  [ "$(compose_args)" = "down -v" ]
  run "$SCRIPT" pm ps
  [ "$(compose_args)" = "$PS_ARGS" ]
  : >"$STUB_LOG"
  run "$SCRIPT" pm build
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "build agent" ]
}

@test "broker on: down --now warns about token revocation and still runs" {
  broker_fixture
  run --separate-stderr "$SCRIPT" pm down --now
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "down -v --timeout 3" ]
  [[ "$stderr" == *"warning: down --now can stop the broker before it revokes its token"* ]]
  run --separate-stderr "$SCRIPT" down --now
  [[ "$stderr" == *"warning: down --now can stop the broker before it revokes its token"* ]]
}

@test "broker on: plain down prints no down --now warning" {
  broker_fixture
  run --separate-stderr "$SCRIPT" pm down
  [ "$(compose_args)" = "down -v" ]
  [[ "$stderr" != *"down --now"* ]]
}

@test "broker off: down --now warns when a broker container exists from an earlier run" {
  export STUB_BROKER_EXISTS=1
  run --separate-stderr "$SCRIPT" pm down --now
  [ "$status" -eq 0 ]
  [[ $(compose_call) == *":$BASE/compose.broker.yaml:"* ]]
  [ "$(compose_args)" = "down -v --timeout 3" ]
  [[ "$stderr" == *"warning: down --now can stop the broker before it revokes its token"* ]]
}

@test "broker off: down --now without a broker container prints no warning" {
  run --separate-stderr "$SCRIPT" pm down --now
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "down -v --timeout 3" ]
  [[ "$stderr" != *warning* ]]
}

@test "broker on: pm test exports SBXI_BROKER=on to the acceptance script" {
  broker_fixture
  make_shadow acceptance.sh
  printf 'echo "broker=${SBXI_BROKER-}"\n' >"$LOCAL/acceptance.sh"
  run "$SCRIPT" pm test
  [ "$status" -eq 0 ]
  output_has_line "broker=on"
  write_proj '[broker]' 'enabled = \"off\"'
  run "$SCRIPT" pm test
  output_has_line "broker="
}

@test "broker off: stop and down still remove an existing broker container (F5)" {
  export STUB_BROKER_EXISTS=1
  run "$SCRIPT" pm stop
  [ "$status" -eq 0 ]
  [[ $(compose_call) == *"COMPOSE_FILE="*":$BASE/compose.broker.yaml:"* ]]
  [ "$(compose_args)" = stop ]
  run "$SCRIPT" pm down
  [[ $(compose_call) == *":$BASE/compose.broker.yaml:"* ]]
  [ "$(compose_args)" = "down -v" ]
}

@test "broker off: stop and down keep the version 5 files without a broker container (F5)" {
  run "$SCRIPT" pm stop
  [[ $(compose_call) != *compose.broker.yaml* ]]
  run "$SCRIPT" pm down
  [[ $(compose_call) != *compose.broker.yaml* ]]
}

@test "broker off: up and ps ignore an existing broker container (F5)" {
  export STUB_BROKER_EXISTS=1
  run "$SCRIPT" pm ps
  [[ $(compose_call) != *compose.broker.yaml* ]]
}

# --- exec --service broker (CMD-12) ---

@test "exec: --service broker with the broker off dies with a broker hint (F4)" {
  run "$SCRIPT" exec --service broker true </dev/null
  [ "$status" -eq 1 ]
  [ "$output" = 'sbxctr.sh: error: the broker is off
hint: set [broker] enabled = "on" in sbxctr.toml or config.toml' ] || { echo "$output" >&2; return 1; }
  log_lacks podman
}

@test "exec: --service broker with the broker on runs in <name>.broker (F4)" {
  broker_fixture
  run "$SCRIPT" exec --service broker true </dev/null
  [ "$status" -eq 0 ]
  grep -q '^podman exec -i demo.broker true$' "$STUB_LOG"
}

# --- config show scope and validate (F2, F3) ---

@test "config show --user and --project read git_author from [agent] (F2, S13)" {
  write_conf '[agent]' 'git_author = "app"'
  run "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  grep -Eq '^agent\.git_author +app +user$' <<<"$output"
  write_proj '[agent]' 'git_author = "app"'
  run "$SCRIPT" config show --project
  grep -Eq '^agent\.git_author +app +project$' <<<"$output"
}

@test "config validate --project sees broker from the user file (F3)" {
  broker_fixture
  mkdir -p "$DEMO/mnt-home/.config/gh"
  write_mounts_file .config/gh
  run "$SCRIPT" config validate --project
  [ "$status" -eq 0 ]
  # OUT-08: a warning (the old line or a status line), never an error
  [[ "$output" == *".config/gh"*"broker"* ]]
  [ "$(error_count)" -eq 0 ]
}

@test "config validate --project does not count or print user file problems (F3)" {
  broker_fixture
  write_conf '[broker]' 'enabled = "on"' 'bogus_key = "x"' \
    'gh_apps_client_id = "Iv1.abc"' 'gh_apps_installation_id = "12345"'
  run "$SCRIPT" config validate --project
  [ "$status" -eq 0 ]
  [[ "$output" != *bogus_key* ]]
}

# --- config validate warning (CMD-20) ---

@test "config validate: the broker on warns about a .config/gh mount (OUT-08 O69)" {
  broker_fixture
  local t
  for t in .config .config/gh .config/gh/hosts.yml; do
    mkdir -p "$DEMO/mnt-home/$t"
    write_mounts_file "$t"
    run "$SCRIPT" config validate
    [ "$status" -eq 0 ]
    # O69: one Warning status line with the old text as details
    [ "$(grep -cx -- "$t Warning mount can expose personal gh credentials, which bypass the broker" <<<"$output")" -eq 1 ] ||
      { echo "$t: $output" >&2; return 1; }
    lacks_line_re 'warning: ' || { echo "$t" >&2; return 1; }
    [ "$(error_count)" -eq 0 ] || { echo "$t: $output" >&2; return 1; }
  done
}

@test "config validate: no broker warning when the broker is off or the mount is elsewhere" {
  mkdir -p "$DEMO/mnt-home/.config/gh" "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.config/other"
  write_mounts_file .config/gh
  run "$SCRIPT" config validate
  [[ "$output" != *broker* ]]
  broker_fixture
  write_mounts_file .claude .config/other
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *"warning"* && "$output" != *"gh credentials"* ]]
}

# --- config validate broker check (CF-56 to CF-58) ---

@test "config validate: the broker on with a missing client ID is an error (CF-56)" {
  broker_fixture
  write_conf '[broker]' 'gh_apps_installation_id = "12345"'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "gh_apps_client_id is not set"
  [[ "$output" != *"broker settings OK"* ]]
}

@test "config validate: the broker on with a missing key file is an error (CF-56)" {
  broker_fixture
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "key file $HOME/.config/sbxctr/gh-app.pem.age is not a readable file"
}

@test "config validate: an invalid broker_refresh exits 1 (CF-56)" {
  broker_fixture
  write_conf '[broker]' 'gh_apps_client_id = "Iv1.abc"' \
    'gh_apps_installation_id = "12345"' 'broker_refresh = "5"'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "broker_refresh '5' is invalid"
}

@test "config validate: no gh_apps_token_repos is one error line with its fix (CFG-10 CF-56)" {
  broker_fixture
  write_proj '[broker]' 'enabled = "on"'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_status "settings Error $REPOS_UNSET" "$REPOS_HINT"
  [ "$(error_count)" -eq 1 ]
}

@test "config validate: every broker problem is its own error line (D3)" {
  broker_fixture
  write_conf '[broker]' 'gh_apps_installation_id = "12345"' \
    'broker_refresh = "5"'
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "gh_apps_client_id is not set"
  output_has_error_start "broker_refresh '5' is invalid"
  output_has_error_start "key file $HOME/.config/sbxctr/gh-app.pem.age is not a readable file"
  [[ "$output" != *"broker_revoke_grace"* ]]
  [[ "$output" != *"broker settings OK"* ]]
}

@test "config validate: broker problems do not stop the other checks (D3)" {
  broker_fixture
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  write_broker_proj 'bogus_key = "x"'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *bogus_key* ]]
  output_has_error_start "key file"
}

@test "broker on: up and start report all broker problems in one run (D4)" {
  broker_fixture
  write_conf '[broker]' 'gh_apps_installation_id = "12345"'
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  local c
  for c in up start broker-restart; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *"gh_apps_client_id is not set"$'\n'"hint: set it in [broker] of $CONF"* ]]
    [[ "$output" == *"key file $HOME/.config/sbxctr/gh-app.pem.age is not a readable file"* ]]
  done
  no_compose_call
}

@test "broker on: no gh_apps_token_repos and invalid permissions are both reported (D3)" {
  broker_fixture
  write_proj '[broker]' 'enabled = "on"'
  SBXCTR_GH_APPS_TOKEN_PERMS='contents:owner' run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"$REPOS_UNSET"$'\n'"hint: $REPOS_HINT"* ]]
  [[ "$output" == *"gh_apps_token_perms entry 'contents:owner' is invalid"* ]]
  [ "$(grep -c "gh_apps_token_repos is not set" <<<"$output")" -eq 1 ]
}

@test "O99 a permission listed twice has its fix in validate and as the hint of up" {
  broker_fixture
  export SBXCTR_GH_APPS_TOKEN_PERMS=contents:read,contents:write
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_status "settings Error gh_apps_token_perms lists 'contents' twice" \
    "remove one of them"
  run --separate-stderr "$SCRIPT" up
  assert_error_hint "gh_apps_token_perms lists 'contents' twice" 'remove one of them'
}

@test "config validate: complete broker settings print broker settings OK (CF-57)" {
  broker_fixture
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_line "broker settings OK"
}

@test "config validate: the broker off prints no broker line (CF-57)" {
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *"broker settings"* ]]
}

@test "config validate --user: the broker on skips the broker check (CF-58)" {
  write_conf '[broker]' 'enabled = "on"'
  run "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [[ "$output" != *"broker settings"* && "$output" != *gh_apps_client_id* ]]
}

@test "broker config: start with a missing key file dies before compose" {
  broker_fixture
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  run "$SCRIPT" pm start
  [ "$status" -eq 1 ]
  [[ "$output" == *"key file $HOME/.config/sbxctr/gh-app.pem.age is not a readable file"* ]]
  no_compose_call
}

# --- version label (CMD-30) ---

@test "usage: lists broker-restart, broker-check, and doctor" {
  run "$SCRIPT" -h
  output_has_word broker-restart
  output_has_word broker-check
  output_has_word doctor
}

# --- S1 states, actions, and waits (CMD-31, CMD-32; TST-08) ---
# The stub keeps a broker state machine (tests/sbxctr-helpers.bash); the waits
# run on a fake clock, so they end at once

# The compose call that starts the rest of the sandbox
REST_UP='^docker-compose up -d( --build)?$'
REST_START='^docker-compose start$'

# Asserts that a wait ran on the fake clock for the timeout $1 seconds, but
# for not much longer
assert_waited() {
  local t
  t=$(sleep_total)
  { [ "$t" -ge "$1" ] && [ "$t" -le $(($1 * 4)) ]; } || {
    echo "slept $t s; expected about $1 s" >&2
    return 1
  }
}

# Asserts the failure of a wait: exit 1, the broker log hint, the broker
# stopped, and no start of the agent
assert_broker_wait_failed() {
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  [[ $output == *"see 'podman logs $(sbxi_name).broker'"* ]] || {
    echo "no broker log hint: $output" >&2
    return 1
  }
  [ "$(log_count '^docker-compose stop broker$')" -ge 1 ]
  [ "$(log_count "$REST_UP|$REST_START")" -eq 0 ]
}

@test "S1 none: up starts the broker, waits for waiting, then loads the key" {
  broker_fixture
  export STUB_BROKER_FRESH=init
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose up -d --no-deps broker$' '^broker-probe: init$' \
    '^broker-probe: waiting$' '^age -d ' \
    '^docker-compose exec -T broker broker-load-key$' \
    '^key-stdin: FAKE-KEY$' '^broker-probe: serving$' "$REST_UP"
  [ "$(log_count '^key-stdin: ')" -eq 1 ]
}

@test "S1 init: up polls for waiting, then loads the key" {
  broker_fixture
  export STUB_BROKER_STATE=init STUB_BROKER_ADVANCE=init:2
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(probe_states) == "init init waiting "* ]]
  assert_order '^broker-probe: waiting$' '^age -d ' 'broker-load-key$' \
    '^broker-probe: serving$' "$REST_UP"
  [ "$(sleep_total)" -ge 1 ]
  [ "$(log_count 'force-recreate|^docker-compose stop')" -eq 0 ]
}

@test "S1 waiting: up loads the key at once" {
  broker_fixture
  export STUB_BROKER_STATE=waiting
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(probe_states) == "waiting serving"* ]]
  assert_order '^broker-probe: waiting$' '^age -d ' 'broker-load-key$' \
    '^key-stdin: FAKE-KEY$' '^broker-probe: serving$' "$REST_UP"
  [ "$(log_count 'force-recreate|^docker-compose stop')" -eq 0 ]
}

@test "S1 minting: up polls until serving and sends no key" {
  broker_fixture
  export STUB_BROKER_STATE=minting STUB_BROKER_ADVANCE=minting:3
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(probe_states) == "minting minting minting serving"* ]]
  [ "$(sleep_total)" -ge 2 ]
  [ "$(log_count '^age |broker-load-key|^key-stdin')" -eq 0 ]
  assert_order '^broker-probe: serving$' "$REST_UP"
}

@test "S1 minting: a broker that reaches none fails with the log hint and no agent" {
  broker_fixture
  export STUB_BROKER_STATE=minting STUB_BROKER_ADVANCE=minting:2:none
  run_sbx pm up
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  [[ $output == *"podman logs $(sbxi_name).broker"* ]]
  [ "$(log_count '^age |broker-load-key|^key-stdin')" -eq 0 ]
  [ "$(log_count "$REST_UP|$REST_START")" -eq 0 ]
}

@test "S1 serving: up loads no key and does not prompt" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(probe_states) == "serving"* ]]
  assert_order '^docker-compose up -d --no-deps broker$' '^broker-probe: serving$' \
    "$REST_UP"
  [ "$(log_count '^age |broker-load-key|^key-stdin|force-recreate|^docker-compose stop')" -eq 0 ]
}

@test "S1 stale: up recreates only the broker, then loads the key" {
  broker_fixture
  export STUB_BROKER_STATE=stale
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose up -d --no-deps broker$' '^broker-probe: stale$' \
    '^docker-compose up -d --force-recreate --no-deps broker$' \
    '^broker-probe: waiting$' '^age -d ' 'broker-load-key$' \
    '^broker-probe: serving$' "$REST_UP"
  [ "$(log_count '^docker-compose stop')" -eq 0 ]
}

@test "S1 serving state file without a socket counts as minting" {
  broker_fixture
  export STUB_BROKER_STATE=serving-nosock STUB_BROKER_ADVANCE=serving-nosock:2:serving
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(probe_states) == "serving-nosock serving-nosock serving"* ]]
  [ "$(sleep_total)" -ge 1 ]
  [ "$(log_count '^age |broker-load-key|^key-stdin|force-recreate')" -eq 0 ]
}

@test "S1 probe errors: two failing state probes are retried" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_PROBE_FAIL=2
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(probe_states) == "error error serving"* ]]
}

@test "S1 probe errors: a probe that keeps failing dies with the broker log hint" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_PROBE_FAIL=always
  run_sbx pm up
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  [[ $output == *"podman logs $(sbxi_name).broker"* ]]
  local n
  n=$(probe_count)
  { [ "$n" -ge 3 ] && [ "$n" -le 4 ]; } || { echo "probes: $n" >&2; return 1; }
  [ "$(log_count '^age |broker-load-key|^key-stdin')" -eq 0 ]
  [ "$(log_count "$REST_UP|$REST_START")" -eq 0 ]
}

@test "S1 timeout: a broker that stays in init is stopped; the hint names its log" {
  broker_fixture
  export SBXCTR_BROKER_KEY_TIMEOUT=10 STUB_BROKER_FRESH=init STUB_BROKER_ADVANCE=init:999
  run_sbx pm up
  assert_broker_wait_failed
  assert_waited 10
  [ "$(log_count '^age |broker-load-key|^key-stdin')" -eq 0 ]
}

@test "S1 timeout: the wait follows broker_key_timeout" {
  broker_fixture
  export SBXCTR_BROKER_KEY_TIMEOUT=25 STUB_BROKER_FRESH=init STUB_BROKER_ADVANCE=init:999
  run_sbx pm up
  assert_broker_wait_failed
  assert_waited 25
}

@test "S1 timeout: a broker that stays in minting is stopped without a key" {
  broker_fixture
  export SBXCTR_BROKER_KEY_TIMEOUT=10 STUB_BROKER_STATE=minting STUB_BROKER_ADVANCE=minting:999
  run_sbx pm up
  assert_broker_wait_failed
  assert_waited 10
  [ "$(log_count '^age |broker-load-key|^key-stdin')" -eq 0 ]
}

@test "S1 timeout: a broker that does not serve after the key load is stopped" {
  broker_fixture
  export SBXCTR_BROKER_KEY_TIMEOUT=10 STUB_BROKER_AFTER_KEY=minting STUB_BROKER_ADVANCE=minting:999
  run_sbx pm up
  assert_broker_wait_failed
  assert_waited 10
  [ "$(log_count '^key-stdin: ')" -eq 1 ]
}

@test "S1 timeout: start stops a broker that stays in init" {
  broker_fixture
  export SBXCTR_BROKER_KEY_TIMEOUT=10 STUB_BROKER_FRESH=init STUB_BROKER_ADVANCE=init:999
  run_sbx pm start
  assert_broker_wait_failed
  assert_waited 10
}

@test "S1 timeout: broker-restart stops a broker that does not serve after the key" {
  broker_fixture
  export SBXCTR_BROKER_KEY_TIMEOUT=10 STUB_BROKER_AFTER_KEY=minting STUB_BROKER_ADVANCE=minting:999
  run_sbx pm broker-restart
  [ "$status" -eq 1 ]
  [[ $output == *"podman logs $(sbxi_name).broker"* ]]
  [ "$(log_count '^docker-compose stop broker$')" -ge 1 ]
  assert_waited 10
}

@test "S1 broker-restart waits for waiting, loads the key, and waits for serving" {
  broker_fixture
  export STUB_BROKER_FRESH=init STUB_BROKER_AFTER_KEY=minting
  run_sbx pm broker-restart
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(probe_states) == "init waiting minting serving"* ]]
  assert_order 'up -d --no-deps --force-recreate broker$' '^age -d ' \
    'broker-load-key$' '^broker-probe: serving$'
}

# --- start order and proxy health (CMD-32, BUG-03) ---

@test "start order: start waits for a healthy proxy before it starts the broker" {
  broker_fixture
  export STUB_PROXY_HEALTH="starting starting healthy"
  run_sbx pm start
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose start proxy$' '^proxy-health: starting$' \
    '^proxy-health: starting$' '^proxy-health: healthy$' \
    '^docker-compose (start|up -d) .*broker' '^broker-probe: waiting$' \
    '^age -d ' 'broker-load-key$' '^broker-probe: serving$' "$REST_START"
  [ "$(sleep_total)" -ge 2 ]
}

@test "start order: start inspects an existing broker only after the proxy is healthy" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_PROXY_HEALTH="starting healthy"
  run_sbx pm start
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose start proxy$' '^proxy-health: healthy$' \
    '^broker-probe: serving$' "$REST_START"
}

@test "start order: a proxy that never gets healthy fails; the agent does not start" {
  broker_fixture
  export SBXCTR_PROXY_TIMEOUT=10 STUB_BROKER_STATE=serving STUB_PROXY_HEALTH=unhealthy
  run_sbx pm start
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  [[ $output == *"podman logs $(sbxi_name).proxy"* ]]
  assert_waited 10
  [ "$(log_count "$REST_START|^docker-compose start .*broker|^age ")" -eq 0 ]
}

@test "start order: up starts the proxy, waits for it, then starts the broker" {
  broker_fixture
  export STUB_COMPOSE_GATE=1 STUB_PROXY_HEALTH="starting healthy"
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose up -d proxy$' '^proxy-health: healthy$' \
    '^docker-compose up -d --no-deps broker$' '^age -d ' "$REST_UP"
  [ "$(log_count '^docker-compose start')" -eq 0 ]
}

@test "start order: up bounds the proxy health wait by proxy_timeout" {
  broker_fixture
  export SBXCTR_PROXY_TIMEOUT=10 STUB_COMPOSE_GATE=1 STUB_BROKER_STATE=none \
    STUB_PROXY_HEALTH=unhealthy
  run_sbx pm up
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  [[ $output == *"the proxy is not healthy within 10s"*"podman logs $(sbxi_name).proxy"*"proxy_timeout"* ]]
  assert_waited 10
  [ "$(log_count "^docker-compose up -d (--no-deps )?broker$|^age |$REST_UP")" -eq 0 ]
}

@test "start order: up does not wait on compose when the proxy turns unhealthy after the check" {
  broker_fixture
  export STUB_COMPOSE_GATE=1 STUB_BROKER_STATE=none STUB_PROXY_HEALTH="healthy unhealthy"
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(sleep_total)" -lt 10 ] || { echo "slept $(sleep_total) s" >&2; return 1; }
  assert_order '^docker-compose up -d proxy$' '^proxy-health: healthy$' \
    '^docker-compose up -d --no-deps broker$' '^age -d ' "$REST_UP"
}

@test "start order: a failing broker start dies before a key is loaded" {
  broker_fixture
  export STUB_UP_BROKER_RC=1
  run_sbx pm up
  [ "$status" -ne 0 ]
  [ "$(log_count '^age |broker-load-key|^key-stdin')" -eq 0 ]
  [ "$(log_count "$REST_UP")" -eq 0 ]
}

@test "start order: broker_key_timeout does not bound the proxy health wait" {
  broker_fixture
  export SBXCTR_BROKER_KEY_TIMEOUT=10 SBXCTR_PROXY_TIMEOUT=30 STUB_COMPOSE_GATE=1 \
    STUB_BROKER_STATE=none STUB_PROXY_HEALTH=unhealthy
  run_sbx pm up
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  [[ $output == *"the proxy is not healthy within 30s"* ]]
  assert_waited 30
}

# --- proxy health with the broker off (issue #37) ---

@test "proxy wait: broker off, up starts the proxy, waits for health, then the rest" {
  export STUB_PROXY_HEALTH="starting starting healthy"
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose up -d proxy$' '^proxy-health: starting$' \
    '^proxy-health: starting$' '^proxy-health: healthy$' "$REST_UP"
  [ "$(sleep_total)" -ge 2 ]
  log_lacks age
}

@test "proxy wait: BI-04 broker off, up --build builds the local images before the proxy" {
  export STUB_PROXY_HEALTH="starting healthy"
  custom_image
  run_sbx pm up --build
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # BI-05: the build goes through docker-compose up --build
  assert_order '^docker-compose up .*proxy$' '^proxy-health: healthy$' '^docker-compose up '
  [ "$(log_count '^docker-compose up (.* )?--build( |$)')" -ge 1 ]
  log_lacks 'podman build'
}

@test "proxy wait: broker off, start starts the proxy, waits for health, then the rest" {
  export STUB_PROXY_HEALTH="starting healthy"
  run_sbx pm start
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose start proxy$' '^proxy-health: starting$' \
    '^proxy-health: healthy$' "$REST_START"
}

@test "proxy wait: broker off, a proxy that never gets healthy fails; the agent does not start" {
  export SBXCTR_PROXY_TIMEOUT=10 STUB_PROXY_HEALTH=unhealthy
  local c
  for c in up start; do
    : >"$STUB_LOG"
    run_sbx pm "$c"
    [ "$status" -eq 1 ] || { echo "$c: $status $output" >&2; return 1; }
    [[ $output == *"the proxy is not healthy within 10s"* ]]
    [[ $output == *"hint: see 'podman logs $(sbxi_name).proxy', or raise proxy_timeout"* ]]
    [ "$(log_count "$REST_UP|$REST_START")" -eq 0 ]
  done
}

@test "proxy wait: the default bound is 60 s" {
  export STUB_PROXY_HEALTH=unhealthy
  run_sbx pm up
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  [[ $output == *"within 60s"* ]]
  assert_waited 60
}

@test "proxy wait: S13 proxy_timeout is read from [proxy]" {
  write_proj '[proxy]' 'proxy_timeout = "20"'
  export STUB_PROXY_HEALTH=unhealthy
  run_sbx pm start
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  assert_waited 20
}

@test "proxy_timeout: an invalid value fails up and start before any compose call" {
  local v c
  for v in 9 601 abc; do
    for c in up start; do
      : >"$STUB_LOG"
      SBXCTR_PROXY_TIMEOUT=$v run --separate-stderr "$SCRIPT" pm "$c"
      [ "$status" -eq 1 ] || { echo "$v $c: $status" >&2; return 1; }
      [[ $stderr == *"proxy_timeout '$v' is invalid"$'\n'"hint: use a number of seconds from 10 to 600"* ]]
      no_compose_call
    done
  done
}

@test "proxy_timeout: accepts 10 and 600" {
  local v
  for v in 10 600; do
    SBXCTR_PROXY_TIMEOUT=$v run_sbx pm up
    [ "$status" -eq 0 ] || { echo "$v: $output" >&2; return 1; }
  done
}

@test "proxy_timeout: other commands ignore an invalid value" {
  export SBXCTR_PROXY_TIMEOUT=0
  run "$SCRIPT" pm stop
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(compose_args)" = stop ]
}

@test "proxy_timeout: with the broker on, it is reported with the broker problems" {
  broker_fixture
  export SBXCTR_PROXY_TIMEOUT=5 SBXCTR_BROKER_REFRESH=1
  local c
  for c in up start; do
    run "$SCRIPT" pm "$c"
    [ "$status" -eq 1 ]
    [[ "$output" == *"proxy_timeout '5' is invalid"* ]]
    [[ "$output" == *"broker_refresh '1' is invalid"* ]]
  done
  no_compose_call
}

@test "config validate: an invalid proxy_timeout is an error with the broker off" {
  write_proj '[proxy]' 'proxy_timeout = "700"'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "proxy_timeout '700' is invalid"
}

@test "config validate: proxy_timeout and broker problems are reported in one run" {
  broker_fixture
  write_broker_proj '[proxy]' 'proxy_timeout = "1"'
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "proxy_timeout '1' is invalid"
  output_has_error_start "key file"
  [[ "$output" != *"broker settings OK"* ]]
}

@test "config validate: an invalid broker value does not hide a proxy_timeout problem" {
  write_proj '[broker]' 'enabled = "maybe"' '[proxy]' 'proxy_timeout = "x"'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "*"'maybe'"* ]]
  output_has_error_start "proxy_timeout 'x' is invalid"
}

# --- key-load failure and interrupts (CMD-32) ---

@test "S1 key load: a failed key load of start stops the broker with the agent message" {
  broker_fixture
  export STUB_BROKER_RC=1
  run_sbx pm start
  [ "$status" -eq 1 ]
  [[ $output == *"key load failed; the agent was not started"* ]]
  [ "$(log_count '^docker-compose stop broker$')" -ge 1 ]
  [ "$(log_count "$REST_START")" -eq 0 ]
}

@test "interrupt: INT or TERM during the key load stops the broker and releases the lock" {
  broker_fixture
  local sig lock
  for sig in INT TERM; do
    : >"$STUB_LOG"
    rm -rf "$STUB_LOG.ctr"
    start_held age pm up
    lock=$(held_lock_dir)
    signal_held "$sig"
    wait_held
    [ "$HELD_STATUS" -ne 0 ] || { echo "$sig: status 0" >&2; return 1; }
    [ "$(log_count '^docker-compose stop broker$')" -ge 1 ] || {
      echo "$sig: the broker was not stopped" >&2
      return 1
    }
    [ "$(log_count "$REST_UP")" -eq 0 ]
    [ ! -e "$lock" ] || { echo "$sig: lock left: $lock" >&2; return 1; }
  done
}

# True when the process $1 is gone; a zombie counts as gone
pid_gone() {
  local st
  st=$(ps -o stat= -p "$1" 2>/dev/null) || return 0
  [[ $st == Z* ]]
}

@test "interrupt: INT or TERM sent only to the parent ends the key-load processes" {
  broker_fixture
  local sig lock apid lpid i bystander
  command -p sleep 300 3>&- &
  bystander=$!
  for sig in INT TERM; do
    : >"$STUB_LOG"
    rm -rf "$STUB_LOG.ctr"
    start_held age pm up
    lock=$(held_lock_dir)
    read -r _ apid <"$TMP/held"
    for ((i = 0; i < 100; i++)); do
      [ ! -s "$STUB_LOG.ctr/load.pid" ] || break
      command -p sleep 0.05
    done
    lpid=$(<"$STUB_LOG.ctr/load.pid")
    kill "-$sig" "$HELD_PID"
    wait_held
    case $sig in INT) [ "$HELD_STATUS" -eq 130 ] ;; TERM) [ "$HELD_STATUS" -eq 143 ] ;; esac ||
      { echo "$sig: status $HELD_STATUS: $(cat "$HELD_OUT")" >&2; return 1; }
    [ "$(log_count '^docker-compose stop broker$')" -ge 1 ] || {
      echo "$sig: the broker was not stopped" >&2
      return 1
    }
    [ "$(log_count "$REST_UP")" -eq 0 ]
    [ ! -e "$lock" ] || { echo "$sig: lock left: $lock" >&2; return 1; }
    pid_gone "$apid" || { echo "$sig: age $apid still runs" >&2; return 1; }
    pid_gone "$lpid" || { echo "$sig: key load $lpid still runs" >&2; return 1; }
  done
  kill -0 "$bystander" || { echo "an unrelated process was ended" >&2; return 1; }
  kill "$bystander"
}

@test "interrupt: key-load processes that ignore TERM are killed and the broker stops first" {
  broker_fixture
  export STUB_IGNORE_TERM=1 STUB_STOP_PROBE_AGE=1
  local sig lock apid lpid i bystander
  command -p sleep 300 3>&- &
  bystander=$!
  for sig in INT TERM; do
    : >"$STUB_LOG"
    rm -rf "$STUB_LOG.ctr"
    start_held age pm up
    lock=$(held_lock_dir)
    read -r _ apid <"$TMP/held"
    for ((i = 0; i < 100; i++)); do
      [ ! -s "$STUB_LOG.ctr/load.pid" ] || break
      command -p sleep 0.05
    done
    lpid=$(<"$STUB_LOG.ctr/load.pid")
    kill "-$sig" "$HELD_PID"
    wait_held
    case $sig in INT) [ "$HELD_STATUS" -eq 130 ] ;; TERM) [ "$HELD_STATUS" -eq 143 ] ;; esac ||
      { echo "$sig: status $HELD_STATUS: $(cat "$HELD_OUT")" >&2; return 1; }
    [ "$(log_count '^docker-compose stop broker$')" -ge 1 ]
    [ "$(log_count '^stop: age running$')" -ge 1 ] || { echo "$sig: the broker stop waited for age" >&2; return 1; }
    [ ! -e "$lock" ] || { echo "$sig: lock left: $lock" >&2; return 1; }
    pid_gone "$apid" || { echo "$sig: age $apid still runs" >&2; return 1; }
    pid_gone "$lpid" || { echo "$sig: key load $lpid still runs" >&2; return 1; }
  done
  kill -0 "$bystander" || { echo "an unrelated process was ended" >&2; return 1; }
  kill "$bystander"
}

@test "interrupt: a second Ctrl-C does not end the stop of the broker" {
  ! is_script || skip "only the binary: the Bash script stops the broker in its own process group"
  broker_fixture
  export STUB_STOP_INT_GROUP=1
  start_held age pm up
  signal_held INT
  wait_held
  [ "$HELD_STATUS" -eq 130 ] || { echo "status $HELD_STATUS: $(cat "$HELD_OUT")" >&2; return 1; }
  [ "$(log_count '^stop: not interrupted$')" -eq 1 ] || { echo "the stop was interrupted" >&2; return 1; }
  [[ $(cat "$HELD_OUT") != *"cannot stop the broker"* ]]
}

@test "interrupt: a failing broker stop is reported with the recovery hint and the exit code stays" {
  broker_fixture
  export STUB_STOP_RC=1
  local sig apid lpid i
  for sig in INT TERM; do
    : >"$STUB_LOG"
    rm -rf "$STUB_LOG.ctr"
    start_held age pm up
    read -r _ apid <"$TMP/held"
    for ((i = 0; i < 100; i++)); do
      [ ! -s "$STUB_LOG.ctr/load.pid" ] || break
      command -p sleep 0.05
    done
    lpid=$(<"$STUB_LOG.ctr/load.pid")
    kill "-$sig" "$HELD_PID"
    wait_held
    case $sig in INT) [ "$HELD_STATUS" -eq 130 ] ;; TERM) [ "$HELD_STATUS" -eq 143 ] ;; esac ||
      { echo "$sig: status $HELD_STATUS: $(cat "$HELD_OUT")" >&2; return 1; }
    [ "$(log_count '^docker-compose stop broker$')" -ge 1 ]
    [[ $(cat "$HELD_OUT") == *"cannot stop the broker"*"podman logs $(sbxi_name).broker"* ]] || {
      echo "$sig: no stop warning: $(cat "$HELD_OUT")" >&2
      return 1
    }
    pid_gone "$apid" || { echo "$sig: age $apid still runs" >&2; return 1; }
    pid_gone "$lpid" || { echo "$sig: key load $lpid still runs" >&2; return 1; }
  done
}

@test "interrupt: the key transfer folder is gone after a parent-only TERM" {
  broker_fixture
  export TMPDIR=$TMP/tmpdir
  mkdir "$TMPDIR"
  start_held age pm up
  [ -n "$(ls -A "$TMPDIR")" ] || { echo "no key transfer folder while held" >&2; return 1; }
  kill -TERM "$HELD_PID"
  wait_held
  [ "$HELD_STATUS" -eq 143 ]
  [ -z "$(ls -A "$TMPDIR")" ] || { echo "left: $(ls -A "$TMPDIR")" >&2; return 1; }
}

@test "interrupt: a failed cleanup of the key transfer folder is reported and the broker still stops" {
  script_only 'its key transfer folder; the binary uses a pipe'
  broker_fixture
  local real_rm
  real_rm=$(command -v rm)
  printf '#!/bin/sh\nfor a; do case $a in */key) echo "rm: stub failure" >&2; exit 1 ;; esac; done\nexec %s "$@"\n' \
    "$real_rm" >"$TMP/stubs/rm"
  chmod +x "$TMP/stubs/rm"
  export TMPDIR=$TMP/tmpdir
  mkdir "$TMPDIR"
  start_held age pm up
  kill -TERM "$HELD_PID"
  wait_held
  [ "$HELD_STATUS" -eq 143 ]
  [[ $(cat "$HELD_OUT") == *"cannot remove the key transfer folder $TMPDIR/"* ]] || {
    echo "no cleanup warning: $(cat "$HELD_OUT")" >&2
    return 1
  }
  [ "$(log_count '^docker-compose stop broker$')" -ge 1 ]
}

@test "S1 key load: a failed cleanup of the key transfer folder fails the command and stops the broker" {
  script_only 'its key transfer folder; the binary uses a pipe'
  broker_fixture
  local real_rm
  real_rm=$(command -v rm)
  printf '#!/bin/sh\nfor a; do case $a in */key) echo "rm: stub failure" >&2; exit 1 ;; esac; done\nexec %s "$@"\n' \
    "$real_rm" >"$TMP/stubs/rm"
  chmod +x "$TMP/stubs/rm"
  export TMPDIR=$TMP/tmpdir
  mkdir "$TMPDIR"
  run_sbx pm up
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  [[ $output == *"cannot remove the key transfer folder $TMPDIR/"* ]]
  [[ $output == *"key load failed; the agent was not started"* ]]
  [ "$(log_count '^docker-compose stop broker$')" -ge 1 ]
  [ "$(log_count "$REST_UP")" -eq 0 ]
}

@test "interrupt: INT, TERM, or HUP outside the key load releases the lock" {
  broker_fixture
  local sig lock
  for sig in INT TERM HUP; do
    start_held up pm up
    lock=$(held_lock_dir)
    signal_held "$sig"
    wait_held
    [ "$HELD_STATUS" -ne 0 ]
    [ ! -e "$lock" ] || { echo "$sig: lock left: $lock" >&2; return 1; }
  done
}

@test "interrupt: a HUP that the caller ignores, as with nohup, does not end the command" {
  [ -r /proc/self/status ] || skip "only Linux tells the binary that a signal is ignored (TD-25)"
  broker_fixture
  trap '' HUP
  start_held up pm up
  trap - HUP
  kill -HUP "$HELD_PID"
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ] || { echo "status $HELD_STATUS: $(cat "$HELD_OUT")" >&2; return 1; }
}

# --- project lock (CMD-33) ---

# Both forms of a command reach pm_exec, which takes the lock: one form per
# command is enough, mixed so that both dispatch paths stay covered
@test "lock: up, start, broker-restart, stop, and down hold a lock until they end" {
  broker_fixture
  local spec lock
  local -a args
  for spec in "up:pm up" "start:start" "up:pm broker-restart" "stop:stop" \
    "stop:pm down"; do
    read -ra args <<<"${spec#*:}"
    start_held "${spec%%:*}" "${args[@]}"
    lock=$(held_lock_dir)
    [ -d "$lock" ]
    release_held
    wait_held
    [ "$HELD_STATUS" -eq 0 ] || { echo "$spec: $(cat "$HELD_OUT")" >&2; return 1; }
    [ ! -e "$lock" ] || { echo "$spec: lock left: $lock" >&2; return 1; }
  done
}

@test "lock: a lock is released after die" {
  broker_fixture
  export STUB_AGE_RC=1
  local lock
  start_held age pm up
  lock=$(held_lock_dir)
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 1 ]
  [ ! -e "$lock" ]
}

@test "lock: a second lifecycle command fails with a message and runs nothing" {
  broker_fixture
  local lock before cmd
  local -a args
  start_held up pm up
  lock=$(held_lock_dir)
  before=$(wc -l <"$STUB_LOG")
  for cmd in "pm up" "start" "pm broker-restart" "stop" "pm down"; do
    read -ra args <<<"$cmd"
    run_sbx "${args[@]}"
    [ "$status" -eq 1 ] || { echo "$cmd: status $status: $output" >&2; return 1; }
    [ -n "$output" ]
    [ "$(wc -l <"$STUB_LOG")" -eq "$before" ] || { echo "$cmd ran a command" >&2; return 1; }
    [ -d "$lock" ] || { echo "$cmd removed the lock of the owner" >&2; return 1; }
  done
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ]
  [ ! -e "$lock" ]
  run_sbx pm up
  [ "$status" -eq 0 ]
}

# D18: the lock belongs to the dispatch, so it does not depend on the broker
# setting of the command

# Number of compose calls that change containers; the lookups of stop and down
# for an existing broker container are not counted
lifecycle_calls() {
  grep -Ec '^docker-compose (up|start|stop|down)( |$)' "$STUB_LOG" || true
}

@test "lock: with the broker off, up, start, stop, and down hold a lock until they end" {
  local spec lock
  local -a args
  for spec in "up:pm up" "start:start" "stop:pm stop" "stop:down"; do
    read -ra args <<<"${spec#*:}"
    start_held "${spec%%:*}" "${args[@]}"
    lock=$(held_lock_dir)
    [ -d "$lock" ]
    release_held
    wait_held
    [ "$HELD_STATUS" -eq 0 ] || { echo "$spec: $(cat "$HELD_OUT")" >&2; return 1; }
    [ ! -e "$lock" ] || { echo "$spec: lock left: $lock" >&2; return 1; }
  done
}

@test "lock: a held broker-on lifecycle command blocks broker-off up, start, stop, and down" {
  broker_fixture
  local lock before cmd
  local -a args
  start_held up pm up
  lock=$(held_lock_dir)
  before=$(lifecycle_calls)
  for cmd in "pm up" "start" "pm stop" "down"; do
    read -ra args <<<"$cmd"
    SBXCTR_BROKER_ENABLED=off run_sbx "${args[@]}"
    [ "$status" -eq 1 ] || { echo "$cmd: status $status: $output" >&2; return 1; }
    [ -n "$output" ]
    [ "$(lifecycle_calls)" -eq "$before" ] || { echo "$cmd ran a command" >&2; return 1; }
    [ -d "$lock" ] || { echo "$cmd removed the lock of the owner" >&2; return 1; }
  done
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ]
  [ ! -e "$lock" ]
  SBXCTR_BROKER_ENABLED=off run_sbx pm stop
  [ "$status" -eq 0 ]
}

@test "lock: a held broker-off lifecycle command blocks broker-on and broker-off commands" {
  broker_fixture
  local lock before cmd
  local -a args
  SBXCTR_BROKER_ENABLED=off start_held up pm up
  lock=$(held_lock_dir)
  before=$(lifecycle_calls)
  for cmd in "pm up" "pm start" "pm stop" "pm down"; do
    read -ra args <<<"$cmd"
    SBXCTR_BROKER_ENABLED=off run_sbx "${args[@]}"
    [ "$status" -eq 1 ] || { echo "off $cmd: status $status: $output" >&2; return 1; }
    [ -n "$output" ]
    run_sbx "${args[@]}"
    [ "$status" -eq 1 ] || { echo "on $cmd: status $status: $output" >&2; return 1; }
    [ -n "$output" ]
    [ "$(lifecycle_calls)" -eq "$before" ] || { echo "$cmd ran a command" >&2; return 1; }
    [ -d "$lock" ] || { echo "$cmd removed the lock of the owner" >&2; return 1; }
  done
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ]
  [ ! -e "$lock" ]
}

@test "lock: a broker-off command takes over a stale lock and releases it" {
  make_stale_lock
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$STALE_LOCK" ]
}

@test "lock: ps, build, proxy-restart, and broker-check take no lock" {
  broker_fixture
  custom_image
  export STUB_BROKER_STATE=serving
  local cmd
  local -a args
  start_held up pm up
  for cmd in "pm ps" "build" "pm proxy-restart" "broker-check"; do
    read -ra args <<<"$cmd"
    run_sbx "${args[@]}"
    [ "$status" -eq 0 ] || { echo "$cmd: status $status: $output" >&2; return 1; }
  done
  release_held
  wait_held
  [ "$HELD_STATUS" -eq 0 ]
}

# A lock left by a killed command: its owner is dead; sets STALE_LOCK
make_stale_lock() {
  start_held stop pm stop
  STALE_LOCK=$(held_lock_dir)
  kill -KILL -- "-$HELD_PID"
  wait_held
  [ -d "$STALE_LOCK" ]
}

@test "lock: a stale lock of a dead process is taken over and released" {
  broker_fixture
  make_stale_lock
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$STALE_LOCK" ]
}

@test "lock: competing stale recoveries let exactly one command proceed" {
  broker_fixture
  make_stale_lock
  rm -f "$TMP/held" "$TMP/release"
  local i n pid st ok=0 failed=0
  local -a pids=()
  for i in 1 2 3 4; do
    STUB_HOLD=up spawn_session "$TMP/c$i.out" pm up
    pids+=("$SPAWN_PID")
  done
  for ((i = 0; i < 200; i++)); do
    n=0
    for pid in "${pids[@]}"; do ! kill -0 "$pid" 2>/dev/null || n=$((n + 1)); done
    ((n <= 1)) && break
    command -p sleep 0.05
  done
  [ "$n" -eq 1 ] || { echo "$n commands still run" >&2; kill -KILL -- "${pids[@]/#/-}"; return 1; }
  # the winner reaches the held stub only after its preflight
  for ((i = 0; i < 200; i++)); do
    [ ! -e "$TMP/held" ] || break
    command -p sleep 0.05
  done
  [ -e "$TMP/held" ] || { echo "the winner never reached the held stub" >&2; kill -KILL -- "${pids[@]/#/-}"; return 1; }
  [ "$(log_count '^docker-compose up -d proxy$')" -eq 1 ]
  release_held
  for pid in "${pids[@]}"; do
    st=0
    wait "$pid" || st=$?
    if [ "$st" -eq 0 ]; then ok=$((ok + 1)); elif [ "$st" -eq 1 ]; then failed=$((failed + 1)); fi
  done
  [ "$ok" -eq 1 ] && [ "$failed" -eq 3 ] || { echo "ok=$ok failed=$failed" >&2; return 1; }
  [ ! -e "$STALE_LOCK" ]
}

@test "lock: a lock without an owner PID fails closed and stays" {
  broker_fixture
  make_stale_lock
  find "$STALE_LOCK" -mindepth 1 -delete
  : >"$STUB_LOG"
  run_sbx pm up
  [ "$status" -eq 1 ]
  [[ $output == *"$STALE_LOCK"* ]]
  [ -d "$STALE_LOCK" ]
  no_compose_call
}

# A lock that a live process owns while `kill -0` on it fails with a
# permission error, as for a process of another user; the failure comes from a
# kill function in a BASH_ENV file, because no such process exists in the test
# sandbox. Sets OWNER_PID and STALE_LOCK; the owner ends by itself after 60 s
active_owner_lock() {
  make_stale_lock
  command -p sleep 60 &
  OWNER_PID=$!
  echo "$OWNER_PID" >"$STALE_LOCK/pid"
  cat >"$TMP/kill-eperm.bash" <<EOF
kill() {
  if [ "\${1-}" = -0 ] && [ "\${2-}" = $OWNER_PID ]; then
    echo "kill: ($OWNER_PID) - Operation not permitted" >&2
    return 1
  fi
  builtin kill "\$@"
}
EOF
  export BASH_ENV=$TMP/kill-eperm.bash
  : >"$STUB_LOG"
}

# The last command died with a message, ran nothing, and left the lock of
# the active owner as it was
assert_active_lock_kept() {
  [ "$status" -eq 1 ] || { echo "status $status: $output" >&2; return 1; }
  [ -n "$output" ]
  [ -d "$STALE_LOCK" ] || { echo "the lock of an active owner was deleted: $output" >&2; return 1; }
  [ "$(cat "$STALE_LOCK/pid")" = "$OWNER_PID" ]
  [ ! -e "$STALE_LOCK.recover" ]
  no_compose_call
}

@test "lock: an owner PID whose liveness cannot be probed fails closed and stays" {
  broker_fixture
  active_owner_lock
  run_sbx pm up
  assert_active_lock_kept
  run_sbx pm stop
  assert_active_lock_kept
  kill "$OWNER_PID"
}

@test "lock: a failing ps cannot turn an active owner into a dead one" {
  broker_fixture
  active_owner_lock
  # ps is missing or broken (no procps, restricted /proc): its failure says
  # nothing about the owner
  printf '#!/bin/sh\nexit 1\n' >"$TMP/stubs/ps"
  chmod +x "$TMP/stubs/ps"
  run_sbx pm up
  assert_active_lock_kept
  run_sbx pm stop
  assert_active_lock_kept
  kill "$OWNER_PID"
}

@test "lock: a stale lock with a foreign entry is never deleted recursively" {
  broker_fixture
  make_stale_lock
  mkdir "$STALE_LOCK/foreign"
  : >"$STALE_LOCK/foreign/keep"
  : >"$STUB_LOG"
  run_sbx pm up
  [ "$status" -eq 1 ]
  [ -e "$STALE_LOCK/foreign/keep" ]
  no_compose_call
}

@test "HN-03 lock: every lock error has its step as the hint" {
  broker_fixture
  make_stale_lock
  local step="if no lifecycle command runs, remove $STALE_LOCK by hand and run the command again"
  mkdir "$STALE_LOCK/foreign"
  sbx pm up
  assert_error_hint "lock $STALE_LOCK holds the unexpected entry 'foreign'" "$step"
  rmdir "$STALE_LOCK/foreign"
  mkdir "$STALE_LOCK.recover"
  sbx pm up
  assert_error_hint "recovery claim $STALE_LOCK.recover is abandoned" \
    'if no lifecycle command runs, remove it by hand and run the command again'
  rmdir "$STALE_LOCK.recover"
  # a read-only folder keeps the PID file, so the stale lock cannot be removed;
  # the stub silences the rm of the Bash script
  printf '#!/bin/sh\nexit 1\n' >"$TMP/stubs/rm"
  chmod +x "$TMP/stubs/rm"
  chmod 0500 "$STALE_LOCK"
  [ ! -w "$STALE_LOCK" ] || skip "root can write every folder"
  sbx pm up
  chmod 0700 "$STALE_LOCK"
  assert_error_hint "cannot remove the stale lock $STALE_LOCK" "$step"
  command -p rm "$TMP/stubs/rm"
  echo x >"$STALE_LOCK/pid"
  sbx pm up
  assert_error_hint "cannot tell whether the owner of lock $STALE_LOCK (PID 'x') still runs" "$step"
  rm "$STALE_LOCK/pid"
  sbx pm up
  assert_error_hint "lock $STALE_LOCK has no owner PID" "$step"
  # a file at the path of the lock folder is no lock to take over
  rmdir "$STALE_LOCK"
  : >"$STALE_LOCK"
  sbx pm up
  assert_error_hint "cannot take the lock $STALE_LOCK" "$step"
}

# --- run options (CFG-22, CFG-23, CMD-32) ---

# Runs `pm start` with the options and checks that compose got $1=$2
expect_export() {
  local var=$1 want=$2
  shift 2
  rm -f "$STUB_LOG.env"
  run_sbx pm start "$@"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $(env_of_compose) == *$'\n'"$var=$want"$'\n'* ]] || {
    echo "want $var=$want" >&2
    env_of_compose >&2
    return 1
  }
}

@test "run options: both forms of --max-runtime and --revoke-grace reach compose" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  local c form e
  local -a cmd
  for c in "pm up" "up" "pm start" "start" "pm broker-restart" "broker-restart"; do
    # the option parser is shared: every form on pm up, one form on the others
    local -a forms=("--max-runtime=2h --revoke-grace=120")
    [ "$c" != "pm up" ] || forms+=("--max-runtime 2h --revoke-grace 120" \
      "--revoke-grace 120 --max-runtime=2h")
    for form in "${forms[@]}"; do
      read -ra cmd <<<"$c $form"
      rm -f "$STUB_LOG.env"
      run_sbx "${cmd[@]}"
      [ "$status" -eq 0 ] || { echo "$c $form: $output" >&2; return 1; }
      e=$(env_of_compose)
      [[ $e == *$'\nSBXI_BROKER_MAX_RUNTIME=2h\n'* ]] || { echo "$c $form: $e" >&2; return 1; }
      [[ $e == *$'\nSBXI_BROKER_REVOKE_GRACE=120\n'* ]] || { echo "$c $form: $e" >&2; return 1; }
    done
  done
  rm -f "$STUB_LOG.env"
  custom_image
  run_sbx pm up --build --max-runtime 2h
  [ "$status" -eq 0 ]
  [[ $(env_of_compose) == *$'\nSBXI_BROKER_MAX_RUNTIME=2h\n'* ]]
}

@test "run options: every compose call of a run sees the options" {
  broker_fixture
  run_sbx pm up --max-runtime 2h --revoke-grace 120
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -Fq 'up -d --no-deps broker :: runtime=2h grace=120 ' "$STUB_LOG.calls"
  grep -Fq 'up -d :: runtime=2h grace=120 ' "$STUB_LOG.calls"
  rm -rf "$STUB_LOG.ctr"
  : >"$STUB_LOG.calls"
  run_sbx pm broker-restart --max-runtime 3h --revoke-grace 90
  [ "$status" -eq 0 ]
  grep -Fq 'up -d --no-deps --force-recreate broker :: runtime=3h grace=90 ' "$STUB_LOG.calls"
}

@test "run options: --max-runtime takes 0 or a nonzero whole number and s, m, h, or d" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  local v
  for v in 30s 90m 2h 1d 10h 0; do
    expect_export SBXI_BROKER_MAX_RUNTIME "$v" --max-runtime "$v"
  done
  # one check (check_run_opts) serves all six commands: every value on one
  # command, one bad value and the missing value on each command
  for v in 0h 00 00m 0s 0d 1.5h 2 h -1h 2w 2hh ""; do
    : >"$STUB_LOG"
    run --separate-stderr "$SCRIPT" pm up --max-runtime="$v"
    [ "$status" -eq 2 ] || { echo "pm up --max-runtime='$v': status $status" >&2; return 1; }
    [[ $stderr == *"--max-runtime"* ]]
    no_compose_call
  done
  local c
  local -a cmd
  for c in "pm up" "pm start" "pm broker-restart" "up" "start" "broker-restart"; do
    : >"$STUB_LOG"
    read -ra cmd <<<"$c"
    run --separate-stderr "$SCRIPT" "${cmd[@]}" --max-runtime=0h
    [ "$status" -eq 2 ] || { echo "$c --max-runtime=0h: status $status" >&2; return 1; }
    [[ $stderr == *"--max-runtime"* ]]
    no_compose_call
    run --separate-stderr "$SCRIPT" "${cmd[@]}" --max-runtime
    [ "$status" -eq 2 ]
    no_compose_call
  done
}

@test "run options: --revoke-grace takes whole seconds in the range of CFG-22" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  local v
  for v in 60 600 840; do
    expect_export SBXI_BROKER_REVOKE_GRACE "$v" --revoke-grace="$v"
  done
  for v in 59 841; do
    : >"$STUB_LOG"
    run "$SCRIPT" pm up --revoke-grace "$v"
    [ "$status" -eq 1 ] || [ "$status" -eq 2 ] || { echo "$v: status $status" >&2; return 1; }
    [[ $output == *broker_revoke_grace* && $output == *broker_refresh* ]] || {
      echo "$v: $output" >&2
      return 1
    }
    no_compose_call
  done
  for v in 0 -5 1.5 abc 600s ""; do
    : >"$STUB_LOG"
    run "$SCRIPT" pm start --revoke-grace="$v"
    [ "$status" -eq 1 ] || [ "$status" -eq 2 ] || { echo "'$v': status $status" >&2; return 1; }
    no_compose_call
  done
  run --separate-stderr "$SCRIPT" pm up --revoke-grace
  [ "$status" -eq 2 ]
}

@test "run options: the options belong to up, start, and broker-restart only" {
  broker_fixture
  local c o
  local -a cmd
  # both forms share the parser: one form per command, mixed
  for c in "pm stop" "down" "pm ps" "build" "pm proxy-restart" "broker-check"; do
    for o in --max-runtime=2h --revoke-grace=120; do
      : >"$STUB_LOG"
      read -ra cmd <<<"$c"
      run --separate-stderr "$SCRIPT" "${cmd[@]}" "$o"
      [ "$status" -eq 2 ] || { echo "$c $o: status $status" >&2; return 1; }
      [[ $stderr == *"${o%%=*}"* ]]
      no_compose_call
    done
  done
}

@test "CFG-22 broker_revoke_grace: 60 through 3600 - refresh - 60, checked with refresh" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  local pair
  for pair in "2700 60" "2700 840" "300 3240" "3300 60" "3300 240"; do
    : >"$STUB_LOG"
    SBXCTR_BROKER_REFRESH=${pair% *} SBXCTR_BROKER_REVOKE_GRACE=${pair#* } run_sbx pm start
    [ "$status" -eq 0 ] || { echo "ok '$pair': $output" >&2; return 1; }
  done
  for pair in "2700 59" "2700 841" "300 3241" "3300 241" "3300 600"; do
    : >"$STUB_LOG"
    SBXCTR_BROKER_REFRESH=${pair% *} SBXCTR_BROKER_REVOKE_GRACE=${pair#* } run_sbx pm start
    [ "$status" -eq 1 ] || { echo "bad '$pair': status $status" >&2; return 1; }
    [[ $output == *broker_revoke_grace* && $output == *broker_refresh* ]] || {
      echo "'$pair': $output" >&2
      return 1
    }
    no_compose_call
  done
  for pair in abc 1.5 0 -1 600s; do
    : >"$STUB_LOG"
    SBXCTR_BROKER_REVOKE_GRACE=$pair run_sbx pm start
    [ "$status" -eq 1 ] || { echo "bad '$pair': status $status" >&2; return 1; }
    [[ $output == *broker_revoke_grace* ]]
    no_compose_call
  done
}

# Checks the precedence of one key (S13.4): option, SBXCTR_ variable, project
# file, user file, default; one section, [broker], per file. $1 key, $2
# variable, $3 option, $4 exported variable, $5 default, $6-$9 the values of
# the user file, the project file, the variable, and the option
check_precedence() {
  local key=$1 env=$2 opt=$3 var=$4
  shift 4
  local def=$1
  shift
  local -a v=("$@")
  local -a app=('gh_apps_client_id = "Iv1.abc"' 'gh_apps_installation_id = "12345"')
  export STUB_BROKER_STATE=serving
  write_conf '[broker]' "${app[@]}"
  expect_export "$var" "$def"
  write_conf '[broker]' "$key = \"${v[0]}\"" "${app[@]}"
  expect_export "$var" "${v[0]}"
  write_broker_proj "$key = \"${v[1]}\""
  expect_export "$var" "${v[1]}"
  export "$env=${v[2]}"
  expect_export "$var" "${v[2]}"
  expect_export "$var" "${v[3]}" "$opt" "${v[3]}"
  expect_export "$var" "${v[3]}" "$opt=${v[3]}"
  unset "$env"
  expect_export "$var" "${v[1]}"
}

@test "CFG-23 precedence of broker_max_runtime: option, variable, project, user, default" {
  broker_fixture
  check_precedence broker_max_runtime SBXCTR_BROKER_MAX_RUNTIME --max-runtime \
    SBXI_BROKER_MAX_RUNTIME 4h 11m 14m 17m 18m
}

@test "CFG-22 precedence of broker_revoke_grace: default, project, variable, option" {
  broker_fixture
  local -a app=('gh_apps_client_id = "Iv1.abc"' 'gh_apps_installation_id = "12345"')
  export STUB_BROKER_STATE=serving
  write_conf '[broker]' "${app[@]}"
  # the resolver is shared with CFG-23: spot checks show each source is wired
  expect_export SBXI_BROKER_REVOKE_GRACE 600
  write_broker_proj 'broker_revoke_grace = "104"'
  expect_export SBXI_BROKER_REVOKE_GRACE 104
  export SBXCTR_BROKER_REVOKE_GRACE=106
  expect_export SBXI_BROKER_REVOKE_GRACE 106
  expect_export SBXI_BROKER_REVOKE_GRACE 108 --revoke-grace 108
  unset SBXCTR_BROKER_REVOKE_GRACE
  expect_export SBXI_BROKER_REVOKE_GRACE 104
}

@test "run options: an empty SBXCTR variable counts as unset" {
  broker_fixture
  export STUB_BROKER_STATE=serving SBXCTR_BROKER_MAX_RUNTIME='' SBXCTR_BROKER_REVOKE_GRACE=''
  expect_export SBXI_BROKER_MAX_RUNTIME 4h
  expect_export SBXI_BROKER_REVOKE_GRACE 600
}

@test "run options: the options last for one run and are not written to a file" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  cp "$CONF" "$TMP/conf.before"
  cp "$PROJFILE" "$TMP/proj.before"
  expect_export SBXI_BROKER_MAX_RUNTIME 5h --max-runtime 5h --revoke-grace 90
  cmp "$CONF" "$TMP/conf.before"
  cmp "$PROJFILE" "$TMP/proj.before"
  expect_export SBXI_BROKER_MAX_RUNTIME 4h
  expect_export SBXI_BROKER_REVOKE_GRACE 600
}

# --- reused, recreated, and restarted brokers (CMD-03, CMD-32) ---

@test "reuse: up and start warn that options cannot change a running broker" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  local c o
  local -a cmd
  # both forms share the warning code: one form per command
  for c in "pm up" "start"; do
    for o in --max-runtime=2h --revoke-grace=120; do
      read -ra cmd <<<"$c $o"
      run_sbx "${cmd[@]}"
      [ "$status" -eq 0 ] || { echo "$c $o: $output" >&2; return 1; }
      [[ $output == *broker-restart* ]] || { echo "$c $o: no warning: $output" >&2; return 1; }
    done
  done
  [ "$(log_count 'force-recreate')" -eq 0 ]
}

@test "reuse: no warning without options, and none when the broker is recreated" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  run_sbx pm up
  [ "$status" -eq 0 ]
  [[ $output != *broker-restart* ]]
  run_sbx pm start
  [[ $output != *broker-restart* ]]
  rm -rf "$STUB_LOG.ctr"
  STUB_BROKER_STATE=stale run_sbx pm up --max-runtime 2h
  [ "$status" -eq 0 ]
  [[ $output != *broker-restart* ]]
  grep -Fq 'up -d --force-recreate --no-deps broker :: runtime=2h ' "$STUB_LOG.calls"
  rm -rf "$STUB_LOG.ctr"
  STUB_BROKER_STATE=none run_sbx pm up --revoke-grace 120
  [ "$status" -eq 0 ]
  [[ $output != *broker-restart* ]]
}

@test "start with an option and no running broker recreates only the broker" {
  broker_fixture
  run_sbx pm start --max-runtime 2h
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose start proxy$' \
    '^docker-compose up -d --force-recreate --no-deps broker$' \
    '^broker-probe: waiting$' '^age -d ' 'broker-load-key$' \
    '^broker-probe: serving$' "$REST_START"
  [ "$(log_count '^docker-compose start .*broker')" -eq 0 ]
  grep -Fq 'up -d --force-recreate --no-deps broker :: runtime=2h ' "$STUB_LOG.calls"
  [[ $output != *broker-restart* ]]
}

@test "up after a configuration change loads the key into the recreated broker" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_BROKER_UP_RECREATES=1
  run_sbx pm up
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_order '^docker-compose up -d --no-deps broker$' '^broker-probe: waiting$' \
    '^age -d ' 'broker-load-key$' '^broker-probe: serving$' "$REST_UP"
  [ "$(log_count 'force-recreate')" -eq 0 ]
}

@test "broker-restart never recreates the agent or its dependencies" {
  broker_fixture
  local st c
  local -a cmd
  local -A form=([serving]="pm broker-restart" [stale]=broker-restart
    [waiting]="pm broker-restart" [minting]=broker-restart)
  # both forms share pm_exec: alternate them across the states
  for st in serving stale waiting minting; do
    c=${form[$st]}
    rm -rf "$STUB_LOG.ctr"
    : >"$STUB_LOG"
    read -ra cmd <<<"$c"
    STUB_BROKER_STATE=$st run_sbx "${cmd[@]}"
    [ "$status" -eq 0 ] || { echo "$st $c: $output" >&2; return 1; }
    [ "$(log_count '^docker-compose up -d --no-deps --force-recreate broker$')" -eq 1 ]
    [ "$(call_log | grep -cE '^docker-compose (up|start|stop|down|build)')" -eq "$(call_log | grep -cE '^docker-compose (up|start|stop|down|build) .*broker$')" ] || {
      echo "$st $c: a call without broker: $(call_log)" >&2
      return 1
    }
    [ "$(log_count "$REST_UP|$REST_START")" -eq 0 ]
  done
}

@test "compose.yaml: the proxy has a healthcheck; the agent needs only a started proxy" {
  local agent proxy
  agent=$(awk '/^  agent:/ { f = 1; next } /^  [a-z]/ { f = 0 } f' "$BASE/compose.yaml")
  proxy=$(awk '/^  proxy:/ { f = 1; next } /^  [a-z]/ { f = 0 } f' "$BASE/compose.yaml")
  grep -q 'healthcheck:' <<<"$proxy"
  grep -Fq '[ -S /run/egress/http.sock ] && : </dev/tcp/127.0.0.1/3128' <<<"$proxy"
  grep -A2 '^      proxy:' <<<"$agent" | grep -Fq 'condition: service_started'
}

@test "compose.broker.yaml: the broker never restarts and waits for a healthy proxy" {
  local broker proxy
  broker=$(awk '/^  broker:/ { f = 1; next } /^  [a-z]/ { f = 0 } f' "$BASE/compose.broker.yaml")
  proxy=$(awk '/^  proxy:/ { f = 1; next } /^  [a-z]/ { f = 0 } f' "$BASE/compose.broker.yaml")
  grep -Fq 'restart: "no"' <<<"$broker"
  grep -A2 '^      proxy:' <<<"$broker" | grep -Fq 'condition: service_healthy'
  grep -q 'healthcheck:' <<<"$proxy"
  grep -q 'broker-health' <<<"$broker"
  grep -Fq 'BROKER_REVOKE_GRACE: ${SBXI_BROKER_REVOKE_GRACE' <<<"$broker"
}

# --- broker-check (CMD-34, CMD-35) ---

@test "broker-check: with the broker off it needs [broker] enabled = on and runs nothing" {
  local c
  local -a cmd
  for c in "pm broker-check" "broker-check"; do
    read -ra cmd <<<"$c"
    run "$SCRIPT" "${cmd[@]}"
    [ "$status" -eq 1 ]
    [ "$output" = 'sbxctr.sh: error: the broker is off
hint: set [broker] enabled = "on" in sbxctr.toml or config.toml' ] || { echo "$output" >&2; return 1; }
    no_compose_call
  done
}

@test "broker-check: reports the state, then runs the check in the agent" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_CHECK_OUT="GH-CHECK-OUTPUT"
  local c
  local -a cmd
  for c in "pm broker-check" "broker-check"; do
    : >"$STUB_LOG"
    read -ra cmd <<<"$c"
    run_sbx "${cmd[@]}"
    [ "$status" -eq 0 ] || { echo "$c: $output" >&2; return 1; }
    [[ $output == *serving*GH-CHECK-OUTPUT* ]] || { echo "$c: $output" >&2; return 1; }
    assert_order '^broker-probe: serving$' \
      '^docker-compose exec -T agent gh-token-client check widgets$'
  done
}

@test "broker-check: passes the repositories of gh_apps_token_repos" {
  broker_fixture
  set_key broker gh_apps_token_repos a,b.c
  export STUB_BROKER_STATE=serving
  run_sbx pm broker-check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(log_count '^docker-compose exec -T agent gh-token-client check a,b\.c$')" -eq 1 ]
}

@test "broker-check: exits 1 when the check fails" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_CHECK_RC=1 STUB_CHECK_OUT="CHECK-FAILED-HERE"
  run_sbx pm broker-check
  [ "$status" -eq 1 ]
  [[ $output == *CHECK-FAILED-HERE* ]]
}

@test "broker-check: reports agent not running and exits 1" {
  broker_fixture
  export STUB_BROKER_STATE=serving STUB_AGENT_RUNNING=0
  run_sbx pm broker-check
  [ "$status" -eq 1 ]
  [[ $output == *"agent not running"* ]]
  [ "$(log_count 'gh-token-client check')" -eq 0 ]
}

@test "broker-check reports only: it loads no key and starts, stops, or recreates nothing" {
  broker_fixture
  local st
  for st in waiting minting stale serving none; do
    rm -rf "$STUB_LOG.ctr"
    : >"$STUB_LOG"
    STUB_BROKER_STATE=$st run_sbx pm broker-check
    [ "$(log_count '^age |broker-load-key|^key-stdin')" -eq 0 ] || { echo "$st: key load" >&2; return 1; }
    [ "$(log_count '^docker-compose (up|start|stop|down|build)|^systemctl')" -eq 0 ] || {
      echo "$st: $(call_log)" >&2
      return 1
    }
  done
  rm -rf "$STUB_LOG.ctr"
  : >"$STUB_LOG"
  STUB_BROKER_STATE=stale run_sbx pm broker-check
  [[ $output == *stale* ]]
}

@test "broker-check needs no key preflight" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  rm "$HOME/.config/sbxctr/gh-app.pem.age"
  export SBXCTR_AGE_IDENTITY=$TMP/no-such-identity
  run_sbx pm broker-check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "broker-check rejects arguments" {
  run --separate-stderr "$SCRIPT" pm broker-check extra
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"pm broker-check: unexpected argument 'extra'"* ]]
}

# --- macOS (MAC-01 to MAC-04) ---

@test "mac: bash older than 4.3 exits 2 with a Homebrew hint (MAC-01)" {
  script_only 'its Bash version'
  sed 's/^readonly BASH_MIN=4.3$/readonly BASH_MIN=99.0/' "$SCRIPT" >"$TMP/old.sh"
  chmod +x "$TMP/old.sh"
  run --separate-stderr "$TMP/old.sh" -v
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "$stderr" = "sbxctr.sh: error: bash 99.0 or later is needed; this is bash $BASH_VERSION
hint: install a newer bash; on macOS: brew install bash" ] || { echo "$stderr" >&2; return 1; }
}

@test "mac: on Darwin the GNU folders of brew --prefix come first on PATH (MAC-02)" {
  local p=$TMP/brewprefix g
  for g in coreutils findutils gnu-sed; do mkdir -p "$p/opt/$g/libexec/gnubin"; done
  mkdir -p "$p/opt/other/libexec/gnubin"
  printf '#!/usr/bin/env bash\necho "brew $*" >>"$STUB_LOG"\necho %q\n' "$p" >"$TMP/stubs/brew"
  chmod +x "$TMP/stubs/brew"
  export STUB_UNAME=Darwin
  if is_script; then
    run "$SCRIPT" pm ps
  else
    # the binary needs the GNU tools only for the acceptance tests
    make_shadow acceptance.sh
    printf 'echo "$PATH" >"$STUB_LOG.path"\n' >"$LOCAL/acceptance.sh"
    run "$SCRIPT" pm test
  fi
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
  [[ "$output" == *"podman machine is not running"* && "$output" == *"podman machine start"* ]]
  STUB_MACHINE_SOCK= run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"podman machine is not running"* && "$output" == *"podman machine start"* ]]
  no_compose_call
}

@test "mac: the script uses no GNU sed command T (MAC-04)" {
  script_only 'its text'
  run ! grep -q ';T;' "$SCRIPT"
}

@test "max runtime 0: the key reaches compose and a new broker run warns" {
  broker_fixture
  export STUB_BROKER_STATE=stale SBXCTR_BROKER_MAX_RUNTIME=0
  run_sbx pm broker-restart
  [ "$status" -eq 0 ]
  [[ $(env_of_compose) == *$'\nSBXI_BROKER_MAX_RUNTIME=0\n'* ]]
  [[ $output == *"warning: broker_max_runtime is 0: the broker runs without a time limit"* ]]
}

@test "max runtime 0: no warning for a limited run or a reused broker" {
  broker_fixture
  export STUB_BROKER_STATE=serving
  run_sbx pm broker-restart --max-runtime 2h
  [[ $output != *"without a time limit"* ]]
  export SBXCTR_BROKER_MAX_RUNTIME=0
  run_sbx pm up
  [[ $output != *"without a time limit"* ]]
}

@test "warnings: orange on a terminal, plain with NO_COLOR or when redirected" {
  broker_fixture
  export STUB_BROKER_STATE=stale SBXCTR_BROKER_MAX_RUNTIME=0
  local out=$BATS_TEST_TMPDIR/tty.out
  unset NO_COLOR
  run_in_tty "'$SCRIPT' pm broker-restart" >"$out" 2>&1 || true
  grep -q $'\e\[38;5;208m.*broker_max_runtime is 0' "$out"
  run_in_tty "NO_COLOR=1 '$SCRIPT' pm broker-restart" >"$out" 2>&1 || true
  grep -q 'broker_max_runtime is 0' "$out"
  ! grep -q $'\e\[38;5;208m' "$out"
  run_sbx pm broker-restart
  [[ $output != *$'\e['* ]]
}
