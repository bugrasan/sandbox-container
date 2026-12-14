#!/usr/bin/env bats
# Tests of sbxctr.sh version 7 images: the precedence of the image
# variables, IMAGES.lock (images lock, images update), and local builds
# (build, up --build). Rule IDs come from docs/spec-layout-v2.md (IM, BI);
# podman is stubbed: build records its tags, inspect prints fake digests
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

# Custom Dockerfile for image $1 in sbx-local/images/$1/; with $2 also a
# VERSION file
custom_image() {
  mkdir -p "$LOCAL/images/$1"
  printf 'FROM scratch\n' >"$LOCAL/images/$1/Dockerfile"
  [ -z "${2-}" ] || printf '%s\n' "$2" >"$LOCAL/images/$1/VERSION"
}

# Writes sbx-local/IMAGES.lock with one record per argument "<VAR>=<ref>"
write_lock() {
  local a
  {
    printf '# sbxctr image lock\n'
    for a in "$@"; do printf '%s\t%s\n' "${a%%=*}" "${a#*=}"; done
  } >"$LOCAL/IMAGES.lock"
}

# The lock record of variable $1 for the reference $2 as images lock writes
# it: <repo>@<digest> with the digest the podman stub reports (salt $3)
lock_record() {
  printf '%s\t%s@%s' "$1" "${2%:*}" "$(stub_digest "$2" "${3-}")"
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

# The podman build lines of the stub log
build_lines() {
  grep '^podman build ' "$STUB_LOG" || true
}

# The podman build line that tags $1
build_line_for() {
  grep -E "^podman build .*(-t |--tag[ =])$(re_escape "$1")( |$)" "$STUB_LOG"
}

# --- precedence of the image variables (IM-03, IM-07, AC9) ---

@test "IM-03 step 4: without a lock or env the image variables stay unset" {
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = '(unset)' ]
  [ "$(compose_var SBX_PROXY_IMAGE)" = '(unset)' ]
  [ "$(compose_var SBX_BROKER_IMAGE)" = '(unset)' ]
}

@test "IM-03 IM-07 AC9 up uses the locked digests without a user-set variable" {
  local a=ghcr.io/bugrasan/sbx-agent@sha256:$(printf 'a%.0s' {1..64})
  local p=ghcr.io/bugrasan/sbx-proxy@sha256:$(printf 'b%.0s' {1..64})
  local b=ghcr.io/bugrasan/sbx-broker@sha256:$(printf 'c%.0s' {1..64})
  write_lock "SBX_AGENT_IMAGE=$a" "SBX_PROXY_IMAGE=$p" "SBX_BROKER_IMAGE=$b"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = "$a" ]
  [ "$(compose_var SBX_PROXY_IMAGE)" = "$p" ]
  [ "$(compose_var SBX_BROKER_IMAGE)" = "$b" ]
}

@test "IM-07 the variables are exported before the first compose command" {
  local a=ghcr.io/bugrasan/sbx-agent@sha256:$(printf 'a%.0s' {1..64})
  write_lock "SBX_AGENT_IMAGE=$a"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep '^docker-compose ' "$STUB_LOG" | grep -v '^docker-compose ps -q' | head -n 1 |
    grep -qF " SBX_AGENT_IMAGE=$a "
}

@test "IM-03 step 1: a variable in the environment beats the lock" {
  local a=ghcr.io/bugrasan/sbx-agent@sha256:$(printf 'a%.0s' {1..64})
  local p=ghcr.io/bugrasan/sbx-proxy@sha256:$(printf 'b%.0s' {1..64})
  write_lock "SBX_AGENT_IMAGE=$a" "SBX_PROXY_IMAGE=$p"
  SBX_AGENT_IMAGE=docker.io/me/agent:dev run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = docker.io/me/agent:dev ]
  [ "$(compose_var SBX_PROXY_IMAGE)" = "$p" ]
}

