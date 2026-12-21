#!/usr/bin/env bats
# Tests of sbxctr.sh version 7, layout v2: init, sources, MANIFEST, update,
# resolution, workspaces, mounts, config show, test, doctor, help, and
# completion. Rule IDs come from docs/spec-layout-v2.md (LY, RS, WS, MF, SY,
# CM), docs/spec-cli.md (V7), and docs/spec-toml-config.md (S12); fetches
# use the fake GitHub of the fixture, no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2153,SC2154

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

BASE_FILES="acceptance.sh compose.broker.yaml compose.mounts.yaml compose.podman.yaml compose.yaml squid.conf"

# Fails unless folder $1 holds the LY-01 layout of a fresh project; $2 is
# the name of a repo folder that must exist in mnt-workspaces/ (optional)
assert_layout() {
  local d=$1
  [ "$(entries "$d")" = ".hidden mnt-home mnt-workspaces sbx-base sbx-local sbxctr.toml " ] ||
    { echo "entries: $(entries "$d")" >&2; return 1; }
  [ "$(cat "$d/.hidden")" = $'mnt-home\nsbx-base\nsbx-local' ]
  [ -d "$d/mnt-home" ]
  [ -d "$d/mnt-workspaces/worktrees" ]
  [ -z "${2-}" ] || [ -d "$d/mnt-workspaces/$2/.git" ]
  [ "$(cat "$d/sbx-local/SHADOWS")" = '# sbxctr shadows' ]
  [ "$(entries "$d/sbx-base")" = "MANIFEST $BASE_FILES " ] ||
    { echo "sbx-base: $(entries "$d/sbx-base")" >&2; return 1; }
}

# Appends line $1 to sbx-base/squid.conf of the checkout $CK and commits it;
# sets CK_SHA
ck_commit() {
  printf '%s\n' "$1" >>"$CK/sbx-base/squid.conf"
  git -C "$CK" add -A
  git -C "$CK" -c user.name=t -c user.email=t@t commit -q -m change
  CK_SHA=$(git -C "$CK" rev-parse HEAD)
}

# Runs `docker-compose config --format json` with the real docker-compose
# and the variables of the last compose call that the stub logged; extra
# compose files in $1 are inserted before the mounts file
real_config_from_log() {
  local files
  files=$(compose_var COMPOSE_FILE)
  [ -z "${1-}" ] || files=${files%:*}:$1:${files##*:}
  run --separate-stderr env -u DOCKER_HOST \
    SBXI_NAME="$(compose_var SBXI_NAME)" SBX_PRIMARY="$(compose_var SBX_PRIMARY)" \
    SBX_SQUID_CONF="$(compose_var SBX_SQUID_CONF)" COMPOSE_FILE="$files" \
    SBXI_GH_APPS_CLIENT_ID=x SBXI_GH_APPS_INSTALLATION_ID=1 \
    SBXI_GH_APPS_TOKEN_REPOS=x SBXI_GH_APPS_TOKEN_PERMS_JSON='{}' \
    SBXI_GIT_NAME=x SBXI_GIT_EMAIL=x@x "$REAL_COMPOSE" config --format json
}

# Stub $1 that prints $2 for --version and logs any other call
stub_tool() {
  printf '#!/usr/bin/env bash\nif [ "${1-}" = --version ]; then echo %q; exit 0; fi\necho "%s $*" >>"$STUB_LOG"\n' "$2" "$1" >"$TMP/stubs/$1"
  chmod +x "$TMP/stubs/$1"
}

# Option help line as H-08 lays it out: description starts in column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
}

# A copy of the script named sbxctr, so help text compares verbatim
script_as_sbxctr() {
  cp "$SCRIPT" "$TMP/bin/sbxctr"
  SBXCTR=$TMP/bin/sbxctr
}

# Writes the bash completion code of the script to $TMP/comp.bash
gen_completion() {
  "$SCRIPT" completion bash >"$TMP/comp.bash"
}

