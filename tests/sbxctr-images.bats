#!/usr/bin/env bats
# Tests of sbxctr.sh version 8 images: the image of each service (IM-04),
# the generated Compose override (BI-03), IMAGES.lock (images lock,
# images update), and builds (build, up --build). Rule IDs come from
# docs/spec-layout-v2.md (IM, BI) and docs/spec-toml-config.md (S13);
# podman is stubbed (inspect prints fake digests); the override is read from
# the copy the docker-compose stub keeps (ovr)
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
  teardown_fixture
}

AGENT_REF=ghcr.io/bugrasan/sbx-agent:1
PROXY_REF=ghcr.io/bugrasan/sbx-proxy:1
BROKER_REF=ghcr.io/bugrasan/sbx-broker:1
# Pinned references for hand-written locks
LOCKED_AGENT=ghcr.io/bugrasan/sbx-agent@sha256:$(printf 'a%.0s' {1..64})
LOCKED_PROXY=ghcr.io/bugrasan/sbx-proxy@sha256:$(printf 'b%.0s' {1..64})

# Custom Dockerfile for image $1 in sbx-local/images/$1/; with $2 also a
# VERSION file
custom_image() {
  mkdir -p "$LOCAL/images/$1"
  printf 'FROM scratch\n' >"$LOCAL/images/$1/Dockerfile"
  [ -z "${2-}" ] || printf '%s\n' "$2" >"$LOCAL/images/$1/VERSION"
}

# Writes sbx-local/IMAGES.lock (IM-05) with one record per argument
# "<VAR>|<reference>|<pinned>"
write_lock() {
  local a v r p
  {
    printf '# sbxctr image lock\n'
    for a in "$@"; do
      IFS='|' read -r v r p <<<"$a"
      printf '%s\t%s\t%s\n' "$v" "$r" "$p"
    done
  } >"$LOCAL/IMAGES.lock"
}

# The lock record of variable $1 for the reference $2 as images lock writes
# it: <VAR>, <reference>, and <repo>@<digest> with the digest the podman stub
# reports (salt $3)
lock_record() {
  printf '%s\t%s\t%s@%s' "$1" "$2" "${2%:*}" "$(stub_digest "$2" "${3-}")"
}

# The records of IMAGES.lock, sorted
lock_records() {
  grep -v -e '^#' -e '^$' "$LOCAL/IMAGES.lock" | LC_ALL=C sort
}