@test "IM-03 step 1: an empty variable in the environment does not count" {
  local a=ghcr.io/bugrasan/sbx-agent@sha256:$(printf 'a%.0s' {1..64})
  write_lock "SBX_AGENT_IMAGE=$a"
  SBX_AGENT_IMAGE= run --separate-stderr "$SCRIPT" up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = "$a" ]
}

@test "IM-03 step 3: images = local uses the local tag of a local image" {
  custom_image agent 2.1.0
  set_key general images local
  export STUB_IMAGES=localhost/sbx-agent:demo-2.1.0
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = localhost/sbx-agent:demo-2.1.0 ]
  [ "$(compose_var SBX_PROXY_IMAGE)" = '(unset)' ]
}

@test "IM-03 step 2 beats step 3: the lock wins over images = local" {
  local a=ghcr.io/bugrasan/sbx-agent@sha256:$(printf 'a%.0s' {1..64})
  custom_image agent 2.1.0
  set_key general images local
  export STUB_IMAGES=localhost/sbx-agent:demo-2.1.0
  write_lock "SBX_AGENT_IMAGE=$a"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = "$a" ]
}

@test "IM-03 BI-07 images = published ignores a local image" {
  custom_image agent 2.1.0
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = '(unset)' ]
  log_lacks 'podman image exists'
}

@test "IM-03 a file: source with images = local uses the local tags of all images" {
  use_checkout
  set_key general base_source "file:$CK"
  set_key general images local
  export STUB_IMAGES="localhost/sbx-agent:demo-1.0.0 localhost/sbx-proxy:demo-1.0.0"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_AGENT_IMAGE)" = localhost/sbx-agent:demo-1.0.0 ]
  [ "$(compose_var SBX_PROXY_IMAGE)" = localhost/sbx-proxy:demo-1.0.0 ]
}

@test "BI-05 up with images = local and a missing local image dies" {
  custom_image agent 2.1.0
  set_key general images local
  sbx up
  assert_runtime_error "local image localhost/sbx-agent:demo-2.1.0 missing; run '$RUN_HINT build'"
  log_lacks 'docker-compose up'
}

@test "BI-07 an invalid images value dies" {
  set_key general images mine
  sbx up
  assert_runtime_error "images 'mine' is invalid; use published or local"
  log_lacks 'docker-compose up'
}

@test "BI-07 S12 env SBXCTR_IMAGES beats the project file" {
  set_key general images local
  SBXCTR_IMAGES=bogus run --separate-stderr "$SCRIPT" up
  assert_runtime_error "images 'bogus' is invalid; use published or local"
}

# --- images lock and images update (IM-04 to IM-06) ---