# Prints the sorted COMPREPLY of _sbxctr for the words $@ (the command name
# first, the word being completed last), run from $DEMO without PATH
bash_complete() {
  (cd "$DEMO" && bash --norc --noprofile -c '
    source "$1" || exit 99
    shift
    COMP_WORDS=("$@")
    COMP_CWORD=$(($# - 1))
    COMP_LINE="$*"
    COMP_POINT=${#COMP_LINE}
    PATH=/nonexistent
    _sbxctr || echo "_sbxctr returned $?"
    ((${#COMPREPLY[@]} == 0)) || printf "%s\n" "${COMPREPLY[@]}"
  ' _ "$TMP/comp.bash" "$@" 2>&1) | LC_ALL=C sort | tr '\n' ' '
}

# Sorted words, on one line as bash_complete prints them
words() {
  printf '%s\n' "$@" | LC_ALL=C sort | tr '\n' ' '
}

# True when the host Git is $1 or later
git_at_least() {
  local v
  v=$(git --version | grep -Eo '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
  [ "$(printf '%s\n%s\n' "$1" "$v" | sort -V | head -n 1)" = "$1" ]
}

# --- init (V7-14, AC1) ---

@test "V7-14 AC1 LY-01 init --here with a file: source creates the layout" {
  use_checkout
  init_fixture
  mkdir -p "$TMP/w/_proj"
  cd "$TMP/w/_proj"
  run --separate-stderr "$SCRIPT" init --here --repo "$REPO" --base-source "file:$CK" </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_layout "$TMP/w/_proj" proj
  [ "$(manifest_value source "$TMP/w/_proj/sbx-base")" = "file:$CK" ]
}

@test "V7-14 AC1 init with the default tag:latest fetches v7 from the fake GitHub" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_layout "$PROJ" demo
  [ "$(manifest_value version "$PROJ/sbx-base")" = v7 ]
  [ "$(manifest_value source "$PROJ/sbx-base")" = tag:v7 ]
  [ "$(manifest_value commit "$PROJ/sbx-base")" = "$FIX_COMMIT" ]
  local f
  for f in $BASE_FILES; do
    cmp "$PROJ/sbx-base/$f" "$FIXTURE/checkout/sbx-base/$f"
  done
}

@test "AC1 IM-02 compose config of a new project references the published images" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ"
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  real_config_from_log "$PROJ/sbx-base/compose.broker.yaml"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(jq -r .services.agent.image <<<"$output")" = ghcr.io/bugrasan/sbx-agent:1 ]
  [ "$(jq -r .services.proxy.image <<<"$output")" = ghcr.io/bugrasan/sbx-proxy:1 ]
  [ "$(jq -r .services.broker.image <<<"$output")" = ghcr.io/bugrasan/sbx-broker:1 ]
  [ "$(jq -r .services.socket.image <<<"$output")" = docker.io/library/debian:trixie-slim ]
}

@test "V7-14 init --repo clones into mnt-workspaces/<name> with relative worktrees" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/mnt-workspaces/demo/README" ]
  [ "$(git -C "$PROJ/mnt-workspaces/demo" config --bool worktree.useRelativePaths)" = true ]
  [ ! -e "$PROJ/demo" ]
  [ ! -e "$PROJ/sandbox" ]
}

@test "V7-14 init --no-relative-worktrees skips worktree.useRelativePaths" {
  init_fixture
  run_init --name demo --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ]
  run git -C "$PROJ/mnt-workspaces/demo" config --bool worktree.useRelativePaths
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "V7-14 init --base-source writes base_source uncommented under [general]" {
  use_checkout
  init_fixture
  run_init --name demo --repo "$REPO" --base-source "file:$CK"
  [ "$status" -eq 0 ]
  sed -n '/^\[general\]$/,/^\[container\]$/p' "$PROJ/sbxctr.toml" >"$TMP/general"
  file_has_line "$TMP/general" "base_source = \"file:$CK\""
}

@test "V7-14 S12 init without --base-source writes base_source and primary commented" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  file_has_line "$PROJ/sbxctr.toml" '# base_source = "tag:latest"'
  file_has_line "$PROJ/sbxctr.toml" '# primary = "demo"'
  run grep -E '^base_source' "$PROJ/sbxctr.toml"
  [ "$status" -eq 1 ]
}

@test "V7-14 init --here plan, clone hint, and next steps" {
  local d=$TMP/w/_proj
  mkdir -p "$d"
  cd "$d"
  run --separate-stderr "$SCRIPT" init --here </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "Project folder: $d" ]
  [ "${lines[1]}" = "Project name: proj" ]
  [ "${lines[2]}" = "  create mnt-home/" ]
  [ "${lines[3]}" = "  create mnt-workspaces/worktrees/" ]
  [ "${lines[4]}" = "  create sbx-local/SHADOWS" ]
  [ "${lines[5]}" = "  create .hidden" ]
  [ "${lines[6]}" = "  create sbxctr.toml (project root marker and config)" ]
  [ "${lines[7]}" = "  skip mnt-workspaces/proj/ (no --repo; see the commands below)" ]
  [ "${lines[8]}" = "  fetch sbx-base/ from tag:latest" ]
  [ "${lines[9]}" = "relative worktrees: git -C $d/mnt-workspaces/proj config worktree.useRelativePaths true" ]
  [ "${lines[10]}" = "Git on this machine: $(git --version)" ]
  output_has_line "Clone the repo later:"
  output_has_line "  git clone -- <repo-url> $d/mnt-workspaces/proj"
  output_has_line "  git -C $d/mnt-workspaces/proj config worktree.useRelativePaths true"
  local n=${#lines[@]}
  [ "${lines[n - 4]}" = "Next steps:" ]
  [ "${lines[n - 3]}" = "  cd $d" ]
  [ "${lines[n - 2]}" = "  put home mount sources in mnt-home/ and run 'sbxctr.sh config mounts'" ]
  [ "${lines[n - 1]}" = "  sbxctr.sh up" ]
  assert_layout "$d"
}

@test "V7-14 init plan without --here names the clone and the given source" {
  init_fixture
  run_init --name demo --repo "$REPO" --base-source tag:v7
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Project folder: $PROJ" ]
  [ "${lines[1]}" = "  create mnt-home/" ]
  output_has_line "  clone mnt-workspaces/demo/ from $REPO"
  output_has_line "  fetch sbx-base/ from tag:v7"
  run grep -c '^Project name:' <<<"$output"
  [ "$output" = 0 ]
}

@test "V7-14 init --here keeps existing items and an sbx-base/ with MANIFEST" {
  local d=$TMP/w/_keep
  mkdir -p "$d/mnt-home" "$d/mnt-workspaces/worktrees" "$d/sbx-local"
  printf '# sbxctr shadows\n' >"$d/sbx-local/SHADOWS"
  cp -a "$BASE" "$d/sbx-base"
  chmod u+w "$d/sbx-base" "$d/sbx-base/MANIFEST"
  printf '# kept\n' >>"$d/sbx-base/MANIFEST"
  cd "$d"
  run --separate-stderr "$SCRIPT" init --here </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "  keep mnt-home/"
  output_has_line "  keep mnt-workspaces/worktrees/"
  output_has_line "  keep sbx-local/SHADOWS"
  output_has_line "  keep sbx-base/"
  file_has_line "$d/sbx-base/MANIFEST" '# kept'
  log_lacks curl
}

@test "V7-14 init --here: an item that is not a folder dies before any change" {
  local d=$TMP/w/_bad item
  for item in mnt-home mnt-workspaces/worktrees sbx-local; do
    rm -rf "$d"
    mkdir -p "$d/mnt-workspaces"
    : >"$d/$item"
    cd "$d"
    run --separate-stderr "$SCRIPT" init --here </dev/null
    [ "$status" -eq 1 ] || { echo "$item: $status" >&2; return 1; }
    [ "${stderr##*$'\n'}" = "sbxctr.sh: $d/$item exists and is not a folder" ] ||
      { echo "$item: $stderr" >&2; return 1; }
    [ ! -e "$d/sbxctr.toml" ]
    [ ! -e "$d/.hidden" ]
  done
}

@test "V7-14 SY-01 init --base-source with an invalid value is a usage error" {
  local d=$TMP/w/_proj v
  mkdir -p "$d"
  cd "$d"
  for v in latest tag:7 git:abc file http://example.com/x; do
    run --separate-stderr "$SCRIPT" init --here --base-source "$v" </dev/null
    assert_usage_error "init: --base-source '$v' is invalid; use tag:<tag>, tag:latest, git:<sha>, git:latest, or file:<path>" init
    [ "$(entries "$d")" = "" ]
  done
}

@test "V7-14 SY-06 init: a failing fetch prints an error, creates the rest, exits 1" {
  init_fixture
  run_init --name demo --repo "$REPO" --base-source tag:v99
  [ "$status" -eq 1 ]
  grep -q '^error: ' <<<"$stderr"
  [ "$(entries "$PROJ")" = ".hidden mnt-home mnt-workspaces sbx-local sbxctr.toml " ]
  [ -d "$PROJ/mnt-workspaces/demo/.git" ]
}

@test "V7-14 SY-06 init: a base file that cannot be copied fails the fetch" {
  use_checkout
  init_fixture
  chmod 0000 "$CK/sbx-base/squid.conf"
  run_init --name demo --repo "$REPO" --base-source "file:$CK"
  chmod 0644 "$CK/sbx-base/squid.conf"
  [ "$status" -eq 1 ]
  [ "${stderr##*$'\n'}" = "error: cannot copy squid.conf from $CK/sbx-base" ] ||
    { echo "$stderr" >&2; return 1; }
  [ ! -e "$PROJ/sbx-base" ]
}

@test "V7-14 init --here: an sbx-base/ without MANIFEST dies before any change" {
  local d=$TMP/w/_proj
  mkdir -p "$d/sbx-base"
  printf 'mine\n' >"$d/sbx-base/notes.txt"
  cd "$d"
  run --separate-stderr "$SCRIPT" init --here </dev/null
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: $d/sbx-base exists without MANIFEST; move it away first" ]
  [ "$(entries "$d")" = "sbx-base " ]
  [ "$(cat "$d/sbx-base/notes.txt")" = mine ]
}

@test "V7-14 init inside another project ignores its base_source" {
  init_fixture
  set_key general base_source tag:v99
  cd "$WS/demo"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "  fetch sbx-base/ from tag:latest"
  [ "$(manifest_value source "$PROJ/sbx-base")" = tag:v7 ]
  file_has_line "$PROJ/sbxctr.toml" '# base_source = "tag:latest"'
}

# --- MANIFEST and sources (MF, SY) ---

@test "MF-01 MF-04 the MANIFEST of a fetched base has all records in order" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  local f m=$PROJ/sbx-base/MANIFEST
  {
    printf 'format\t1\nversion\tv7\nsource\ttag:v7\ncommit\t%s\n' "$FIX_COMMIT"
    for f in $BASE_FILES; do
      printf 'file\t%s\t%s\n' "$(sha_of "$PROJ/sbx-base/$f")" "$f"
    done
  } >"$TMP/want"
  grep -v -e '^#' -e '^$' "$m" | assert_file_is "$TMP/want"
}

@test "LY-06 a fetched base has files 0444 and the folder 0555" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$PROJ/sbx-base")" = 555 ]
  run find "$PROJ/sbx-base" -mindepth 1 ! -perm 0444
  [ -z "$output" ]
}

@test "SY-03 MF-03 tag:<t> fetches that release and records tag:<t>" {
  release_v8_squid
  printf 'v7\n' >"$GH_REPO/releases/latest"
  set_key general base_source tag:v8
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = v8 ]
  [ "$(manifest_value source)" = tag:v8 ]
  [ "$(manifest_value commit)" = "$REL_COMMIT" ]
  cmp "$BASE/squid.conf" "$REL/squid.conf"
}

