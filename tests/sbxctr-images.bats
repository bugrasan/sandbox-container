#!/usr/bin/env bats
# Tests of the images of sbxctr.sh: the image of each service (IM-04), the
# generated Compose override (BI-03), IMAGES.lock and the check against the
# registry, and builds (build, up --build). Rule IDs come from
# docs/spec-layout-v2.md (IM, BI) and docs/spec-toml-config.md (S13); podman
# is stubbed (fake digests and images)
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

AGENT_REF=ghcr.io/bugrasan/sbx-agent:2
PROXY_REF=ghcr.io/bugrasan/sbx-proxy:2
# The references of a lock: the versions of sbx-base/images/ of the fixture
AGENT_VREF=ghcr.io/bugrasan/sbx-agent:$(head -n 1 "$BATS_TEST_DIRNAME/../images/agent/VERSION")
PROXY_VREF=ghcr.io/bugrasan/sbx-proxy:$(head -n 1 "$BATS_TEST_DIRNAME/../images/proxy/VERSION")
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
# stub of Podman reports (salt $3)
lock_record() {
  printf '%s\t%s\t%s@%s' "$1" "$2" "${2%:*}" "$(stub_digest "$2" "${3-}")"
}

# The last word of the podman build call for service $1: its context
build_ctx() {
  sed -nE "s/^podman build .*sbx-$1:.* ([^ ]+)\$/\1/p" "$STUB_LOG" | tail -n 1
}

# The Dockerfile of that call
build_df() {
  sed -nE "s/^podman build .*sbx-$1:.*--file ([^ ]+) .*/\1/p" "$STUB_LOG" | tail -n 1
}

# The build arguments of that call as KEY=VALUE lines, sorted
build_args() {
  grep "^podman build .*sbx-$1:" "$STUB_LOG" | tail -n 1 | tr ' ' '\n' |
    sed -n 's/^--build-arg=//p' | LC_ALL=C sort
}

# --- the image of each service (IM-03, IM-04, IM-08, BI-03) ---

@test "IM-04 step 3 without keys up uses the published images, and pulls none that is there" {
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = "$AGENT_REF" ]
  [ "$(created_image proxy)" = "$PROXY_REF" ]
  log_lacks 'podman pull'
  log_lacks 'podman build'
}

@test "IM-03 IM-04 the image key of a section sets the image of its service" {
  set_key agent image ghcr.io/me/agent:5
  set_key proxy image localhost/my-proxy:dev
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = ghcr.io/me/agent:5 ]
  [ "$(created_image proxy)" = localhost/my-proxy:dev ]
}

@test "IM-04 IL-02 an image without a registry is one of Docker Hub, as in Compose" {
  set_key agent image me/agent:5
  set_key proxy image squid
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = docker.io/me/agent:5 ]
  [ "$(created_image proxy)" = docker.io/library/squid ]
  check
  has_row "agent|Unlocked|docker.io/me/agent:5|$(pin_of docker.io/me/agent:5)|||"
}

@test "IM-03 S13 the image key in [agent] of the user file applies too" {
  set_user_key agent image ghcr.io/me/agent:6
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = ghcr.io/me/agent:6 ]
}

# up with pull_policy $1 for the agent, from a machine without its container
up_with_policy() {
  sbx down
  : >"$STUB_LOG"
  set_key agent pull_policy "$1"
  sbx up
}

@test "IM-03 pull_policy: always pulls, the others only a missing image" {
  local v
  for v in always never missing build; do
    up_with_policy "$v"
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    [ "$(grep -c "^podman pull -- $AGENT_REF\$" "$STUB_LOG")" -eq "$([ $v = always ] && echo 1 || echo 0)" ] ||
      { echo "value: $v" >&2; cat "$STUB_LOG" >&2; return 1; }
  done
  # the stub remembers the pull of always
  rm "$STUB_LOG".ctr/image.*
  export STUB_NO_IMAGE=$AGENT_REF
  up_with_policy missing
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -qx "podman pull -- $AGENT_REF" "$STUB_LOG"
}

