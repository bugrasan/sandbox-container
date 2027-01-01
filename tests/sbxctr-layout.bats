#!/usr/bin/env bats
# Tests of sbxctr.sh version 8, layout v2: init, sources, MANIFEST, update,
# resolution, workspaces, mounts, config show, test, doctor, help, and
# completion. Rule IDs come from docs/spec-layout-v2.md (LY, RS, WS, MF, SY,
# CM, HN), docs/spec-cli.md (V7), and docs/spec-toml-config.md (S13);
# fetches use the local base repo of the fixture, no network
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

BASE_FILES="acceptance.sh other.conf"
# Top-level entries of a fetched sbx-base/ in LC_ALL=C order (entries output)
BASE_ENTRIES="MANIFEST acceptance.sh images other.conf "

# Fails unless folder $1 holds the LY-01 layout of a fresh project; $2 is
# the name of a repo folder that must exist in mnt-workspaces/ (optional)
assert_layout() {
  local d=$1
  [ "$(entries "$d")" = ".hidden mnt-home mnt-workspaces sbx-base sbx-local sbxctr.toml " ] ||
    { echo "entries: $(entries "$d")" >&2; return 1; }
  [ "$(cat "$d/.hidden")" = $'mnt-home\nsbx-base\nsbx-keep\nsbx-local' ]
  [ -d "$d/mnt-home" ]
  [ -d "$d/mnt-workspaces/worktrees" ]
  [ -z "${2-}" ] || [ -d "$d/mnt-workspaces/$2/.git" ]
  [ "$(cat "$d/sbx-local/SHADOWS")" = '# sbxctr shadows' ]
  [ "$(entries "$d/sbx-base")" = "$BASE_ENTRIES" ] ||
    { echo "sbx-base: $(entries "$d/sbx-base")" >&2; return 1; }
}

# The four lines of the fetch hint block of HN-05 for project root $1
fetch_hint() {
  printf '%s\n' \
    "hint: check base_repo and base_ref in $1/sbxctr.toml (or --base-repo and --base-ref of init), then run '$RUN_HINT update'" \
    '  # a local checkout works as well:' \
    '  # base_repo = "/path/to/sandbox-container"' \
    '  # base_ref = "<branch>"'
}

# Fails unless stderr is the fetch error $1 (without PROG) followed by the
# HN-05 hint block for root $2 (default $DEMO), exit 1
assert_fetch_error() {
  local want
  want="sbxctr.sh: error: $1"$'\n'"$(fetch_hint "${2:-$DEMO}")"
  [ "$status" -eq 1 ] || { echo "status $status: $stderr" >&2; return 1; }
  [ "$stderr" = "$want" ] || {
    printf 'stderr differs\nwant:\n%s\ngot:\n%s\n' "$want" "$stderr" >&2
    return 1
  }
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

# Sets [project] base_repo to $1 in the project file; the fixture's env
# SBXCTR_BASE_REPO would beat it (S13.4), so it is unset
set_base_repo() {
  unset SBXCTR_BASE_REPO
  set_key project base_repo "$1"
}

# Puts a git first on PATH that logs its arguments to $TMP/git.log, one
# call per line, and runs $REAL_GIT
log_git() {
  mkdir -p "$TMP/loggit"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>%q\nexec %q "$@"\n' \
    "$TMP/git.log" "$REAL_GIT" >"$TMP/loggit/git"
  chmod +x "$TMP/loggit/git"
  export PATH=$TMP/loggit:$PATH
}

# --- init (V7-14, AC1) ---

@test "V7-14 AC1 LY-01 init --here with a local base_repo creates the layout" {
  init_fixture
  mkdir -p "$TMP/w/proj"
  cd "$TMP/w/proj"
  run --separate-stderr "$SCRIPT" init --here --repo "$REPO" --base-repo "$BASE_REPO" </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_layout "$TMP/w/proj" project
  [ "$(manifest_value source "$TMP/w/proj/sbx-base")" = "$BASE_REPO" ]
}

@test "V7-14 AC1 SY-01 init with the default base_ref fetches tag v8" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_layout "$PROJ" project
  [ "$(manifest_value version "$PROJ/sbx-base")" = v8 ]
  [ "$(manifest_value ref "$PROJ/sbx-base")" = v8 ]
  [ "$(manifest_value source "$PROJ/sbx-base")" = "$BASE_REPO" ]
  [ "$(manifest_value commit "$PROJ/sbx-base")" = "$FIX_COMMIT" ]
  local f
  for f in $BASE_FILES; do
    cmp "$PROJ/sbx-base/$f" "$FIXTURE/checkout/sbx-base/$f"
  done
}

@test "LY-01 LY-02 SY-03 init fetches the repo folder images/ into sbx-base/images/" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  diff -r "$FIXTURE/checkout/images" "$PROJ/sbx-base/images"
}

@test "AC1 IM-02 IN-A1 a new project starts with the locked published images" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local img repo
  for img in agent proxy; do
    repo=ghcr.io/bugrasan/sbx-$img
    [ "$(created_image $img)" = \
      "$repo@$(stub_digest "$repo:$(head -n 1 "$PROJ/sbx-base/images/$img/VERSION")")" ] ||
      { echo "$img: $(created_image $img)" >&2; return 1; }
  done
}

@test "V7-14 AD-69 O71 init --repo clones into mnt-workspaces/<repo> and sets no relative worktrees" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/mnt-workspaces/project/README" ]
  run git -C "$PROJ/mnt-workspaces/project" config --bool worktree.useRelativePaths
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ ! -e "$PROJ/mnt-workspaces/demo" ]
}

@test "V7-14 WS-04 init --no-relative-worktrees writes relative_worktrees = off under [project]" {
  init_fixture
  run_init --name demo --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sed -n '/^\[project\]$/,/^\[agent\]$/p' "$PROJ/sbxctr.toml" >"$TMP/project"
  file_has_line "$TMP/project" 'relative_worktrees = "off"'
  run git -C "$PROJ/mnt-workspaces/project" config --bool worktree.useRelativePaths
  [ -z "$output" ]
}

@test "V7-14 init --base-repo and --base-ref write both keys uncommented under [project]" {
  init_fixture
  run_init --name demo --repo "$REPO" --base-repo "$BASE_REPO" --base-ref dev
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sed -n '/^\[project\]$/,/^\[agent\]$/p' "$PROJ/sbxctr.toml" >"$TMP/project"
  file_has_line "$TMP/project" "base_repo = \"$BASE_REPO\""
  file_has_line "$TMP/project" 'base_ref = "dev"'
  [ "$(manifest_value ref "$PROJ/sbx-base")" = dev ]
}

@test "V7-14 S13 init without --base-ref writes base_ref commented; O72 working_dir is the cloned repo" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  file_has_line "$PROJ/sbxctr.toml" '#base_ref = "v8"'
  file_has_line "$PROJ/sbxctr.toml" 'working_dir = "/workspaces/project"'
  run grep -E '^base_ref' "$PROJ/sbxctr.toml"
  [ "$status" -eq 1 ]
}

@test "V7-14 AD-77 init --here: label lines, status lines, and one block of next steps" {
  local d=$TMP/w/proj n
  mkdir -p "$d"
  cd "$d"
  # a current Git, so no Outdated line comes between labels and steps
  fake_git_version 2.56.1
  run --separate-stderr "$SCRIPT" init --here </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "${lines[0]}" = "Project folder: $d" ]
  [ "${lines[1]}" = "Project name:   proj" ]
  [[ $output != *"relative worktrees:"* ]]
  [[ $output != *useRelativePaths* ]]
  [[ $output != *"Clone the repo later"* ]]
  [[ $output != *"Result:"* ]]
  [[ $output != *"Git on this machine"* ]]
  # one status line per step, in step order (V7-14)
  assert_status_order "mnt-home/ Created" "mnt-workspaces/worktrees/ Created" \
    "sbx-local/SHADOWS Created" ".hidden Created" \
    "mnt-workspaces/ Skipped no --repo" "sbxctr.toml Created" "sbx-base/ Fetching $BASE_REPO at v8"
  output_has_status "sbx-base/ Fetched v8"
  [ "${lines[2]}" = "mnt-home/ Created" ]
  file_has_line "$d/sbxctr.toml" '#working_dir = "/workspaces/<repo>"'
  output_has_line "Next steps:"
  # OUT-06: the current folder is the project folder, so no cd line
  n=${#lines[@]}
  [ "${lines[n - 3]}" = "  # put home mount sources in mnt-home/, then:" ]
  [ "${lines[n - 2]}" = "  $RUN_HINT config mounts" ]
  [ "${lines[n - 1]}" = "  $RUN_HINT up" ]
  lacks_line_re '^  cd '
  assert_layout "$d"
}

@test "V7-14 AD-77 the status lines keep the step order and are plain without a terminal" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output != *$'\e'* ]]
  assert_status_order "mnt-home/ Created" "mnt-workspaces/worktrees/ Created" \
    "sbx-local/SHADOWS Created" ".hidden Created" \
    "mnt-workspaces/project/ Cloning $REPO" "mnt-workspaces/project/ Cloned $REPO" \
    "sbxctr.toml Created" \
    "sbx-base/ Fetching $BASE_REPO at v8" "sbx-base/ Fetched v8"
  lacks_line_re '^ ?(✔|✘|!|-|…) '
}

@test "V7-14 OUT-01 the done glyph is green and the error glyph red on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script not installed"
  init_fixture
  local cmd
  printf -v cmd 'cd %q && env -u NO_COLOR SBXCTR_BASE_REF=nope %q init --name demo --repo %q </dev/null 2>/dev/null' \
    "$TMP" "$SCRIPT" "$REPO"
  run run_in_tty "$cmd"
  [ "$status" -eq 1 ]
  [[ $output =~ $'\e'\[32m\ ?✔ ]] || { echo "$output" >&2; return 1; }
  [[ $output =~ $'\e'\[31m\ ?✘ ]]
  [[ $output != *"[ok]"* && $output != *"[fail]"* ]]
}

@test "V7-14 init without --here names the clone, the repo, and the ref in its working lines" {
  init_fixture
  fake_git_version 2.56.1
  run_init --name demo --repo "$REPO" --base-ref dev
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Project folder: $PROJ" ]
  [ "${lines[1]}" = "Project name:   demo" ]
  [ "${lines[2]}" = "mnt-home/ Created" ]
  output_has_line "mnt-workspaces/project/ Cloning $REPO"
  output_has_status "mnt-workspaces/project/ Cloned $REPO"
  output_has_line "sbx-base/ Fetching $BASE_REPO at dev"
  output_has_status "sbx-base/ Fetched dev+${FIX_COMMIT:0:7}"
}

@test "V7-14 O58 init --here reports existing items and an sbx-base/ with MANIFEST as Exists" {
  local d=$TMP/w/keep
  mkdir -p "$d/mnt-home" "$d/mnt-workspaces/worktrees" "$d/sbx-local"
  printf '# sbxctr shadows\n' >"$d/sbx-local/SHADOWS"
  cp -a "$BASE" "$d/sbx-base"
  chmod u+w "$d/sbx-base" "$d/sbx-base/MANIFEST"
  printf '# kept\n' >>"$d/sbx-base/MANIFEST"
  cd "$d"
  log_git
  run --separate-stderr "$SCRIPT" init --here </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "mnt-home/ Exists"
  output_has_status "mnt-workspaces/worktrees/ Exists"
  output_has_status "sbx-local/SHADOWS Exists"
  output_has_status "sbx-base/ Exists v8"
  output_has_status ".hidden Created"
  [[ $output != *Fetching* ]]
  file_has_line "$d/sbx-base/MANIFEST" '# kept'
  run grep -E '(^| )(ls-remote|fetch)( |$)' "$TMP/git.log"
  [ -z "$output" ]
}

@test "V7-14 init --here: an item that is not a folder dies before any change" {
  local d=$TMP/w/bad item
  for item in mnt-home mnt-workspaces/worktrees sbx-local; do
    rm -rf "$d"
    mkdir -p "$d/mnt-workspaces"
    : >"$d/$item"
    cd "$d"
    run --separate-stderr "$SCRIPT" init --here </dev/null
    assert_runtime_error "$d/$item exists and is not a folder" ||
      { echo "item: $item" >&2; return 1; }
    [ ! -e "$d/sbxctr.toml" ]
    [ ! -e "$d/.hidden" ]
  done
}

@test "V7-14 SY-02 init --base-repo with an invalid value is a usage error" {
  local d=$TMP/w/proj v
  mkdir -p "$d"
  cd "$d"
  for v in http://example.com/x.git git://example.com/x.git file:///srv/x.git \
    relative/path/x ./x sbx 'a b/c'; do
    run --separate-stderr "$SCRIPT" init --here --base-repo "$v" </dev/null
    assert_usage_error "init: --base-repo '$v' is invalid" init '' \
      'use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path' ||
      { echo "value: $v" >&2; return 1; }
    [ "$(entries "$d")" = "" ]
  done
}

@test "V7-14 SY-01 init --base-ref with a partial hash is a usage error" {
  local d=$TMP/w/proj
  mkdir -p "$d"
  cd "$d"
  run --separate-stderr "$SCRIPT" init --here --base-ref 8539a63 </dev/null
  assert_usage_error "init: --base-ref '8539a63' looks like a partial commit hash" init '' \
    'use the full 40-character hash'
  [ "$(entries "$d")" = "" ]
}

@test "V7-14 SY-05 HN-05 init: a failing fetch prints its Error line, creates the rest, exits 1" {
  init_fixture
  run_init --name demo --repo "$REPO" --base-ref v99
  [ "$status" -eq 1 ]
  output_has_status "sbx-base/ Error ref 'v99' not found in $BASE_REPO"
  lacks_line_re 'error: ' "$stderr"
  fetch_hint "$PROJ" >"$TMP/hint"
  grep -Fxq -f "$TMP/hint" <<<"$stderr"
  [ "$(entries "$PROJ")" = ".hidden mnt-home mnt-workspaces sbx-local sbxctr.toml " ]
  [ -d "$PROJ/mnt-workspaces/project/.git" ]
}

@test "V7-14 HN-03 after a failed fetch the next steps start with the fetch hint as comment and command" {
  init_fixture
  run_init --name demo --repo "$REPO" --base-ref v99
  [ "$status" -eq 1 ]
  local n
  n=$(grep -nx 'Next steps:' <<<"$output" | cut -d: -f1)
  [ -n "$n" ] || { echo "$output" >&2; return 1; }
  # bats leaves the blank line before the title out of the lines array
  [ "$(sed -n "$((n + 1)),$((n + 3))p" <<<"$output")" = "  cd $PROJ
  # fix base_repo or base_ref in sbxctr.toml, then:
  $RUN_HINT update" ] || { echo "$output" >&2; return 1; }
}

@test "V7-14 init --here: an sbx-base/ without MANIFEST dies before any change" {
  local d=$TMP/w/proj
  mkdir -p "$d/sbx-base"
  printf 'mine\n' >"$d/sbx-base/notes.txt"
  cd "$d"
  run --separate-stderr "$SCRIPT" init --here </dev/null
  assert_runtime_error "$d/sbx-base exists without MANIFEST" '' "move it away first"
  [ "$(entries "$d")" = "sbx-base " ]
  [ "$(cat "$d/sbx-base/notes.txt")" = mine ]
}

@test "V7-14 init inside another project ignores its base_repo and base_ref" {
  init_fixture
  unset SBXCTR_BASE_REPO
  set_user_key project base_repo "$BASE_REPO"
  set_key project base_repo /nonexistent/base.git
  set_key project base_ref v99
  cd "$WS/demo"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "sbx-base/ Fetching $BASE_REPO at v8"
  [ "$(manifest_value ref "$PROJ/sbx-base")" = v8 ]
  file_has_line "$PROJ/sbxctr.toml" '#base_ref = "v8"'
}

@test "V7-14 S13 init reads base_repo and base_ref from [project] of the user file" {
  init_fixture
  unset SBXCTR_BASE_REPO
  set_user_key project base_repo "$BASE_REPO"
  set_user_key project base_ref dev
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value ref "$PROJ/sbx-base")" = dev ]
  [ "$(manifest_value source "$PROJ/sbx-base")" = "$BASE_REPO" ]
}

# --- MANIFEST and sources (MF, SY) ---

@test "MF-01 MF-04 the MANIFEST of a fetched base has all records in order" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  local f m=$PROJ/sbx-base/MANIFEST
  {
    printf 'format\t1\nversion\tv8\nsource\t%s\nref\tv8\ncommit\t%s\n' \
      "$BASE_REPO" "$FIX_COMMIT"
    while IFS= read -r f; do
      printf 'file\t%s\t%s\n' "$(sha_of "$PROJ/sbx-base/$f")" "$f"
    done < <( (cd "$PROJ/sbx-base" && find . -type f ! -name MANIFEST -printf '%P\n') |
      LC_ALL=C sort)
  } >"$TMP/want"
  grep -v -e '^#' -e '^$' "$m" | assert_file_is "$TMP/want"
  grep -q $'^file\t[0-9a-f]\\{64\\}\timages/agent/Dockerfile$' "$m"
}