@test "SY-03 MF-03 tag:latest follows the releases/latest redirect; latest is never stored" {
  release_v8_squid
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = v8 ]
  [ "$(manifest_value source)" = tag:v8 ]
  log_has "curl -fsSI -o /dev/null -w %{redirect_url} $SBXCTR_GITHUB_URL/$GH_REPO_NAME/releases/latest"
  file_lacks "$BASE/MANIFEST" latest
}

@test "SY-03 tag:latest without a release dies and keeps sbx-base/" {
  private_github
  rm "$GH_REPO/releases/latest"
  tree_sum "$DEMO" >"$TMP/before"
  sbx update
  assert_runtime_error "no release found in $GH_REPO_NAME"
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "SY-03 MF-03 git:<sha> extracts only sbx-base/ of the source archive" {
  gh_commit squid.conf '# git change'
  set_key general base_source "git:$GH_SHA"
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = "git+${GH_SHA:0:7}" ]
  [ "$(manifest_value source)" = "git:$GH_SHA" ]
  [ "$(manifest_value commit)" = "$GH_SHA" ]
  [ "$(entries "$BASE")" = "MANIFEST $BASE_FILES " ]
  file_has_line "$BASE/squid.conf" '# git change'
}

@test "SY-03 MF-03 git:latest takes the sha of main from ls-remote" {
  gh_commit squid.conf '# main moved'
  set_key general base_source git:latest
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value source)" = "git:$GH_SHA" ]
  [ "$(manifest_value commit)" = "$GH_SHA" ]
  file_lacks "$BASE/MANIFEST" latest
}

@test "SY-03 MF-03 file: a clean checkout gives dev+<short> and HEAD" {
  use_checkout
  ck_commit '# file change'
  set_key general base_source "file:$CK"
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = "dev+${CK_SHA:0:7}" ]
  [ "$(manifest_value source)" = "file:$CK" ]
  [ "$(manifest_value commit)" = "$CK_SHA" ]
  cmp "$BASE/squid.conf" "$CK/sbx-base/squid.conf"
}

@test "MF-03 file: uncommitted changes in sbx-base/ add -dirty" {
  use_checkout
  printf '# uncommitted\n' >>"$CK/sbx-base/squid.conf"
  set_key general base_source "file:$CK"
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = "dev+${FIX_COMMIT:0:7}-dirty" ]
  [ "$(manifest_value commit)" = "$FIX_COMMIT" ]
  file_has_line "$BASE/squid.conf" '# uncommitted'
}

@test "MF-03 file: any change git status reports adds -dirty, also an untracked file" {
  use_checkout
  ck_commit '# committed'
  : >"$CK/untracked.txt"
  set_key general base_source "file:$CK"
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = "dev+${CK_SHA:0:7}-dirty" ]
}

@test "SY-01 file: a relative path starts at the project root" {
  use_checkout
  ck_commit '# relative'
  set_key general base_source file:../checkout
  cd "$WS/demo"
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value source)" = "file:$TMP/checkout" ]
}

@test "SY-01 file: a path may start with ~/" {
  use_checkout
  mv "$CK" "$HOME/ck"
  CK=$HOME/ck
  ck_commit '# home'
  set_key general base_source 'file:~/ck'
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value source)" = "file:$HOME/ck" ]
}