@test "IM-03 pull_policy never: a missing image is an error before any change" {
  export STUB_NO_IMAGE=$AGENT_REF
  up_with_policy never
  assert_error_hint "the image $AGENT_REF is not on this machine" 'pull it, or change pull_policy in [agent]'
  no_change
}

@test "IM-03 pull_policy with a time pulls only when the last pull is older" {
  local v secs since
  for v in daily:86400 weekly:604800 every_12h:43200 every_1d2h:93600; do
    secs=${v#*:} v=${v%:*}
    STUB_PULLED=$AGENT_REF up_with_policy "$v"
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    log_lacks 'podman pull'
    since=$(sed -n 's/^podman events .*--since \([0-9]*\) .*/\1/p' "$STUB_LOG")
    [ $(($(date +%s) - since)) -ge "$secs" ] && [ $(($(date +%s) - since)) -le $((secs + 5)) ] ||
      { echo "$v: since $since" >&2; return 1; }
    up_with_policy "$v"
    grep -qx "podman pull -- $AGENT_REF" "$STUB_LOG" || { echo "$v: no pull" >&2; return 1; }
  done
}

@test "UP-A1 a new image with the same name makes only its container new" {
  sbx up
  : >"$STUB_LOG"
  sbx up
  no_change
  STUB_IMAGE_SALT=x sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^podman create --name=demo.agent.new ' "$STUB_LOG"
}

@test "IM-03 HN-03 an invalid pull_policy dies before any change" {
  local sec
  for sec in agent proxy; do
    write_proj "[$sec]" 'pull_policy = "sometimes"'
    sbx up
    assert_error_hint "[$sec] pull_policy 'sometimes' is invalid" \
      "use always, never, missing, build, daily, weekly, or every_<duration>" ||
      { echo "section: $sec" >&2; return 1; }
  done
  no_change
}

@test "IM-03 an image with whitespace is invalid" {
  set_key agent image 'ghcr.io/me/a b:1'
  sbx up
  [ "$status" -eq 1 ]
  [[ ${stderr%%$'\n'*} == "sbxctr.sh: error: [agent] image 'ghcr.io/me/a b:1' is invalid"* ]] ||
    { echo "$stderr" >&2; return 1; }
  no_change
}

@test "IM-04 IM-08 AC9 up uses the locked digest of a matching record" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT" "SBX_PROXY_IMAGE|$PROXY_VREF|$LOCKED_PROXY"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *IMAGES.lock* ]] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = "$LOCKED_AGENT" ]
  [ "$(created_image proxy)" = "$LOCKED_PROXY" ]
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
  [ "$(created_image agent)" = ghcr.io/me/agent:5 ]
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
    [ "$(created_image agent)" = "$LOCKED_AGENT" ]
    # no record: the default stays (UP-A4)
    [ "$(created_image proxy)" = "$PROXY_REF" ]
  done
  # the other commands do not warn
  sbx ps
  [ "$status" -eq 0 ]
  [[ $stderr != *IMAGES.lock* ]] || { echo "$stderr" >&2; return 1; }
}

@test "UP-A2 config validate reports a lock of another base version as a Warning line" {
  write_lock "SBX_AGENT_IMAGE|${AGENT_REF%:*}:0.9.0|$LOCKED_AGENT"
  sbx config validate
  output_has_status "SBX_AGENT_IMAGE Warning IMAGES.lock pins ${AGENT_REF%:*}:0.9.0, not $AGENT_VREF of sbx-base/; using the locked image" \
    "run '$RUN_HINT update --images'"
  lacks_line_re 'warning: ' "$stderr"
}

@test "UP-A2 IL-01 up keeps the locked image and warns when the base has no valid version" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT" "SBX_PROXY_IMAGE|other.example/p:1|$LOCKED_PROXY"
  base_unlock
  chmod u+w "$BASE/images/agent"
  rm "$BASE/images/agent/VERSION"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "sbx-base/images/agent/VERSION is missing" "run '$RUN_HINT update --base'"
  [ "$(created_image agent)" = "$LOCKED_AGENT" ]
  # UP-A3 without a key: the lock names another repository than the default
  warned "IMAGES.lock pins other.example/p:1, not $PROXY_REF" "run '$RUN_HINT update --images'"
  [ "$(created_image proxy)" = "$PROXY_REF" ]
}

