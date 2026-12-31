#!/usr/bin/env bats
# Tests of the proxy that all projects share (AD-103), with stubbed container
# tools: the key mode and what may change this proxy, its start and end, and the
# question before it is made new. tests/live/shared-proxy.bats uses real containers
# shellcheck disable=SC2030,SC2031,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  unset SBXCTR_PROXY_MODE
  cd "$DEMO" || return 1
}

teardown() {
  teardown_fixture
}

# refused <text of the error> <hint>: config validate shows it, and up and
# proxy-restart end with it before any change
refused() {
  local cmd
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ] || { echo "validate: $status $output" >&2; return 1; }
  [[ $output == *"Error $1"* ]] || { echo "validate: $output" >&2; return 1; }
  for cmd in up proxy-restart; do
    : >"$STUB_LOG"
    run --separate-stderr "$SCRIPT" "$cmd"
    [ "$status" -eq 1 ] || { echo "$cmd: $status" >&2; return 1; }
    assert_error_hint "$1" "$2"
    no_change
  done
}

# --- the key mode ---

@test "mode is shared by default, and the project wins over the user file" {
  mode() { "$SCRIPT" config show | grep '^proxy\.mode ' | tr -s ' '; }
  [ "$(mode)" = 'proxy.mode shared default' ]
  write_conf '[proxy]' 'mode = "dedicated"'
  [ "$(mode)" = 'proxy.mode dedicated user' ]
  write_proj '[proxy]' 'mode = "shared"'
  [ "$(mode)" = 'proxy.mode shared project' ]
  [ "$(SBXCTR_PROXY_MODE=dedicated mode)" = 'proxy.mode dedicated env' ]
}

@test "another mode is refused" {
  write_proj '[proxy]' 'mode = "Shared"'
  refused "[proxy] mode is 'Shared'" 'use "shared" or "dedicated"'
}

@test "a project cannot change the shared proxy, and the error names mode = \"dedicated\"" {
  local key value
  for key in 'image = "x:1"' 'pull_policy = "never"' 'proxy_timeout = "30"' 'squid_file = "a"' \
    'allowed_hosts = ["a.org"]' 'allowed_hosts = []' 'allowed_hosts_file = "f"'; do
    write_proj '[proxy]' "$key"
    value=${key%% *}
    refused "$value in [proxy] of $PROJFILE cannot change the shared proxy" \
      "set mode = \"dedicated\" in [proxy] of $PROJFILE, or move $value to $CONF"
  done
  # a wrong type is no way around it
  write_proj '[proxy]' 'allowed_hosts = "a.org"'
  run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 1 ]
  [[ $stderr == *"error: allowed_hosts in [proxy] of $PROJFILE cannot change the shared proxy"* ]]
  no_change
  write_proj '[proxy]' 'mode = "dedicated"' 'allowed_hosts = ["a.org"]'
  "$SCRIPT" config validate
}

@test "variables of the environment cannot change the shared proxy" {
  local var
  for var in SBX_PROXY_IMAGE=x:1 SBXCTR_PROXY_TIMEOUT=30 SBXCTR_SQUID_FILE=/x; do
    export "${var?}"
    refused "${var%%=*} cannot change the shared proxy" \
      "unset it, or set mode = \"dedicated\" in [proxy] of $PROJFILE"
    unset "${var%%=*}"
  done
}

@test "the shared proxy is not built, also not with the user file" {
  mkdir -p img && echo FROM x >img/Dockerfile
  write_proj '[proxy]' 'build = "img"'
  refused "build in [proxy] of $PROJFILE cannot change the shared proxy" \
    "set mode = \"dedicated\" in [proxy] of $PROJFILE, or use an image"
  write_proj
  write_conf '[proxy]' "build = \"$DEMO/img\""
  refused "build in [proxy] of $CONF is not possible for the shared proxy" \
    "remove it, or set mode = \"dedicated\" in [proxy] of $PROJFILE"
}