@test "LY-06 a fetched base has files 0444 and the folder 0555" {
  init_fixture
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$PROJ/sbx-base")" = 555 ]
  run find "$PROJ/sbx-base" -type f ! -perm 0444
  [ -z "$output" ]
}

@test "SY-03 MF-03 a tag ref fetches the tag and records version, ref, and commit" {
  release_v9_base
  set_key project base_ref v9
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = v9 ]
  [ "$(manifest_value ref)" = v9 ]
  [ "$(manifest_value source)" = "$BASE_REPO" ]
  [ "$(manifest_value commit)" = "$NEW_SHA" ]
  [ "$(tail -n 1 "$BASE/other.conf")" = '# v9' ]
}

@test "SY-03 an annotated tag is peeled to its commit" {
  set_key project base_ref v8
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value commit)" = "$FIX_COMMIT" ]
}

@test "SY-03 MF-03 a branch ref gives <branch>+<short> and keeps the branch as ref" {
  base_change dev 'printf "# dev\n" >>sbx-base/other.conf'
  set_key project base_ref dev
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = "dev+${NEW_SHA:0:7}" ]
  [ "$(manifest_value ref)" = dev ]
  [ "$(manifest_value commit)" = "$NEW_SHA" ]
}

@test "SY-03 CM-05 update follows a branch to its new head" {
  base_change dev 'printf "# one\n" >>sbx-base/other.conf'
  set_key project base_ref dev
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local first=$NEW_SHA
  base_change dev 'printf "# two\n" >>sbx-base/other.conf'
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "sbx-base/ Updated dev+${first:0:7} -> dev+${NEW_SHA:0:7}"
  [ "$(manifest_value commit)" = "$NEW_SHA" ]
}

@test "SY-03 a branch wins over a tag of the same name" {
  base_change main 'printf "# tag\n" >>sbx-base/other.conf'
  base_tag both
  base_change both 'printf "# branch\n" >>sbx-base/other.conf'
  set_key project base_ref both
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value commit)" = "$NEW_SHA" ]
  [ "$(tail -n 1 "$BASE/other.conf")" = '# branch' ]
}

@test "SY-03 MF-03 a full commit hash gives <short> and keeps the hash as ref" {
  base_change main 'printf "# one\n" >>sbx-base/other.conf'
  local first=$NEW_SHA
  base_change main 'printf "# two\n" >>sbx-base/other.conf'
  # first is no longer the tip of any ref: SY-03 step 2 fetches it anyway
  set_key project base_ref "$first"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = "${first:0:7}" ]
  [ "$(manifest_value ref)" = "$first" ]
  [ "$(manifest_value commit)" = "$first" ]
  [ "$(tail -n 1 "$BASE/other.conf")" = '# one' ]
}

@test "SY-01 SY-03 a full ref such as refs/heads/dev fetches that ref" {
  base_change dev 'printf "# dev\n" >>sbx-base/other.conf'
  set_key project base_ref refs/heads/dev
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value commit)" = "$NEW_SHA" ]
  [ "$(manifest_value ref)" = refs/heads/dev ]
}

@test "SY-03 a server that refuses the commit gets a fetch of the full ref by name" {
  local w=$TMP/base-work pr next real
  real=$(command -v git)
  # the commit of refs/pull/1/head is on no branch or tag
  base_change pr 'printf "# pr\n" >>sbx-base/other.conf'
  pr=$NEW_SHA
  git -C "$w" -c user.name=t -c user.email=t@t commit -q --allow-empty -m next
  next=$(git -C "$w" rev-parse HEAD)
  git -C "$w" push -q origin HEAD:refs/tmp/next
  git -C "$BASE_REPO" update-ref refs/pull/1/head "$pr"
  git -C "$BASE_REPO" update-ref -d refs/heads/pr
  git -C "$BASE_REPO" update-ref -d refs/tmp/next
  git -C "$BASE_REPO" config uploadpack.allowReachableSHA1InWant false
  git -C "$BASE_REPO" config uploadpack.allowAnySHA1InWant false
  # A push to the pull request between ls-remote and the fetch: the listed
  # commit is no tip any more, which protocol v0 refuses to send by hash
  mkdir -p "$TMP/racegit"
  printf '#!/usr/bin/env bash\ncase " $* " in\n*" ls-remote "*) %q "$@"; rc=$?; [ -e %q ] || { %q -C %q update-ref refs/pull/1/head %q; : >%q; }; exit $rc ;;\n*" fetch "*) %q "$@"; rc=$?; echo "fetch $rc" >>%q; exit $rc ;;\nesac\nexec %q "$@"\n' \
    "$real" "$TMP/moved" "$real" "$BASE_REPO" "$next" "$TMP/moved" \
    "$real" "$TMP/fetches" "$real" >"$TMP/racegit/git"
  chmod +x "$TMP/racegit/git"
  set_key project base_ref refs/pull/1/head
  PATH=$TMP/racegit:$PATH GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.version \
    GIT_CONFIG_VALUE_0=0 sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; cat "$TMP/fetches" >&2; return 1; }
  [ -e "$TMP/moved" ]
  # the fetch by hash was refused; the fallback fetch found the commit
  [ "$(head -n 1 "$TMP/fetches")" != "fetch 0" ] || { cat "$TMP/fetches" >&2; return 1; }
  [ "$(manifest_value commit)" = "$pr" ]
  [ "$(manifest_value ref)" = refs/pull/1/head ]
  [ "$(tail -n 1 "$BASE/other.conf")" = '# pr' ]
}

@test "SY-01 a partial commit hash is refused" {
  set_key project base_ref 8539a63
  tree_sum "$DEMO" >"$TMP/before"
  sbx update --base --yes
  assert_error_hint "base_ref '8539a63' looks like a partial commit hash" \
    "use the full 40-character hash"
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "SY-03 HN-05 a ref that ls-remote does not list dies with the fetch hint" {
  set_key project base_ref nope
  tree_sum "$DEMO" >"$TMP/before"
  sbx update --base --yes
  assert_fetch_error "ref 'nope' not found in $BASE_REPO"
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "SY-05 a full hash that the repo lacks dies with cannot fetch" {
  local sha
  sha=$(fake_sha missing)
  set_key project base_ref "$sha"
  sbx update --base --yes
  [ "$status" -eq 1 ]
  [[ ${stderr%%$'\n'*} =~ ^sbxctr\.sh:\ error:\ cannot\ fetch\ $sha\ from\ $(re_escape "$BASE_REPO"):\ .+$ ]] ||
    { echo "$stderr" >&2; return 1; }
}

@test "SY-05 HN-05 a failed ls-remote dies with cannot fetch, the first Git error line, and the hint" {
  set_base_repo "$TMP/nothing.git"
  sbx update --base --yes
  [ "$status" -eq 1 ]
  [[ ${stderr%%$'\n'*} =~ ^sbxctr\.sh:\ error:\ cannot\ fetch\ v8\ from\ $(re_escape "$TMP/nothing.git"):\ [^$'\n']+$ ]] ||
    { echo "$stderr" >&2; return 1; }
  fetch_hint "$DEMO" | diff - <(tail -n +2 <<<"$stderr")
}

@test "SY-05 the default base_ref of a version without a tag is not found" {
  private_base_repo
  git -C "$BASE_REPO" tag -d v8 >/dev/null
  sbx update --base --yes
  assert_fetch_error "ref 'v8' not found in $BASE_REPO"
}

@test "SY-02 a shorthand <owner>/<name> expands to a GitHub https URL" {
  set_base_repo acme/sbx
  sbx update --base --yes
  [ "$status" -eq 1 ]
  [[ ${stderr%%$'\n'*} == "sbxctr.sh: error: cannot fetch v8 from https://github.com/acme/sbx.git: "* ]] ||
    { echo "$stderr" >&2; return 1; }
}

@test "SY-02 an https:// URL, an ssh:// URL, and git@host:path are used as they are" {
  local v
  for v in https://example.com/a/b.git ssh://git@example.com/a/b.git git@example.com:a/b.git; do
    set_base_repo "$v"
    sbx update --base --yes
    [ "$status" -eq 1 ]
    [[ ${stderr%%$'\n'*} == "sbxctr.sh: error: cannot fetch v8 from $v: "* ]] ||
      { echo "$v: $stderr" >&2; return 1; }
  done
}

@test "SY-02 a path that starts with ~/ is expanded" {
  cp -a "$BASE_REPO" "$HOME/base.git"
  set_base_repo '~/base.git'
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value source)" = "$HOME/base.git" ]
}

@test "SY-02 an invalid base_repo dies with the list of forms" {
  local v
  for v in http://example.com/x.git git://example.com/x.git "file://$BASE_REPO" \
    relative/path/x sbx; do
    set_base_repo "$v"
    sbx update --base --yes
    assert_error_hint "base_repo '$v' is invalid" \
      "use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path" ||
      { echo "value: $v" >&2; return 1; }
  done
}

@test "SY-02 AD-75 a local base_repo the agent can write is refused" {
  local p
  mkdir -p "$DEMO/mnt-home/sub"
  cp -a "$BASE_REPO" "$WS/sbx.git"
  cp -a "$BASE_REPO" "$DEMO/mnt-home/sub/sbx.git"
  for p in "$WS/sbx.git" "$DEMO/mnt-home/sub/sbx.git" "$WS" "$DEMO"; do
    set_base_repo "$p"
    tree_sum "$BASE" >"$TMP/before"
    sbx update --base --yes
    assert_error_hint "base_repo $p is writable by the agent" \
      "use a checkout outside mnt-workspaces/ and mnt-home/" ||
      { echo "path: $p" >&2; return 1; }
    tree_sum "$BASE" | diff "$TMP/before" -
  done
}

@test "SY-02 AD-75 a base_repo that the agent of another project can write is refused" {
  local other=$TMP/other dir
  for dir in mnt-workspaces mnt-home; do
    mkdir -p "$other/$dir"
    touch "$other/sbxctr.toml"
    git clone -q "$BASE_REPO" "$other/$dir/sbx"
    export SBXCTR_BASE_REPO=$other/$dir/sbx
    sbx update --base --yes
    assert_error_hint "base_repo $SBXCTR_BASE_REPO is writable by the agent" \
      'use a checkout outside mnt-workspaces/ and mnt-home/'
  done
  # a link of the agent, which leads outside now
  ln -s "$BASE_REPO" "$other/mnt-home/link"
  export SBXCTR_BASE_REPO=$other/mnt-home/link
  sbx update --base --yes
  assert_error_hint "base_repo $SBXCTR_BASE_REPO is writable by the agent" \
    'use a checkout outside mnt-workspaces/ and mnt-home/'
  # a worktree outside, whose Git folder is in there
  git -C "$other/mnt-home/sbx" worktree add -q "$TMP/tree" HEAD
  export SBXCTR_BASE_REPO=$TMP/tree
  sbx update --base --yes
  assert_error_hint "base_repo $TMP/tree is writable by the agent" \
    'use a checkout outside mnt-workspaces/ and mnt-home/'
}

@test "SY-02 AD-75 the agent-writable check compares after realpath" {
  cp -a "$BASE_REPO" "$WS/sbx.git"
  ln -s "$WS" "$TMP/ws-link"
  set_base_repo "$TMP/ws-link/sbx.git"
  sbx update --base --yes
  [ "$status" -eq 1 ]
  [[ ${stderr%%$'\n'*} == "sbxctr.sh: error: base_repo "*" is writable by the agent" ]] ||
    { echo "$stderr" >&2; return 1; }
}

# A work tree clone of the base repo in $WS/main with branch mybr; the
# agent can move its refs
agent_main_repo() {
  git clone -q "$BASE_REPO" "$WS/main"
  git -C "$WS/main" branch -q mybr
}

# Fails unless update refused base_repo $1 as agent-writable (SY-02) and
# left sbx-base/ as it was (tree sum in $TMP/before)
refused_writable() {
  assert_error_hint "base_repo $1 is writable by the agent" \
    "use a checkout outside mnt-workspaces/ and mnt-home/" || return 1
  tree_sum "$BASE" | diff "$TMP/before" -
}

@test "SY-02 AD-75 a worktree whose Git folders are in mnt-workspaces/ is refused" {
  agent_main_repo
  git -C "$WS/main" worktree add -q "$TMP/sbx-wt" mybr
  set_base_repo "$TMP/sbx-wt"
  set_key project base_ref mybr
  tree_sum "$BASE" >"$TMP/before"
  sbx update --base --yes
  refused_writable "$TMP/sbx-wt"
}

@test "SY-02 AD-75 a gitdir outside whose commondir is in mnt-workspaces/ is refused" {
  agent_main_repo
  mkdir -p "$TMP/gd" "$TMP/wt2"
  printf 'ref: refs/heads/mybr\n' >"$TMP/gd/HEAD"
  printf '%s\n' "$WS/main/.git" >"$TMP/gd/commondir"
  printf 'gitdir: %s\n' "$TMP/gd" >"$TMP/wt2/.git"
  set_base_repo "$TMP/wt2"
  tree_sum "$BASE" >"$TMP/before"
  sbx update --base --yes
  refused_writable "$TMP/wt2"
}

@test "SY-02 AD-75 a .git symlink into mnt-workspaces/ is refused" {
  agent_main_repo
  mkdir -p "$TMP/sym-repo"
  ln -s "$WS/main/.git" "$TMP/sym-repo/.git"
  set_base_repo "$TMP/sym-repo"
  tree_sum "$BASE" >"$TMP/before"
  sbx update --base --yes
  refused_writable "$TMP/sym-repo"
}

@test "SY-02 AD-75 a relative gitdir resolves against the repo folder" {
  agent_main_repo
  git -C "$WS/main" worktree add -q "$TMP/a/b/rel-wt" mybr
  # from the folder the command runs in ($DEMO), the path leads elsewhere
  printf 'gitdir: %s\n' "$(realpath --relative-to="$TMP/a/b/rel-wt" \
    "$WS/main/.git/worktrees/rel-wt")" >"$TMP/a/b/rel-wt/.git"
  set_base_repo "$TMP/a/b/rel-wt"
  set_key project base_ref mybr
  tree_sum "$BASE" >"$TMP/before"
  sbx update --base --yes
  refused_writable "$TMP/a/b/rel-wt"
}

@test "SY-02 a worktree of a repo outside the project is accepted" {
  git clone -q "$BASE_REPO" "$TMP/outside"
  git -C "$TMP/outside" worktree add -q -b mybr "$TMP/outside-wt"
  set_base_repo "$TMP/outside-wt"
  set_key project base_ref mybr
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value ref)" = mybr ]
  [ "$(manifest_value commit)" = "$FIX_COMMIT" ]
}