@test "UP-A3 the image key with another tag of the default repository is used without the lock" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$LOCKED_AGENT"
  set_key agent image "${AGENT_REF%:*}:0.8.0"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "IMAGES.lock pins $AGENT_VREF, not ${AGENT_REF%:*}:0.8.0" "run '$RUN_HINT update --images'"
  [ "$(created_image agent)" = "${AGENT_REF%:*}:0.8.0" ]
  # the key that the lock names is pinned, without a warning
  write_lock "SBX_AGENT_IMAGE|${AGENT_REF%:*}:0.8.0|$LOCKED_AGENT"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = "$LOCKED_AGENT" ]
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
    [ "$(created_image agent)" = "$AGENT_REF" ]
    [ "$(created_image proxy)" = "$LOCKED_PROXY" ]
  done
  # an image key as well, also when the record names it
  set_key agent image ghcr.io/me/agent:5
  write_lock "SBX_AGENT_IMAGE|ghcr.io/me/agent:5|$LOCKED_AGENT"
  sbx up
  warned "IMAGES.lock pins ghcr.io/me/agent:5, but pull_policy is every_12h; using ghcr.io/me/agent:5" \
    "run '$RUN_HINT update --images'"
  [ "$(created_image agent)" = ghcr.io/me/agent:5 ]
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
    [ "$(created_image agent)" = "$LOCKED_AGENT" ] || { echo "value: $v" >&2; return 1; }
    [[ $stderr != *IMAGES.lock* ]] || { echo "$v: $stderr" >&2; return 1; }
  done
}

@test "IM-04 step 1: a variable in the environment beats the lock" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  SBX_AGENT_IMAGE=docker.io/me/agent:2 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = docker.io/me/agent:2 ]
}

@test "IM-04 step 1: a variable in the environment ignores build" {
  set_key agent build sbx-base/images/agent
  SBX_AGENT_IMAGE=docker.io/me/agent:2 run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = docker.io/me/agent:2 ]
  log_lacks 'podman build'
}

@test "IM-04 step 1: an empty variable in the environment does not count" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  SBX_AGENT_IMAGE= run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = "$LOCKED_AGENT" ]
}

@test "IM-04 step 2 BI-02 build without image: localhost/sbx-<image>:<name>-<version>; the lock does not apply" {
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  set_key agent build sbx-base/images/agent
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = "localhost/sbx-agent:demo-$(head -n 1 "$BASE/images/agent/VERSION")" ]
  [ "$(created_image proxy)" = "$PROXY_REF" ]
}

@test "IM-04 step 2 build with image: the image key names the built image" {
  export STUB_NO_IMAGE=localhost/my-agent:dev
  set_key agent build sbx-base/images/agent
  set_key agent image localhost/my-agent:dev
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = localhost/my-agent:dev ]
  grep -q "^podman build --tag localhost/my-agent:dev .* $BASE\$" "$STUB_LOG"
}

@test "BI-01 BI-03 a build folder below sbx-base/images/ builds with the context sbx-base/" {
  export STUB_NO_IMAGE='*'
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
  export STUB_NO_IMAGE='*'
  custom_image agent 2.1.0
  set_key agent build sbx-local/images/agent
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_ctx agent)" = "$LOCAL/images/agent" ]
  [ "$(build_df agent)" = "$LOCAL/images/agent/Dockerfile" ]
  [ "$(created_image agent)" = localhost/sbx-agent:demo-2.1.0 ]
}

@test "BI-01 an absolute build folder works" {
  export STUB_NO_IMAGE='*'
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
  [ "$(created_image proxy)" = localhost/sbx-proxy:demo-custom ]
}

