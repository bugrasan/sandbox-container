#!/usr/bin/env bats
# Tests of the images of sbxctr.sh: the image of each service (IM-04), the
# generated Compose override (BI-03), IMAGES.lock and the check against the
# registry, and builds (build, up --build). Rule IDs come from
# docs/spec-layout-v2.md (IM, BI) and docs/spec-toml-config.md (S13); podman
# and docker-compose are stubbed (fake digests); the override is read from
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
PROXY_REF=ghcr.io/bugrasan/sbx-proxy:2
BROKER_REF=ghcr.io/bugrasan/sbx-broker:1
# The references of a lock: the versions of sbx-base/images/ of the fixture
AGENT_VREF=ghcr.io/bugrasan/sbx-agent:$(head -n 1 "$BATS_TEST_DIRNAME/../images/agent/VERSION")
PROXY_VREF=ghcr.io/bugrasan/sbx-proxy:$(head -n 1 "$BATS_TEST_DIRNAME/../images/proxy/VERSION")
BROKER_VREF=ghcr.io/bugrasan/sbx-broker:$(head -n 1 "$BATS_TEST_DIRNAME/../images/broker/VERSION")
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

# The lock record of variable $1 for the reference $2 as the script writes
# it: <VAR>, <reference>, and <repo>@<digest> with the digest the
# docker-compose stub reports (salt $3)
lock_record() {
  printf '%s\t%s\t%s@%s' "$1" "$2" "${2%:*}" "$(stub_digest "$2" "${3-}")"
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
  script_only 'jq'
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
  # only the Bash script needs jq
  is_script || return 0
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
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT" "SBX_PROXY_IMAGE|$PROXY_VREF|$LOCKED_PROXY"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *IMAGES.lock* ]] || { echo "$stderr" >&2; return 1; }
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
    "run '$RUN_HINT update --images'"
  lacks_line_re ' Warning '
  [ "$(ovr .services.agent.image)" = ghcr.io/me/agent:5 ]
}

@test "IM-05 OUT-08 O69 config validate reports a lock record for another reference as a Warning line" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  set_key agent image ghcr.io/me/agent:5
  sbx config validate
  output_has_status "SBX_AGENT_IMAGE Warning IMAGES.lock pins $AGENT_REF, not ghcr.io/me/agent:5" \
    "run '$RUN_HINT update --images'"
  lacks_line_re 'warning: ' "$stderr"
}

@test "UP-A2 up keeps the locked image and warns when the base has another version" {
  local v
  # :1 is the record of an older sbxctr
  for v in 0.9.0 1; do
    write_lock "SBX_AGENT_IMAGE|${AGENT_REF%:*}:$v|$LOCKED_AGENT"
    sbx up
    [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
    warned "IMAGES.lock pins ${AGENT_REF%:*}:$v, not $AGENT_VREF of sbx-base/; using the locked image" \
      "run '$RUN_HINT update --images'"
    [ "$(ovr .services.agent.image)" = "$LOCKED_AGENT" ]
    # no record: the default stays (UP-A4)
    [ "$(ovr .services.proxy.image)" = "$PROXY_REF" ]
  done
  # the other commands use the same image, without the warning
  sbx ps
  [ "$status" -eq 0 ]
  [ "$(ovr .services.agent.image)" = "$LOCKED_AGENT" ]
  [[ $stderr != *IMAGES.lock* ]] || { echo "$stderr" >&2; return 1; }
}

@test "UP-A2 config validate reports a lock of another base version as a Warning line" {
  write_lock "SBX_AGENT_IMAGE|${AGENT_REF%:*}:0.9.0|$LOCKED_AGENT"
  sbx config validate
  output_has_status "SBX_AGENT_IMAGE Warning IMAGES.lock pins ${AGENT_REF%:*}:0.9.0, not $AGENT_VREF of sbx-base/; using the locked image" \
    "run '$RUN_HINT update --images'"
  lacks_line_re 'warning: ' "$stderr"
}

@test "UP-A2 a lock of another broker version warns only with the broker on" {
  write_lock "SBX_BROKER_IMAGE|${BROKER_REF%:*}:0.9.0|${BROKER_REF%:*}@${LOCKED_AGENT##*@}"
  sbx config validate
  lacks_line_re 'IMAGES\.lock'
  broker_fixture
  sbx config validate
  output_has_status "SBX_BROKER_IMAGE Warning IMAGES.lock pins ${BROKER_REF%:*}:0.9.0, not $BROKER_VREF of sbx-base/; using the locked image"
}

@test "UP-A2 IL-01 up keeps the locked image and warns when the base has no valid version" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT" "SBX_PROXY_IMAGE|other.example/p:1|$LOCKED_PROXY"
  base_unlock
  chmod u+w "$BASE/images/agent"
  rm "$BASE/images/agent/VERSION"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "sbx-base/images/agent/VERSION is missing" "run '$RUN_HINT update --base'"
  [ "$(ovr .services.agent.image)" = "$LOCKED_AGENT" ]
  # UP-A3 without a key: the lock names another repository than the default
  warned "IMAGES.lock pins other.example/p:1, not $PROXY_REF" "run '$RUN_HINT update --images'"
  [ "$(ovr .services.proxy.image)" = "$PROXY_REF" ]
}