@test "S13 SY-01 env SBXCTR_BASE_REF beats the project file" {
  set_key project base_ref nope
  SBXCTR_BASE_REF=v8 sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "sbx-base/ Up to date v8"
}

@test "S13 SY-01 env SBXCTR_BASE_REPO beats the project file" {
  set_key project base_repo /nonexistent/base.git
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
}

@test "SY-03 the fetch takes only regular files directly in the repo folder sbx-base/" {
  base_change main 'mkdir -p sbx-base/sub && printf "x\n" >sbx-base/sub/deep.conf && printf "x\n" >top.txt'
  base_tag v9
  set_key project base_ref v9
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(entries "$BASE")" = "$BASE_ENTRIES" ]
  run manifest_files
  [[ $output != *deep.conf* && $output != *top.txt* ]]
}

@test "SY-03 every host Git call of a fetch disables core.fsmonitor" {
  release_v9_base
  set_key project base_ref v9
  log_git
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -E '(^| )(ls-remote|fetch)( |$)' "$TMP/git.log" >"$TMP/fetch.log"
  [ -s "$TMP/fetch.log" ] || { cat "$TMP/git.log" >&2; return 1; }
  run grep -v -e '-c core.fsmonitor=false' "$TMP/fetch.log"
  [ -z "$output" ]
}

@test "SY-03 AD-75 the fetch runs no command configured in a source work tree" {
  local ck=$TMP/ck
  git clone -q "$BASE_REPO" "$ck"
  git -C "$ck" tag v9 "$FIX_COMMIT"
  printf '#!/bin/sh\ntouch %q\n' "$TMP/fsmonitor-ran" >"$TMP/fsmon"
  chmod +x "$TMP/fsmon"
  git -C "$ck" config core.fsmonitor "$TMP/fsmon"
  set_base_repo "$ck"
  set_key project base_ref v9
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ ! -e "$TMP/fsmonitor-ran" ]
  [ "$(manifest_value source)" = "$ck" ]
}