@test "BI-01 a build folder without a Dockerfile dies" {
  mkdir -p "$LOCAL/images/agent"
  set_key agent build sbx-local/images/agent
  sbx up
  assert_error_hint "sbx-local/images/agent/Dockerfile missing" \
    "add it, or change build in [agent]"
  no_change
  # O99: config validate holds the same step in its error line
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "sbx-local/images/agent/Dockerfile missing" \
    "add it, or change build in [agent]"
}

@test "BI-03 O33 agent build args: AGENT_UID, AGENT_GID, and BASE_IMAGE only when set" {
  export STUB_NO_IMAGE='*'
  set_key agent build sbx-base/images/agent
  set_key proxy build sbx-base/images/proxy
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_args agent | cut -d= -f1 | tr '\n' ' ')" = "AGENT_GID AGENT_UID " ]
  build_args agent | grep -qx "AGENT_UID=1000"
  build_args agent | grep -qx "AGENT_GID=1000"
  set_key agent base_image me/base:2
  sbx up --build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_args agent | grep -qx 'BASE_IMAGE=docker.io/me/base:2'
  [[ $(build_args proxy) != *BASE_IMAGE* ]]
}

@test "BI-03 S13 base_image in [agent] of the user file applies too" {
  export STUB_NO_IMAGE='*'
  set_key agent build sbx-base/images/agent
  set_user_key agent base_image ghcr.io/me/base:3
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_args agent | grep -qx 'BASE_IMAGE=ghcr.io/me/base:3'
}

@test "BI-02 O31 two projects get different local images" {
  set_key agent build sbx-base/images/agent
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local one version
  version=$(head -n 1 "$BASE/images/agent/VERSION")
  one=$(created_image agent)
  cp -a "$DEMO" "$TMP/_other"
  set_key_in "$TMP/_other/sbxctr.toml" project name other
  mv "$TMP/_other/mnt-workspaces/demo" "$TMP/_other/mnt-workspaces/other"
  cd "$TMP/_other"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$one" = "localhost/sbx-agent:demo-$version" ]
  [ "$(DEMO_NAME=other created_image agent)" = "localhost/sbx-agent:other-$version" ]
}

# --- build and up --build (BI-04, BI-05, V7-17, V7-21) ---

@test "BI-04 build builds the services with a build key" {
  set_key agent build sbx-base/images/agent
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(grep -c '^podman build ' "$STUB_LOG")" -eq 1 ]
  [ "$(build_ctx agent)" = "$BASE" ]
  : >"$STUB_LOG"
  set_key proxy build sbx-base/images/proxy
  sbx pm build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(grep -c '^podman build ' "$STUB_LOG")" -eq 2 ]
  log_lacks 'podman create'
}

@test "BI-04 V7-21 build --pull pulls newer base images" {
  set_key agent build sbx-base/images/agent
  sbx build --pull
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^podman build .*--pull=always ' "$STUB_LOG"
  sbx build
  [ "$(grep -c -- '--pull=always' "$STUB_LOG")" -eq 1 ]
}

@test "BI-04 DF9 UP-A5 nothing to build is a usage error with the hint" {
  sbx build
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  assert_usage_error "build: nothing to build; the images are published ones" '' '' \
    "run '$RUN_HINT update' to get newer images, or set build in [agent] or [proxy] of sbxctr.toml"
  no_change
}

@test "BI-04 a failing build fails the command" {
  set_key agent build sbx-base/images/agent
  STUB_FAIL=build run --separate-stderr "$SCRIPT" build
  [ "$status" -ne 0 ]
}

@test "BI-05 up --build builds also an image that is there, and only that of its service" {
  set_key agent build sbx-base/images/agent
  sbx up
  log_lacks 'podman build'
  sbx up --build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(grep -c '^podman build ' "$STUB_LOG")" -eq 1 ]
  [ "$(build_ctx agent)" = "$BASE" ]
}

@test "BI-05 a failed build or pull of up changes no container" {
  sbx up
  : >"$STUB_LOG"
  set_key agent build sbx-base/images/agent
  STUB_FAIL=build run --separate-stderr "$SCRIPT" up --build
  [ "$status" -ne 0 ]
  log_lacks 'podman create'
  log_lacks 'podman stop'
}