@test "UP-A3 the image key with another tag of the default repository is used without the lock" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT"
  set_key agent image "${AGENT_REF%:*}:0.8.0"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "IMAGES.lock pins $AGENT_VREF, not ${AGENT_REF%:*}:0.8.0" "run '$RUN_HINT update --images'"
  [ "$(ovr .services.agent.image)" = "${AGENT_REF%:*}:0.8.0" ]
  # the key that the lock names is pinned, without a warning
  write_lock "SBX_AGENT_IMAGE|${AGENT_REF%:*}:0.8.0|$LOCKED_AGENT"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = "$LOCKED_AGENT" ]
  [[ $stderr != *IMAGES.lock* ]] || { echo "$stderr" >&2; return 1; }
}

@test "IL-03 up uses the unpinned image of a pull_policy for a moving tag and warns about its record" {
  local v
  for v in always daily weekly every_12h; do
    write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT" "SBX_PROXY_IMAGE|$PROXY_VREF|$LOCKED_PROXY"
    set_key agent pull_policy "$v"
    sbx up
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    warned "IMAGES.lock pins $AGENT_VREF, but pull_policy is $v; using $AGENT_REF" \
      "run '$RUN_HINT update --images'" || { echo "value: $v" >&2; return 1; }
    [ "$(ovr .services.agent.image)" = "$AGENT_REF" ]
    [ "$(compose_var SBX_AGENT_IMAGE)" = "$AGENT_REF" ]
    [ "$(ovr .services.proxy.image)" = "$LOCKED_PROXY" ]
  done
  # an image key as well, also when the record names it
  set_key agent image ghcr.io/me/agent:5
  write_lock "SBX_AGENT_IMAGE|ghcr.io/me/agent:5|$LOCKED_AGENT"
  sbx up
  warned "IMAGES.lock pins ghcr.io/me/agent:5, but pull_policy is every_12h; using ghcr.io/me/agent:5" \
    "run '$RUN_HINT update --images'"
  [ "$(ovr .services.agent.image)" = ghcr.io/me/agent:5 ]
  # without a record there is nothing to say
  rm "$LOCAL/IMAGES.lock"
  sbx up
  [ "$status" -eq 0 ]
  [[ $stderr != *IMAGES.lock* ]] || { echo "$stderr" >&2; return 1; }
}

@test "IL-03 up uses the lock with pull_policy missing, never, and build" {
  local v
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT"
  for v in missing never build; do
    set_key agent pull_policy "$v"
    sbx up
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    [ "$(ovr .services.agent.image)" = "$LOCKED_AGENT" ] || { echo "value: $v" >&2; return 1; }
    [[ $stderr != *IMAGES.lock* ]] || { echo "$v: $stderr" >&2; return 1; }
  done
}

