#!/usr/bin/env bats
# Tests of the CI helper scripts of layout v2: .github/scripts/image-checks.sh
# (RL-05, RL-07, RL-09, AC8) in a temp git repo built from this repo's
# images/ and sbx-base/compose*.yaml, and .github/scripts/base-manifest.sh
# (RL-02, MF-01); rule IDs come from docs/spec-layout-v2.md; no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0

REPO_ROOT=$BATS_TEST_DIRNAME/..
CHECKS=$REPO_ROOT/.github/scripts/image-checks.sh
MANIFEST_SCRIPT=$REPO_ROOT/.github/scripts/base-manifest.sh
BASE_FILES="acceptance.sh compose.broker.yaml compose.mounts.yaml compose.podman.yaml compose.yaml squid.conf"

# The template repo: images/, sbx-base/compose*.yaml, and a README, in one
# commit; built once per file
setup_file() {
  local t=$BATS_FILE_TMPDIR/repo
  mkdir -p "$t/sbx-base"
  cp -a "$REPO_ROOT/images" "$t/images"
  cp "$REPO_ROOT"/sbx-base/compose*.yaml "$t/sbx-base/"
  echo readme >"$t/README.md"
  HOME=$BATS_FILE_TMPDIR XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/xdg git init -q -b main "$t"
  git -C "$t" add -A
  HOME=$BATS_FILE_TMPDIR XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/xdg \
    git -C "$t" -c user.name=t -c user.email=t@t commit -q -m base
}

setup() {
  TMP=$(readlink -f "$BATS_TEST_TMPDIR")
  export HOME=$TMP/home XDG_CONFIG_HOME=$TMP/home/.config
  mkdir -p "$HOME"
  R=$TMP/repo
  cp -a "$BATS_FILE_TMPDIR/repo" "$R"
  cd "$R" || return 1
  BASE_SHA=$(git rev-parse HEAD)
}

# Commits every change in the repo; prints nothing
commit_all() {
  git add -A
  git -c user.name=t -c user.email=t@t commit -q -m "${1:-change}"
}

# Changes a file of image $1 (its Dockerfile, or the file $2)
touch_image() {
  printf '# change\n' >>"images/$1/${2:-Dockerfile}"
}

# Sets images/$1/VERSION to $2
set_version() {
  printf '%s\n' "$2" >"images/$1/VERSION"
}

# Makes the compose file reference major $2 for image $1
set_compose_major() {
  local f=sbx-base/compose.yaml
  [ "$1" != broker ] || f=sbx-base/compose.broker.yaml
  sed -i "s|ghcr.io/bugrasan/sbx-$1:[0-9]*}|ghcr.io/bugrasan/sbx-$1:$2}|" "$f"
  grep -q "sbx-$1:$2}" "$f"
}

# Runs image-checks.sh from the base commit to HEAD (stdout and stderr)
checks() {
  run "$CHECKS" "$BASE_SHA" "$(git rev-parse HEAD)"
}

# Number of error lines in $output
error_count() {
  grep -c '^error: ' <<<"$output" || true
}

# Fails unless the output has exactly $1 error lines
assert_errors() {
  [ "$(error_count)" -eq "$1" ] || {
    printf 'want %s error lines, got:\n%s\n' "$1" "$output" >&2
    return 1
  }
}

# --- image-checks.sh (RL-05, RL-07, RL-09, AC8) ---

@test "RL-07 a change outside the image files passes" {
  echo more >>README.md
  commit_all
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_errors 0
}

@test "RL-07 image files changed without a VERSION bump fail" {
  touch_image proxy
  commit_all
  checks
  [ "$status" -eq 1 ]
  assert_errors 1
  grep '^error: ' <<<"$output" | grep -q proxy
}