@test "IM-04 IM-05 images lock pulls the default images and writes their digests" {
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

@test "IM-05 images lock prints one locked line per record with a short digest" {
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${#lines[@]}" -eq 3 ]
  local var ref re
  for var in SBX_AGENT_IMAGE:$AGENT_REF SBX_PROXY_IMAGE:$PROXY_REF SBX_BROKER_IMAGE:$BROKER_REF; do
    ref=${var#*:} var=${var%%:*}
    re="^sbxctr\.sh: locked $var $(re_escape "${ref%:*}")@([^ ]+)$"
    grep -Eq "$re" <<<"$output" || { echo "no line for $var: $output" >&2; return 1; }
    [[ $(grep -E "$re" <<<"$output") =~ $re ]]
    is_short_of "${BASH_REMATCH[1]}" "$(stub_digest "$ref")"
  done
}

@test "IM-05 images lock locks an env reference that is not localhost/" {
  SBX_AGENT_IMAGE=docker.io/me/agent:2 run --separate-stderr "$SCRIPT" images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -qxF "$(lock_record SBX_AGENT_IMAGE docker.io/me/agent:2)" "$LOCAL/IMAGES.lock"
}

@test "IM-05 images lock skips an env reference to localhost/" {
  SBX_AGENT_IMAGE=localhost/sbx-agent:mine run --separate-stderr "$SCRIPT" images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(lock_records | cut -f1 | tr '\n' ' ')" = "SBX_BROKER_IMAGE SBX_PROXY_IMAGE " ]
  log_lacks 'podman pull localhost/'
}

@test "IM-05 images lock skips an image that resolves to its local tag" {
  custom_image agent 2.1.0
  set_key general images local
  export STUB_IMAGES=localhost/sbx-agent:demo-2.1.0
  sbx images lock
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(lock_records | cut -f1 | tr '\n' ' ')" = "SBX_BROKER_IMAGE SBX_PROXY_IMAGE " ]
}

@test "IM-05 images lock refuses an existing lock" {
  write_lock "SBX_AGENT_IMAGE=ghcr.io/bugrasan/sbx-agent@sha256:$(printf 'a%.0s' {1..64})"
  local before
  before=$(checksum "$LOCAL/IMAGES.lock")
  sbx images lock
  assert_runtime_error "sbx-local/IMAGES.lock exists; run '$RUN_HINT images update'"
  [ "$(checksum "$LOCAL/IMAGES.lock")" = "$before" ]
  log_lacks 'podman pull'
}

@test "IM-06 images update needs the lock" {
  sbx images update
  assert_runtime_error "sbx-local/IMAGES.lock missing; run '$RUN_HINT images lock'"
  log_lacks 'podman pull'
}

@test "IM-06 images update prints unchanged for the same digests" {
  sbx images lock
  [ "$status" -eq 0 ]
  sbx images update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "sbxctr.sh: SBX_AGENT_IMAGE unchanged"
  output_has_line "sbxctr.sh: SBX_PROXY_IMAGE unchanged"
  output_has_line "sbxctr.sh: SBX_BROKER_IMAGE unchanged"
}

@test "IM-06 images update rewrites the lock and prints old -> new" {
  sbx images lock
  [ "$status" -eq 0 ]
  export STUB_DIGEST_SALT=2
  sbx images update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local re='^sbxctr\.sh: SBX_AGENT_IMAGE ([^ ]+) -> ([^ ]+)$'
  [[ $(grep -E "$re" <<<"$output") =~ $re ]] || { echo "$output" >&2; return 1; }
  is_short_of "${BASH_REMATCH[1]}" "$(stub_digest "$AGENT_REF")"
  is_short_of "${BASH_REMATCH[2]}" "$(stub_digest "$AGENT_REF" 2)"
  grep -qxF "$(lock_record SBX_AGENT_IMAGE "$AGENT_REF" 2)" "$LOCAL/IMAGES.lock"
}

@test "IM-06 images update resolves with the lock ignored" {
  write_lock "SBX_AGENT_IMAGE=ghcr.io/bugrasan/sbx-agent@sha256:$(printf '0%.0s' {1..64})"
  sbx images update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq "^podman pull (.* )?$(re_escape "$AGENT_REF")$" "$STUB_LOG"
  grep -qxF "$(lock_record SBX_AGENT_IMAGE "$AGENT_REF")" "$LOCAL/IMAGES.lock"
}

# --- local builds (BI) ---

@test "BI-01 BI-02 BI-03 build builds a custom Dockerfile under the project tag" {
  custom_image agent 2.1.0
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(build_lines | wc -l)" -eq 1 ]
  local l d
  l=$(build_line_for localhost/sbx-agent:demo-2.1.0)
  d=$(re_escape "$DEMO/")
  [[ $l =~ \ -f\ ($d)?sbx-local/images/agent/Dockerfile\  ]] || { echo "$l" >&2; return 1; }
  [[ $l =~ \ ($d)?sbx-local/images/agent/?$ ]] || { echo "$l" >&2; return 1; }
  [[ $l =~ --build-arg[\ =]AGENT_UID= ]]
  [[ $l =~ --build-arg[\ =]AGENT_GID= ]]
  [[ $l != *BASE_IMAGE* ]]
}

@test "BI-02 a custom Dockerfile without VERSION is tagged custom" {
  custom_image proxy
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_line_for localhost/sbx-proxy:demo-custom
}

@test "BI-01 BI-03 a file: source builds agent and proxy from the checkout" {
  use_checkout
  set_key general base_source "file:$CK"
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local l img
  for img in agent proxy; do
    l=$(build_line_for "localhost/sbx-$img:demo-1.0.0") || { build_lines >&2; return 1; }
    [[ $l == *" -f $CK/images/$img/Dockerfile "* ]] || { echo "$l" >&2; return 1; }
    [[ $l == *" $CK" || $l == *" $CK/" ]] || { echo "$l" >&2; return 1; }
  done
  [ "$(build_lines | wc -l)" -eq 2 ]
}

@test "BI-03 the broker image is built only with the broker on" {
  use_checkout
  broker_fixture
  set_key general base_source "file:$CK"
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_line_for localhost/sbx-broker:demo-1.0.0
  [ "$(build_lines | wc -l)" -eq 3 ]
}

@test "BI-01 a custom Dockerfile wins over the file: source for that image" {
  use_checkout
  set_key general base_source "file:$CK"
  custom_image agent 3.0.0
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_line_for localhost/sbx-agent:demo-3.0.0
  build_line_for localhost/sbx-proxy:demo-1.0.0
  [ "$(build_lines | grep -c 'sbx-agent:')" = 1 ]
}

@test "BI-03 base_image passes BASE_IMAGE to the agent build only" {
  use_checkout
  set_key general base_source "file:$CK"
  set_key container.agent base_image docker.io/acme/base:2
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $(build_line_for localhost/sbx-agent:demo-1.0.0) =~ --build-arg[\ =]BASE_IMAGE=docker\.io/acme/base:2 ]]
  [[ $(build_line_for localhost/sbx-proxy:demo-1.0.0) != *BASE_IMAGE* ]]
}

@test "BI-03 S12 base_image in the user file applies too" {
  custom_image agent 2.1.0
  set_user_key container.agent base_image docker.io/acme/base:3
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $(build_line_for localhost/sbx-agent:demo-2.1.0) =~ --build-arg[\ =]BASE_IMAGE=docker\.io/acme/base:3 ]]
}