@test "BI-05 UP-A5 up --build without a build key is the usage error of build" {
  sbx up --build
  [ "$status" -eq 2 ]
  assert_usage_error "build: nothing to build; the images are published ones" '' '' \
    "run '$RUN_HINT update' to get newer images, or set build in [agent] or [proxy] of sbxctr.toml"
  no_change
}

@test "BI-07 S13 the key images is gone: an unknown key" {
  write_proj '[project]' 'images = "local"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"$PROJFILE:2: unknown key 'images'"* ]]
  [ "$(created_image agent)" = "$AGENT_REF" ]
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
for i in agent proxy; do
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
no_lookup() { log_lacks 'socket GET '; }

@test "IL-01 RD-01 the check without a lock: Unlocked, the versions of sbx-base/, one lookup per image, no pull" {
  check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Unlocked|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
  has_row "proxy|Unlocked|$PROXY_VREF|$(pin_of "$PROXY_VREF")|||"
  [ "$(grep '^socket ' "$STUB_LOG")" = "socket GET /v1.41/distribution/$AGENT_VREF/json HTTP/1.0
socket GET /v1.41/distribution/$PROXY_VREF/json HTTP/1.0" ]
  log_lacks 'podman pull'
  [ ! -e "$LOCAL/IMAGES.lock" ]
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
  check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row 'agent|Skipped|||built locally||'
  has_row 'proxy|Skipped|||local image||'
  # nothing to look up, so an old Podman does not matter
  no_lookup
  STUB_PODMAN_SERVER=5.4.0 SBX_AGENT_IMAGE=docker.io/me/a:1 check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row 'agent|Skipped|||set by SBX_AGENT_IMAGE||'
  set_key proxy image "$LOCKED_PROXY"
  check
  has_row 'proxy|Skipped|||already has a digest||'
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
  write_lock "SBX_AGENT_IMAGE|$AGENT_VREF|$(pin_of "$AGENT_VREF")" \
    "SBX_PROXY_IMAGE|$PROXY_VREF|$LOCKED_PROXY"
  STUB_CREATED="${LOCKED_PROXY##*@}=2026-12-23T10:11:12Z $(stub_digest "$PROXY_VREF")=2026-12-25T23:59:59+02:00" check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Up to date|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
  has_row "proxy|Rebuilt|$PROXY_VREF|$(pin_of "$PROXY_VREF")||2026-12-23|2026-12-25"
  # only changed images are read, by digest
  log_lacks "podman manifest inspect ${AGENT_REF%:*}"
  grep -qxF "podman manifest inspect $(pin_of "$PROXY_VREF")" "$STUB_LOG"
  # the new image has no date
  write_lock "SBX_AGENT_IMAGE|$AGENT_REF|$LOCKED_AGENT"
  STUB_CREATED="${LOCKED_AGENT##*@}=2026-11-01T00:00:00Z" check
  has_row "agent|Outdated|$AGENT_VREF|$(pin_of "$AGENT_VREF")||2026-11-01|"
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
  # the server of the stub, at the socket that podman machine inspect names
  systemctl --user start podman.socket
  STUB_MACHINE_SOCK=$XDG_RUNTIME_DIR/podman/podman.sock STUB_UNAME=Darwin check
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  has_row "agent|Unlocked|$AGENT_VREF|$(pin_of "$AGENT_VREF")|||"
  [ "$(grep -c '^systemctl ' "$STUB_LOG")" -eq 1 ]
}

@test "LF-01 LF-03 write_lock writes the records in variable order; the next up uses them" {
  set_key proxy image localhost/my-proxy:1
  check "$BASE" write_lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  {
    echo '# sbxctr image lock'
    lock_record SBX_AGENT_IMAGE "$AGENT_VREF"; echo
  } >"$TMP/want"
  assert_file_is "$TMP/want" <"$LOCAL/IMAGES.lock"
  [ ! -e "$LOCAL/IMAGES.lock.new" ]
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_image agent)" = "$(pin_of "$AGENT_VREF")" ]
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
  no_change
}

# --- Dockerfiles of the repo (BI-06) ---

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