@test "IL-03 config validate reports a record that pull_policy leaves unused, for the broker only with it on" {
  write_lock "SBX_BROKER_IMAGE|$BROKER_VREF|${BROKER_REF%:*}@${LOCKED_AGENT##*@}"
  export SBXCTR_BROKER_PULL_POLICY=daily
  sbx config validate
  lacks_line_re 'IMAGES\.lock'
  broker_fixture
  sbx config validate
  output_has_status "SBX_BROKER_IMAGE Warning IMAGES.lock pins $BROKER_VREF, but pull_policy is daily; using $BROKER_REF" \
    "run '$RUN_HINT update --images'"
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

@test "BI-04 DF9 UP-A5 nothing to build is a usage error with the hint" {
  sbx build
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  assert_usage_error "build: nothing to build; the images are published ones" '' '' \
    "run '$RUN_HINT update' to get newer images, or set build in [agent], [proxy], or [broker] of sbxctr.toml"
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

@test "BI-05 UP-A5 up --build without a build key is the usage error of build" {
  sbx up --build
  [ "$status" -eq 2 ]
  assert_usage_error "build: nothing to build; the images are published ones" '' '' \
    "run '$RUN_HINT update' to get newer images, or set build in [agent], [proxy], or [broker] of sbxctr.toml"
  log_lacks 'docker-compose up'
}

@test "BI-07 S13 the key images is gone: an unknown key" {
  write_proj '[project]' 'images = "local"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"$PROJFILE:2: unknown key 'images'"* ]]
  [ "$(ovr .services.agent.image)" = "$AGENT_REF" ]
}

# --- the lock file and the check against the registry ---

# Runs only the check of the images for base folder $1 (default sbx-base/),
# then writes the lock with $2 = write_lock: a hidden command of the binary for
# these tests, and the functions of the Bash script. Prints
# a line "<image>|<state>|<reference>|<pin>|<why>|<old date>|<new date>" per
# image, or "failed: <error>" with exit 3 when check_images returns 1
check() {
  if ! is_script; then
    run --separate-stderr "$SCRIPT" __check-images "$@"
    return
  fi
  mkdir -p "$TMP/fn"
  {
    sed '/^main "\$@"$/,$d' "$SCRIPT"
    cat <<'BODY'
OS=$(uname)
load_config
load_context
check_images "${1:-$BASE_DIR}" || { echo "failed: $IMG_ERR"; exit 3; }
for i in agent proxy broker; do
  echo "$i|${IMG_STATE[$i]}|${IMG_REF[$i]-}|${IMG_PIN[$i]-}|${IMG_WHY[$i]-}|${IMG_OLD_DATE[$i]-}|${IMG_NEW_DATE[$i]-}"
done
eval "${2-}"
BODY
  } >"$TMP/fn/sbxctr.sh"
  run --separate-stderr bash "$TMP/fn/sbxctr.sh" "$@"
}

# The pin of reference $1 as the check returns it (salt $2)
pin_of() { printf '%s@%s' "${1%:*}" "$(stub_digest "$1" "${2-}")"; }

# Fails unless the last check printed the line $1
has_row() {
  output_has_line "$1" || { printf 'no line: %s\n%s\n%s\n' "$1" "$output" "$stderr" >&2; return 1; }
}

# Fails unless the last check looked up no digest
no_lookup() { log_lacks '--resolve-image-digests'; }

@test "IL-01 IL-04 RD-01 the check without a lock: Unlocked, the versions of sbx-base/, one lookup, no pull" {
  check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Unlocked|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
  has_row "proxy|Unlocked|$PROXY_VREF|$(pin_of "$PROXY_VREF")|||"
  has_row "broker|Unlocked|$BROKER_VREF|$(pin_of "$BROKER_VREF")|||"
  [ "$(grep -c -- '--resolve-image-digests' "$STUB_LOG")" -eq 1 ]
  grep -q "^docker-compose config --resolve-image-digests --format json | DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock " "$STUB_LOG"
  log_lacks 'podman pull'
  [ ! -e "$LOCAL/IMAGES.lock" ]
  # the temp folder of the compose file is gone
  local f
  f=$(sed -n 's/.*--resolve-image-digests.* COMPOSE_FILE=//p' "$STUB_LOG")
  [ -n "$f" ] && [ ! -e "${f%/*}" ]
}

@test "IL-01 the check takes the versions of the given base folder" {
  mkdir -p "$TMP/new"
  cp -r "$BASE/images" "$TMP/new/"
  chmod -R u+w "$TMP/new"
  echo 7.8.9 >"$TMP/new/images/agent/VERSION"
  check "$TMP/new"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Unlocked|${AGENT_REF%:*}:7.8.9|$(pin_of "${AGENT_REF%:*}:7.8.9")|||"
  # an invalid or missing version of a fetched base has its own hint
  echo latest >"$TMP/new/images/agent/VERSION"
  check "$TMP/new"
  assert_error_hint "images/agent/VERSION of the fetched base holds 'latest', not a version X.Y.Z" \
    "correct it in the base repo, or change base_ref"
}

@test "IL-01 the check dies when VERSION of sbx-base/ is invalid or missing" {
  base_unlock
  chmod u+w "$BASE/images/agent"
  local v
  for v in 1.0 '1.0.0-rc1' '' 'x:1.0.0'; do
    printf '%s\n' "$v" >"$BASE/images/agent/VERSION"
    check
    assert_error_hint "sbx-base/images/agent/VERSION holds '$v', not a version X.Y.Z" \
      "run '$RUN_HINT update --base'"
  done
  rm "$BASE/images/agent/VERSION"
  check
  assert_error_hint "sbx-base/images/agent/VERSION is missing" "run '$RUN_HINT update --base'"
  no_lookup
}

@test "IL-02 the check takes the image key as it is and needs no VERSION for it" {
  set_key agent image docker.io/library/debian:trixie
  set_key proxy image reg.example:5000/me/p:2
  base_unlock
  chmod u+w "$BASE/images/agent"
  rm "$BASE/images/agent/VERSION"
  check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Unlocked|docker.io/library/debian:trixie|$(pin_of docker.io/library/debian:trixie)|||"
  has_row "proxy|Unlocked|reg.example:5000/me/p:2|$(pin_of reg.example:5000/me/p:2)|||"
}

@test "IL-03 the check skips images that need no lock, with the reason" {
  set_key agent build sbx-base/images/agent
  set_key proxy image localhost/my-proxy:1
  set_key broker image "$LOCKED_PROXY"
  check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row 'agent|Skipped|||built locally||'
  has_row 'proxy|Skipped|||local image||'
  has_row 'broker|Skipped|||already has a digest||'
  # nothing to look up, so an old Podman does not matter
  no_lookup
  STUB_PODMAN_SERVER=5.4.0 SBX_AGENT_IMAGE=docker.io/me/a:1 check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row 'agent|Skipped|||set by SBX_AGENT_IMAGE||'
}

@test "IL-03 the check skips a service whose pull_policy asks for a moving tag" {
  local v
  for v in always daily weekly every_1h30m; do
    set_key agent pull_policy "$v"
    check
    [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
    has_row "agent|Skipped|||pull_policy is $v||" || return 1
  done
  for v in missing never build; do
    set_key agent pull_policy "$v"
    check
    has_row "agent|Unlocked|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||" || { echo "value: $v" >&2; return 1; }
  done
}

@test "IL-01 the check ignores a CR at the end of the VERSION line, as CI does" {
  local v=${AGENT_VREF##*:}
  base_unlock
  printf '%s\r\n' "$v" >"$BASE/images/agent/VERSION"
  check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Unlocked|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
}

@test "RD-01 RD-02 the check compares the lock: Up to date, Rebuilt, and Outdated with both dates" {
  local old=${BROKER_REF%:*}@${LOCKED_AGENT##*@}
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$(pin_of "$AGENT_VREF")" \
    "SBX_PROXY_IMAGE|$PROXY_VREF|$LOCKED_PROXY" "SBX_BROKER_IMAGE|$BROKER_REF|$old"
  STUB_CREATED="${LOCKED_PROXY##*@}=2026-12-23T10:11:12Z ${old##*@}=2026-11-01T00:00:00Z $(stub_digest "$PROXY_VREF")=2026-12-25T23:59:59+02:00" check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Up to date|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
  has_row "proxy|Rebuilt|$PROXY_VREF|$(pin_of "$PROXY_VREF")||2026-12-23|2026-12-25"
  # the new broker image has no date
  has_row "broker|Outdated|$BROKER_VREF|$(pin_of "$BROKER_VREF")||2026-11-01|"
  # only changed images are read, by digest
  log_lacks "podman manifest inspect ${AGENT_REF%:*}"
  grep -qxF "podman manifest inspect $(pin_of "$PROXY_VREF")" "$STUB_LOG"
}

@test "RD-02 a failed or unreadable date lookup is no error" {
  mv "$TMP/stubs/podman" "$TMP/stubs/podman-orig"
  local how
  for how in 'exit 125' 'echo "not json"; exit 0' 'echo "{}"; exit 0'; do
    printf '#!/usr/bin/env bash\n[ "${1-}" != manifest ] || { %s; }\nexec "${0%%/*}/podman-orig" "$@"\n' "$how" >"$TMP/stubs/podman"
    chmod +x "$TMP/stubs/podman"
    check
    [ "$status" -eq 0 ] || { echo "$how: $stderr" >&2; return 1; }
    has_row "agent|Unlocked|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
    [ -z "$stderr" ] || { echo "$how: $stderr" >&2; return 1; }
  done
}

@test "RD-01 a failed lookup returns the last line of the error to the caller" {
  STUB_RESOLVE_ERR=$'warning: x\nfailed to resolve digest: manifest unknown' check
  [ "$status" -eq 3 ]
  [ "$output" = 'failed: failed to resolve digest: manifest unknown' ] || { echo "$output" >&2; return 1; }
  [ -z "$stderr" ]
}

@test "PV-02 the check dies with a Podman server older than 6.2 and names the needed version" {
  STUB_PODMAN_SERVER=6.1.9 check
  assert_error_hint "podman 6.1.9 cannot look up image digests; 6.2 or later is needed" \
    "install podman 6.2 or later with the package manager of your system"
  no_lookup
}

@test "PV-04 the check reads the version of the server, else that of the client" {
  STUB_PODMAN_CLIENT=5.0.0 STUB_PODMAN_SERVER=6.2.0 check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  STUB_PODMAN_CLIENT=5.0.0 STUB_PODMAN_SERVER='' check
  [ "$status" -eq 1 ]
  [[ $stderr == *"podman 5.0.0 cannot look up"* ]] || { echo "$stderr" >&2; return 1; }
}

@test "PV-04 RD-01 on macOS the check asks the Podman machine" {
  STUB_UNAME=Darwin check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q -- '--resolve-image-digests .* DOCKER_HOST=unix:///tmp/podman-machine.sock ' "$STUB_LOG"
}

@test "PV-05 with the runtime docker the check has no Podman minimum and keeps the engine of Docker" {
  STUB_PODMAN_SERVER=5.4.0 SBXCTR_RUNTIME=docker check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Unlocked|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
  grep -q -- '--resolve-image-digests .* DOCKER_HOST=(unset) ' "$STUB_LOG"
}

@test "LF-01 LF-03 write_lock writes the records in variable order; the next up uses them" {
  set_key proxy image localhost/my-proxy:1
  check "$BASE" write_lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  {
    echo '# sbxctr image lock'
    lock_record SBX_AGENT_IMAGE "$AGENT_VREF"; echo
    lock_record SBX_BROKER_IMAGE "$BROKER_VREF"; echo
  } >"$TMP/want"
  assert_file_is "$TMP/want" <"$LOCAL/IMAGES.lock"
  [ ! -e "$LOCAL/IMAGES.lock.new" ]
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(ovr .services.agent.image)" = "$(pin_of "$AGENT_VREF")" ]
  [[ $stderr != *IMAGES.lock* ]] || { echo "$stderr" >&2; return 1; }
}

@test "LF-03 write_lock dies and leaves the old lock when it cannot write" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT"
  local before
  before=$(checksum "$LOCAL/IMAGES.lock")
  mkdir "$LOCAL/IMAGES.lock.new"
  check "$BASE" write_lock
  [ "$status" -eq 1 ]
  hint_after 'cannot write sbx-local/IMAGES.lock' 'check that you can write to sbx-local/'
  [ "$(checksum "$LOCAL/IMAGES.lock")" = "$before" ]
}

@test "LF-01 the check reads a malformed lock and write_lock repairs it" {
  printf 'SBX_AGENT_IMAGE x\n' >"$LOCAL/IMAGES.lock"
  check "$BASE" 'echo "bad: $LOCK_BAD"; write_lock'
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row 'bad: 1'
  grep -qxF "$(lock_record SBX_AGENT_IMAGE "$AGENT_VREF")" "$LOCAL/IMAGES.lock"
  file_lacks "$LOCAL/IMAGES.lock" 'SBX_AGENT_IMAGE x'
}

@test "IM-05 AD-75 a malformed IMAGES.lock record is an error in up and config validate" {
  local bad fix="run '$RUN_HINT update --images'"
  for bad in "SBX_AGENT_IMAGE	$LOCKED_AGENT" "SBX_AGENT_IMAGE $AGENT_REF $LOCKED_AGENT" \
    "SBX_SOCKET_IMAGE	x:1	$LOCKED_AGENT" "SBX_AGENT_IMAGE	$AGENT_REF	ghcr.io/x:1"; do
    printf '# sbxctr image lock\n\n%s\n' "$bad" >"$LOCAL/IMAGES.lock"
    sbx up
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
  grep -qF 'image: ${SBX_PROXY_IMAGE:-ghcr.io/bugrasan/sbx-proxy:2}' "$BASE/compose.yaml"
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
  # AD-95: the package squid accepts forged server certificates
  grep -qE 'apt-get install .* squid-openssl( |$)' "$f"
}