@test "MF-05 AD-73 a commit without base files fails the fetch and keeps sbx-base/" {
  base_change empty 'git rm -q -r sbx-base'
  set_key project base_ref empty
  tree_sum "$DEMO" >"$TMP/before"
  sbx update --base --yes
  assert_runtime_error "base snapshot check failed: no base files in $BASE_REPO at empty"
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "MF-02 the project MANIFEST with a higher format is refused" {
  base_unlock
  sed -i 's/^format\t1$/format\t2/' "$BASE/MANIFEST"
  base_lock
  sbx shadow other.conf
  assert_error_hint "sbx-base/MANIFEST has format 2; this sbxctr.sh supports 1" \
    "install a newer sbxctr.sh"
  [ ! -e "$LOCAL/other.conf" ]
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
  printf 'ref\tother\n' >>"$BASE/MANIFEST"
  base_lock
  sbx config validate
  [ "$status" -eq 1 ]
  # OUT-08: the MANIFEST problem is a status line on stdout
  [[ $output == *MANIFEST* ]]
}

@test "CM-02 HN-03 a project command needs sbx-base/" {
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  sbx ps
  assert_error_hint "$DEMO/sbx-base missing" "run '$RUN_HINT update --base'"
  no_change
}

@test "CM-02 HN-03 a project command needs sbx-base/MANIFEST" {
  remove_base MANIFEST
  sbx ps
  assert_error_hint "$DEMO/sbx-base/MANIFEST missing" "run '$RUN_HINT update --base'"
  no_change
}

# --- version check (MF-06, AD-81) ---

# The source record of the default base repo (SY-02)
readonly DEFAULT_SOURCE=https://github.com/bugrasan/sandbox-container.git

@test "MF-06 up warns about an older and a newer release tag before any change" {
  rewrite_manifest v6 "$DEFAULT_SOURCE"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "sbx-base/ v6 is older than sbxctr 8" "run '$RUN_HINT update --base'"
  rewrite_manifest v10 "$DEFAULT_SOURCE"
  : >"$STUB_LOG"
  sbx down
  STUB_FAIL=create sbx up
  [ "$status" -eq 1 ]
  [ "$(head -n 2 <<<"$stderr")" = "sbxctr.sh: warning: sbx-base/ v10 is newer than sbxctr 8
hint: install a newer sbxctr" ] ||
    { echo "$stderr" >&2; return 1; }
}

@test "MF-06 with another base_ref the text names the ref to set" {
  rewrite_manifest v6 "$DEFAULT_SOURCE"
  set_key project base_ref v6
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "sbx-base/ v6 is older than sbxctr 8" \
    "set base_ref = \"v8\" or remove it, then run '$RUN_HINT update --base'"
  set_key project base_ref v8
  sbx up
  warned "sbx-base/ v6 is older than sbxctr 8" "run '$RUN_HINT update --base'"
}

@test "MF-06 AD-94 semantic versions compare part by part, also with the tags until v8" {
  ! is_script || skip "only the binary: the Bash script has whole numbers"
  set_version 10.2.0
  local v
  for v in v8 10.1.9; do
    rewrite_manifest "$v" "$DEFAULT_SOURCE"
    set_key project base_ref "$v"
    sbx up
    [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
    warned "sbx-base/ $v is older than sbxctr 10.2.0" \
      "set base_ref = \"10.2.0\" or remove it, then run '$RUN_HINT update --base'"
  done
  rewrite_manifest 10.10.0 "$DEFAULT_SOURCE"
  sbx up
  warned "sbx-base/ 10.10.0 is newer than sbxctr 10.2.0" 'install a newer sbxctr'
  for v in 10.2.0 v10.1.0 10.1.0-rc1; do
    rewrite_manifest "$v" "$DEFAULT_SOURCE"
    sbx up
    lacks_line_re 'than sbxctr' "$stderr" || return 1
  done
}

@test "MF-06 config validate prints an Outdated warning line and exits 0" {
  rewrite_manifest v6 "$DEFAULT_SOURCE"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output$stderr" >&2; return 1; }
  output_has_status "sbx-base/ Outdated v6 is older than sbxctr 8" \
    "run '$RUN_HINT update --base'"
  output_has_status "local files OK 0 mounts, 0 shadows"
  [ -z "$stderr" ]
  sbx config validate --console tty
  grep -Eq '^ ! sbx-base/ +Outdated +v6 is older' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "MF-06 no warning for the same version, a branch, a commit, or another repo" {
  local v
  for v in v8 main+1234abc 1234abc v6-rc1; do
    rewrite_manifest "$v" "$DEFAULT_SOURCE"
    sbx config validate
    lacks_line_re Outdated || return 1
    sbx up
    lacks_line_re 'than sbxctr' "$stderr" || return 1
  done
  rewrite_manifest v6 https://github.com/me/fork.git
  sbx config validate
  lacks_line_re Outdated
  sbx up
  lacks_line_re 'than sbxctr' "$stderr"
}

@test "MF-06 BUG-18 a tagged build of sbxctr compares no version in up and config validate" {
  local v
  for v in 9-my_tag 8-rc1; do
    set_version "$v"
    rewrite_manifest v6 "$DEFAULT_SOURCE"
    sbx up
    [ "$status" -eq 0 ] || { echo "$v: $stderr" >&2; return 1; }
    [ -z "$stderr" ] || { echo "$v: $stderr" >&2; return 1; }
    sbx config validate
    [ "$status" -eq 0 ] || { echo "$v: $output$stderr" >&2; return 1; }
    [ -z "$stderr" ] || { echo "$v: $stderr" >&2; return 1; }
    lacks_line_re Outdated || return 1
  done
}

# --- containers of another folder (CM-11) ---

# Every command that acts on containers; ps only lists them
readonly CONTAINER_CMDS=(up start stop down proxy-restart
  'update --rebuild' build 'exec true' test)

# The lookup of CM-11 for the project demo; the format string is the one that
# podman accepts ('{{index .Labels ...}}' fails)
readonly PS_CALL='podman ps -a --filter=label=sbxctr.project=demo --format={{.Label "sbxctr.root"}}'

# Fails if the log shows a call that acts on containers
no_container_action() {
  no_change || return 1
  if grep '^podman ' "$STUB_LOG" | grep -Fvx -- "$PS_CALL" >&2; then return 1; fi
}

@test "CM-11 every command stops when another existing folder started the containers" {
  local c
  mkdir -p "$TMP/other"
  export STUB_PS_DIRS=$TMP/other
  for c in "${CONTAINER_CMDS[@]}"; do
    : >"$STUB_LOG"
    # shellcheck disable=SC2086 # words of a command
    sbx $c
    assert_error_hint "the name 'demo' is in use by $TMP/other" \
      "set another [project] name in $DEMO/sbxctr.toml" || { echo "command: $c" >&2; return 1; }
    no_container_action || { echo "command: $c" >&2; return 1; }
    [ "$(grep -Fxc -- "$PS_CALL" "$STUB_LOG")" -eq 1 ] || { echo "command: $c" >&2; return 1; }
  done
  [ ! -e "$LOCAL/.lifecycle.lock" ]
}

@test "CM-11 a failing lookup stops every command" {
  local c
  export STUB_FAIL=ps
  for c in "${CONTAINER_CMDS[@]}"; do
    : >"$STUB_LOG"
    # shellcheck disable=SC2086 # words of a command
    sbx $c
    assert_runtime_error "cannot list the containers of 'demo': stub: ps failed" ||
      { echo "command: $c" >&2; return 1; }
    no_container_action || { echo "command: $c" >&2; return 1; }
  done
}

@test "CM-11 containers of this folder or of a folder that is gone let up continue" {
  local d
  ln -s "$DEMO" "$TMP/link"
  for d in "$DEMO" "$TMP/gone" "$TMP/link" "$TMP/gone"$'\n\n'"$DEMO"; do
    sbx down
    : >"$STUB_LOG"
    STUB_PS_DIRS=$d sbx up
    [ "$status" -eq 0 ] || { printf '%s\n' "$d" "$stderr" >&2; return 1; }
    log_has 'podman create' || return 1
  done
}

@test "CM-11 one container of another existing folder is enough to stop" {
  mkdir -p "$TMP/other"
  export STUB_PS_DIRS=$DEMO$'\n'$TMP/gone$'\n'$TMP/other
  sbx down
  assert_error_hint "the name 'demo' is in use by $TMP/other" \
    "set another [project] name in $DEMO/sbxctr.toml"
  no_container_action
}

@test "CM-11 ps, update, and config validate do not check the containers" {
  mkdir -p "$TMP/other"
  export STUB_PS_DIRS=$TMP/other
  local c
  for c in ps "update --yes" 'config validate'; do
    # shellcheck disable=SC2086 # words of a command
    sbx $c
    [ "$status" -eq 0 ] || { printf '%s\n' "$c" "$stderr" >&2; return 1; }
  done
  log_lacks 'podman ps .*sbxctr.root'
}

@test "CM-11 MAC-06 on macOS a stopped podman machine is named before the lookup" {
  export STUB_UNAME=Darwin STUB_MACHINE_STATE=stopped STUB_PS_RC=125
  sbx down
  [ "$status" -eq 1 ]
  [[ $stderr == "sbxctr.sh: error: podman machine is not running"* ]] || { echo "$stderr" >&2; return 1; }
}

# --- update (CM-05) ---

@test "CM-05 update with the same commit and files is up to date" {
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # OUT-03: the fetch is a slow step; OUT-10 CM-05: the up-to-date line
  assert_status_order "sbx-base/ Fetching $BASE_REPO at v8" "sbx-base/ Up to date v8"
  [[ $output != *"is up to date"* ]]
  no_prog_prefix
  [ "$(manifest_value version)" = v8 ]
}

@test "CM-05 update lists changed, added, and removed base files" {
  base_change main 'printf "# v9\n" >>sbx-base/other.conf; git rm -q sbx-base/acceptance.sh; printf "x\n" >sbx-base/extra.conf'
  base_tag v9
  set_key project base_ref v9
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # OUT-10 CM-05: the Outdated line, then one Changed line per changed file;
  # the Updated line comes after the swap
  assert_status_order "sbx-base/ Outdated v8 -> v9" "other.conf Changed" "sbx-base/ Updated v8 -> v9"
  [[ $output != *"updated sbx-base"* ]]
  grep -Eq '^acceptance\.sh Changed( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -Eq '^extra\.conf Changed( |$)' <<<"$output"
  output_has_line "other.conf Changed"
  [[ $output != *"changed:"* ]]
  lacks_line_re '^  (acceptance\.sh|extra\.conf|other\.conf)'
  [ "$(manifest_value version)" = v9 ]
  [ -f "$BASE/extra.conf" ]
  [ ! -e "$BASE/acceptance.sh" ]
}

@test "CM-05 MF-01 a change below images/ updates the MANIFEST record" {
  base_change main 'printf "# v9\n" >>images/agent/Dockerfile'
  base_tag v9
  set_key project base_ref v9
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(tail -n 1 "$BASE/images/agent/Dockerfile")" = '# v9' ]
  grep -q $'^file\t'"$(sha_of "$BASE/images/agent/Dockerfile")"$'\timages/agent/Dockerfile$' "$BASE/MANIFEST"
}

@test "CM-05 SH-04 update lists the shadows that became stale" {
  make_shadow other.conf
  make_shadow acceptance.sh
  release_v9_base
  set_key project base_ref v9
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "sbx-base/ Updated v8 -> v9"
  output_has_line "other.conf Changed"
  [[ $output != *"changed:"* ]]
  # OUT-10 CM-05: one Stale line per stale shadow, no stale shadows: block
  output_has_status "other.conf Stale base changed since the shadow" "run '$RUN_HINT diff other.conf'"
  lacks_line_re '^acceptance\.sh Stale'
  [[ $output != *"stale shadows:"* ]]
}

@test "CM-05 OUT-01 the Stale line of update has the warning glyph in the tty form" {
  make_shadow other.conf
  release_v9_base
  set_key project base_ref v9
  sbx update --base --yes --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -A1 -E '^ ! other\.conf +Stale +base changed since the shadow$' <<<"$(tty_lines)" |
    grep -Eq "^ +hint: run '$RUN_HINT diff other\.conf'\$" ||
    { echo "$output" >&2; return 1; }
  grep -Eq '^ ✔ sbx-base/ +Updated +v8 -> v9$' <<<"$(tty_lines)"
}

@test "CM-05 OUT-10 update --dry-run prefixes every status line with DRY-RUN MODE and writes nothing" {
  make_shadow other.conf
  release_v9_base
  set_key project base_ref v9
  tree_sum "$DEMO" >"$TMP/before"
  sbx update --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "DRY-RUN MODE - sbx-base/ Outdated v8 -> v9"
  output_has_line "DRY-RUN MODE - other.conf Changed"
  output_has_status "DRY-RUN MODE - other.conf Stale base changed since the shadow" \
    "run '$RUN_HINT diff other.conf'"
  # no status line without the prefix, and no old words
  lacks_line_re '^(DRY-RUN MODE - )?sbx-base/ (Updated|Fetched|Up to date)|^(sbx-base/ Outdated|other\.conf (Changed|Stale))'
  [[ $output != *"would update"* && $output != *"changed:"* && $output != *"stale shadows:"* ]]
  tree_sum "$DEMO" | diff "$TMP/before" -
}

@test "CM-05 OUT-10 update --dry-run of a missing sbx-base/ prints a DRY-RUN MODE Missing line" {
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  sbx update --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "DRY-RUN MODE - sbx-base/ Missing -> v8"
  [[ $output != *"would fetch"* ]]
  [ ! -e "$BASE" ]
}

@test "CM-05 CM-02 update fetches sbx-base/ when it is missing" {
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value version)" = v8 ]
  [ "$(entries "$BASE")" = "$BASE_ENTRIES" ]
  # OUT-10 CM-05: without an old base the status line is Fetched
  output_has_status "sbx-base/ Fetched v8"
  [[ $output != *"fetched sbx-base"* ]]
}

@test "LY-06 SY-06 update leaves the new base read-only and no temp folder" {
  release_v9_base
  set_key project base_ref v9
  sbx update --base --yes
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(stat -c %a "$BASE")" = 555 ]
  run find "$BASE" -type f ! -perm 0444
  [ -z "$output" ]
  [ "$(entries "$DEMO")" = ".hidden mnt-home mnt-workspaces sbx-base sbx-local sbxctr.toml " ]
}

# --- resolution (RS) ---

@test "RS-01 AC4 test runs the shadow of acceptance.sh, and the base file after its removal" {
  make_shadow acceptance.sh
  echo 'echo shadow' >"$LOCAL/acceptance.sh"
  sbx test
  [ "$output" = shadow ]
  rm "$LOCAL/acceptance.sh"
  sbx test
  [[ $output != shadow ]]
}

@test "RS-03 HN-03 a base file missing in sbx-base/ and sbx-local/ dies" {
  remove_base acceptance.sh
  sbx test
  assert_error_hint "acceptance.sh missing in sbx-base/ and sbx-local/" "run '$RUN_HINT update --base'"
  no_change
}

@test "LY-02 RS-01 sbx-base/images/ is never resolved as a base file" {
  mkdir -p "$LOCAL/images"
  sbx shadow images
  [ "$status" -eq 1 ]
  [[ ${stderr%%$'\n'*} == "sbxctr.sh: error: 'images' is not a base file"* ]] ||
    { echo "$stderr" >&2; return 1; }
}

# --- workspaces (WS) ---

@test "RS-07 WS-02 BI-03 without working_dir up sets none, and no repo folder is needed" {
  rm -rf "$WS/demo"
  local c
  for c in up start ps; do
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
    [ -z "$(created_opt agent workdir)" ] || return 1
  done
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "WS-02 BI-03 the key [agent] working_dir sets the folder of the agent" {
  mkdir -p "$WS/other/src"
  set_key agent working_dir /workspaces/other/src
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent workdir)" = /workspaces/other/src ]
}

@test "WS-02 a worktree folder is a valid working_dir" {
  mkdir -p "$WS/worktrees/demo/feat"
  set_key agent working_dir /workspaces/worktrees/demo/feat
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent workdir)" = /workspaces/worktrees/demo/feat ]
}

@test "S13 WS-02 env SBXCTR_AGENT_WORKING_DIR beats the project file" {
  mkdir -p "$WS/other"
  set_key agent working_dir /workspaces/nope
  SBXCTR_AGENT_WORKING_DIR=/workspaces/other sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(created_opt agent workdir)" = /workspaces/other ]
}

@test "WS-02 an invalid working_dir dies before any change" {
  local v
  for v in workspaces/demo /workspaces /workspaces/ /workspaces/demo/ /home/vscode \
    /workspaces/demo/../x /workspaces/./demo /workspaces//demo /workspacesx/demo; do
    set_key agent working_dir "$v"
    sbx up
    assert_error_hint "[agent] working_dir '$v' is invalid" 'use /workspaces/<repo>[/<path>]' ||
      { echo "value: $v" >&2; return 1; }
  done
  no_change
}

@test "WS-02 down, stop, and ps ignore working_dir, also an invalid one" {
  local c
  set_key agent working_dir Bad
  for c in down stop ps; do
    : >"$STUB_LOG"
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
  done
}

@test "WS-02 an invalid working_dir still stops start and test" {
  local c
  set_key agent working_dir Bad
  for c in start test; do
    sbx "$c"
    assert_error_hint "[agent] working_dir 'Bad' is invalid" 'use /workspaces/<repo>[/<path>]' ||
      { echo "command: $c" >&2; return 1; }
  done
  no_change
}

@test "WS-02 up needs the host folder of working_dir" {
  rm -rf "$WS/demo"
  set_key agent working_dir /workspaces/demo
  sbx up
  assert_error_hint "mnt-workspaces/demo missing" \
    "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  no_change
}

@test "WS-02 start needs the host folder of working_dir" {
  set_key agent working_dir /workspaces/other/sub
  sbx start
  assert_error_hint "mnt-workspaces/other/sub missing" \
    "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  log_lacks 'podman start'
}

@test "WS-02 CM-09 config validate reports a missing working_dir folder" {
  rm -rf "$WS/demo"
  set_key agent working_dir /workspaces/demo
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "mnt-workspaces/demo missing" \
    "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  no_hint
}

@test "WS-02 S13 working_dir in config.toml warns as a project setting and is skipped" {
  write_conf '[agent]' 'working_dir = "/workspaces/nope"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$CONF:2: 'working_dir' is a project setting" \
    "put it in the sbxctr.toml of the project"
  [ -z "$(created_opt agent workdir)" ]
}

# --- WS-08: the git identity of the agent (AD-79) ---

# The agent git config calls of WS-08 in the stub log, without the prefix
# "podman exec demo.agent git config --global "
identity_calls() {
  stub_log | sed -n 's/^podman exec demo.agent git config --global //p'
}

# The global git identity of the host (HOME is the test's): $1 and $2
host_identity() {
  git config --global user.name "$1"
  git config --global user.email "$2"
}

# Fails unless the identity calls of the last run are the lines $@
assert_identity_calls() {
  diff -u <(printf '%s' "${@/%/$'\n'}") <(identity_calls) >&2
}

NO_HOST_NAME="git user.name is not set in your global Git config; the agent gets none"
NO_HOST_EMAIL="git user.email is not set in your global Git config; the agent gets none"
HOST_NAME_FIX="run 'git config --global user.name \"<name>\"', then '$RUN_HINT up' again"
HOST_EMAIL_FIX="run 'git config --global user.email \"<email>\"', then '$RUN_HINT up' again"
NO_APP_NAME='git_author is app, but git_app_name is not set; the agent gets no user.name'
NO_APP_EMAIL='git_author is app, but git_app_email is not set; the agent gets no user.email'
APP_NAME_FIX="set git_app_name in [agent], then run '$RUN_HINT up' again"
APP_EMAIL_FIX="set git_app_email in [agent], then run '$RUN_HINT up' again"

@test "WS-08 the default none does not touch the agent's git config" {
  host_identity 'Host User' host@example.com
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(identity_calls)" ]
  [[ $output$stderr != *'git identity'* ]]
}

@test "WS-08 WS-05 host sets the global identity of the host, not that of a repo" {
  host_identity 'Host User' host@example.com
  # the repo demo has the identity Test User
  set_key agent working_dir /workspaces/demo
  set_key agent git_author host
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_identity_calls 'user.name Host User' 'user.email host@example.com'
  assert_order '^podman start demo.agent$' '^podman exec demo.agent git config --global user.name'
  output_has_status 'git identity Set host'
  lacks_line_re 'warning: ' "$stderr"
}

@test "WS-08 app sets git_app_name and git_app_email" {
  write_proj '[agent]' 'git_author = "app"' 'git_app_name = "bot[bot]"' \
    'git_app_email = "bot@example.com"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_identity_calls 'user.name bot[bot]' 'user.email bot@example.com'
  output_has_status 'git identity Set app'
}

@test "WS-08 RV-10 host without a value warns, removes it from the agent, and goes on" {
  set_key agent git_author host
  git config --global user.name 'Host User'
  # with --global, Git does not follow [include]
  git config --file "$HOME/inc" user.email inc@example.com
  git config --global include.path "$HOME/inc"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_HOST_EMAIL" "$HOST_EMAIL_FIX"
  [[ $stderr != *'user.name is not set'* ]]
  assert_identity_calls 'user.name Host User' '--unset-all user.email'
  output_has_status 'git identity Set host'
}

@test "WS-08 host without any value prints both warnings and no Set line" {
  set_key agent git_author host
  # 5 is the exit status of --unset-all for a value that is not set
  STUB_EXEC_RC=5 sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_HOST_NAME" "$HOST_NAME_FIX"
  warned "$NO_HOST_EMAIL" "$HOST_EMAIL_FIX"
  assert_identity_calls '--unset-all user.name' '--unset-all user.email'
  lacks_line_re 'could not (set|remove) ' "$stderr"
  [[ $output != *'git identity'* ]]
}

@test "WS-08 O96 app without git_app_name or git_app_email warns and goes on" {
  write_proj '[agent]' 'git_author = "app"' 'git_app_email = "bot@example.com"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_APP_NAME" "$APP_NAME_FIX"
  assert_identity_calls '--unset-all user.name' 'user.email bot@example.com'
  : >"$STUB_LOG"
  write_proj '[agent]' 'git_author = "app"' 'git_app_name = "bot"'
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "$NO_APP_EMAIL" "$APP_EMAIL_FIX"
  assert_identity_calls 'user.name bot' '--unset-all user.email'
}

@test "WS-08 a failing git config in the agent is a warning" {
  host_identity 'Host User' host@example.com
  set_key agent git_author host
  STUB_EXEC_RC=1 sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q '^sbxctr.sh: warning: could not set user.name in the agent' <<<"$stderr"
  grep -q '^sbxctr.sh: warning: could not set user.email in the agent' <<<"$stderr"
  [[ $output != *'git identity Set'* ]]
  # a failed removal too, unlike exit status 5
  git config --global --unset user.email
  STUB_EXEC_RC=1 sbx up
  [ "$status" -eq 0 ]
  grep -q '^sbxctr.sh: warning: could not remove user.email from the agent' <<<"$stderr"
}

@test "WS-08 a mounted git config is left alone" {
  host_identity 'Host User' host@example.com
  set_key agent git_author host
  local t
  for t in .gitconfig .config .config/git .config/git/config; do
    : >"$STUB_LOG"
    mkdir -p "$DEMO/mnt-home/$t"
    set_mounts "$t"
    sbx up
    [ "$status" -eq 0 ] || { echo "$t: $stderr" >&2; return 1; }
    output_has_status "git identity Skipped $DEMO/mnt-home/$t is mounted; set user.name and user.email there"
    [ -z "$(identity_calls)" ] || { echo "$t" >&2; return 1; }
    [[ $output != *'git identity Set'* ]]
  done
}

@test "WS-08 a mount elsewhere in .config is no git config" {
  host_identity 'Host User' host@example.com
  set_key agent git_author host
  mkdir -p "$DEMO/mnt-home/.config/gh" "$DEMO/mnt-home/.gitconfig.d"
  set_mounts .config/gh .gitconfig.d
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status 'git identity Set host'
}

@test "WS-08 none prints nothing about a mounted git config" {
  : >"$DEMO/mnt-home/.gitconfig"
  set_mounts .gitconfig
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output$stderr != *'git identity'* ]]
}