# Fails unless $1 is a short form (7 or more hex digits, optional sha256:)
# of digest $2
is_short_of() {
  local s=${1#sha256:} d=${2#sha256:}
  [[ ${#s} -ge 7 && $s =~ ^[0-9a-f]+$ && $d == "$s"* ]] ||
    { echo "'$1' is not a short form of '$2'" >&2; return 1; }
}

# The build context of service $1 in the logged override (of subcommand $2),
# absolute: a relative context starts at the folder of the first compose
# file, sbx-base/ (RS-06)
build_ctx() {
  local c
  c=$(ovr ".services.$1.build.context" "${2-}") || return 1
  [ "$c" != null ] || { echo null; return 0; }
  [[ $c == /* ]] || c=$BASE/$c
  realpath -m "$c"
}

# The Dockerfile of service $1 in the logged override, absolute (Compose
# reads a relative dockerfile from the context; default Dockerfile)
build_df() {
  local c d
  c=$(build_ctx "$1") || return 1
  d=$(ovr ".services.$1.build.dockerfile // \"Dockerfile\"") || return 1
  [[ $d == /* ]] || d=$c/$d
  realpath -m "$d"
}

# The build args of service $1 in the logged override as KEY=VALUE lines,
# sorted; Compose allows a map or a list
build_args() {
  ovr ".services.$1.build.args // {} | if type == \"array\" then .[] else to_entries[] | \"\\(.key)=\\(.value)\" end" |
    LC_ALL=C sort
}

# --- the image of each service (IM-03, IM-04, IM-08, BI-03) ---

@test "IM-04 step 3 BI-03 without keys the override sets the published images and pull_policy missing" {
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = "$AGENT_REF" ]
  [ "$(ovr .services.proxy.image)" = "$PROXY_REF" ]
  [ "$(ovr .services.agent.pull_policy)" = missing ]
  [ "$(ovr .services.proxy.pull_policy)" = missing ]
  [ "$(ovr .services.agent.build)" = null ]
  [ "$(ovr .services.proxy.build)" = null ]
}

@test "BI-03 the broker is in the override only with the broker on" {
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.broker)" = null ]
  [ "$(ovr '.services | has("socket")')" = false ]
  broker_fixture
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.broker.image)" = "$BROKER_REF" ]
}

@test "BI-03 the override depends only on the config" {
  set_key agent build sbx-base/images/agent
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  cp "$STUB_LOG.override" "$TMP/first"
  cd "$WS/demo"
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  diff "$TMP/first" "$STUB_LOG.override"
}

@test "BI-03 every compose command gets the override" {
  local c
  for c in ps stop down; do
    rm -f "$STUB_LOG.override"
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
    [ "$(ovr .services.agent.image)" = "$AGENT_REF" ] || { echo "command: $c" >&2; return 1; }
  done
}

# Fails unless the last compose call ran subcommand $1 without the override
# and stderr warns with reason $2 and hint $3 (stop, down, and ps on a broken setup)
ran_without_override() {
  [ "$status" -eq 0 ] || { echo "$1: status $status: $stderr" >&2; return 1; }
  grep -q "^docker-compose $1 " "$STUB_LOG" || { cat "$STUB_LOG" >&2; return 1; }
  [[ $(compose_var COMPOSE_FILE) != *compose.override.yaml* ]] ||
    { echo "$1: $(compose_var COMPOSE_FILE)" >&2; return 1; }
  warned "$2; running without the image override" "$3" || { echo "$1" >&2; return 1; }
}

@test "BI-03 without jq, stop, down, and ps warn and run without the override" {
  local c
  hide_command jq
  for c in stop down ps; do
    : >"$STUB_LOG"
    sbx "$c"
    ran_without_override "$c" 'jq not found' "install it; '$RUN_HINT doctor' lists the required tools"
  done
}

@test "BI-03 with an unwritable TMPDIR, stop, down, and ps warn and run without the override" {
  local c
  for c in stop down ps; do
    : >"$STUB_LOG"
    run --separate-stderr env TMPDIR="$TMP/no/such/dir" "$SCRIPT" "$c"
    ran_without_override "$c" 'cannot create a temp folder for the compose override' \
      "check that you can write to $TMP/no/such/dir"
  done
}

@test "BI-03 up and start still die without jq or with an unwritable TMPDIR" {
  local c
  for c in up start; do
    : >"$STUB_LOG"
    run --separate-stderr env TMPDIR="$TMP/no/such/dir" "$SCRIPT" "$c"
    [ "$status" -eq 1 ] || { echo "$c: status $status: $stderr" >&2; return 1; }
    [[ $stderr == *"cannot create a temp folder for the compose override"* ]] ||
      { echo "$c: $stderr" >&2; return 1; }
  done
  hide_command jq
  for c in up start; do
    sbx "$c"
    [ "$status" -eq 1 ] || { echo "$c: status $status: $stderr" >&2; return 1; }
    [[ $stderr == *"jq not found"* ]] || { echo "$c: $stderr" >&2; return 1; }
  done
}

@test "IM-03 IM-04 the image key of a section sets the image of its service" {
  set_key agent image ghcr.io/me/agent:5
  set_key proxy image localhost/my-proxy:dev
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = ghcr.io/me/agent:5 ]
  [ "$(ovr .services.proxy.image)" = localhost/my-proxy:dev ]
}

@test "IM-03 S13 the image key in [agent] of the user file applies too" {
  set_user_key agent image ghcr.io/me/agent:6
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = ghcr.io/me/agent:6 ]
}

@test "IM-03 pull_policy takes every Compose value" {
  local v
  for v in always never missing build daily weekly every_12h every_2d; do
    set_key agent pull_policy "$v"
    sbx up
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    [ "$(ovr .services.agent.pull_policy)" = "$v" ] || { echo "value: $v" >&2; return 1; }
  done
}

@test "IM-03 HN-03 an invalid pull_policy dies before any compose call" {
  local sec
  for sec in agent proxy; do
    write_proj "[$sec]" 'pull_policy = "sometimes"'
    sbx up
    assert_error_hint "[$sec] pull_policy 'sometimes' is invalid" \
      "use always, never, missing, build, daily, weekly, or every_<duration>" ||
      { echo "section: $sec" >&2; return 1; }
  done
  no_compose_call
}

@test "IM-03 an image with whitespace is invalid" {
  set_key agent image 'ghcr.io/me/a b:1'
  sbx up
  [ "$status" -eq 1 ]
  [[ ${stderr%%$'\n'*} == "sbxctr.sh: error: [agent] image 'ghcr.io/me/a b:1' is invalid"* ]] ||
    { echo "$stderr" >&2; return 1; }
  no_compose_call
}

@test "IM-04 IM-08 AC9 up uses the locked digest of a matching record" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT" "SBX_PROXY_IMAGE|$PROXY_REF|$LOCKED_PROXY"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = "$LOCKED_AGENT" ]
  [ "$(ovr .services.proxy.image)" = "$LOCKED_PROXY" ]
  [ "$(compose_var SBX_AGENT_IMAGE)" = "$LOCKED_AGENT" ]
  [ "$(compose_var SBX_PROXY_IMAGE)" = "$LOCKED_PROXY" ]
}

@test "IM-08 the variables are exported before the first compose command" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local first
  first=$(grep '^docker-compose ' "$STUB_LOG" | grep -v '^docker-compose ps -q' | head -n 1)
  [[ $first == *" SBX_AGENT_IMAGE=$LOCKED_AGENT "* ]] || { echo "$first" >&2; return 1; }
}

@test "IM-05 O69 a lock record for another reference warns and is not used" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  set_key agent image ghcr.io/me/agent:5
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # O69: up keeps the stderr warning; only config validate prints Warning
  warned "IMAGES.lock pins $AGENT_REF, not ghcr.io/me/agent:5" \
    "run '$RUN_HINT images update'"
  lacks_line_re ' Warning '
  [ "$(ovr .services.agent.image)" = ghcr.io/me/agent:5 ]
}

@test "IM-05 OUT-08 O69 config validate reports a lock record for another reference as a Warning line" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  set_key agent image ghcr.io/me/agent:5
  sbx config validate
  output_has_status "SBX_AGENT_IMAGE Warning IMAGES.lock pins $AGENT_REF, not ghcr.io/me/agent:5" \
    "run '$RUN_HINT images update'"
  lacks_line_re 'warning: ' "$stderr"
}

@test "IM-04 step 1: a variable in the environment beats the lock" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  SBX_AGENT_IMAGE=docker.io/me/agent:2 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = docker.io/me/agent:2 ]
  [ "$(compose_var SBX_AGENT_IMAGE)" = docker.io/me/agent:2 ]
}

@test "IM-04 step 1: a variable in the environment ignores build" {
  set_key agent build sbx-base/images/agent
  SBX_AGENT_IMAGE=docker.io/me/agent:2 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = docker.io/me/agent:2 ]
  [ "$(ovr .services.agent.build)" = null ]
}

@test "IM-04 step 1: an empty variable in the environment does not count" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  SBX_AGENT_IMAGE= run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = "$LOCKED_AGENT" ]
}

@test "IM-04 step 2 BI-02 build without image: localhost/sbx-<image>:<name>-<version>; the lock does not apply" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  set_key agent build sbx-base/images/agent
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = "localhost/sbx-agent:demo-$(head -n 1 "$BASE/images/agent/VERSION")" ]
  [ "$(ovr .services.proxy.image)" = "$PROXY_REF" ]
}

@test "IM-04 step 2 build with image: the image key names the built image" {
  set_key agent build sbx-base/images/agent
  set_key agent image localhost/my-agent:dev
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = localhost/my-agent:dev ]
  [ "$(build_ctx agent)" = "$BASE" ]
}

@test "BI-01 BI-03 a build folder below sbx-base/images/ builds with the context sbx-base/" {
  set_key agent build sbx-base/images/agent
  set_key proxy build sbx-base/images/proxy
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_ctx agent)" = "$BASE" ]
  [ "$(build_df agent)" = "$BASE/images/agent/Dockerfile" ]
  [ "$(build_ctx proxy)" = "$BASE" ]
  [ "$(build_df proxy)" = "$BASE/images/proxy/Dockerfile" ]
}

@test "BI-01 a custom build folder is its own context" {
  custom_image agent 2.1.0
  set_key agent build sbx-local/images/agent
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_ctx agent)" = "$LOCAL/images/agent" ]
  [ "$(build_df agent)" = "$LOCAL/images/agent/Dockerfile" ]
  [ "$(ovr .services.agent.image)" = localhost/sbx-agent:demo-2.1.0 ]
}

@test "BI-01 an absolute build folder works" {
  mkdir -p "$TMP/img"
  printf 'FROM scratch\n' >"$TMP/img/Dockerfile"
  set_key proxy build "$TMP/img"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_ctx proxy)" = "$TMP/img" ]
}

@test "BI-02 a build folder without VERSION is tagged custom" {
  custom_image proxy
  set_key proxy build sbx-local/images/proxy
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.proxy.image)" = localhost/sbx-proxy:demo-custom ]
}

@test "BI-01 a build folder without a Dockerfile dies" {
  mkdir -p "$LOCAL/images/agent"
  set_key agent build sbx-local/images/agent
  sbx up
  assert_error_hint "sbx-local/images/agent/Dockerfile missing" \
    "add it, or change build in [agent]"
  no_compose_call
  # O99: config validate holds the same step in its error line
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/images/agent/Dockerfile missing" \
    "add it, or change build in [agent]"
}

@test "BI-03 O33 agent build args: AGENT_UID, AGENT_GID, and BASE_IMAGE only when set" {
  set_key agent build sbx-base/images/agent
  set_key proxy build sbx-base/images/proxy
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_args agent | cut -d= -f1 | tr '\n' ' ')" = "AGENT_GID AGENT_UID " ]
  build_args agent | grep -qx "AGENT_UID=1000"
  build_args agent | grep -qx "AGENT_GID=1000"
  set_key agent base_image ghcr.io/me/base:2
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_args agent | grep -qx 'BASE_IMAGE=ghcr.io/me/base:2'
  [[ $(build_args proxy) != *BASE_IMAGE* ]]
}

@test "BI-03 S13 base_image in [agent] of the user file applies too" {
  set_key agent build sbx-base/images/agent
  set_user_key agent base_image ghcr.io/me/base:3
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_args agent | grep -qx 'BASE_IMAGE=ghcr.io/me/base:3'
}

@test "BI-03 the broker builds with the broker on and [broker] build set" {
  broker_fixture
  set_key broker build sbx-base/images/broker
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_ctx broker)" = "$BASE" ]
  [ "$(build_df broker)" = "$BASE/images/broker/Dockerfile" ]
}

@test "BI-03 AD-72 with the Podman runtime sbxctr exports DOCKER_BUILDKIT=0" {
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var DOCKER_BUILDKIT)" = 0 ]
}

@test "BI-02 O31 two projects get different local images" {
  set_key agent build sbx-base/images/agent
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local one
  one=$(ovr .services.agent.image)
  cp -a "$DEMO" "$TMP/_other"
  set_key_in "$TMP/_other/sbxctr.toml" project name other
  mv "$TMP/_other/mnt-workspaces/demo" "$TMP/_other/mnt-workspaces/other"
  cd "$TMP/_other"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$one" = "localhost/sbx-agent:demo-1.0.0" ]
  [ "$(ovr .services.agent.image)" = "localhost/sbx-agent:other-1.0.0" ]
}

# --- build and up --build (BI-04, BI-05, V7-17, V7-21) ---

@test "BI-04 build runs docker-compose build for the services with a build key" {
  set_key agent build sbx-base/images/agent
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_args)" = "build agent" ]
  [ "$(build_ctx agent build)" = "$BASE" ]
  set_key proxy build sbx-base/images/proxy
  sbx pm build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_args)" = "build agent proxy" ]
}

@test "BI-04 V7-21 build --pull passes --pull to docker-compose build" {
  set_key agent build sbx-base/images/agent
  sbx build --pull
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_args)" = "build --pull agent" ]
  log_lacks 'podman build'
}

@test "BI-04 the broker builds only with the broker on" {
  set_key broker build sbx-base/images/broker
  sbx build
  [ "$status" -eq 2 ]
  broker_fixture
  set_key broker build sbx-base/images/broker
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_args)" = "build broker" ]
}

@test "BI-04 DF9 nothing to build is a usage error with the hint" {
  sbx build
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "${stderr%%$'\n'*}" = "sbxctr.sh: error: build: nothing to build" ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"set build in [agent], [proxy], or [broker] of sbxctr.toml"* ]]
  no_compose_call
}

@test "BI-04 a failing docker-compose build fails the build" {
  set_key agent build sbx-base/images/agent
  STUB_BUILD_RC=1 run --separate-stderr "$SCRIPT" build
  [ "$status" -ne 0 ]
}

@test "BI-05 up --build runs docker-compose up --build with the override" {
  set_key agent build sbx-base/images/agent
  sbx up --build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ " $(compose_args) " == *" --build "* ]] || { compose_call >&2; return 1; }
  [[ $(compose_args) == up* ]]
  [ "$(build_ctx agent up)" = "$BASE" ]
}

@test "BI-05 up --build without a build key is the usage error of build" {
  sbx up --build
  [ "$status" -eq 2 ]
  [ "${stderr%%$'\n'*}" = "sbxctr.sh: error: build: nothing to build" ] || { echo "$stderr" >&2; return 1; }
  log_lacks 'docker-compose up'
}

@test "BI-07 S13 the key images is gone: an unknown key" {
  write_proj '[project]' 'images = "local"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"$PROJFILE:2: unknown key 'images'"* ]]
  [ "$(ovr .services.agent.image)" = "$AGENT_REF" ]
}

# --- images lock and images update (IM-05 to IM-07) ---

@test "IM-05 IM-06 images lock pulls the published images and writes reference and digest" {
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(head -n 1 "$LOCAL/IMAGES.lock")" = '# sbxctr image lock' ]
  {
    lock_record SBX_AGENT_IMAGE "$AGENT_REF"; echo
    lock_record SBX_BROKER_IMAGE "$BROKER_REF"; echo
    lock_record SBX_PROXY_IMAGE "$PROXY_REF"; echo
  } >"$TMP/want"
  lock_records | assert_file_is "$TMP/want"
  local r
  for r in "$AGENT_REF" "$PROXY_REF" "$BROKER_REF"; do
    grep -Eq "^podman pull (.* )?$(re_escape "$r")$" "$STUB_LOG" ||
      { echo "no pull of $r" >&2; return 1; }
  done
  [[ $(cat "$LOCAL/IMAGES.lock") != *debian* ]]
}

@test "IM-06 OUT-10 images lock prints one Locked line per record with a short digest" {
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(grep -c ' Locked ' <<<"$output")" -eq 3 ]
  local var ref re
  for var in SBX_AGENT_IMAGE:$AGENT_REF SBX_PROXY_IMAGE:$PROXY_REF SBX_BROKER_IMAGE:$BROKER_REF; do
    ref=${var#*:} var=${var%%:*}
    re="^$var Locked $(ere "${ref%:*}")@([^ ]+)\$"
    grep -Eq "$re" <<<"$output" || { echo "no line for $var: $output" >&2; return 1; }
    [[ $(grep -E "$re" <<<"$output") =~ $re ]]
    is_short_of "${BASH_REMATCH[1]}" "$(stub_digest "$ref")"
  done
  no_prog_prefix
}

@test "IM-06 OUT-03 images lock: each pull is a slow step with a Pulling working line" {
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local var ref
  for var in SBX_AGENT_IMAGE:$AGENT_REF SBX_PROXY_IMAGE:$PROXY_REF SBX_BROKER_IMAGE:$BROKER_REF; do
    ref=${var#*:} var=${var%%:*}
    output_has_line "$var Pulling $ref" || return 1
    # the working line comes before the status line of the same object
    [ "$(grep -n "^$var Pulling " <<<"$output" | cut -d: -f1)" -lt \
      "$(grep -n "^$var Locked " <<<"$output" | cut -d: -f1)" ] || { echo "$output" >&2; return 1; }
  done
  # OUT-03 O77: no elapsed time, so the reference is the last word
  grep -Eq "^SBX_AGENT_IMAGE Locked [^ ]+\$" <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "IM-06 OUT-03 images lock --console tty ends each Pulling line with a newline" {
  sbx images lock --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # BUG-15: each working line ends before its pull, since podman writes to
  # the terminal; the Locked lines come after the lock file is written
  local re=" … SBX_AGENT_IMAGE +Pulling +$(ere "$AGENT_REF") *"$'\n'" … SBX_PROXY_IMAGE +Pulling "
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
  re=" … SBX_BROKER_IMAGE +Pulling +$(ere "$BROKER_REF") *"$'\n'" ✔ SBX_AGENT_IMAGE +Locked +"
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
  [[ $output != *$'\r\e[2K'* ]] || { printf '%q\n' "$output" >&2; return 1; }
  assert_tty_columns
}

# Wraps the podman stub: a pull prints "stub-pull-out <ref>" on stdout and
# "stub-pull-err <ref>" on stderr; the pull of reference $1, if given, fails
stub_noisy_pull() {
  mv "$TMP/stubs/podman" "$TMP/stubs/podman-orig"
  cat >"$TMP/stubs/podman" <<STUB
#!/usr/bin/env bash
if [ "\${1-}" = pull ]; then
  echo "stub-pull-out \$2"
  echo "stub-pull-err \$2" >&2
  [ "\$2" != "${1-}" ] || exit 125
fi
exec "\${0%/*}/podman-orig" "\$@"
STUB
  chmod +x "$TMP/stubs/podman"
}

@test "IM-06 OUT-09 images lock: podman's pull output reaches the command's stderr" {
  stub_noisy_pull
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # BUG-15: podman's stdout and stderr both go to the user's stderr, unchanged
  local ref
  for ref in "$AGENT_REF" "$PROXY_REF" "$BROKER_REF"; do
    stderr_has_line "stub-pull-out $ref" || return 1
    stderr_has_line "stub-pull-err $ref" || return 1
  done
  lacks_line_re 'stub-pull-'
}

@test "IM-06 OUT-03 images lock --console tty: podman's pull output never lands in a working line" {
  stub_noisy_pull
  # stdout and stderr in one stream, as on a terminal
  run "$SCRIPT" images lock --console tty
  [ "$status" -eq 0 ] || { printf '%q\n' "$output" >&2; return 1; }
  # the working line ends with a newline before podman writes
  local re=" … SBX_AGENT_IMAGE +Pulling +$(ere "$AGENT_REF") *"$'\n'"stub-pull-out $(ere "$AGENT_REF")"$'\n'"stub-pull-err $(ere "$AGENT_REF")"$'\n'" … SBX_PROXY_IMAGE +Pulling "
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
}

@test "IM-06 OUT-03 images lock --console tty: a failed pull ends its working line, then podman's output and the error" {
  stub_noisy_pull "$PROXY_REF"
  run "$SCRIPT" images lock --console tty
  [ "$status" -eq 1 ]
  # podman's output as it wrote it (not indented), then the error and a hint
  local re=" … SBX_PROXY_IMAGE +Pulling +$(ere "$PROXY_REF") *"$'\n'"stub-pull-out $(ere "$PROXY_REF")"$'\n'"stub-pull-err $(ere "$PROXY_REF")"$'\n'"sbxctr\\.sh: (error: )?cannot pull $(ere "$PROXY_REF")"$'\n'"hint: "
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
  lacks_line_re '^    stub-pull-'
}

@test "IM-06 OUT-10 images lock: a failed second pull prints no Locked line and writes no lock" {
  stub_noisy_pull "$PROXY_REF"
  sbx images lock
  [ "$status" -eq 1 ]
  lacks_line_re ' Locked( |$)'
  [ ! -e "$LOCAL/IMAGES.lock" ]
  # the pull of the first image happened; its line would claim a lock
  output_has_line "SBX_AGENT_IMAGE Pulling $AGENT_REF"
}

@test "IM-07 OUT-10 images update: a failed second pull prints no Unchanged or Updated line" {
  sbx images lock
  [ "$status" -eq 0 ]
  local before
  before=$(checksum "$LOCAL/IMAGES.lock")
  stub_noisy_pull "$PROXY_REF"
  export STUB_DIGEST_SALT=2
  sbx images update
  [ "$status" -eq 1 ]
  lacks_line_re ' (Unchanged|Updated)( |$)'
  [ "$(checksum "$LOCAL/IMAGES.lock")" = "$before" ]
}

@test "IM-06 OUT-03 images lock plain: each working line and podman's output, then the Locked lines in variable order" {
  stub_noisy_pull
  # stdout and stderr in one stream, as in a log
  run "$SCRIPT" images lock --console plain
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local order
  order=$(grep -Eo '^(SBX_[A-Z]+_IMAGE (Pulling|Locked)|stub-pull-out [^:]+)' <<<"$output" |
    sed 's/^stub-pull-out .*sbx-\([a-z]*\)$/pull \1/' | tr '\n' ',')
  [ "$order" = "SBX_AGENT_IMAGE Pulling,pull agent,SBX_PROXY_IMAGE Pulling,pull proxy,SBX_BROKER_IMAGE Pulling,pull broker,SBX_AGENT_IMAGE Locked,SBX_PROXY_IMAGE Locked,SBX_BROKER_IMAGE Locked," ] ||
    { echo "$order: $output" >&2; return 1; }
}

@test "OUT-04 images lock and images update refuse an invalid --console value" {
  sbx images lock --console 1
  assert_usage_error 'images lock: --console takes auto, tty, or plain' images
  sbx images update --console 1
  assert_usage_error 'images update: --console takes auto, tty, or plain' images
  log_lacks 'podman pull'
}

@test "IM-05 IM-06 images lock records the image key as the reference" {
  set_key agent image ghcr.io/me/agent:5
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -qxF "$(lock_record SBX_AGENT_IMAGE ghcr.io/me/agent:5)" "$LOCAL/IMAGES.lock"
}

@test "IM-06 images lock skips a service whose image the environment sets" {
  SBX_AGENT_IMAGE=docker.io/me/agent:2 run --separate-stderr "$SCRIPT" images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(lock_records | cut -f1 | tr '\n' ' ')" = "SBX_BROKER_IMAGE SBX_PROXY_IMAGE " ]
  log_lacks 'podman pull docker.io/me/agent'
}

@test "IM-05 IM-06 images lock never locks a service with build" {
  set_key agent build sbx-base/images/agent
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(lock_records | cut -f1 | tr '\n' ' ')" = "SBX_BROKER_IMAGE SBX_PROXY_IMAGE " ]
  # OUT-10 IM-06: a service that builds gets a Skipped line
  output_has_line "SBX_AGENT_IMAGE Skipped built locally"
  lacks_line_re '^SBX_AGENT_IMAGE (Pulling|Locked)'
}

@test "IM-06 OUT-01 the Skipped line of a built service has the skipped glyph in the tty form" {
  set_key agent build sbx-base/images/agent
  sbx images lock --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^ - SBX_AGENT_IMAGE +Skipped +built locally$' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
}

@test "IM-06 HN-03 images lock refuses an existing lock" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  local before
  before=$(checksum "$LOCAL/IMAGES.lock")
  sbx images lock
  assert_error_hint "sbx-local/IMAGES.lock exists" "run '$RUN_HINT images update'"
  [ "$(checksum "$LOCAL/IMAGES.lock")" = "$before" ]
  log_lacks 'podman pull'
}

@test "IM-07 HN-03 images update needs the lock" {
  sbx images update
  assert_error_hint "sbx-local/IMAGES.lock missing" "run '$RUN_HINT images lock'"
  log_lacks 'podman pull'
}

@test "IM-07 OUT-10 images update prints Unchanged for the same digests" {
  sbx images lock
  [ "$status" -eq 0 ]
  sbx images update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "SBX_AGENT_IMAGE Unchanged"
  output_has_status "SBX_PROXY_IMAGE Unchanged"
  output_has_status "SBX_BROKER_IMAGE Unchanged"
  no_prog_prefix
}

@test "IM-07 OUT-10 images update rewrites the lock and prints Updated old -> new" {
  sbx images lock
  [ "$status" -eq 0 ]
  export STUB_DIGEST_SALT=2
  sbx images update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local re="^SBX_AGENT_IMAGE Updated ([^ ]+) -> ([^ ]+)\$"
  [[ $(grep -E "$re" <<<"$output") =~ $re ]] || { echo "$output" >&2; return 1; }
  # is_short_of runs =~ itself, which replaces BASH_REMATCH
  local old=${BASH_REMATCH[1]} new=${BASH_REMATCH[2]}
  is_short_of "$old" "$(stub_digest "$AGENT_REF")"
  is_short_of "$new" "$(stub_digest "$AGENT_REF" 2)"
  grep -qxF "$(lock_record SBX_AGENT_IMAGE "$AGENT_REF" 2)" "$LOCAL/IMAGES.lock"
}

@test "IM-07 images update resolves with the lock ignored" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|ghcr.io/bugrasan/sbx-agent@sha256:$(printf '0%.0s' {1..64})"
  sbx images update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq "^podman pull (.* )?$(re_escape "$AGENT_REF")$" "$STUB_LOG"
  grep -qxF "$(lock_record SBX_AGENT_IMAGE "$AGENT_REF")" "$LOCAL/IMAGES.lock"
}

@test "IM-05 AD-75 a malformed IMAGES.lock record is an error in up, images update, and config validate" {
  local bad fix="delete the file and run '$RUN_HINT images lock'"
  for bad in "SBX_AGENT_IMAGE	$LOCKED_AGENT" "SBX_AGENT_IMAGE $AGENT_REF $LOCKED_AGENT" \
    "SBX_SOCKET_IMAGE	x:1	$LOCKED_AGENT" "SBX_AGENT_IMAGE	$AGENT_REF	ghcr.io/x:1"; do
    printf '# sbxctr image lock\n\n%s\n' "$bad" >"$LOCAL/IMAGES.lock"
    sbx up
    assert_error_hint "sbx-local/IMAGES.lock:3: malformed record" "$fix" || { echo "record: $bad" >&2; return 1; }
    sbx images update
    assert_error_hint "sbx-local/IMAGES.lock:3: malformed record" "$fix" || { echo "record: $bad" >&2; return 1; }
    sbx config validate
    [ "$status" -eq 1 ]
    output_has_error "sbx-local/IMAGES.lock:3: malformed record" "$fix" || { echo "record: $bad" >&2; return 1; }
  done
  log_lacks 'docker-compose up'
}

# --- compose files and Dockerfiles of the repo (IM-01, IM-02, BI-06) ---

@test "IM-02 the base compose files reference the floating majors" {
  grep -qF 'image: ${SBX_AGENT_IMAGE:-ghcr.io/bugrasan/sbx-agent:1}' "$BASE/compose.yaml"
  grep -qF 'image: ${SBX_PROXY_IMAGE:-ghcr.io/bugrasan/sbx-proxy:1}' "$BASE/compose.yaml"
  grep -qF 'image: ${SBX_BROKER_IMAGE:-ghcr.io/bugrasan/sbx-broker:1}' "$BASE/compose.broker.yaml"
  grep -qF 'image: docker.io/library/debian:trixie-slim' "$BASE/compose.yaml"
}

@test "IM-01 IM-02 no compose file has a build section or an old image variable" {
  run grep -nE '^\s*build:|(^|[^_A-Z])(AGENT|SQUID|BROKER)_IMAGE' "$BASE"/compose*.yaml
  [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
}

@test "BI-06 the agent Dockerfile starts with ARG BASE_IMAGE and FROM it" {
  run grep -vE '^\s*(#|$)' "$FIXTURE/checkout/images/agent/Dockerfile"
  [ "${lines[0]}" = 'ARG BASE_IMAGE=ghcr.io/bugrasan/devcontainer-base-ai/base:latest' ]
  [ "${lines[1]}" = 'FROM ${BASE_IMAGE}' ]
}

@test "IMG-01 IMG-04 the proxy image uses the slim Debian base and checks UID and GID 13" {
  local f=$FIXTURE/checkout/images/proxy/Dockerfile
  grep -qxF 'FROM docker.io/library/debian:trixie-slim' "$f"
  grep -qF '[ "$(id -u proxy)" = 13 ] && [ "$(id -g proxy)" = 13 ]' "$f"
  grep -qxF 'USER 13:13' "$f"
}
