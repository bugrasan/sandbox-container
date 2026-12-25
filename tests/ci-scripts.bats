#!/usr/bin/env bats
# Tests of the CI helper scripts of layout v2: .github/scripts/image-checks.sh
# (RL-02 reserved names, RL-05, RL-07, RL-09, AC8) in a temp git repo built
# from this repo's images/ and sbx-base/compose*.yaml; base-manifest.sh is
# gone (RL-02); rule IDs come from docs/spec-layout-v2.md; no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0

REPO_ROOT=$BATS_TEST_DIRNAME/..
CHECKS=$REPO_ROOT/.github/scripts/image-checks.sh
BASE_FILES="acceptance.sh compose.broker.yaml compose.mounts.yaml compose.podman.yaml compose.yaml squid.conf"

# The template repo: images/, sbx-base/compose*.yaml, and a README, in one
# commit; built once per file
setup_file() {
  local t=$BATS_FILE_TMPDIR/repo
  mkdir -p "$t/sbx-base"
  cp -a "$REPO_ROOT/images" "$t/images"
  cp "$REPO_ROOT"/sbx-base/compose*.yaml "$t/sbx-base/"
  # fixed start versions, so a release of an image never changes these tests
  printf '1.0.0\n' | tee "$t"/images/{agent,proxy,broker}/VERSION >/dev/null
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

# --- reserved names in the repo folder sbx-base/ (RL-02, LY-04) ---
# Interface chosen for RL-02: image-checks.sh <base> <head> also checks the
# tree of sbx-base/ at <head>; each reserved name or folder is one 'error:'
# line that names sbx-base/<name>, and the run exits 1

@test "RL-02 LY-04 a reserved name in the repo folder sbx-base/ fails the checks" {
  local f
  for f in MANIFEST SHADOWS IMAGES.lock .ancestor images; do
    git reset -q --hard "$BASE_SHA"
    printf 'x\n' >"sbx-base/$f"
    commit_all "add $f"
    checks
    [ "$status" -eq 1 ] || { echo "name: $f, status $status: $output" >&2; return 1; }
    assert_errors 1 || { echo "name: $f" >&2; return 1; }
    grep -q "^error: .*sbx-base/$f" <<<"$output" || { echo "name: $f: $output" >&2; return 1; }
  done
}

@test "RL-02 a folder in the repo folder sbx-base/ fails the checks" {
  mkdir -p sbx-base/sub
  printf 'x\n' >sbx-base/sub/file.conf
  commit_all "add a folder"
  checks
  [ "$status" -eq 1 ]
  assert_errors 1
  grep -q '^error: .*sbx-base/sub' <<<"$output"
}

@test "RL-02 the checks pass for plain base files" {
  printf 'x\n' >sbx-base/extra.conf
  commit_all "add a base file"
  checks
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_errors 0
}

@test "RL-02 base-manifest.sh is gone" {
  [ ! -e "$REPO_ROOT/.github/scripts/base-manifest.sh" ]
}

@test "LY-02 the repo folder sbx-base/ holds the base files and never MANIFEST" {
  [ ! -e "$REPO_ROOT/sbx-base/MANIFEST" ]
  [ "$(cd "$REPO_ROOT/sbx-base" && find . -mindepth 1 -maxdepth 1 -printf '%f\n' |
    LC_ALL=C sort | tr '\n' ' ')" = "$BASE_FILES " ]
}

# Runs acceptance.sh with a stub compose command; $1 is the answer of curl
# for api.github.com, as <http code>/<connect code>
run_acceptance() {
  cat >"$TMP/compose" <<STUB
#!/usr/bin/env bash
case "\$*" in
  *"proxy getent ahosts api.github.com") printf '10.1.0.4 STREAM api.github.com\n10.1.0.4 DGRAM\n' ;;
  *"agent curl"*--noproxy*) printf 000/000 ;;
  *"agent curl"*https://api.github.com) printf $1 ;;
  "logs proxy") printf '%s\n' 'TCP_DENIED/403 CONNECT example.com:443' 'TCP_DENIED/403 CONNECT api.github.com:443' ;;
esac
STUB
  chmod +x "$TMP/compose"
  COMPOSE=$TMP/compose COMPOSE_FILE=x SBXI_NAME=demo SBXI_MOUNT_TARGETS='' \
    run bash "$REPO_ROOT/sbx-base/acceptance.sh"
}

@test "AT-01 a failure shows the addresses the proxy gets and its log lines" {
  run_acceptance 000/403
  grep -Fx "FAIL AT-01: expected '200', got '403'" <<<"$output"
  grep -Fx 'INFO AT-01: api.github.com in the proxy: 10.1.0.4' <<<"$output"
  grep -Fx 'INFO AT-01: proxy log: TCP_DENIED/403 CONNECT api.github.com:443' <<<"$output"
  [[ $output != *'INFO'*example.com* ]]
}

@test "AT-01 a pass prints no INFO lines" {
  run_acceptance 200/200
  grep -Fx 'PASS AT-01' <<<"$output"
  [[ $output != *INFO* ]]
}

@test "LY-03 acceptance.sh lives in sbx-base/, not in tests/" {
  [ -f "$REPO_ROOT/sbx-base/acceptance.sh" ]
  [ ! -e "$REPO_ROOT/tests/acceptance.sh" ]
}