@test "BI-03 nothing to build is a usage error" {
  sbx build
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "${stderr%%$'\n'*}" = "sbxctr.sh: build: nothing to build: base_source is not file: and sbx-local/images/ has no Dockerfile" ]
  log_lacks 'podman build'
}

@test "BI-03 with images = published build ends with the note" {
  custom_image agent 2.1.0
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[${#lines[@]} - 1]}" = 'sbxctr.sh: note: images = "published"; set images = "local" to use these builds' ]
}

@test "BI-03 with images = local build prints no note" {
  custom_image agent 2.1.0
  set_key general images local
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output$stderr != *'note: images'* ]]
}

@test "BI-03 a failing podman build fails the build" {
  custom_image agent 2.1.0
  export STUB_BUILD_RC=1
  sbx build
  [ "$status" -eq 1 ]
  log_has 'podman build '
}

@test "BI-02 O31 two projects get different local tags" {
  custom_image agent 2.1.0
  cp -a "$DEMO" "$TMP/_other"
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  cd "$TMP/_other"
  sbx build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  build_line_for localhost/sbx-agent:demo-2.1.0
  build_line_for localhost/sbx-agent:other-2.1.0
}

@test "BI-04 up --build builds first, then starts with the local tag" {
  custom_image agent 2.1.0
  set_key general images local
  sbx up --build
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_order '^podman build ' '^docker-compose up'
  [ "$(compose_var SBX_AGENT_IMAGE)" = localhost/sbx-agent:demo-2.1.0 ]
}

@test "BI-04 up --build without a local image is the usage error of build" {
  sbx up --build
  [ "$status" -eq 2 ]
  [[ $stderr == *"nothing to build: base_source is not file: and sbx-local/images/ has no Dockerfile"* ]]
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