@test "WS-08 an invalid git_author stops up before any change, but not start or stop" {
  sbx up
  : >"$STUB_LOG"
  set_key agent git_author bot
  sbx up
  assert_error_hint "[agent] git_author is 'bot'" 'use "none", "host", or "app"'
  no_change
  local c
  for c in start stop; do
    sbx "$c"
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
  done
}

@test "WS-08 CM-09 config validate reports an invalid git_author as one error" {
  set_key agent git_author bot
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_status "settings Error [agent] git_author is 'bot'" \
    "use \"none\", \"host\", or \"app\""
  [ "$(error_count)" -eq 1 ]
}

@test "WS-08 CM-09 config validate warns about missing values of host and app" {
  set_key agent git_author host
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status "git identity Warning $NO_HOST_NAME" "$HOST_NAME_FIX"
  output_has_status "git identity Warning $NO_HOST_EMAIL" "$HOST_EMAIL_FIX"
  [ -z "$stderr" ]
  set_key agent git_author app
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status "git identity Warning $NO_APP_NAME" "$APP_NAME_FIX"
  output_has_status "git identity Warning $NO_APP_EMAIL" "$APP_EMAIL_FIX"
  [ -z "$(identity_calls)" ]
}

@test "WS-08 CM-09 config validate has no identity line for none, a full identity, or a mounted git config" {
  sbx config validate
  [ "$status" -eq 0 ]
  [[ $output != *'git identity'* ]]
  set_key agent git_author host
  : >"$DEMO/mnt-home/.gitconfig"
  set_mounts .gitconfig
  sbx config validate
  [ "$status" -eq 0 ]
  [[ $output != *'git identity'* ]]
  set_mounts
  host_identity 'Host User' host@example.com
  sbx config validate
  [ "$status" -eq 0 ]
  [[ $output != *'git identity'* ]]
}

# The agent git config calls of WS-04 in the stub log
relpath_calls() {
  stub_log | grep -E '^podman exec demo.agent git -C /workspaces/[^ ]+ config worktree\.useRelativePaths true$' || true
}

@test "WS-04 AD-69 up sets relative worktrees in the agent for each repo without them" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  make_workspace_repo "$WS/fine" https://example.com/fine.git t t@t
  make_workspace_repo "$WS/later" https://example.com/later.git t t@t
  git -C "$WS/later" config worktree.useRelativePaths false
  mkdir "$WS/notes"
  git init -q "$WS/worktrees"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(relpath_calls)" = "podman exec demo.agent git -C /workspaces/demo config worktree.useRelativePaths true
podman exec demo.agent git -C /workspaces/later config worktree.useRelativePaths true" ] ||
    { stub_log >&2; return 1; }
  assert_order '^podman start demo.agent' '^podman exec demo.agent git -C /workspaces/demo config'
  # OUT-10 WS-04: one status line per repo on stdout
  output_has_line "mnt-workspaces/demo/ Set worktree.useRelativePaths"
  output_has_line "mnt-workspaces/later/ Set worktree.useRelativePaths"
  [[ $output$stderr != *"sbxctr.sh: set worktree"* ]]
  [[ $output$stderr != *mnt-workspaces/fine* ]]
}

@test "WS-04 BUG-19 a repo whose name starts with a dot gets relative worktrees too" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  local r
  for r in .github ..x; do
    make_workspace_repo "$WS/$r" https://example.com/x.git t t@t
    git -C "$WS/$r" config --unset worktree.useRelativePaths
  done
  # neither mnt-workspaces/ itself (.) nor the project (..) is such a repo
  git init -q "$WS"
  git init -q "$DEMO"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status "mnt-workspaces/.github/ Missing worktree.useRelativePaths is not true" \
    "run '$RUN_HINT up', which sets it"
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(relpath_calls | LC_ALL=C sort)" = "podman exec demo.agent git -C /workspaces/..x config worktree.useRelativePaths true
podman exec demo.agent git -C /workspaces/.github config worktree.useRelativePaths true" ] ||
    { stub_log >&2; return 1; }
}

@test "WS-04 relative_worktrees = off sets nothing" {
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  set_key project relative_worktrees off
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(relpath_calls)" ]
}

@test "WS-04 S13 env SBXCTR_RELATIVE_WORKTREES=off sets nothing" {
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  SBXCTR_RELATIVE_WORKTREES=off sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(relpath_calls)" ]
}

@test "WS-04 with a host Git older than 2.48 up sets nothing and warns once" {
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  make_workspace_repo "$WS/two" https://example.com/two.git t t@t
  git -C "$WS/two" config --unset worktree.useRelativePaths
  fake_git_version 2.43.0
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$(relpath_calls)" ]
  local err=$stderr
  run grep -c "^sbxctr.sh: warning: host git 2.43.0 is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container$" <<<"$err"
  [ "$output" = 1 ]
  [[ $err == *"install Git 2.48 or later on the host"* ]]
}

@test "WS-04 a failed git config in the agent is a warning, not an error" {
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  mkdir -p "$TMP/wrap"
  printf '#!/usr/bin/env bash\ncase "$*" in *"config worktree.useRelativePaths true") echo "$*" >>%q; exit 1 ;; esac\nexec %q "$@"\n' \
    "$STUB_LOG" "$TMP/stubs/podman" >"$TMP/wrap/podman"
  chmod +x "$TMP/wrap/podman"
  PATH=$TMP/wrap:$PATH sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned "could not set worktree.useRelativePaths in mnt-workspaces/demo; worktrees will not resolve in the container" \
    "run 'git -C $WS/demo config worktree.useRelativePaths true'"
}

@test "WS-04 the agent can name a repo, so the hint to paste quotes the name" {
  ! is_script || skip "only the binary: the Bash script prints the name as it is"
  git_at_least 2.48 || skip "needs a host Git 2.48 or later"
  make_workspace_repo "$WS/x;id" https://example.com/x.git t t@t
  git -C "$WS/x;id" config --unset worktree.useRelativePaths
  mkdir -p "$TMP/wrap"
  printf '#!/usr/bin/env bash\ncase "$*" in *"config worktree.useRelativePaths true") exit 1 ;; esac\nexec %q "$@"\n' \
    "$TMP/stubs/podman" >"$TMP/wrap/podman"
  chmod +x "$TMP/wrap/podman"
  PATH=$TMP/wrap:$PATH sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr == *"run 'git -C $WS/x\\;id config worktree.useRelativePaths true'"* ]] || { echo "$stderr" >&2; return 1; }
}

@test "WS-04 the name of a repo cannot send escape sequences to the terminal" {
  ! is_script || skip "only the binary: the Bash script prints the name as it is"
  local name=$'x\e]0;t\a'
  make_workspace_repo "$WS/$name" https://example.com/x.git t t@t
  git -C "$WS/$name" config --unset worktree.useRelativePaths
  sbx config validate
  [[ $output == *'mnt-workspaces/x?]0;t?/ '* ]] || { printf '%q\n' "$output" >&2; return 1; }
  [[ $output$stderr != *$'\e'* ]]
}

@test "WS-04 config validate warns when useRelativePaths is not true" {
  git -C "$WS/demo" config worktree.useRelativePaths false
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # CM-09, OUT-08: a warning status line (not Error) for the repo
  output_has_status 'mnt-workspaces/demo/ Missing worktree.useRelativePaths is not true' \
    "run '$RUN_HINT up', which sets it"
  [ "$(error_count)" -eq 0 ]
}

@test "WS-04 config validate is silent about it with relative_worktrees = off" {
  git -C "$WS/demo" config worktree.useRelativePaths false
  set_key project relative_worktrees off
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $stderr != *useRelativePaths* ]]
}

@test "WS-04 S13.2 config validate reports a relative_worktrees value other than on or off" {
  local v
  for v in false no 0; do
    set_key project relative_worktrees "$v"
    sbx config validate
    [ "$status" -eq 1 ] || { echo "$v: status $status" >&2; return 1; }
    output_has_error "[project] relative_worktrees is '$v'" "use \"on\" or \"off\"" || return 1
  done
}

@test "WS-04 S13.2 up stops on an invalid relative_worktrees before any change" {
  local v
  git -C "$WS/demo" config --unset worktree.useRelativePaths
  for v in false no 0; do
    : >"$STUB_LOG"
    set_key project relative_worktrees "$v"
    sbx up
    assert_error_hint "[project] relative_worktrees is '$v'" 'use "on" or "off"'
    no_change
  done
}

@test "WS-01 AC2 mnt-workspaces is one bind mount at /workspaces; a new repo needs no change" {
  sbx up
  [ "$status" -eq 0 ]
  [ "$(created_opt agent mount | grep -F "$WS")" = "type=bind,source=$WS,target=/workspaces" ]
  make_workspace_repo "$WS/newrepo" https://example.com/new.git t t@t
  : >"$STUB_LOG"
  sbx up
  [ "$status" -eq 0 ]
  no_change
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

@test "WS-06 config validate reports a mount source missing in mnt-home/" {
  set_mounts .gone
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "source missing: mnt-home/.gone" "create it, or remove the entry"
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
  grep -Eq "^base: *v8 \($(re_escape "$(manifest_value source)"), ${FIX_COMMIT:0:7}\)$" <<<"$output"
  [[ $output != *sandbox/local* ]]
}

@test "CM-08 config show marks shadows, stale shadows, and untracked overrides" {
  make_shadow other.conf
  make_shadow acceptance.sh
  edit_base acceptance.sh '# changed'
  sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^other\.conf: *sbx-local/other\.conf   \[shadow\]$' <<<"$output"
  grep -Eq '^acceptance\.sh: *sbx-local/acceptance\.sh   \[shadow, stale\]$' <<<"$output"
  printf '# sbxctr shadows\n' >"$LOCAL/SHADOWS"
  sbx config show
  grep -Eq '^acceptance\.sh: *sbx-local/acceptance\.sh   \[override, untracked\]$' <<<"$output"
}

@test "CM-08 config show puts the base lines after the project line, before the table" {
  sbx config show
  [ "$status" -eq 0 ]
  local proj base sq blank
  # line numbers in stdout (bats drops empty lines from $lines)
  proj=$(grep -n '^project:' <<<"$output" | cut -d: -f1)
  base=$(grep -n '^base:' <<<"$output" | cut -d: -f1)
  sq=$(grep -n '^other\.conf:' <<<"$output" | cut -d: -f1)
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

@test "CM-07 RS-07 test passes SBX_WORKING_DIR, empty when the key is unset" {
  make_shadow acceptance.sh
  printf 'echo "wd=<${SBX_WORKING_DIR-unset}>"\n' >"$LOCAL/acceptance.sh"
  SBX_WORKING_DIR=/leftover sbx test
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "wd=<>"
  set_key agent working_dir /workspaces/demo
  sbx test
  output_has_line "wd=</workspaces/demo>"
}

# Runs the base acceptance.sh with working directory $1 with a fake podman:
# its agent runs file commands on the host, with /workspaces as $WS, and logs
# them in $TMP/agent.log. All network checks fail, so only lines count
run_acceptance() {
  cat >"$TMP/stubs/podman" <<STUB
#!/usr/bin/env bash
[ "\$1 \$2" = "exec demo.agent" ] || exit 0
shift 2
case \$1 in touch | rm | test | ls) ;; pwd) echo "$1"; exit ;; *) exit 0 ;; esac
echo "\$*" >>"$TMP/agent.log"
exec "\${@/#\/workspaces/$WS}"
STUB
  chmod +x "$TMP/stubs/podman"
  run env SBXI_NAME=demo SBXI_PROXY=demo.proxy SBX_WORKING_DIR="$1" \
    bash "$BASE/acceptance.sh"
}