@test "RL-07 a minor bump with the file change passes" {
  touch_image proxy
  set_version proxy 1.1.0
  commit_all
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "RL-07 the range from base to head counts, not the last commit" {
  touch_image proxy
  commit_all first
  set_version proxy 1.0.1
  commit_all second
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "RL-07 AC8 a major bump without the compose change fails" {
  touch_image agent
  set_version agent 2.0.0
  commit_all
  checks
  [ "$status" -eq 1 ]
  assert_errors 1
  grep '^error: ' <<<"$output" | grep -q agent
}

@test "RL-07 AC8 a major bump with the matching compose change passes" {
  touch_image agent
  set_version agent 2.0.0
  set_compose_major agent 2
  commit_all
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "RL-07 the broker major is checked against compose.broker.yaml" {
  touch_image broker broker-health
  set_version broker 2.0.0
  commit_all
  checks
  [ "$status" -eq 1 ]
  grep '^error: ' <<<"$output" | grep -q broker
  set_compose_major broker 2
  commit_all
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "RL-07 a compose major that differs from VERSION fails" {
  set_compose_major proxy 2
  commit_all
  checks
  [ "$status" -eq 1 ]
  assert_errors 1
  grep '^error: ' <<<"$output" | grep -q proxy
}

@test "RL-07 a VERSION that is not X.Y.Z fails" {
  local v
  for v in 1.1 v1.1.0 1.1.0-rc1 1.1.x; do
    git reset -q --hard "$BASE_SHA"
    touch_image proxy
    set_version proxy "$v"
    commit_all
    checks
    [ "$status" -eq 1 ] || { echo "$v: $output" >&2; return 1; }
    grep '^error: ' <<<"$output" | grep -q proxy || { echo "$v: $output" >&2; return 1; }
  done
}

@test "RL-07 a VERSION lower than before fails" {
  set_version proxy 1.2.0
  touch_image proxy
  commit_all
  BASE_SHA=$(git rev-parse HEAD)
  set_version proxy 1.1.9
  touch_image proxy
  commit_all
  checks
  [ "$status" -eq 1 ]
  assert_errors 1
}

@test "RL-07 VERSION values compare as numbers, not as text" {
  set_version proxy 1.9.0
  commit_all
  BASE_SHA=$(git rev-parse HEAD)
  set_version proxy 1.10.0
  touch_image proxy
  commit_all
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "RL-05 RL-09 a gh-token-client change needs agent and broker bumps" {
  touch_image broker gh-token-client
  set_version broker 1.0.1
  commit_all
  checks
  [ "$status" -eq 1 ]
  assert_errors 1
  grep '^error: ' <<<"$output" | grep -q agent
  set_version agent 1.0.1
  commit_all
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "RL-07 each problem gets its own error line" {
  touch_image proxy
  touch_image agent
  set_version agent 2.0.0
  commit_all
  checks
  [ "$status" -eq 1 ]
  assert_errors 2
}

# --- base-manifest.sh (RL-02, MF-01) ---

# Copies this repo's sbx-base/ to $TMP/b
base_copy() {
  B=$TMP/b
  cp -a "$REPO_ROOT/sbx-base" "$B"
}

@test "RL-02 MF-01 base-manifest.sh writes the release MANIFEST of a folder" {
  base_copy
  local sha=0123456789abcdef0123456789abcdef01234567 f
  run "$MANIFEST_SCRIPT" "$B" v7 "$sha"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(head -n 1 "$B/MANIFEST")" = '# sbxctr base manifest' ]
  {
    printf 'format\t1\nversion\tv7\ncommit\t%s\n' "$sha"
    for f in $BASE_FILES; do
      printf 'file\t%s\t%s\n' "$(sha256sum <"$B/$f" | cut -d' ' -f1)" "$f"
    done
  } >"$TMP/want"
  grep -v -e '^#' -e '^$' "$B/MANIFEST" | diff -u "$TMP/want" -
}

@test "MF-01 RL-02 the file records are sorted in the C locale" {
  base_copy
  printf 'z\n' >"$B/Z.conf"
  printf 'a\n' >"$B/a.conf"
  run "$MANIFEST_SCRIPT" "$B" v8 0123456789abcdef0123456789abcdef01234567
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  awk -F '\t' '$1 == "file" { print $3 }' "$B/MANIFEST" >"$TMP/names"
  LC_ALL=C sort "$TMP/names" | diff -u - "$TMP/names"
  [ "$(head -n 1 "$TMP/names")" = Z.conf ]
}

@test "RL-02 MF-01 MANIFEST never lists itself and has no source record" {
  base_copy
  run "$MANIFEST_SCRIPT" "$B" v7 0123456789abcdef0123456789abcdef01234567
  [ "$status" -eq 0 ]
  cp "$B/MANIFEST" "$TMP/first"
  run "$MANIFEST_SCRIPT" "$B" v7 0123456789abcdef0123456789abcdef01234567
  [ "$status" -eq 0 ]
  diff -u "$TMP/first" "$B/MANIFEST"
  run grep -E $'^source\t|\tMANIFEST$' "$B/MANIFEST"
  [ "$status" -eq 1 ]
}

@test "RL-02 LY-04 base-manifest.sh rejects every reserved name as a base file" {
  local f
  for f in SHADOWS IMAGES.lock .ancestor images; do
    rm -rf "$TMP/b"
    base_copy
    printf 'x\n' >"$B/$f"
    run "$MANIFEST_SCRIPT" "$B" v7 0123456789abcdef0123456789abcdef01234567
    [ "$status" -eq 1 ] || { echo "name: $f, status $status" >&2; return 1; }
    [ "$output" = "base-manifest.sh: $f is a reserved name (LY-04)" ] ||
      { echo "name: $f, output: $output" >&2; return 1; }
    [ ! -e "$B/MANIFEST" ]
  done
}

@test "LY-02 the repo folder sbx-base/ holds the base files and never MANIFEST" {
  [ ! -e "$REPO_ROOT/sbx-base/MANIFEST" ]
  [ "$(cd "$REPO_ROOT/sbx-base" && find . -mindepth 1 -maxdepth 1 -printf '%f\n' |
    LC_ALL=C sort | tr '\n' ' ')" = "$BASE_FILES " ]
}

@test "LY-03 acceptance.sh lives in sbx-base/, not in tests/" {
  [ -f "$REPO_ROOT/sbx-base/acceptance.sh" ]
  [ ! -e "$REPO_ROOT/tests/acceptance.sh" ]
}