@test "SY-03 file: a path that is not a git work tree dies" {
  mkdir -p "$TMP/plain"
  cp -a "$FIXTURE/checkout/sbx-base" "$TMP/plain/sbx-base"
  set_key general base_source "file:$TMP/plain"
  tree_sum "$DEMO" >"$TMP/before"
  sbx update
  assert_runtime_error "file source $TMP/plain is not a git work tree"
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "SY-01 an invalid base_source dies with the list of forms" {
  local v
  for v in tag:7 tag:V7 tag:v7.1 tag: git:abc123 \
    "git:$(printf 'A%.0s' {1..40})" latest v7 http://example.com/x; do
    set_key general base_source "$v"
    sbx update
    assert_runtime_error "base_source '$v' is invalid; use tag:<tag>, tag:latest, git:<sha>, git:latest, or file:<path>" ||
      { echo "value: $v" >&2; return 1; }
  done
}

@test "S12 SY-01 env SBXCTR_BASE_SOURCE beats the project file" {
  set_key general base_source tag:v7
  SBXCTR_BASE_SOURCE=git:nope run --separate-stderr "$SCRIPT" update
  assert_runtime_error "base_source 'git:nope' is invalid; use tag:<tag>, tag:latest, git:<sha>, git:latest, or file:<path>"
}

@test "SY-02 an invalid base_repo dies" {
  local v
  for v in noslash a/b/c 'a b/c'; do
    set_user_key general base_repo "$v"
    sbx update
    assert_runtime_error "base_repo '$v' is invalid; use <owner>/<name>" ||
      { echo "value: $v" >&2; return 1; }
  done
}

@test "SY-02 SY-04 base_repo names the GitHub repo of tag: sources" {
  private_github
  mkdir -p "$GH/fork"
  cp -a "$GH_REPO" "$GH/fork/sbx"
  set_user_key general base_repo fork/sbx
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  log_has "curl -fsSI -o /dev/null -w %{redirect_url} $SBXCTR_GITHUB_URL/fork/sbx/releases/latest"
  log_has "curl -fsSL $SBXCTR_GITHUB_URL/fork/sbx/releases/download/v7/sbx-base-v7.tar.gz"
  log_lacks "curl .*$GH_REPO_NAME"
}

@test "SY-05 a failed download dies with cannot fetch and the URL" {
  set_key general base_source tag:v99
  sbx update
  [ "$status" -eq 1 ]
  local url
  url=$(re_escape "$SBXCTR_GITHUB_URL/$GH_REPO_NAME/releases/download/v99/sbx-base-v99.tar.gz")
  [[ $stderr =~ ^sbxctr\.sh:\ cannot\ fetch\ .+\ from\ $url$ ]] || { echo "$stderr" >&2; return 1; }
}

@test "SY-05 a failed ls-remote dies with cannot fetch and the URL" {
  set_user_key general base_repo nobody/none
  set_key general base_source git:latest
  sbx update
  [ "$status" -eq 1 ]
  local url
  url=$(re_escape "$SBXCTR_GITHUB_URL/nobody/none")
  [[ $stderr =~ ^sbxctr\.sh:\ cannot\ fetch\ .+\ from\ $url$ ]] || { echo "$stderr" >&2; return 1; }
}

@test "MF-05 SY-06 a hash that differs fails the check and keeps sbx-base/" {
  release_v8_squid
  printf '# tampered\n' >>"$REL/squid.conf"
  pack_release v8
  tree_sum "$DEMO" >"$TMP/before"
  sbx update
  [ "$status" -eq 1 ]
  [[ $stderr =~ ^sbxctr\.sh:\ base\ snapshot\ check\ failed:\ squid\.conf:\ .+$ ]] ||
    { echo "$stderr" >&2; return 1; }
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "MF-05 SY-06 a listed file that is missing fails the check and keeps sbx-base/" {
  release_v8_squid
  rm "$REL/acceptance.sh"
  pack_release v8
  tree_sum "$DEMO" >"$TMP/before"
  sbx update
  [ "$status" -eq 1 ]
  [[ $stderr =~ ^sbxctr\.sh:\ base\ snapshot\ check\ failed:\ acceptance\.sh:\ .+$ ]] ||
    { echo "$stderr" >&2; return 1; }
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "MF-05 SY-06 a file without a record fails the check and keeps sbx-base/" {
  release_v8_squid
  printf 'x\n' >"$REL/extra.conf"
  pack_release v8
  tree_sum "$DEMO" >"$TMP/before"
  sbx update
  [ "$status" -eq 1 ]
  [[ $stderr =~ ^sbxctr\.sh:\ base\ snapshot\ check\ failed:\ extra\.conf:\ .+$ ]] ||
    { echo "$stderr" >&2; return 1; }
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "MF-05 SY-06 a source without base files fails the check and keeps sbx-base/" {
  use_checkout
  rm "$CK"/sbx-base/*
  set_key general base_source "file:$CK"
  tree_sum "$DEMO" >"$TMP/before"
  sbx update
  assert_runtime_error "base snapshot check failed: no base files in the source"
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "MF-02 a fetched MANIFEST with a higher format is refused" {
  release_v8_squid
  sed -i 's/^format\t1$/format\t2/' "$REL/MANIFEST"
  pack_release v8
  tree_sum "$DEMO" >"$TMP/before"
  sbx update
  [ "$status" -eq 1 ]
  [[ $stderr == *"has format 2; this sbxctr.sh supports 1; install a newer sbxctr.sh" ]] ||
    { echo "$stderr" >&2; return 1; }
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "MF-02 the project MANIFEST with a higher format is refused" {
  base_unlock
  sed -i 's/^format\t1$/format\t2/' "$BASE/MANIFEST"
  base_lock
  sbx shadow squid.conf
  assert_runtime_error "sbx-base/MANIFEST has format 2; this sbxctr.sh supports 1; install a newer sbxctr.sh"
  [ ! -e "$LOCAL/squid.conf" ]
}

@test "MF-01 unknown record names in MANIFEST are ignored" {
  base_unlock
  printf 'future\tvalue\n' >>"$BASE/MANIFEST"
  base_lock
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *MANIFEST* ]]
}

@test "MF-01 a record other than file that appears twice is an error" {
  base_unlock
  printf 'version\tv9\n' >>"$BASE/MANIFEST"
  base_lock
  sbx config validate
  [ "$status" -eq 1 ]
  [[ $stderr == *MANIFEST* ]]
}

@test "CM-02 a project command needs sbx-base/" {
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  sbx ps
  assert_runtime_error "$DEMO/sbx-base missing; run '$RUN_HINT update'"
  no_compose_call
}

@test "CM-02 a project command needs sbx-base/MANIFEST" {
  remove_base MANIFEST
  sbx ps
  assert_runtime_error "$DEMO/sbx-base/MANIFEST missing; run '$RUN_HINT update'"
  no_compose_call
}

# --- update (CM-05) ---

@test "CM-05 update with the same commit and files is up to date" {
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "sbxctr.sh: sbx-base is up to date (v7)" ]
  [ "$(manifest_value version)" = v7 ]
}

@test "CM-05 update lists changed, added, and removed base files" {
  new_release v8
  printf '# v8\n' >>"$REL/squid.conf"
  rm "$REL/acceptance.sh"
  printf 'x\n' >"$REL/extra.conf"
  publish_release v8
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "sbxctr.sh: updated sbx-base: v7 -> v8
changed:
  acceptance.sh   [removed]
  extra.conf   [added]
  squid.conf" ]
  [ "$(manifest_value version)" = v8 ]
  [ -f "$BASE/extra.conf" ]
  [ ! -e "$BASE/acceptance.sh" ]
}

@test "CM-05 SH-04 update lists the shadows that became stale" {
  make_shadow squid.conf
  make_shadow compose.yaml
  release_v8_squid
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "sbxctr.sh: updated sbx-base: v7 -> v8
changed:
  squid.conf
stale shadows:
  squid.conf   (run '$RUN_HINT diff squid.conf')" ]
}

@test "CM-05 update --dry-run prints would update and writes nothing" {
  make_shadow squid.conf
  release_v8_squid
  tree_sum "$DEMO" >"$TMP/before"
  sbx update --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$output" = "sbxctr.sh: would update sbx-base: v7 -> v8
changed:
  squid.conf
stale shadows:
  squid.conf   (run '$RUN_HINT diff squid.conf')" ]
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "CM-05 CM-02 update fetches sbx-base/ when it is missing" {
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = v7 ]
  [ "$(entries "$BASE")" = "MANIFEST $BASE_FILES " ]
}

@test "LY-06 SY-06 update leaves the new base read-only and no temp folder" {
  release_v8_squid
  sbx update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(stat -c %a "$BASE")" = 555 ]
  run find "$BASE" -mindepth 1 ! -perm 0444
  [ -z "$output" ]
  [ "$(entries "$DEMO")" = ".hidden mnt-home mnt-workspaces sbx-base sbx-local sbxctr.toml " ]
}

# --- resolution (RS) ---

@test "RS-04 COMPOSE_FILE order without the broker" {
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var COMPOSE_FILE)" = "$BASE/compose.yaml:$BASE/compose.podman.yaml:$BASE/compose.mounts.yaml" ]
}

@test "RS-04 COMPOSE_FILE order with the broker" {
  broker_fixture
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var COMPOSE_FILE)" = "$BASE/compose.yaml:$BASE/compose.podman.yaml:$BASE/compose.broker.yaml:$BASE/compose.mounts.yaml" ]
}

@test "RS-01 RS-02 RS-04 a shadow replaces its base file in COMPOSE_FILE" {
  make_shadow compose.podman.yaml
  make_shadow compose.mounts.yaml
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var COMPOSE_FILE)" = "$BASE/compose.yaml:$LOCAL/compose.podman.yaml:$LOCAL/compose.mounts.yaml" ]
}

@test "RS-05 AC4 SBX_SQUID_CONF is the base file without a shadow" {
  sbx ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBX_SQUID_CONF)" = "$BASE/squid.conf" ]
}

@test "RS-01 RS-05 AC4 SBX_SQUID_CONF points at the shadow, and back at the base after removal" {
  make_shadow squid.conf
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_SQUID_CONF)" = "$LOCAL/squid.conf" ]
  rm "$LOCAL/squid.conf"
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_SQUID_CONF)" = "$BASE/squid.conf" ]
}

@test "RS-03 a base file missing in sbx-base/ and sbx-local/ dies" {
  remove_base compose.podman.yaml
  sbx ps
  assert_runtime_error "compose.podman.yaml missing in sbx-base/ and sbx-local/; run '$RUN_HINT update'"
  no_compose_call
}

# --- workspaces (WS) ---

@test "RS-07 WS-02 SBX_PRIMARY defaults to the project name" {
  sbx ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBX_PRIMARY)" = demo ]
}

@test "WS-02 the key primary sets SBX_PRIMARY" {
  mkdir "$WS/other"
  set_key general primary other
  sbx ps
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(compose_var SBX_PRIMARY)" = other ]
}

@test "WS-02 an invalid primary dies before any compose call" {
  local v
  for v in Bad 1abc a_b "a$(printf 'b%.0s' {1..40})"; do
    set_key general primary "$v"
    sbx up
    assert_runtime_error "primary '$v' is invalid: use lowercase letters, digits, and '-'; start with a letter; max 40" ||
      { echo "value: $v" >&2; return 1; }
  done
  no_compose_call
}

@test "WS-02 primary 'worktrees' is reserved (WS-07)" {
  mkdir -p "$WS/worktrees"
  set_key general primary worktrees
  sbx up
  assert_runtime_error "primary 'worktrees' is reserved"
  no_compose_call
  sbx config validate
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: primary 'worktrees' is reserved"
}

@test "WS-02 BI-07 an invalid primary or images does not stop down, stop, or ps" {
  local c
  set_key general primary Bad
  set_key general images mine
  for c in down stop ps; do
    : >"$STUB_LOG"
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
    grep -q "^docker-compose $c " "$STUB_LOG" || { cat "$STUB_LOG" >&2; return 1; }
    [ "$(compose_var SBX_PRIMARY)" = Bad ]
    [ "$(compose_var SBX_AGENT_IMAGE)" = '(unset)' ]
  done
}

@test "WS-02 BI-07 an invalid primary or images still stops start and build" {
  local c
  set_key general primary Bad
  for c in start build test proxy-restart; do
    sbx "$c"
    assert_runtime_error "primary 'Bad' is invalid: use lowercase letters, digits, and '-'; start with a letter; max 40" ||
      { echo "command: $c" >&2; return 1; }
  done
  set_key general primary demo
  set_key general images mine
  for c in start test proxy-restart; do
    sbx "$c"
    assert_runtime_error "images 'mine' is invalid; use published or local" ||
      { echo "command: $c" >&2; return 1; }
  done
  no_compose_call
}

@test "WS-02 up needs the folder mnt-workspaces/<primary>" {
  rm -rf "$WS/demo"
  sbx up
  assert_runtime_error "mnt-workspaces/demo missing; clone the repo there or set primary in sbxctr.toml"
  log_lacks 'docker-compose up'
}

@test "WS-02 start needs the folder mnt-workspaces/<primary>" {
  set_key general primary other
  sbx start
  assert_runtime_error "mnt-workspaces/other missing; clone the repo there or set primary in sbxctr.toml"
  log_lacks 'docker-compose start'
}

@test "WS-02 CM-09 config validate reports a missing primary folder" {
  rm -rf "$WS/demo"
  sbx config validate
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: mnt-workspaces/demo missing; clone the repo there or set primary in sbxctr.toml"
}

@test "WS-05 the broker repo default comes from the origin of mnt-workspaces/<primary>" {
  broker_fixture
  make_workspace_repo "$WS/other" https://github.com/acme/gadgets.git 'Other User' other@example.com
  set_key general primary other
  sbx start
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $(cat "$STUB_LOG.env"; echo) == *$'\nSBXI_GH_APPS_TOKEN_REPOS=gadgets\n'* ]]
}

@test "WS-05 git_author = host reads the identity of mnt-workspaces/<primary>" {
  broker_fixture
  make_workspace_repo "$WS/other" https://github.com/acme/gadgets.git 'Other User' other@example.com
  set_key general primary other
  sbx start
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $(cat "$STUB_LOG.env"; echo) == *$'\nSBXI_GIT_NAME=Other User\n'* ]]
  [[ $(cat "$STUB_LOG.env"; echo) == *$'\nSBXI_GIT_EMAIL=other@example.com\n'* ]]
}

@test "WS-04 up warns once per repo without relative worktrees and still starts" {
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  make_workspace_repo "$WS/fine" https://example.com/fine.git t t@t
  mkdir "$WS/notes"
  git init -q "$WS/worktrees"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local d
  d=$(re_escape "$DEMO/")
  run grep -Ec "^sbxctr\.sh: warning: mnt-workspaces/demo: worktree\.useRelativePaths is not true; worktrees will not resolve in the container; run: git -C ($d)?mnt-workspaces/demo config worktree\.useRelativePaths true$" <<<"$stderr"
  [ "$output" = 1 ]
  [[ $stderr != *mnt-workspaces/fine* ]]
  [[ $stderr != *mnt-workspaces/notes* ]]
  [[ $stderr != *mnt-workspaces/worktrees* ]]
  log_has 'docker-compose up'
}

@test "WS-04 config validate warns when useRelativePaths is false" {
  git -C "$WS/demo" config worktree.useRelativePaths false
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"sbxctr.sh: warning: mnt-workspaces/demo: worktree.useRelativePaths is not true"* ]]
}

@test "WS-01 AC2 mnt-workspaces is one bind mount at /workspaces; a new repo needs no change" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  sbx ps
  [ "$status" -eq 0 ]
  real_config_from_log
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # Only type, source, and target: the bind object differs between compose
  # versions (2.26.1 adds create_host_path)
  local binds='[.services.agent.volumes[] | select(.type == "bind")
    | {type, source, target}]'
  jq -c "$binds" <<<"$output" >"$TMP/before"
  [ "$(cat "$TMP/before")" = "[{\"type\":\"bind\",\"source\":\"$WS\",\"target\":\"/workspaces\"}]" ] ||
    { cat "$TMP/before" >&2; return 1; }
  [ "$(jq -r .services.agent.working_dir <<<"$output")" = /workspaces/demo ]
  make_workspace_repo "$WS/newrepo" https://example.com/new.git t t@t
  sbx ps
  real_config_from_log
  [ "$status" -eq 0 ]
  jq -c "$binds" <<<"$output" |
    diff "$TMP/before" -
}

@test "LY-05 neither sbx-base/ nor sbx-local/ is mounted into the agent" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  sbx ps
  real_config_from_log
  [ "$status" -eq 0 ]
  run jq -r '.services.agent.volumes[].source' <<<"$output"
  [[ $output != *sbx-base* && $output != *sbx-local* ]]
}

@test "WS-03 AC3 a host worktree with relative paths resolves at another mount path" {
  git_at_least 2.48 || skip "worktree.useRelativePaths needs Git 2.48"
  git -C "$WS/demo" worktree add -q ../worktrees/demo/feat -b feat
  [ "$(cat "$WS/worktrees/demo/feat/.git")" = "gitdir: ../../../demo/.git/worktrees/feat" ]
  [ "$(cat "$WS/demo/.git/worktrees/feat/gitdir")" = "../../../../worktrees/demo/feat/.git" ]
  mkdir -p "$TMP/container"
  cp -a "$WS" "$TMP/container/workspaces"
  run git -C "$TMP/container/workspaces/worktrees/demo/feat" rev-parse --abbrev-ref HEAD
  [ "$status" -eq 0 ]
  [ "$output" = feat ]
  run git -C "$TMP/container/workspaces/worktrees/demo/feat" status --porcelain
  [ "$status" -eq 0 ]
  run git -C "$TMP/container/workspaces/demo" worktree list --porcelain
  [[ $output == *"worktree $TMP/container/workspaces/worktrees/demo/feat"* ]]
}

@test "WS-03 AC3 a worktree made at the container path resolves on the host" {
  git_at_least 2.48 || skip "worktree.useRelativePaths needs Git 2.48"
  mkdir -p "$TMP/container"
  cp -a "$WS" "$TMP/container/workspaces"
  git -C "$TMP/container/workspaces/demo" worktree add -q ../worktrees/demo/fix -b fix
  rm -rf "$WS"
  cp -a "$TMP/container/workspaces" "$WS"
  run git -C "$WS/worktrees/demo/fix" rev-parse --abbrev-ref HEAD
  [ "$status" -eq 0 ]
  [ "$output" = fix ]
  run git -C "$WS/worktrees/demo/fix" status --porcelain
  [ "$status" -eq 0 ]
}

# --- home mounts (WS-06, SH-07) ---

@test "SH-07 WS-06 config mounts shadows compose.mounts.yaml and enables a mnt-home source" {
  mkdir -p "$DEMO/mnt-home/.claude"
  sbx config mounts
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  file_has_line "$MOUNTS_FILE" '      - "../mnt-home/.claude:/home/vscode/.claude"'
  cmp "$LOCAL/.ancestor/compose.mounts.yaml" "$BASE/compose.mounts.yaml"
  [ "$(shadow_records)" = "compose.mounts.yaml	tag:v7	$FIX_COMMIT	$(sha_of "$BASE/compose.mounts.yaml")" ]
  output_has_line "sbxctr.sh: wrote sbx-local/compose.mounts.yaml (1 mounts)"
}

@test "WS-06 config mounts adds an entry for a new mnt-home folder" {
  make_shadow compose.mounts.yaml
  mkdir -p "$DEMO/mnt-home/.foo"
  sbx config mounts --update
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  file_has_line "$MOUNTS_FILE" '      - "../mnt-home/.foo:/home/vscode/.foo"'
  [[ $stderr == *"added: .foo"* ]]
}

@test "SH-07 config mounts --force regenerates from sbx-base/ and keeps a backup" {
  mkdir -p "$DEMO/mnt-home/.x"
  write_mounts_file .x
  printf '# mine\n' >>"$MOUNTS_FILE"
  sbx config mounts --force
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local bak
  bak=$(backup_of "$MOUNTS_FILE")
  file_has_line "$bak" '# mine'
  file_lacks "$MOUNTS_FILE" '# mine'
  file_has_line "$MOUNTS_FILE" '      # - "../mnt-home/.claude:/home/vscode/.claude"'
  file_has_line "$MOUNTS_FILE" '      - "../mnt-home/.x:/home/vscode/.x"'
}

@test "V7-10 config mounts --diff labels both sides sbx-local/compose.mounts.yaml" {
  make_shadow compose.mounts.yaml
  mkdir -p "$DEMO/mnt-home/.foo"
  local before
  before=$(checksum "$MOUNTS_FILE")
  sbx config mounts --diff
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "--- a/sbx-local/compose.mounts.yaml" ]
  [ "${lines[1]}" = "+++ b/sbx-local/compose.mounts.yaml" ]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "WS-06 config validate reports a mount source missing in mnt-home/" {
  write_mounts_file .gone
  sbx config validate
  [ "$status" -eq 1 ]
  stderr_has_line "sbxctr.sh: error: source missing: mnt-home/.gone"
}

@test "WS-06 a mount entry maps mnt-home/<source> to /home/vscode/<target>" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  mkdir -p "$DEMO/mnt-home/.claude"
  write_mounts_file .claude
  sbx ps
  [ "$status" -eq 0 ]
  real_config_from_log
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(jq -r '.services.agent.volumes[] | select(.target == "/home/vscode/.claude")
      | .source' <<<"$output")" = "$DEMO/mnt-home/.claude" ]
}

# --- config show, test, doctor (CM-07, CM-08, CM-10) ---

@test "CM-08 config show lists each base file and the base version" {
  sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local f
  for f in $BASE_FILES; do
    grep -Eq "^$(re_escape "$f"): *sbx-base/$(re_escape "$f")$" <<<"$output" ||
      { echo "no line for $f: $output" >&2; return 1; }
  done
  grep -Eq "^base: *v7 \(tag:v7, ${FIX_COMMIT:0:7}\)$" <<<"$output"
  [[ $output != *sandbox/local* ]]
}

@test "CM-08 config show marks shadows, stale shadows, and untracked overrides" {
  make_shadow squid.conf
  make_shadow compose.yaml
  edit_base compose.yaml '# changed'
  cp "$BASE/compose.podman.yaml" "$LOCAL/compose.podman.yaml"
  sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^squid\.conf: *sbx-local/squid\.conf   \[shadow\]$' <<<"$output"
  grep -Eq '^compose\.yaml: *sbx-local/compose\.yaml   \[shadow, stale\]$' <<<"$output"
  grep -Eq '^compose\.podman\.yaml: *sbx-local/compose\.podman\.yaml   \[override, untracked\]$' <<<"$output"
  grep -Eq '^acceptance\.sh: *sbx-base/acceptance\.sh$' <<<"$output"
}

@test "CM-08 config show puts the base lines after the project line, before the table" {
  sbx config show
  [ "$status" -eq 0 ]
  local proj base sq blank
  # line numbers in stdout (bats drops empty lines from $lines)
  proj=$(grep -n '^project:' <<<"$output" | cut -d: -f1)
  base=$(grep -n '^base:' <<<"$output" | cut -d: -f1)
  sq=$(grep -n '^squid\.conf:' <<<"$output" | cut -d: -f1)
  blank=$(grep -n '^$' <<<"$output" | head -n 1 | cut -d: -f1)
  ((proj > 0 && sq > proj && base > proj && sq < blank && base < blank))
}

@test "CM-07 test runs the base acceptance.sh with bash" {
  base_unlock
  printf 'echo "base acceptance $#"\n' >"$BASE/acceptance.sh"
  base_lock
  sbx test
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "base acceptance 0"
}

@test "CM-07 RS-02 test runs the shadowed acceptance.sh" {
  make_shadow acceptance.sh
  printf 'echo "local acceptance"\nexit 3\n' >"$LOCAL/acceptance.sh"
  sbx test
  [ "$status" -eq 3 ]
  output_has_line "local acceptance"
}

@test "CM-10 doctor requires curl, tar, sha256sum, and jq" {
  stub_tool git 'git version 2.53.0'
  local t
  for t in curl tar sha256sum jq; do
    (hide_command "$t"; run "$SCRIPT" doctor; echo "$status" >"$TMP/rc"; printf '%s\n' "$output" >"$TMP/out")
    [ "$(cat "$TMP/rc")" -eq 1 ] || { echo "$t: $(cat "$TMP/out")" >&2; return 1; }
    grep -q "^failed .*$t" "$TMP/out" || { echo "$t: $(cat "$TMP/out")" >&2; return 1; }
  done
}

@test "CM-10 doctor lists curl, tar, and sha256sum as ok" {
  stub_tool git 'git version 2.53.0'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local t
  for t in curl tar sha256sum jq; do
    grep -q "^ok .*$t" <<<"$output" || { echo "$t: $output" >&2; return 1; }
  done
}

@test "CM-10 doctor warns about Git older than 2.48 without failing" {
  stub_tool git 'git version 2.47.3'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $output == *"git 2.47.3"*"2.48"* ]]
}

# --- help, usage, completion, version (V7) ---

@test "V7-02 short help is verbatim" {
  script_as_sbxctr
  run --separate-stderr "$SBXCTR" -h
  [ "$status" -eq 0 ]
  cat >"$TMP/want" <<'EOF'
Usage: sbxctr <command> [options]

Project:
  init           create a project folder (--here: use the current folder)
  update         fetch the base snapshot again and list stale shadows
  shadow         copy a base file to sbx-local/ to edit it (--ack: accept)
  diff           3-way diff of a shadow, its ancestor, and the base file
  exec           run a command in a container (default: bash in agent)
  doctor         check the tools and settings on this host

Sandbox (see 'sbxctr help pm'):
  pm             sandbox commands with podman (alias podman)
  dk             sandbox commands with docker (alias docker; not implemented)
  build          build the local images
  up             start the sandbox (--build: build first)
  ps             list the containers
  stop           stop the containers
  start          start stopped containers
  down           remove the containers and their volumes
  proxy-restart  check squid.conf and restart the proxy
  broker-restart restart the GitHub token broker (needs broker = "on")
  broker-check   check the broker and gh in the agent (needs broker = "on")
  test           run the acceptance tests

Config (see 'sbxctr help config'):
  config         show, generate, and validate config and policy files
  images         lock the image digests (see 'sbxctr help images')

Other:
  completion     print or install shell completion for bash or zsh
  install        install sbxctr.sh, the sbxctr link, aliases, and completion
  help           show this text, or help for a group or command

Options:
  -h, --help     show this help
  -v, --version  show the version

Groups: config (alias cf), images, pm (alias podman)
Exit codes: 0 ok, 1 error, 2 usage
Run 'sbxctr help <group>' for the commands of a group.
EOF
  printf '%s\n' "$output" | assert_file_is "$TMP/want"
}

@test "V7-05 images group help is verbatim for help images, images, and images -h" {
  script_as_sbxctr
  cat >"$TMP/want" <<'EOF'
Usage: sbxctr images <command> [options]

Lock the published images of this project to their digests.
The lock is sbx-local/IMAGES.lock; up uses it unless an image variable is set.

Commands:
  lock      pull the images and write their digests to the lock
  update    pull the images again and rewrite the lock

Options:
  -h, --help   show this help

Exit codes: 0 ok, 1 error, 2 usage
Run 'sbxctr images <command> -h' for the options of one command.
EOF
  local f
  local -a form
  for f in "help images" images "images -h" "images --help"; do
    read -ra form <<<"$f"
    run --separate-stderr "$SBXCTR" "${form[@]}"
    [ "$status" -eq 0 ] || { echo "$f: $stderr" >&2; return 1; }
    printf '%s\n' "$output" | assert_file_is "$TMP/want"
  done
}

@test "V7-03 pm group help names local builds and the --unsafe option" {
  script_as_sbxctr
  run "$SBXCTR" help pm
  [ "$status" -eq 0 ]
  output_has_line "  build          build the local images"
  output_has_line "  proxy-restart  check squid.conf and restart the proxy"
  output_has_line "  --unsafe       up: start despite failed invariant checks"
  [[ $output == *"  --build "*$'\n'"  --unsafe "* ]]
}

@test "V7-04 V7-09 config group help has no policy command" {
  script_as_sbxctr
  run "$SBXCTR" help config
  [ "$status" -eq 0 ]
  output_has_line "Manage the TOML config files and the local files of the project."
  output_has_line "  validate  check the config, base, shadows, mounts, and broker settings"
  output_has_line "  mounts    generate or merge sbx-local/compose.mounts.yaml"
  output_has_line "  --diff       gen, mounts: print a diff; write nothing"
  output_has_line "  --force      gen, mounts: overwrite; keep a backup"
  [[ $output != *policy* ]]
}

@test "V7-06 command help: usage and description of the new and changed rows" {
  script_as_sbxctr
  local words usage desc
  while IFS='^' read -r words usage desc; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SBXCTR" help $words </dev/null
    [ "$status" -eq 0 ] || { echo "$words: $stderr" >&2; return 1; }
    [ "${lines[0]}" = "Usage: sbxctr $usage" ] || { echo "$words: ${lines[0]}" >&2; return 1; }
    [ "${lines[1]}" = "$desc" ] || { echo "$words: ${lines[1]}" >&2; return 1; }
  done <<'EOF'
init^init [--here|--name <n>|--dir <p>] [--repo <url>] [options]^Create a project folder with the base snapshot and the repo.
update^update [--dry-run]^Fetch the base snapshot again and list the shadows that became stale.
shadow^shadow [--ack] <file>^Copy a base file to sbx-local/ to edit it, or accept a changed base.
diff^diff <file>^Show a 3-way merge of the shadow, its ancestor, and the base file.
images lock^images lock^Pull the published images and write their digests to the lock.
images update^images update^Pull the images again and rewrite the lock.
config validate^config validate [--user|--project]^Check the config files; in a project also base, shadows, and mounts.
config mounts^config mounts [--update|--force] [--diff]^Generate or merge sbx-local/compose.mounts.yaml from mnt-home/.
pm build^pm build^Build the local images.
pm up^pm up [--build] [--unsafe] [options]^Start the sandbox.
pm proxy-restart^pm proxy-restart^Check squid.conf with squid and restart the proxy.
EOF
}

@test "V7-07 option lines of init, shadow, and pm up" {
  script_as_sbxctr
  run "$SBXCTR" help init
  output_has_line "$(opt_line '--base-source <src>' 'base snapshot: tag:<t>, git:<sha>, or file:<path>')"
  output_has_line "$(opt_line '--repo <url>' 'repo to clone into mnt-workspaces/<name>')"
  [[ $output != *--sandbox-url* ]]
  run "$SBXCTR" help shadow
  output_has_line "$(opt_line --ack 'accept the current base file as the new ancestor')"
  run "$SBXCTR" help pm up
  output_has_line "$(opt_line --unsafe 'start despite failed invariant checks')"
}

@test "V7-08 help topics add shadow, diff, and images; config policy is gone" {
  local t
  for t in shadow diff images "images lock" "images update"; do
    # shellcheck disable=SC2086
    run "$SCRIPT" help $t
    [ "$status" -eq 0 ] || { echo "$t: $output" >&2; return 1; }
  done
  run --separate-stderr "$SCRIPT" help config policy
  [ "$status" -eq 2 ]
  [[ $stderr == "sbxctr.sh: help: unknown topic "* ]]
}

@test "V7-09 config policy is an unknown command" {
  sbx config policy
  assert_usage_error "config: unknown command 'policy'" config
}

@test "V7-01 an unknown images verb is a usage error" {
  sbx images bogus
  assert_usage_error "images: unknown command 'bogus'" images
}

@test "V7-19 shadow and diff need exactly one operand" {
  local c
  for c in shadow diff; do
    sbx "$c"
    assert_usage_error "$c: file required" "$c" || return 1
    sbx "$c" squid.conf compose.yaml
    assert_usage_error "$c: unexpected argument 'compose.yaml'" "$c" || return 1
  done
}

@test "V7-19 images lock and images update take no operand" {
  local c
  for c in lock update; do
    sbx images "$c" x
    assert_usage_error "images $c: unexpected argument 'x'" images || return 1
  done
  log_lacks podman
}

@test "V7-15 completion: word 1 offers shadow, diff, and images" {
  gen_completion
  local got
  got=$(bash_complete sbxctr '')
  [[ " $got" == *" shadow "* && " $got" == *" diff "* && " $got" == *" images "* ]] ||
    { echo "$got" >&2; return 1; }
}

@test "V7-15 completion: shadow offers --ack, --help, and the base file names" {
  gen_completion
  # shellcheck disable=SC2086
  [ "$(bash_complete sbxctr shadow '')" = "$(words --ack --help $BASE_FILES)" ]
}

@test "V7-15 completion: diff offers --help and the shadowed file names" {
  make_shadow squid.conf
  gen_completion
  [ "$(bash_complete sbxctr diff '')" = "$(words --help squid.conf)" ]
}

@test "V7-15 completion: images offers lock, update, and --help" {
  gen_completion
  [ "$(bash_complete sbxctr images '')" = "$(words lock update --help)" ]
}

@test "V7-15 completion: up offers --unsafe; init offers --base-source" {
  gen_completion
  [ "$(bash_complete sbxctr up '')" = "$(words --build --unsafe --max-runtime --revoke-grace --help)" ]
  [ "$(bash_complete sbxctr pm up '')" = "$(words --build --unsafe --max-runtime --revoke-grace --help)" ]
  local got
  got=$(bash_complete sbxctr init '')
  [[ " $got" == *" --base-source "* && " $got" != *" --sandbox-url "* ]] ||
    { echo "$got" >&2; return 1; }
}

@test "V7-15 completion: config verbs have no policy" {
  gen_completion
  [ "$(bash_complete sbxctr config '')" = "$(words show path gen keys validate mounts --help)" ]
}

@test "V7-18 -v prints version 7" {
  sbx -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh version 7" ]
  grep -qx 'readonly VERSION=7' "$SCRIPT"
}

# --- keys (S12) ---

@test "S12 config keys lists the version 7 keys" {
  sbx config keys
  [ "$status" -eq 0 ]
  local want
  for want in \
    $'base_repo\n  env:       SBXCTR_BASE_REPO\n  files:     user\n  sections:  general\n  default:   bugrasan/sandbox-container\n  GitHub repo <owner>/<name> of tag: and git: base sources' \
    $'base_source\n  env:       SBXCTR_BASE_SOURCE\n  files:     project\n  sections:  general\n  default:   tag:latest\n  where sbx-base/ comes from: tag:<t>, git:<sha>, file:<path>, or latest' \
    $'stale_shadow\n  env:       SBXCTR_STALE_SHADOW\n  files:     project\n  sections:  general\n  default:   refuse\n  up with a stale shadow: refuse or warn' \
    $'images\n  env:       SBXCTR_IMAGES\n  files:     project\n  sections:  general\n  default:   published\n  images up uses: published or local (local builds)' \
    $'base_image\n  env:       SBXCTR_BASE_IMAGE\n  files:     user, project\n  sections:  container.agent\n  default:   ""\n  base image for local agent builds (empty: the Dockerfile default)'; do
    [[ $output == *"$want"* ]] || { echo "missing block: ${want%%$'\n'*}" >&2; return 1; }
  done
  [[ $output == *$'\nprimary\n  env:       SBXCTR_PRIMARY\n  files:     project\n  sections:  general\n'* ]]
  [[ $output != *sandbox_url* ]]
}

@test "S12 sandbox_url is an unknown key" {
  write_conf '[general]' 'sandbox_url = "https://example.com/x.git"'
  sbx config show
  [ "$status" -eq 0 ]
  [[ $stderr == *"$CONF:2: unknown key 'sandbox_url'"* ]]
}

@test "S12 S9 the project template lists the new keys with the project name" {
  sbx config gen --project --dry-run
  [ "$status" -eq 0 ]
  local l
  for l in '# base_source = "tag:latest"' '# primary = "demo"' \
    '# stale_shadow = "refuse"' '# images = "published"'; do
    output_has_line "$l" || { echo "missing: $l" >&2; return 1; }
  done
  sed -n '/^\[container\.agent\]$/,/^\[container\.proxy\]$/p' <<<"$output" >"$TMP/agent"
  file_has_line "$TMP/agent" '# base_image = ""'
  [[ $output != *base_repo* ]]
}

@test "S12 S9 the user template lists base_repo and no sandbox_url" {
  sbx config gen --user --dry-run
  [ "$status" -eq 0 ]
  output_has_line '# base_repo = "bugrasan/sandbox-container"'
  [[ $output != *sandbox_url* ]]
}