@test "CM-07 O76 AT-L1 is skipped without a working_dir and checked with one" {
  run_acceptance ''
  output_has_line "SKIP AT-L1: [agent] working_dir is not set" || { echo "$output" >&2; return 1; }
  lacks_line_re '(PASS|FAIL) AT-L1'
  run_acceptance /workspaces/demo
  output_has_line "PASS AT-L1-dir" || { echo "$output" >&2; return 1; }
  output_has_line "PASS AT-L1-cwd"
  lacks_line_re 'SKIP AT-L1'
}

@test "CM-07 O91 AT-20 compares the file owner on the host and deletes the file through the agent" {
  local wd
  for wd in '' /workspaces/demo; do
    : >"$TMP/agent.log"
    run_acceptance "$wd"
    output_has_line "PASS AT-20" || { echo "$output" >&2; return 1; }
    lacks_line_re 'inspect .* on the host'
    grep -Eq "^touch (-- )?${wd:-/workspaces}/\.acceptance-" "$TMP/agent.log"
    grep -Eq "^rm (-f )?(-- )?${wd:-/workspaces}/\.acceptance-" "$TMP/agent.log"
    [ -z "$(find "$WS" -name '.acceptance-*')" ]
  done
}

@test "CM-10 doctor requires sha256sum and jq" {
  script_only 'jq and sha256sum'
  stub_tool git 'git version 2.53.0'
  local t
  for t in sha256sum jq; do
    (hide_command "$t"; run "$SCRIPT" doctor; echo "$status" >"$TMP/rc"; printf '%s\n' "$output" >"$TMP/out")
    [ "$(cat "$TMP/rc")" -eq 1 ] || { echo "$t: $(cat "$TMP/out")" >&2; return 1; }
    grep -Eq "^$t Missing( |\$)" "$TMP/out" || { echo "$t: $(cat "$TMP/out")" >&2; return 1; }
  done
}

@test "CM-10 OUT-10 doctor lists sha256sum and jq as OK" {
  script_only 'jq and sha256sum'
  stub_tool git 'git version 2.53.0'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local t
  for t in sha256sum jq; do
    grep -Eq "^$t OK( |\$)" <<<"$output" || { echo "$t: $output" >&2; return 1; }
  done
}

@test "CM-10 doctor warns about Git older than 2.48 without failing" {
  stub_tool git 'git version 2.47.3'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -Eq '^git Outdated 2\.47\.3 .*2\.48' <<<"$output" || { echo "$output" >&2; return 1; }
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
  update         update the base snapshot and the image lock, after a question
  shadow         copy a base file to sbx-local/ to edit it (--ack: accept)
  diff           3-way diff of a shadow, its ancestor, and the base file
  exec           run a command in a container (default: bash in agent)
  attach         open the terminal of an agent in a microVM
  keep           copy files of a container to a new folder in sbx-keep/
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
  test           run the acceptance tests

Config (see 'sbxctr help config'):
  config         show, generate, and validate config and policy files

Credentials (see 'sbxctr help cred'):
  cred           give the agent logins without their secrets

Other:
  completion     print or install shell completion for bash or zsh
  install        install sbxctr.sh, the sbxctr link, aliases, and completion
  help           show this text, or help for a group or command

Options:
  -h, --help     show this help
  -v, --version  show the version

Groups: config (alias cf), cred (alias credential), pm (alias podman)
Exit codes: 0 ok, 1 error, 2 usage
Run 'sbxctr help <group>' for the commands of a group.
EOF
  printf '%s\n' "$output" | assert_file_is "$TMP/want"
}

@test "V7-03 pm group help names local builds" {
  script_as_sbxctr
  run "$SBXCTR" help pm
  [ "$status" -eq 0 ]
  output_has_line "  build          build the local images"
  output_has_line "  proxy-restart  check squid.conf and restart the proxy"
  [[ $output == *"  --build "* && $output != *--unsafe* ]]
}

@test "V7-04 V7-09 config group help has no policy command" {
  script_as_sbxctr
  run "$SBXCTR" help config
  [ "$status" -eq 0 ]
  output_has_line "Manage the TOML config files and the local files of the project."
  output_has_line "  validate  check the config, base, shadows, and mounts"
  output_has_line "  mounts    merge the folders of mnt-home/ into mounts of sbxctr.toml"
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
init^init [--here|--dir <p>] [--name <n>] [--repo <url>] [options]^Create a project folder with the base snapshot and the repo.
update^update [--base] [--images] [--dry-run] [--yes]^Show new versions of the base snapshot and the images, then ask and apply.
shadow^shadow [--ack] <file>^Copy a base file to sbx-local/ to edit it, or accept a changed base.
diff^diff <file>^Show a 3-way merge of the shadow, its ancestor, and the base file.
config validate^config validate [--user|--project]^Check the config files; in a project also base, shadows, and mounts.
config mounts^config mounts [--update|--force] [--diff]^Merge the folders of mnt-home/ into mounts of sbxctr.toml.
pm build^pm build [--pull]^Build the local images.
pm up^pm up [--build] [--allow-proxy-restart] [--allow-proxy-pull]^Start the sandbox.
pm proxy-restart^pm proxy-restart^Check squid.conf with squid and restart the proxy.
EOF
}

@test "V7-07 option lines of init, shadow, and pm up" {
  script_as_sbxctr
  run "$SBXCTR" help init
  output_has_line "$(opt_line '--base-repo <repo>' 'base repo: <owner>/<name>, Git URL, or path')"
  # v<VERSION> of V7-07 read as the version of this script, or literally
  output_has_line "$(opt_line '--base-ref <ref>' 'base branch, tag, or commit (default v8)')" ||
    output_has_line "$(opt_line '--base-ref <ref>' 'base branch, tag, or commit (default v<VERSION>)')"
  output_has_line "$(opt_line '--repo <url>' 'repo to clone into mnt-workspaces/<repo>')"
  [[ $output != *--sandbox-url* && $output != *--base-source* ]]
  run "$SBXCTR" help shadow
  output_has_line "$(opt_line --ack 'accept the current base file as the new ancestor')"
  run "$SBXCTR" help pm up
  output_has_line "$(opt_line --build 'build the images first')"
}

@test "V7-08 help topics add shadow and diff; config policy is gone" {
  local t
  for t in shadow diff; do
    run "$SCRIPT" help "$t"
    [ "$status" -eq 0 ] || { echo "$t: $output" >&2; return 1; }
  done
  run --separate-stderr "$SCRIPT" help config policy
  [ "$status" -eq 2 ]
  [[ $stderr == "sbxctr.sh: error: help: unknown topic "* ]]
}

@test "V7-09 config policy is an unknown command" {
  sbx config policy
  assert_usage_error "config: unknown command 'policy'" config
}

@test "V7-01 images is an unknown command and an unknown help topic" {
  local c
  for c in images "images lock" "images update" "images -h"; do
    # shellcheck disable=SC2086
    sbx $c
    assert_usage_error "unknown command 'images'" "" || return 1
  done
  sbx help images
  assert_usage_error "help: unknown topic 'images'" ""
}

@test "V7-19 shadow and diff need exactly one operand" {
  local c
  for c in shadow diff; do
    sbx "$c"
    assert_usage_error "$c: file required" "$c" || return 1
    sbx "$c" other.conf acceptance.sh
    assert_usage_error "$c: unexpected argument 'acceptance.sh'" "$c" || return 1
  done
}

@test "V7-15 completion: word 1 offers shadow and diff, but not images" {
  gen_completion
  local got
  got=$(bash_complete sbxctr '')
  [[ " $got" == *" shadow "* && " $got" == *" diff "* && " $got" != *" images "* ]] ||
    { echo "$got" >&2; return 1; }
}

@test "V7-15 OUT-04 completion: shadow offers --ack, --help, --console, and the base file names" {
  gen_completion
  # shellcheck disable=SC2086
  [ "$(bash_complete sbxctr shadow '')" = "$(words --ack --help --console $BASE_FILES)" ]
  [ "$(bash_complete sbxctr shadow --console '')" = "$(words auto tty plain)" ]
}

@test "V7-15 completion: diff offers --help and the shadowed file names" {
  make_shadow other.conf
  gen_completion
  [ "$(bash_complete sbxctr diff '')" = "$(words --help other.conf)" ]
}

@test "V7-15 completion: up offers --build; init offers --base-repo and --base-ref" {
  gen_completion
  [ "$(bash_complete sbxctr up '')" = "$(words --build --allow-proxy-restart --allow-proxy-pull --console --help)" ]
  [ "$(bash_complete sbxctr pm up '')" = "$(words --build --allow-proxy-restart --allow-proxy-pull --console --help)" ]
  local got
  got=$(bash_complete sbxctr init '')
  [[ " $got" == *" --base-repo "* && " $got" == *" --base-ref "* &&
    " $got" != *" --base-source "* && " $got" != *" --sandbox-url "* ]] ||
    { echo "$got" >&2; return 1; }
}

@test "V7-21 completion: build and pm build offer --pull" {
  gen_completion
  local got
  got=$(bash_complete sbxctr build '')
  [[ " $got" == *" --pull "* ]] || { echo "$got" >&2; return 1; }
  got=$(bash_complete sbxctr pm build '')
  [[ " $got" == *" --pull "* ]] || { echo "$got" >&2; return 1; }
}

@test "V7-15 completion: config verbs have no policy" {
  gen_completion
  [ "$(bash_complete sbxctr config '')" = "$(words show path gen keys validate mounts ca --help)" ]
}

@test "V7-18 -v prints the repository version, and the binary its commit" {
  repo_version
  sbx -v
  [ "$status" -eq 0 ]
  [ -n "$REPO_VERSION" ]
  if is_script; then
    [ "$output" = "sbxctr.sh version $REPO_VERSION" ]
  else
    [[ $output =~ ^"sbxctr.sh version $REPO_VERSION"(, build [0-9a-f]{10,})?$ ]]
  fi
}

@test "AD-94 the default base_ref of a semantic version is the version without a v" {
  ! is_script || skip "only the binary: the Bash script has whole numbers"
  set_version 10.0.0
  sbx config keys
  [ "$status" -eq 0 ]
  [[ $output == *$'base_ref\n'*$'  default:   10.0.0\n'* ]]
  sbx init --help
  [[ $output == *"(default 10.0.0)"* ]]
}

# --- keys and sections (S13, V7-21) ---

@test "S13 V7-21 config keys prints the section of each key" {
  sbx config keys
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local want
  for want in \
    $'base_repo\n  env:       SBXCTR_BASE_REPO\n  files:     user, project\n  section:   project\n  default:   bugrasan/sandbox-container\n  Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path' \
    $'base_ref\n  env:       SBXCTR_BASE_REF\n  files:     user, project\n  section:   project\n' \
    $'stale_shadow\n  env:       SBXCTR_STALE_SHADOW\n  files:     user, project\n  section:   project\n  default:   refuse\n  up with a stale shadow: refuse or warn' \
    $'relative_worktrees\n  env:       SBXCTR_RELATIVE_WORKTREES\n  files:     user, project\n  section:   project\n  default:   on\n' \
    $'hints\n  env:       SBXCTR_HINTS\n  files:     user\n  section:   user\n  default:   on\n  print a hint line after each error and warning: on or off' \
    $'working_dir\n  env:       SBXCTR_AGENT_WORKING_DIR\n  files:     project\n  section:   agent\n  default:   ""\n' \
    $'proxy_timeout\n  env:       SBXCTR_PROXY_TIMEOUT\n  files:     user, project\n  section:   proxy\n'; do
    [[ $output == *"$want"* ]] || { echo "missing block: ${want%%$'\n'*}" >&2; return 1; }
  done
  [[ $output != *$'\n  sections:'* ]]
  local k
  for k in primary images base_source broker sandbox_url; do
    ! grep -qx "$k" <<<"$output" || { echo "old key listed: $k" >&2; return 1; }
  done
}

@test "S13 V7-21 config show names each key <section>.<key>" {
  sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local k
  for k in user.code_dir project.base_repo project.base_ref project.stale_shadow \
    agent.working_dir agent.git_author proxy.proxy_timeout; do
    grep -Eq "^$(re_escape "$k")( |$)" <<<"$output" || { echo "no row $k: $output" >&2; return 1; }
  done
  ! grep -Eq '^(primary|images|base_source)( |$)' <<<"$output"
}

@test "S13 removed keys are unknown keys: warning, skipped" {
  local k
  for k in primary images base_source sandbox_url; do
    write_proj '[project]' "$k = \"x\""
    sbx config show
    [ "$status" -eq 0 ] || { echo "$k: $stderr" >&2; return 1; }
    [[ $stderr == *"$PROJFILE:2: unknown key '$k'"* ]] || { echo "$k: $stderr" >&2; return 1; }
  done
}

@test "S13.1 a key in a section it does not belong to warns and is skipped" {
  write_proj '[agent]' 'stale_shadow = "warn"' '[project]' 'working_dir = "/workspaces/x"'
  sbx config show
  [ "$status" -eq 0 ]
  warned "$PROJFILE:2: 'stale_shadow' is not a key of [agent]" 'move it to [project]'
  warned "$PROJFILE:4: 'working_dir' is not a key of [project]" 'move it to [agent]'
}

@test "S13.1 [user] in the project file warns once and its keys are skipped" {
  write_proj '[user]' 'code_dir = "/x"' 'hints = "off"'
  sbx config show
  [ "$status" -eq 0 ]
  local err=$stderr
  run grep -c "user file only" <<<"$err"
  [ "$output" = 1 ]
  [[ $err == *"$PROJFILE:1: [user] is allowed in the user file only"$'\n'"hint: move it to $CONF"* ]] || { echo "$err" >&2; return 1; }
}

@test "S13.1 the v6 sections are unknown and share one warning (HN-08)" {
  write_conf '[general]' 'code_dir = "/x"' 'runtime = "podman"' '[container]' \
    '[container.agent]' 'git_author = "app"' '[container.proxy]' '[container.broker]'
  sbx config show
  [ "$status" -eq 0 ]
  local sec err=$stderr
  # the others are part of [container]
  for sec in general container; do
    run grep -c "\[$sec\]" <<<"$err"
    [ "$output" = 1 ] || { echo "[$sec]: $err" >&2; return 1; }
  done
  [ "$(grep -c ' warning: ' <<<"$err")" -eq 1 ]
  [[ $err != *"unknown key"* ]]
}

@test "S13.4 the project file beats the user file within the key's section" {
  write_conf '[project]' 'stale_shadow = "warn"' 'runtime = "docker"'
  write_proj '[project]' 'stale_shadow = "refuse"'
  sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^project\.stale_shadow +refuse +project$' <<<"$output"
  grep -Eq '^project\.runtime +docker +user$' <<<"$output"
}

@test "S13.3 env names of multi-section keys carry the section" {
  mkdir -p "$TMP/b/agent"
  printf 'FROM x\n' >"$TMP/b/agent/Dockerfile"
  STUB_NO_IMAGE='*' SBXCTR_AGENT_BUILD=$TMP/b/agent SBXCTR_PROXY_PULL_POLICY=always sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -q "^podman build --tag localhost/sbx-agent:.* $TMP/b/agent\$" "$STUB_LOG"
  grep -q '^podman pull -- .*sbx-proxy' "$STUB_LOG"
}

@test "S13.3 SBXCTR_BUILD without a section is not read" {
  mkdir -p "$TMP/b/agent"
  printf 'FROM x\n' >"$TMP/b/agent/Dockerfile"
  STUB_NO_IMAGE='*' SBXCTR_BUILD=$TMP/b/agent sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  log_lacks 'podman build'
}

@test "S13.5 V7-21 the project template has [project], [agent], [proxy], and [proxy.credentials]" {
  sbx config gen --project --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(grep -E '^\[' <<<"$output" | tr '\n' ' ')" = "[project] [agent] [proxy] [proxy.credentials] " ]
  sed -n '/^\[project\]$/,/^\[agent\]$/p' <<<"$output" >"$TMP/project"
  sed -n '/^\[agent\]$/,/^\[proxy\]$/p' <<<"$output" >"$TMP/agent"
  sed -n '/^\[proxy\]$/,$p' <<<"$output" >"$TMP/proxy"
  local l
  for l in '#base_repo = "bugrasan/sandbox-container"' '#base_ref = "v8"' \
    '#stale_shadow = "refuse"' '#relative_worktrees = "on"' '#runtime = "podman"' \
    '#down_now_timeout = "3"'; do
    file_has_line "$TMP/project" "$l" || { echo "[project] lacks: $l" >&2; return 1; }
  done
  for l in '#working_dir = "/workspaces/<repo>"' '#git_author = "none"' '#base_image = ""' \
    '#build = ""' '#pull_policy = "missing"'; do
    file_has_line "$TMP/agent" "$l" || { echo "[agent] lacks: $l" >&2; return 1; }
  done
  file_has_line "$TMP/proxy" '#proxy_timeout = "60"'
  file_has_line "$TMP/proxy" '#pull_policy = "missing"'
  [[ $output != *code_dir* && $output != *hints* && $output != *primary* ]]
}

@test "S13.5 V7-21 the user template starts with the [user] body of S13.5" {
  sbx config gen --user --dry-run
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  sed -n '/^\[user\]$/,/^$/p' <<<"$output" >"$TMP/user"
  cat >"$TMP/want" <<'EOF2'
[user]
# folder that holds the project folders
#code_dir = "~/code"
# folder that 'install' copies sbxctr.sh to
#install_dir = "~/.local/bin"
# extra command names for install and completion, comma-separated
#aliases = ""
# print a hint line after each error and warning: on or off
#hints = "on"

EOF2
  assert_file_is "$TMP/user" <"$TMP/want"
  [ "$(grep -E '^\[' <<<"$output" | tr '\n' ' ')" = "[user] [project] [agent] [proxy] [proxy.credentials] " ]
  sed -n '/^\[agent\]$/,/^\[proxy\]$/p' <<<"$output" >"$TMP/agent"
  file_lacks "$TMP/agent" working_dir
  sed -n '/^\[project\]$/,/^\[agent\]$/p' <<<"$output" >"$TMP/project"
  file_has_line "$TMP/project" '#base_repo = "bugrasan/sandbox-container"'
  [[ $output != *sandbox_url* ]]
}

# --- hint lines (HN) ---

@test "HN-01 HN-03 an error that exits 1 is followed by its hint line" {
  sbx shadow nope.conf
  assert_error_hint "'nope.conf' is not a base file" "see 'ls $DEMO/sbx-base'"
}

@test "HN-01 ER-01 the hint of a usage error is its help topic" {
  sbx shadow
  assert_usage_error "shadow: file required" shadow
}

@test "HN-01 a warning is followed by its hint line" {
  make_shadow other.conf
  change_base other.conf '# changed'
  set_key project stale_shadow warn
  sbx up
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  warned 'stale shadow: other.conf' "run '$RUN_HINT diff other.conf'"
  # the general hint of HN-04 is never the hint of a warning
  [[ $stderr != *'to check the project'* ]]
}

@test "HN-01 CM-09 config validate problem lines get their hints on stdout" {
  set_mounts .gone .dup .dup
  mkdir -p "$DEMO/mnt-home/.dup"
  set_key project stale_shadow maybe
  set_key project relative_worktrees no
  set_key agent working_dir /workspaces/nowhere
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_error "source missing: mnt-home/.gone" "create it, or remove the entry"
  output_has_error "duplicate source '.dup'" "remove one of them"
  output_has_error_start "mnt-workspaces/nowhere missing" "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  output_has_error "stale_shadow 'maybe' is invalid" 'use refuse or warn'
  output_has_error "[project] relative_worktrees is 'no'" 'use "on" or "off"'
  lacks_line_re '^sbxctr\.sh: error: ' "$stderr"
  no_hint
}

@test "HN-01 O99 up prints the fix of each mount problem as its hint" {
  set_mounts .gone link .dup .dup .dup/sub
  mkdir -p "$DEMO/mnt-home/.dup/sub"
  ln -s "$TMP" "$DEMO/mnt-home/link"
  sbx up
  [ "$status" -eq 1 ]
  hint_after "source missing: mnt-home/.gone" 'create it, or remove the entry'
  hint_after "source mnt-home/link is a symlink" 'use the real file or folder'
  # HN-07: errors in a row with the same hint share it
  next_hint "sbxctr.sh: error: duplicate source '.dup'" 'remove one of them' "$stderr"
  next_hint "sbxctr.sh: error: nested sources '.dup' and '.dup/sub'" 'remove one of them' "$stderr"
  [ "$(grep -c '^hint: remove one of them$' <<<"$stderr")" -eq 1 ]
  # every error has its own step, so there is no default hint
  [[ $stderr != *"to check the project"* ]]
  no_change
}

@test "HN-01 a mount problem that states its rule has a hint of its own in up" {
  set_mounts ../x:/home/vscode/x
  sbx up
  assert_error_hint "invalid source '../x': must be relative, without '.' or '..' components or '\\'" \
    'correct the source path of this entry'
}

@test "HN-02 [user] hints = off drops only the hint lines" {
  write_conf '[user]' 'hints = "off"'
  sbx shadow nope.conf
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: 'nope.conf' is not a base file" ]
}

@test "HN-02 S13.3 env SBXCTR_HINTS=off drops the hint lines and beats the user file" {
  write_conf '[user]' 'hints = "on"'
  SBXCTR_HINTS=off run --separate-stderr "$SCRIPT" shadow nope.conf
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: 'nope.conf' is not a base file" ]
}

@test "HN-02 an invalid hints value warns once and counts as on" {
  write_conf '[user]' 'hints = "maybe"'
  sbx shadow nope.conf
  [ "$status" -eq 1 ]
  [ "$(grep -c "warning: hints 'maybe' is invalid; using on" <<<"$stderr")" -eq 1 ] ||
    { echo "$stderr" >&2; return 1; }
  hint_after "'nope.conf' is not a base file" "see 'ls $DEMO/sbx-base'"
}

@test "HN-02 S13 hints in the project file is skipped with a warning" {
  write_proj '[project]' 'hints = "off"'
  sbx shadow nope.conf
  [ "$status" -eq 1 ]
  warned "$PROJFILE:2: 'hints' is a user setting" "put it in $CONF"
  hint_after "'nope.conf' is not a base file" "see 'ls $DEMO/sbx-base'"
}

@test "HN-02 a user file with a warning and no hints key does not recurse" {
  write_conf '[nope]' 'x = "1"'
  sbx config show
  [ "$status" -eq 0 ] || { echo "$status $stderr" >&2; return 1; }
  warned "$CONF:1: unknown section [nope]; skipping its keys" \
    "move the keys you need to a section listed by '$RUN_HINT config keys', then remove the unknown section"
  [ "$(wc -l <<<"$stderr")" -eq 2 ]
  # the quiet read of the hint switch prints none of the file's warnings
  sbx shadow
  [ "$status" -eq 2 ]
  SBXCTR_CONSOLE=loud run --separate-stderr "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  [[ $stderr != *nope* ]]
}

@test "HN-02 a warning and an invalid hints value in one file: each warns once, with a hint" {
  write_conf '[nope]' '[user]' 'hints = "maybe"'
  sbx config show
  [ "$status" -eq 0 ] || { echo "$status $stderr" >&2; return 1; }
  [ "$stderr" = "sbxctr.sh: warning: hints 'maybe' is invalid; using on
hint: set hints in [user] of $CONF, or SBXCTR_HINTS, to on or off
sbxctr.sh: warning: $CONF:1: unknown section [nope]; skipping its keys
hint: move the keys you need to a section listed by '$RUN_HINT config keys', then remove the unknown section" ] ||
    { echo "$stderr" >&2; return 1; }
  # config validate shows it as a warning line; it is no error
  write_conf '[user]' 'hints = "maybe"'
  sbx config validate --user
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  output_has_status "settings Warning hints 'maybe' is invalid; using on" \
    "set hints in [user] of $CONF, or SBXCTR_HINTS, to on or off"
}

@test "HN-02 hints = off holds for the warnings of the same file, also above the key" {
  write_conf '[nope]' '[proxy]' 'proxy_timeout = 1.5' '[user]' 'hints = "off"'
  sbx config show
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr.sh: warning: $CONF:1: unknown section [nope]; skipping its keys
sbxctr.sh: warning: $CONF:3: value must be text, a whole number, true, or false" ] || { echo "$stderr" >&2; return 1; }
}

@test "HN-08 several unknown sections and keys of a file are one warning each" {
  write_proj '[one]' 'a = "1"' '[two] # old' '[project]' 'x = "1"' 'runtime = 1.5' 'y = "1"'
  local secs="unknown sections [one] (line 1), [two] (line 3); skipping their keys"
  local keys="unknown keys 'x' (line 5), 'y' (line 7)"
  local secfix="move the keys you need to a section listed by '$RUN_HINT config keys', then remove the unknown sections"
  local keyfix="see '$RUN_HINT config keys' for the valid keys, or remove the unknown keys"
  sbx config show
  warned "$PROJFILE: $secs" "$secfix"
  warned "$PROJFILE: $keys" "$keyfix"
  warned "$PROJFILE:6: value must be text, a whole number, true, or false" 'put the value in double quotes'
  [ "$(grep -c ' warning: ' <<<"$stderr")" -eq 3 ]
  sbx config validate
  [ "$status" -eq 1 ]
  output_has_status "$PROJFILE Error $secs" "$secfix"
  output_has_status "$PROJFILE Error $keys" "$keyfix"
}

@test "HN-07 collected messages in a row share an equal hint, others keep their own" {
  write_proj '[project]' 'runtime = 1.5' 'base_ref = 2.5' '[agent]' 'code_dir = "x"' \
    'working_dir = [1]'
  sbx config show
  [ "$stderr" = "sbxctr.sh: warning: $PROJFILE:2: value must be text, a whole number, true, or false
sbxctr.sh: warning: $PROJFILE:3: value must be text, a whole number, true, or false
hint: put the value in double quotes
sbxctr.sh: warning: $PROJFILE:6: 'code_dir' is a user setting
hint: put it in $CONF
sbxctr.sh: warning: $PROJFILE:7: value must not be a list
hint: write one value in double quotes" ] || { echo "$stderr" >&2; return 1; }
  sbx config validate
  [ "$(head -n 8 <<<"$output" | tail -n 7)" = "$PROJFILE:2 Error value must be text, a whole number, true, or false
$PROJFILE:3 Error value must be text, a whole number, true, or false
hint: put the value in double quotes
$PROJFILE:6 Error 'code_dir' is a user setting
hint: put it in $CONF
$PROJFILE:7 Error value must not be a list
hint: write one value in double quotes" ] || { echo "$output" >&2; return 1; }
}

@test "HN-02 OUT-08 config validate and doctor: hints off drops the hint lines and nothing else" {
  write_conf '[nope]' '[user]' 'bogus = "1"'
  set_mounts .gone .dup .dup
  set_key project stale_shadow maybe
  # doctor needs a finding, too
  fake_git_version 2.43.0
  local c form on rc
  for c in 'config validate' doctor; do
    for form in plain tty; do
      # shellcheck disable=SC2086
      run "$SCRIPT" $c --console "$form"
      on=$output rc=$status
      # shellcheck disable=SC2086
      SBXCTR_HINTS=off run "$SCRIPT" $c --console "$form"
      [ "$status" -eq "$rc" ]
      [[ $output != *hint:* ]]
      if [ "$form" = plain ]; then
        [[ $on == *$'\nhint: '* ]]
        [ "$(grep -v '^hint: ' <<<"$on")" = "$output" ] ||
          { diff <(echo "$on") <(echo "$output") >&2; return 1; }
      else
        # every line without hints is there, in this order; the rest are hints
        [ "$(diff <(echo "$on") <(echo "$output") | grep -c '^>')" -eq 0 ] ||
          { diff <(echo "$on") <(echo "$output") >&2; return 1; }
      fi
    done
  done
}

# Prints the calls of stdin that have fewer words than their function needs
CALL_WORDS=$(cat <<'EOF3'
import re, shlex, sys
need = {'warn': 2, 'check_warn': 3, 'st_line': 5, 'override_failed': 2,
        'mount_problem': 2, 'conf_warn': 3}
for line in sys.stdin:
    call = line.strip(' ;|{(\n')
    # a command substitution counts as one plain word
    while re.search(r'\$\([^()]*\)', call):
        call = re.sub(r'\$\([^()]*\)', 'X', call)
    lex = shlex.shlex(call, posix=True, punctuation_chars=';|&(){}')
    lex.whitespace_split, lex.commenters = True, ''
    name, n = lex.get_token(), 0
    if name not in need:
        continue
    while (word := lex.get_token()) is not None and word[:1] not in (';', '|', '&', '}', ')'):
        n += 1
    if n < need[name]:
        print(n, line.strip())
EOF3
)

@test "HN-01 OUT-08 static: every warning and every ! or ✘ line passes a hint" {
  script_only 'its text'
  # joins continued lines, then looks at the words of each call; the failed
  # steps of init print their hint themselves, on stderr
  local calls bad
  calls=$(sed -E '/^(init_fail|init_stop)\(\) \{/,/^\}/d; /^ *#/d' "$SCRIPT" |
    sed -e ':a' -e '/\\$/N; s/\\\n */ /; ta' |
    grep -vE '(^| )warn( \| err)?( \]|\))' |
    grep -oE '(^|[ ;|{(])(warn|check_warn|st_line (warn|err)|override_failed|mount_problem|conf_warn) .*')
  [ "$(wc -l <<<"$calls")" -gt 70 ]
  bad=$(python3 -c "$CALL_WORDS" <<<"$calls")
  [ -z "$bad" ] || { echo "$bad" >&2; return 1; }
}

@test "OUT-12 update --dry-run at 80 columns shows the changed file names in full, also next to a stale shadow" {
  command -v script >/dev/null || skip "script not installed"
  local cmd f files=(a-new-file.yaml another-file.conf)
  make_shadow other.conf
  make_shadow acceptance.sh
  base_change main "printf '# v9\n' >>sbx-base/acceptance.sh"
  for f in "${files[@]}"; do base_change main "printf '# v9\n' >>sbx-base/$f"; done
  release_v9_base
  set_key project base_ref v9
  printf -v cmd 'cd %q && NO_COLOR=1 %q update --dry-run' "$DEMO" "$SCRIPT"
  run run_in_cols 80 "$cmd"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  max_columns 80
  for f in "${files[@]}"; do
    tty_lines | grep -Eq "^ ! DRY-RUN MODE - ${f//./\\.} +Changed( |\$)" || { echo "$output" >&2; return 1; }
  done
  tty_lines | grep -Eq '^ ! DRY-RUN MODE - other\.conf +Stale ' || { echo "$output" >&2; return 1; }
  tty_lines | grep -Eq "^ +'$RUN_HINT diff acceptance\.sh'\$" || { echo "$output" >&2; return 1; }
  [[ $output != *"--console plain"* ]]
}

@test "OUT-08 a hint wraps under the details column, and its quoted command stays whole" {
  command -v script >/dev/null || skip "script not installed"
  cp "$BASE/acceptance.sh" "$LOCAL/acceptance.sh"
  local line col cmd n=0
  printf -v cmd 'cd %q && NO_COLOR=1 %q config validate' "$DEMO" "$SCRIPT"
  run run_in_cols 80 "$cmd"
  [ "$status" -eq 1 ]
  tty_lines | grep -A9 'acceptance.sh overrides' >"$TMP/rows" || { echo "$output" >&2; return 1; }
  # the hint and its later lines start where the details start
  line=$(head -n 1 "$TMP/rows")
  [[ $line =~ ^(.*\ Error\ +) ]]
  col=${#BASH_REMATCH[1]}
  sed -n '/hint: /,$p' "$TMP/rows" | sed -E '/^ ?[^ ]/,$d' >"$TMP/hint"
  while IFS= read -r line; do
    [[ $line =~ ^\ * ]]
    [ "${#BASH_REMATCH[0]}" -eq "$col" ] || { cat "$TMP/rows" >&2; return 1; }
    n=$((n + 1))
  done <"$TMP/hint"
  [ "$n" -ge 2 ] || { cat "$TMP/rows" >&2; return 1; }
  grep -Fq "'$RUN_HINT shadow acceptance.sh'" "$TMP/hint" || { cat "$TMP/hint" >&2; return 1; }
}

@test "OUT-08 a quoted command that is wider than the details column is not broken" {
  command -v script >/dev/null || skip "script not installed"
  set_key project git_author host
  local cmd
  set_key agent git_author host
  printf -v cmd 'cd %q && %q config validate' "$DEMO" "$SCRIPT"
  run run_in_cols 80 "$cmd"
  tty_lines | grep -Fq "'git config --global user.email \"<email>\"'" || { echo "$output" >&2; return 1; }
  # and the hint moves left, so that the terminal does not break it either
  max_columns 80
}

@test "HN-06 OUT-08 the hint of a status line is cyan on a terminal" {
  command -v script >/dev/null || skip "script not installed"
  make_shadow other.conf
  change_base other.conf '# changed'
  local cmd
  printf -v cmd 'cd %q && env -u NO_COLOR %q config validate' "$DEMO" "$SCRIPT"
  run run_in_tty "$cmd"
  [[ $output =~ $'\e[36m'\ +"hint: run '$RUN_HINT diff other.conf'"$'\e[0m' ]] || { echo "$output" | od -c | head -40 >&2; return 1; }
}

@test "HN-06 hint: is cyan on a terminal without NO_COLOR, plain when captured" {
  command -v script >/dev/null || skip "script not installed"
  sbx shadow nope.conf
  [[ $stderr != *$'\e'* ]]
  local cmd
  printf -v cmd 'cd %q && env -u NO_COLOR %q shadow nope.conf' "$DEMO" "$SCRIPT"
  run run_in_tty "$cmd"
  [ "$status" -eq 1 ]
  [[ $output == *$'\e[36mhint:'* ]] || { echo "$output" | od -c | head >&2; return 1; }
  printf -v cmd 'cd %q && NO_COLOR=1 %q shadow nope.conf' "$DEMO" "$SCRIPT"
  run run_in_tty "$cmd"
  [[ $output != *$'\e['* ]]
}

# Fails unless the terminal output $output has line $1 in the SGR color $2
tty_colored() {
  tty_lines | grep -Fxq -- $'\e['"$2m$1"$'\e[0m' || {
    printf 'no line in color %s: %s\n%q\n' "$2" "$1" "$output" >&2
    return 1
  }
}

@test "OUT-04 HN-06 every error line is red and its hint cyan on a terminal" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  # a runtime error, a usage error, and errors that are collected first
  run run_in_tty "'$SCRIPT' shadow nope.conf"
  [ "$status" -eq 1 ]
  tty_colored "sbxctr.sh: error: 'nope.conf' is not a base file" 31
  run run_in_tty "'$SCRIPT' shadow --bogus"
  [ "$status" -eq 2 ]
  tty_colored "sbxctr.sh: error: shadow: unknown option '--bogus'" 31
  tty_colored "hint: see 'sbxctr.sh help shadow'" 36
  set_mounts .gone
  run run_in_tty "'$SCRIPT' up"
  [ "$status" -eq 1 ]
  tty_colored "sbxctr.sh: error: source missing: mnt-home/.gone" 31
  tty_colored 'hint: create it, or remove the entry' 36
}

@test "OUT-04 error lines have no color with NO_COLOR, in the plain form, and in a pipe" {
  command -v script >/dev/null || skip "script not installed"
  set_mounts .gone
  local a
  for a in 'shadow nope.conf' 'shadow --bogus' up; do
    run run_in_tty "NO_COLOR= '$SCRIPT' $a"
    [ "$status" -ne 0 ]
    [[ $output == *'sbxctr.sh: error: '* ]]
    no_escape "$output" || { echo "NO_COLOR: $a" >&2; return 1; }
    run run_in_tty "env -u NO_COLOR SBXCTR_CONSOLE=plain '$SCRIPT' $a"
    [[ $output == *'sbxctr.sh: error: '* ]]
    no_escape "$output" || { echo "plain: $a" >&2; return 1; }
    # shellcheck disable=SC2086 # words of a command
    run --separate-stderr env -u NO_COLOR "$SCRIPT" $a
    [[ $stderr == *'sbxctr.sh: error: '* ]]
    no_escape "$stderr" || { echo "pipe: $a" >&2; return 1; }
  done
}

@test "OUT-04 a long error line is red as a whole, also when it wraps" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  cd "$TMP"
  run run_in_cols 80 "'$SCRIPT' shadow x"
  [ "$status" -eq 1 ]
  # one code before the text and one after it, on another line
  [[ $(tty_lines) =~ $'\e[31m'"sbxctr.sh: error: no project root found: "[^$'\e']*$'\n'[^$'\e']*'or above'$'\e[0m' ]] ||
    { printf '%q\n' "$output" >&2; return 1; }
}

@test "ER-01 HN-02 hints = off leaves only the line of a usage error" {
  local a
  write_conf '[user]' 'hints = "off"'
  for a in bogus 'shadow' 'up --max-runtime 0h' build 'completion fish' 'help bogus'; do
    # shellcheck disable=SC2086 # words of a command
    sbx $a
    [ "$status" -eq 2 ] || { echo "$a: $status" >&2; return 1; }
    [[ $(wc -l <<<"$stderr") -eq 1 && $stderr == 'sbxctr.sh: error: '* ]] ||
      { echo "$a: $stderr" >&2; return 1; }
  done
  write_conf '[user]' 'hints = "on"'
  SBXCTR_HINTS=off run --separate-stderr "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: error: unknown command 'bogus'" ]
}

@test "ER-01 HN-02 an invalid hints value warns before the usage error, never below it" {
  local warning="sbxctr.sh: warning: hints 'maybe' is invalid; using on
hint: set hints in [user] of $CONF, or SBXCTR_HINTS, to on or off"
  write_conf '[user]' 'hints = "maybe"'
  sbx bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "$warning
sbxctr.sh: error: unknown command 'bogus'
hint: see 'sbxctr.sh help'" ] || { echo "$stderr" >&2; return 1; }
  sbx build
  [ "$status" -eq 2 ]
  [ "$stderr" = "$warning
sbxctr.sh: error: build: nothing to build; the images are published ones
hint: run 'sbxctr.sh update' to get newer images, or set build in [agent] or [proxy] of sbxctr.toml" ] ||
    { echo "$stderr" >&2; return 1; }
}

@test "ER-01 HN-03 a usage error never splits what the user typed into a hint" {
  run --separate-stderr "$SCRIPT" 'foo; use bar'
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: error: unknown command 'foo; use bar'
hint: see 'sbxctr.sh help'" ] || { echo "$stderr" >&2; return 1; }
}

@test "ER-01 a usage error without HOME keeps its text and exit code" {
  run --separate-stderr env -u HOME -u XDG_CONFIG_HOME "$SCRIPT" shadow --bogus
  assert_usage_error "shadow: unknown option '--bogus'" shadow
  # the user file is read for its key hints; its other keys may need HOME
  write_conf '[user]' 'code_dir = "~/code"' 'install_dir = "~"' '[broker]' \
    'gh_apps_key_file = "key.age"'
  run --separate-stderr env -u HOME "$SCRIPT" shadow --bogus
  assert_usage_error "shadow: unknown option '--bogus'" shadow
  write_conf '[user]' 'code_dir = "~/code"' 'hints = "off"'
  run --separate-stderr env -u HOME "$SCRIPT" shadow --bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: error: shadow: unknown option '--bogus'" ]
}

@test "HN-02 without HOME and XDG_CONFIG_HOME no user file is read or named" {
  run --separate-stderr env -u HOME -u XDG_CONFIG_HOME SBXCTR_HINTS=zz "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr.sh: warning: hints 'zz' is invalid; using on
hint: set SBXCTR_HINTS to on or off
sbxctr.sh: error: unknown command 'bogus'
hint: see 'sbxctr.sh help'" ] || { echo "$stderr" >&2; return 1; }
}

