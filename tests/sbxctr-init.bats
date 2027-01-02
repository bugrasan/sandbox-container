#!/usr/bin/env bats
# Tests of sbxctr.sh init, init --here, and the TOML config files that init
# reads; rule IDs come from docs/spec-cli.md (V7-14, which replaces IN-01 to
# IN-12, and OP, ER, H), docs/spec-toml-config.md (S1, S4, S13), and
# docs/spec-layout-v2.md (HN). The layout itself is in
# tests/sbxctr-layout.bats; clones local bare repos and fetches from the
# local base repo of the fixture, no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  init_fixture
  HERE=$TMP/here/proj
  mkdir -p "$HERE"
}

teardown() {
  cleanup_held
  teardown_fixture
}

# Runs `sbxctr.sh init --here <args>` in $HERE with stdin from /dev/null;
# $output is stdout only, $stderr is stderr
run_here() {
  cd "$HERE" || return 1
  run --separate-stderr "$SCRIPT" init --here "$@" </dev/null
}

# Like run_here, with stdin $1 (one answer per line)
run_here_input() {
  local input=$1
  shift
  cd "$HERE" || return 1
  run --separate-stderr bash -c 'printf "%s\n" "$1" | "$2" init --here "${@:3}"' _ "$input" "$SCRIPT" "$@"
}

# The rule of WS-07 in the invalid name errors
NAME_RULE="use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31"
HERE_RULE='use another folder; init never overwrites a project'

# Option help line as H-08 lays it out: description starts in column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
}

# --- init: success ---

@test "V7-14 S9 --name writes the project file, clones the repo, and fetches the base" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -f "$PROJ/sbxctr.toml" ]
  [ ! -e "$PROJ/.sbxctr" ]
  [ ! -e "$PROJ/sbxctr.conf" ]
  file_has_line "$PROJ/sbxctr.toml" '[project]'
  file_has_line "$PROJ/sbxctr.toml" '# container runtime for top-level commands: podman or docker'
  file_has_line "$PROJ/sbxctr.toml" '#runtime = "podman"'
  file_has_line "$PROJ/sbxctr.toml" 'working_dir = "/workspaces/project"'
  [ "$(git -C "$PROJ/mnt-workspaces/project" log --format=%s)" = init ]
  [ -f "$PROJ/sbx-base/MANIFEST" ]
  output_has_status "sbxctr.toml Created"
}

@test "V7-14 AD-77 the status lines name sbxctr.toml and never the old files" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_status "sbxctr.toml Created"
  output_has_status "sbx-local/SHADOWS Created"
  [[ "$output" != *".sbxctr"* ]]
  [[ "$output" != *"sbxctr.conf"* ]]
  [[ "$output" != *sandbox/* ]]
}

@test "V7-14 S13.5 the project file has the header, four sections, and loads cleanly" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(grep -E '^\[' "$PROJ/sbxctr.toml" | tr '\n' ' ')" = "[project] [agent] [proxy] [broker] " ]
  file_has_line "$PROJ/sbxctr.toml" '# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)'
  file_has_line "$PROJ/sbxctr.toml" "# The folder that holds this file is the project root; the key name in [project] is the project name"
  file_has_line "$PROJ/sbxctr.toml" '# Home mounts are configured separately in sbx-local/compose.mounts.yaml, not here'
  file_has_line "$PROJ/sbxctr.toml" 'name = "demo"'
  file_has_line "$PROJ/sbxctr.toml" '# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default'
  file_has_line "$PROJ/sbxctr.toml" '#runtime = "podman"'
  file_lacks "$PROJ/sbxctr.toml" '#code_dir = '
  file_lacks "$PROJ/sbxctr.toml" '[user]'
  cd "$PROJ"
  sbx config show
  [ "$status" -eq 0 ]
  [[ "$stderr" != *warning* ]]
}

@test "V7-14 S9 init writes the same file as config gen --project --dry-run" {
  # base_repo from the user file: init writes only an env value other than
  # the default (V7-14 step 3), and config gen ignores env (S13.5)
  write_conf '[project]' "base_repo = \"$SBXCTR_BASE_REPO\""
  unset SBXCTR_BASE_REPO
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ"
  sbx config gen --project --dry-run
  [ "$status" -eq 0 ]
  # init sets working_dir to the cloned repo (O72)
  sed 's|^#working_dir = "/workspaces/<repo>"$|working_dir = "/workspaces/project"|' <<<"$output" |
    assert_file_is "$PROJ/sbxctr.toml"
}

@test "V7-14 creates a missing code dir" {
  export SBXCTR_CODE_DIR=$TMP/a/b/code
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/a/b/code/demo/mnt-workspaces/project/.git" ]
}

@test "OP-05 init options work in any order" {
  run_init --repo "$REPO" --no-relative-worktrees --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/project/.git" ]
}

@test "V7-14 CM-09 a new project passes config validate" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "local files OK 0 mounts, 0 shadows"
}

@test "V7-14 AD-77 prints no plan, no result block, and does not ask" {
  fake_git_version 2.56.1
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$PROJ"* ]]
  [[ "$output" == *"$REPO"* ]]
  output_has_line "sbx-base/ Fetching $BASE_REPO at v8"
  [[ "$output" != *"Git on this machine"* ]]
  [[ "$output" != *"Result:"* ]]
  [[ "$output" != *"[ok]"* ]]
  lacks_line_re '^  (create|keep|clone|fetch|skip) '
  # a current Git gets no git line (V7-14: only an old one is reported)
  lacks_line_re '^git '
  [[ "$output" != *"absolute paths"* ]]
  [[ "$stderr" != *aborted* ]]
  [[ "$stderr" != *"Proceed?"* ]]
}

@test "H-08 H-09 H-10 V7-06 V7-07 init -h prints the command help on stdout" {
  cd "$TMP"
  sbx init -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "${lines[0]}" = 'Usage: sbxctr.sh init [--here|--dir <p>] [--name <n>] [--repo <url>] [options]' ]
  [ -z "$(sed -n 2p <<<"$output")" ]
  [ "$(sed -n 3p <<<"$output")" = 'Create a project folder with the base snapshot and the repo.' ]
  output_has_line "Options:"
  output_has_line "$(opt_line '--here' 'use the current folder as the project folder')"
  output_has_line "$(opt_line '--name <name>' 'project name; new folder: <code-dir>/<name>')"
  output_has_line "$(opt_line '--dir <path>' 'new project folder; name: --name, else its basename')"
  output_has_line "$(opt_line '--repo <url>' 'repo to clone into mnt-workspaces/<repo>')"
  output_has_line "$(opt_line '--code-dir <path>' 'folder that holds projects; excludes --dir')"
  output_has_line "$(opt_line '--base-repo <repo>' 'base repo: <owner>/<name>, Git URL, or path')"
  grep -Fxq -e "$(opt_line '--base-ref <ref>' 'base branch, tag, or commit (default v8)')" \
    -e "$(opt_line '--base-ref <ref>' 'base branch, tag, or commit (default v<VERSION>)')" <<<"$output"
  grep -q -- '^  --no-relative-worktrees ' <<<"$output"
  [[ $output != *--base-source* ]]
  output_has_line "$(opt_line '--interactive' 'ask for missing values and confirm the inputs')"
  output_has_line "$(opt_line '--console <form>' 'output form: auto, tty, or plain')"
  output_has_line "$(opt_line '-h, --help' 'show this help')"
  [ -z "$(tail -n 2 <<<"$output" | head -n 1)" ]
  [ "$(tail -n 1 <<<"$output")" = 'Exit codes: 0 ok, 1 error, 2 usage' ]
  [ "$(tail -n 3 <<<"$output" | head -n 1)" = "$(opt_line '-h, --help' 'show this help')" ]
}

@test "OP-06 UP-11 init -h wins over every other error and needs no project" {
  cd "$TMP"
  sbx init --bogus --name -h
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh init "* ]]
  sbx init --here --dir x --help
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh init "* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "H-04 no help text mentions the hidden --rebuild" {
  cd "$TMP"
  run "$SCRIPT" init -h
  [[ "$output" != *--rebuild* ]]
}

@test "V7-14 OUT-08 Git older than 2.48 is an Outdated line right after the label lines, with its hint" {
  fake_git_version 2.47.3
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "${lines[2]}" = "git Outdated 2.47.3 is older than 2.48; 'up' cannot set worktree.useRelativePaths" ] ||
    { echo "$output" >&2; return 1; }
  [ "${lines[3]}" = 'hint: install Git 2.48 or later on the host' ]
  [ "${lines[4]}" = "mnt-home/ Created" ]
  [[ "$output" != *"Git on this machine"* ]]
  [[ "$output$stderr" != *"warning: Git is older"* ]]
}

@test "V7-14 OUT-01 the Outdated line has the warning glyph in the tty form" {
  fake_git_version 2.47.3
  run_init --name demo --repo "$REPO" --console tty
  [ "$status" -eq 0 ]
  grep -Eq "^ ! git +Outdated +2\.47\.3 is older than 2\.48; 'up' cannot set worktree\.useRelativePaths\$" <<<"$output" ||
    { echo "$output" >&2; return 1; }
}

@test "V7-14 a Git of 2.48 or later prints no git line" {
  fake_git_version 2.48.0
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  lacks_line_re '^git '
}

@test "V7-14 V7-20 AD-70 prints the next steps as a command block with PROG" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  local want
  want="
Next steps:
  cd $PROJ
  # create the files/folders you want to share in mnt-home/, then:
  sbxctr.sh config mounts
  sbxctr.sh up"
  [ "$(tail -n 6 <<<"$output")" = "$want" ]
  [[ "$output" != *"./sbxctr.sh"* ]]
}

# --- init --dir ---

@test "V7-14 --dir creates the project there and ignores SBXCTR_CODE_DIR" {
  mkdir "$TMP/work"
  run_init --dir "$TMP/work/proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/proj/mnt-workspaces/project/.git" ]
  [ -f "$TMP/work/proj/sbx-base/MANIFEST" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 a relative --dir is made absolute" {
  mkdir "$TMP/work"
  cd "$TMP/work"
  run "$SCRIPT" init --dir ./rel --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/rel/mnt-workspaces/project/.git" ]
  [[ "$output" == *"cd $TMP/work/rel"* ]]
}

@test "V7-14 --dir with a missing parent exits 1 and creates nothing" {
  run_init --dir "$TMP/nope/demo" --repo "$REPO"
  assert_error_hint "$TMP/nope missing" 'create the parent folder first'
  [ ! -e "$TMP/nope" ]
}

@test "V7-14 --dir uses the folder name as the name" {
  mkdir -p "$TMP/work"
  run_init --dir "$TMP/work/proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/proj/mnt-workspaces/project/.git" ]
  [ -f "$TMP/work/proj/sbxctr.toml" ]
  cd "$TMP/work/proj/mnt-workspaces"
  sbx config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$TMP/work/proj/sbxctr.toml" ]
}

@test "V7-14 --dir with an invalid name exits 1" {
  run_init --dir "$TMP/Bad_Name" --repo "$REPO"
  assert_error_hint "invalid project name 'Bad_Name'" \
    "$NAME_RULE; choose a name: sbxctr.sh init --dir $TMP/Bad_Name --name bad_name"
  [ ! -e "$TMP/Bad_Name" ]
}

@test "S1 a project made by init is found from its folders by sbxctr.toml" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ/mnt-workspaces/project"
  sbx config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$PROJ/sbxctr.toml" ]
}

@test "WS-07 init --dir accepts worktrees as a project name" {
  run_init --dir "$TMP/worktrees" --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  file_has_line "$TMP/worktrees/sbxctr.toml" 'name = "worktrees"'
}

@test "V7-14 AD-78 --name goes with --here, --dir, and --code-dir" {
  run_here --name other --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "Project folder: $HERE"
  output_has_line "Project name:   other"
  file_has_line "$HERE/sbxctr.toml" 'name = "other"'
  # the folder name need not be a valid name
  run_init --dir "$TMP/My App" --name my-app --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "Project folder: $TMP/My App"
  file_has_line "$TMP/My App/sbxctr.toml" 'name = "my-app"'
  # AD-70: the line can be pasted as it is
  output_has_line "  cd ${TMP}/My\\ App"
  run_init --code-dir "$TMP/c" --name x1 --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -f "$TMP/c/x1/sbxctr.toml" ]
}

@test "V7-14 RV-15 an invalid --name with --dir or --here gets a hint made from that name" {
  run_init --dir "$TMP/My.App" --name Bad.Name --repo "$REPO"
  assert_error_hint "invalid project name 'Bad.Name'" \
    "$NAME_RULE; choose a name: sbxctr.sh init --dir $TMP/My.App --name bad-name"
  HERE=$TMP/here/plain
  mkdir -p "$HERE"
  run_here --name Other_1
  assert_error_hint "invalid project name 'Other_1'" \
    "$NAME_RULE; choose a name: sbxctr.sh init --here --name other_1"
  HERE=$TMP/here/___
  mkdir -p "$HERE"
  run_here
  assert_error_hint "invalid project name '___'" \
    "$NAME_RULE; choose a name: sbxctr.sh init --here --name <name>"
  [ -z "$(ls -A "$HERE")" ]
}

# --- init: usage errors ---

@test "V7-14 ER-01 missing --repo exits 2 without prompting" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --name demo <&-
  assert_usage_error 'init: --repo required, not empty' init
  [ ! -e "$PROJ" ]
}

@test "V7-14 ER-01 no --name, no --dir, and no derivable name exits 2" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --repo "$TMP/_" <&-
  assert_usage_error "init: no name can be derived from '$TMP/_'" init '' 'give --name'
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 an empty --repo or --name exits 2 without reading stdin" {
  run_init_input $'demo\n'"$REPO"$'\ny' --name demo --repo ""
  [ "$status" -eq 2 ]
  [ "$output" = "sbxctr.sh: error: init: --repo required, not empty
hint: see 'sbxctr.sh help init'" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
  run_init_input $'demo\n'"$REPO"$'\ny' --name "" --repo "$TMP/_"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--name"* ]]
  [[ "$output" != *"Sandbox name"* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-08 ER-02 an option given twice exits 2" {
  run_init --name demo --name other --repo "$REPO"
  assert_usage_error 'init: --name given twice' init
  run_init --name demo --repo "$REPO" --interactive --interactive
  assert_usage_error 'init: --interactive given twice' init
  run_init --name demo --repo "$REPO" --no-relative-worktrees --no-relative-worktrees
  assert_usage_error 'init: --no-relative-worktrees given twice' init
  run_init --name demo --repo "$REPO" --base-ref v8 --base-ref v8
  assert_usage_error 'init: --base-ref given twice' init
  run_init --name demo --repo "$REPO" --base-repo "$BASE_REPO" --base-repo "$BASE_REPO"
  assert_usage_error 'init: --base-repo given twice' init
  run_here --here
  [ "$status" -eq 2 ]
  [[ "$stderr" == "sbxctr.sh: error: init: --here given twice"* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-07 ER-02 an option without its value exits 2" {
  run_init --name demo --repo
  assert_usage_error 'init: --repo needs a value' init
  run_init --name demo --repo "$REPO" --base-ref
  assert_usage_error 'init: --base-ref needs a value' init
  run_init --name demo --repo "$REPO" --base-repo
  assert_usage_error 'init: --base-repo needs a value' init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-02 ER-02 an unknown option exits 2" {
  run_init --name demo --repo "$REPO" --bogus
  assert_usage_error "init: unknown option '--bogus'" init
  run_init --name demo --repo "$REPO" -x
  assert_usage_error "init: unknown option '-x'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-07 ER-02 --sandbox-url and --base-source are unknown options" {
  run_init --name demo --repo "$REPO" --sandbox-url "$REPO"
  assert_usage_error "init: unknown option '--sandbox-url'" init
  run_init --name demo --repo "$REPO" --base-source tag:v8
  assert_usage_error "init: unknown option '--base-source'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-02 clustered short options and -v after the command are unknown" {
  run_init --name demo --repo "$REPO" -hx
  assert_usage_error "init: unknown option '-hx'" init
  run_init --name demo --repo "$REPO" -v
  assert_usage_error "init: unknown option '-v'" init
}

@test "OP-04 an abbreviated long option is an unknown option" {
  run_init --nam demo --repo "$REPO"
  assert_usage_error "init: unknown option '--nam'" init
  run_init --name demo --rep "$REPO"
  assert_usage_error "init: unknown option '--rep'" init
  run_init --name demo --repo "$REPO" --base v8
  assert_usage_error "init: unknown option '--base'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-03 long options accept --opt=value" {
  run_init --name=demo --repo="$REPO" --base-ref=dev --base-repo="$BASE_REPO" --code-dir="$TMP/eq"
  [ "$status" -eq 0 ]
  [ -d "$TMP/eq/demo/mnt-workspaces/project/.git" ]
  [ "$(manifest_value ref "$TMP/eq/demo/sbx-base")" = dev ]
}

@test "OP-03 ER-02 an unknown --opt=value reports the token without the value" {
  run_init --name demo --repo "$REPO" --bogus=1
  assert_usage_error "init: unknown option '--bogus'" init
}

@test "OP-10 init takes no operands" {
  run_init --name demo --repo "$REPO" extra
  assert_usage_error "init: unexpected argument 'extra'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-05 options end at --" {
  run_init --name demo --repo "$REPO" -- extra
  assert_usage_error "init: unexpected argument 'extra'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 SY-01 SY-02 an invalid --base-repo or --base-ref is checked before --repo and the name" {
  run_init --base-repo http://example.com/x.git
  assert_usage_error "init: --base-repo 'http://example.com/x.git' is invalid" init '' \
    'use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path'
  run_init --base-ref abc1234
  assert_usage_error "init: --base-ref 'abc1234' looks like a partial commit hash" init '' 'use the full 40-character hash'
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

# --- init: name checks ---

@test "V7-14 an invalid name exits 1 and creates nothing" {
  local n
  for n in Bad _x a.b "$(printf 'a%.0s' {1..32})"; do
    run_init --name "$n" --repo "$REPO"
    assert_error_hint "invalid project name '$n'" "$NAME_RULE" ||
      return 1
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "WS-07 init writes [project] name for every valid --name, none is reserved" {
  local n
  for n in worktrees 1abc a_b; do
    run_init --name "$n" --repo "$REPO"
    [ "$status" -eq 0 ] || { echo "$n: $stderr" >&2; return 1; }
    file_has_line "$SBXCTR_CODE_DIR/$n/sbxctr.toml" "name = \"$n\"" || return 1
  done
}

@test "V7-14 an existing project folder exits 1" {
  mkdir -p "$PROJ"
  run_init --name demo --repo "$REPO"
  assert_runtime_error "$PROJ exists" "" \
    "choose another name with --name, or another folder with --dir"
  [ -z "$(ls -A "$PROJ")" ]
}

@test "V7-14 an existing symlink as project folder exits 1" {
  mkdir -p "$SBXCTR_CODE_DIR"
  ln -s nowhere "$PROJ"
  run_init --name demo --repo "$REPO"
  assert_runtime_error "$PROJ exists" "" \
    "choose another name with --name, or another folder with --dir"
  [ "$(readlink "$PROJ")" = nowhere ]
}

@test "V7-14 RV-16 a folder of an interrupted init gets the hint to continue with --here" {
  mkdir -p "$PROJ/mnt-workspaces/worktrees"
  run_init --name demo --repo "$REPO"
  assert_error_hint "$PROJ exists" "to continue, run 'cd $PROJ' and 'sbxctr.sh init --here' with your other options"
  # with an sbxctr.toml the project is complete
  : >"$PROJ/sbxctr.toml"
  run_init --name demo --repo "$REPO"
  assert_error_hint "$PROJ exists" \
    "choose another name with --name, or another folder with --dir"
  mkdir -p "$TMP/int/mnt-workspaces"
  run_init --dir "$TMP/int" --repo "$REPO"
  assert_error_hint "$TMP/int exists" "to continue, run 'cd $TMP/int' and 'sbxctr.sh init --here' with your other options"
}

# --- init: the repo folder (O71) ---

@test "V7-14 O71 the repo folder is the last part of the URL in its original case" {
  local r
  local -A cases=(
    ["https://example.invalid/o/Some.Repo.git"]=Some.Repo
    ["https://example.invalid/o/tool/"]=tool
    ["git@example.invalid:My_Repo.git"]=My_Repo
    ["$TMP/none/_x.git/"]=_x
  )
  for r in "${!cases[@]}"; do
    run_init_input n --interactive --name demo --repo "$r"
    output_has_line "Clone:          $r into mnt-workspaces/${cases[$r]}/" ||
      { echo "$r: $output" >&2; return 1; }
  done
}

@test "V7-14 O71 a repo folder that is not valid exits 2 before any change" {
  local r
  for r in /srv/worktrees /srv/worktrees.git /srv/.. /srv/-x /srv/a+b "/srv/a b"; do
    run_init --name demo --repo "$r"
    r=${r##*/} r=${r%.git}
    assert_usage_error "init: --repo: '$r' cannot be a folder in mnt-workspaces/" init || return 1
  done
  run_init --name demo --repo /
  assert_usage_error "init: --repo: '' cannot be a folder in mnt-workspaces/" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
  run_here --repo /srv/worktrees
  assert_usage_error "init: --repo: 'worktrees' cannot be a folder in mnt-workspaces/" init
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 O72 a failed clone leaves working_dir commented out" {
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  file_has_line "$PROJ/sbxctr.toml" '#working_dir = "/workspaces/<repo>"'
  lacks_line_re '^working_dir' "$(cat "$PROJ/sbxctr.toml")"
}

@test "V7-14 O70 after a failed clone the next steps hold the real URL and repo folder" {
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  local want
  want="
Next steps:
  cd $PROJ
  # clone the repo into mnt-workspaces/:
  git clone -- $TMP/repos/nope.git mnt-workspaces/nope
  # optional: set the working directory of the agent container in sbxctr.toml:
  #   [agent]
  #   working_dir = \"/workspaces/nope\"
  # create the files/folders you want to share in mnt-home/, then:
  sbxctr.sh config mounts
  sbxctr.sh up"
  [ "$(tail -n 11 <<<"$output")" = "$want" ] || { echo "$output" >&2; return 1; }
  # a relative local path would not work after the cd
  run_init --name rel --repo repos/nope.git
  [ "$status" -eq 1 ]
  output_has_line "  git clone -- $TMP/repos/nope.git mnt-workspaces/nope"
}

@test "V7-14 O85 an interrupted clone leaves no sbxctr.toml, and init --here continues" {
  mkdir -p "$TMP/fakegit"
  # a clone that hangs until Ctrl-C, which reaches the whole process group
  printf '#!/usr/bin/env bash\n[ "$1" != clone ] || { : >%q; exec sleep 60; }\nexec %q "$@"\n' \
    "$TMP/held" "$REAL_GIT" >"$TMP/fakegit/git"
  chmod +x "$TMP/fakegit/git"
  rm -f "$TMP/stubs/sleep"
  PATH=$TMP/fakegit:$PATH spawn_session "$TMP/int.out" init --name demo --repo "$REPO"
  HELD_PID=$SPAWN_PID HELD_OUT=$TMP/int.out
  local i
  for ((i = 0; i < 200; i++)); do [ ! -e "$TMP/held" ] || break; sleep 0.05; done
  signal_held INT
  wait_held
  [ "$HELD_STATUS" -ne 0 ]
  [ -d "$PROJ/mnt-workspaces/worktrees" ]
  [ ! -e "$PROJ/sbxctr.toml" ]
  HERE=$PROJ
  run_here --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "mnt-home/ Exists"
  output_has_status "mnt-workspaces/project/ Cloned $REPO"
  file_has_line "$PROJ/sbxctr.toml" 'working_dir = "/workspaces/project"'
}

# --- init --interactive ---

@test "V7-14 IN-08 --interactive prompts for name and repo, y proceeds" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/project/.git" ]
  [ -f "$PROJ/sbx-base/MANIFEST" ]
  output_has_line "Clone:          $REPO into mnt-workspaces/project/"
  output_has_line "Base:           $BASE_REPO at v8"
}

@test "V7-14 IN-08 --interactive prompts only for what is missing" {
  run_init_input "$REPO"$'\nYES' --interactive --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/project/.git" ]
  run_init_input "y" --interactive --dir "$TMP/other" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/other/mnt-workspaces/project/.git" ]
}

@test "V7-14 IN-08 --interactive prompts for an empty --name and --repo" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive --name "" --repo ""
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repository (git URL or path): "*"Sandbox name [project]: "* ]]
  [ -d "$PROJ/mnt-workspaces/project/.git" ]
}

@test "V7-14 IN-08 --interactive n aborts without creating the folder" {
  run_init_input n --interactive --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  output_has_line "Clone:          $REPO into mnt-workspaces/project/"
  [[ "$output" != *Created* ]]
  [ ! -e "$PROJ" ]
  log_lacks curl
}

@test "V7-14 IN-08 --interactive end of input aborts" {
  cd "$TMP"
  run "$SCRIPT" init --interactive --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  [ ! -e "$PROJ" ]
}

@test "V7-14 IN-08 --interactive an existing folder exits 1 before the label lines" {
  mkdir -p "$PROJ"
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists"$'\n'"hint: choose another name with --name, or another folder with --dir"* ]]
  [[ "$output" != *"Clone:"* ]]
  [[ "$output" != *"Proceed?"* ]]
  [ -z "$(ls -A "$PROJ")" ]
}

@test "V7-14 IN-08 --interactive an invalid typed name exits 1" {
  run_init_input "$REPO"$'\nBad\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *Bad* ]]
  [ ! -e "$SBXCTR_CODE_DIR/Bad" ]
}

@test "V7-14 IN-08 --interactive an empty answer takes the derived name" {
  run_init_input "$REPO"$'\n\ny' --interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"Sandbox name [project]: "* ]]
  [ -d "$SBXCTR_CODE_DIR/project/mnt-workspaces/project/.git" ]
}

@test "V7-14 IN-08 --interactive no name prompt when --name or --dir is given" {
  run_init_input "y" --interactive --name demo --repo "$REPO"
  [[ "$output" != *"Sandbox name"* ]]
}

# --- init: failures (V7-14, O52, O54, O68) ---

@test "V7-14 a failed repo clone is an Error status line; init continues and exits 1" {
  local bad=$TMP/repos/nope.git
  run_init --name demo --repo "$bad"
  [ "$status" -eq 1 ]
  grep -Eq '^mnt-workspaces/nope/ Error .+' <<<"$output" || { echo "$output" >&2; return 1; }
  # the run continues: the fetch runs after the failed clone
  output_has_status "sbx-base/ Fetched v8"
  assert_status_order "mnt-workspaces/nope/ Cloning $bad" "sbx-base/ Fetching $BASE_REPO at v8"
  # HN-01: the hint follows on stderr; no error line repeats the status line
  grep -q '^hint: ' <<<"$stderr" || { echo "$stderr" >&2; return 1; }
  lacks_line_re '^sbxctr\.sh: error:' "$stderr"
  lacks_line_re '^error: ' "$stderr"
  [ ! -e "$PROJ/mnt-workspaces/nope" ]
  [ "$(cat "$PROJ/.hidden")" = $'mnt-home\nsbx-base\nsbx-keep\nsbx-local' ]
  [ -f "$PROJ/sbx-base/MANIFEST" ]
  [ -f "$PROJ/sbx-local/SHADOWS" ]
  output_has_line "Next steps:"
}

@test "V7-14 O54 O68 Git's output of a failed clone follows on stderr, last 5 lines, indented by 4 spaces, then the hint" {
  run_init_errfile --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  errfile_tail_then_hint 'check the repo and your access to it, then clone it as shown in the next steps'
  grep -q '^    .*nope\.git' "$ERR_FILE" || { cat "$ERR_FILE" >&2; return 1; }
  # Git's lines appear only indented, never as they are
  lacks_line_re '^(fatal|error|Cloning into)' "$(cat "$ERR_FILE")"
  [[ "$output" != *fatal:* ]]
}

@test "V7-14 O68 a failed clone prints its error line, then Git's last lines, then the hint" {
  local bad=$TMP/repos/nope.git
  cd "$TMP"
  # one stream keeps the order of stdout and stderr
  run bash -c '"$1" init "${@:2}" 2>&1 </dev/null' _ "$SCRIPT" --name demo --repo "$bad"
  [ "$status" -eq 1 ]
  local e g h
  e=$(grep -n '^mnt-workspaces/nope/ Error ' <<<"$output" | head -n 1 | cut -d: -f1)
  g=$(grep -n "^    .*nope\.git" <<<"$output" | head -n 1 | cut -d: -f1)
  h=$(grep -n '^hint: check the repo' <<<"$output" | head -n 1 | cut -d: -f1)
  [[ -n $e && -n $g && -n $h && $e -lt $g && $g -lt $h ]] || { echo "$output" >&2; return 1; }
}

@test "V7-14 O68 the reason of a failed clone is Git's last line without 'fatal: '" {
  local bad=$TMP/repos/nope.git
  run_init --name demo --repo "$bad"
  [ "$status" -eq 1 ]
  output_has_status "mnt-workspaces/nope/ Error repository '$bad' does not exist"
}

@test "V7-14 O54 Git's output of a good clone and fetch is hidden" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"Cloning into"* ]]
  [[ "$output" != *"Cloning into"* ]]
  lacks_line_re '^    ' "$stderr"
}

@test "V7-14 a failed clone and a failed fetch each print an Error status line" {
  run_init --name demo --repo "$TMP/repos/nope.git" --base-ref v99
  [ "$status" -eq 1 ]
  [ "$(grep -c ' Error ' <<<"$output")" -eq 2 ] || { echo "$output" >&2; return 1; }
  grep -Eq '^mnt-workspaces/nope/ Error ' <<<"$output"
  grep -Eq "^sbx-base/ Error ref 'v99' not found in $(ere "$BASE_REPO")( |\$)" <<<"$output" ||
    { echo "$output" >&2; return 1; }
  lacks_line_re 'error: ' "$stderr"
  [ "$(grep -c '^hint: ' <<<"$stderr")" -eq 2 ]
  [ ! -e "$PROJ/sbx-base" ]
  output_has_line "Next steps:"
}

@test "V7-14 OUT-04 the error of a failed fetch stays without color in its status line" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  cd "$TMP"
  run run_in_tty "'$SCRIPT' init --name demo --repo '$REPO' --base-ref nope </dev/null"
  [ "$status" -eq 1 ]
  [[ $output == *"ref 'nope' not found"* ]] || { printf '%q\n' "$output" >&2; return 1; }
  # only the glyph is red
  [[ ${output//$'\e[31m✘\e[0m'/} != *$'\e[31m'* ]] || { printf '%q\n' "$output" >&2; return 1; }
}

@test "V7-14 O54 O68 a fetch from a repo that does not exist shows Git's last lines indented, then the hint" {
  export SBXCTR_BASE_REPO=$TMP/repos/nobase.git
  run_init_errfile --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  grep -q '^sbx-base/ Error ' <<<"$output" || { echo "$output" >&2; return 1; }
  errfile_tail_then_hint 'check base_repo and base_ref in '
  lacks_line_re '^(fatal|error):' "$(cat "$ERR_FILE")"
}

@test "V7-14 O52 a failed step 1 stops init with exit 1; no later step runs" {
  chmod 0555 "$HERE"
  [ ! -w "$HERE" ] || skip "running as root: every folder is writable"
  run_here --repo "$REPO"
  [ "$status" -eq 1 ]
  grep -Eq '^mnt-home/ Error .+' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -q '^hint: ' <<<"$stderr"
  lacks_line_re '^sbxctr\.sh: error:' "$stderr"
  lacks_line_re '^(mnt-workspaces/worktrees/|sbx-local/SHADOWS|\.hidden|sbxctr\.toml|mnt-workspaces/project/|sbx-base/) '
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 O52 a failed step 2 stops init before the clone and sbxctr.toml" {
  mkdir -p "$HERE/mnt-home" "$HERE/mnt-workspaces/worktrees" "$HERE/sbx-local"
  printf '# sbxctr shadows\n' >"$HERE/sbx-local/SHADOWS"
  chmod 0555 "$HERE"
  [ ! -w "$HERE" ] || skip "running as root: every folder is writable"
  run_here --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_status "mnt-home/ Exists"
  output_has_status "mnt-workspaces/worktrees/ Exists"
  output_has_status "sbx-local/SHADOWS Exists"
  grep -Eq '^\.hidden Error .+' <<<"$output" || { echo "$output" >&2; return 1; }
  lacks_line_re '^(sbxctr\.toml|mnt-workspaces/project/|sbx-base/) '
  [ ! -e "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/mnt-workspaces/project" ]
}

@test "V7-14 OUT-01 the error line has the glyph in the tty form" {
  run_init --name demo --repo "$TMP/repos/nope.git" --console tty
  [ "$status" -eq 1 ]
  grep -Eq '^ ✘ mnt-workspaces/nope/ +Error +[^ ]' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
}

@test "V7-14 errors are plain with NO_COLOR or without a terminal" {
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "* ]]
  no_escape "$output"
  no_escape "$stderr"
  unset NO_COLOR
  chmod -R u+w "$PROJ"
  rm -rf "$PROJ"
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "* ]]
  no_escape "$output"
  no_escape "$stderr"
}

@test "V7-14 OUT-01 the error glyph is red on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  cd "$TMP"
  run run_in_tty "'$SCRIPT' init --name demo --repo '$TMP/repos/nope.git' </dev/null"
  [ "$status" -eq 1 ]
  [[ $output =~ $'\e'\[31m\ ?✘ ]] || { echo "$output" >&2; return 1; }
}

# --- config file ---

@test "S1 S6 config.toml values are used by init" {
  unset SBXCTR_CODE_DIR
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/demo/mnt-workspaces/project/.git" ]
  [ -f "$TMP/fromfile/demo/sbx-base/MANIFEST" ]
}

@test "S6 the environment beats config.toml" {
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/project/.git" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "S6 an empty environment variable counts as unset" {
  export SBXCTR_CODE_DIR=
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/demo/mnt-workspaces/project/.git" ]
}

@test "V7-14 S13 SBXCTR_BASE_REF sets the ref without --base-ref" {
  export SBXCTR_BASE_REF=dev
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "sbx-base/ Fetching $BASE_REPO at dev"
  [ "$(manifest_value ref "$PROJ/sbx-base")" = dev ]
  # a value other than the default is written uncommented (V7-14 step 3)
  run grep -E '^base_ref' "$PROJ/sbxctr.toml"
  [ "$output" = 'base_ref = "dev"' ]
}

@test "V7-14 S13 SBXCTR_BASE_REPO other than the default is written uncommented" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  run grep -E '^base_repo' "$PROJ/sbxctr.toml"
  [ "$output" = "base_repo = \"$BASE_REPO\"" ]
}

@test "V7-14 SBXCTR_BASE_REF=v8 (the default) leaves base_ref commented" {
  export SBXCTR_BASE_REF=v8
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  run grep -E '^base_ref' "$PROJ/sbxctr.toml"
  [ "$status" -eq 1 ]
  grep -q '^#base_ref = "v8"$' "$PROJ/sbxctr.toml"
}

@test "V7-14 S13 --base-ref beats SBXCTR_BASE_REF" {
  export SBXCTR_BASE_REF=v99
  run_init --name demo --repo "$REPO" --base-ref v8
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "sbx-base/ Fetching $BASE_REPO at v8"
  [ "$(manifest_value version "$PROJ/sbx-base")" = v8 ]
  [[ "$output$stderr" != *v99* ]]
}

@test "V7-14 S13 --base-repo beats SBXCTR_BASE_REPO" {
  local other=$TMP/other.git
  cp -a "$BASE_REPO" "$other"
  run_init --name demo --repo "$REPO" --base-repo "$other"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ "$(manifest_value source "$PROJ/sbx-base")" = "$other" ]
}

@test "S6 code_dir precedence is option, then env, then file" {
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/fromopt"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromopt/demo/mnt-workspaces/project/.git" ]
  [ ! -e "$PROJ" ]
  run_init --name other --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$SBXCTR_CODE_DIR/other/mnt-workspaces/project/.git" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "PA-01 init: repeated and trailing slashes of code_dir are removed" {
  local want=$TMP/a/b
  # the environment variable, then the user file
  export SBXCTR_CODE_DIR=$TMP//a///b//
  run_init --name one --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "Project folder: $want/one"
  [ -f "$want/one/sbxctr.toml" ]
  [[ $output$stderr != *"$TMP//"* && $output$stderr != */b//* ]]
  unset SBXCTR_CODE_DIR
  write_conf '[user]' "code_dir = \"$TMP//a///b//\""
  run_init --name two --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "Project folder: $want/two"
  [ -f "$want/two/sbxctr.toml" ]
}

@test "S13.4 init: a literal ~ in SBXCTR_CODE_DIR, --code-dir, and --dir is the home folder" {
  local n
  SBXCTR_CODE_DIR='~/x' run_init --name one --repo "$REPO"
  output_has_line "Project folder: $HOME/x/one"
  run_init --code-dir='~/x' --name two --repo "$REPO"
  output_has_line "Project folder: $HOME/x/two"
  run_init --dir='~/x/three' --repo "$REPO"
  output_has_line "Project folder: $HOME/x/three"
  for n in one two three; do [ -f "$HOME/x/$n/sbxctr.toml" ]; done
  [ ! -e "$TMP/~" ]
}

@test "PA-01 init: only the text of code_dir changes; / stays /, and .. and symlinks stay" {
  mkdir -p "$TMP/real"
  ln -s real "$TMP/link"
  SBXCTR_CODE_DIR=$TMP/link/../link// run_init_input n --interactive --name demo --repo "$REPO"
  output_has_line "Project folder: $TMP/link/../link/demo"
  # the answer n stops init before any change
  SBXCTR_CODE_DIR=// run_init_input n --interactive --name sbxctr-test-none --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_line "Project folder: /sbxctr-test-none"
}

# Fails unless the file of $PROJ has key $1 once, as the active line $2
# (AD-84: no commented line of the same key is left)
active_once() {
  local f=$PROJ/sbxctr.toml
  file_has_line "$f" "$2" || return 1
  [ "$(grep -Ec "^#? ?$1 = " "$f")" -eq 1 ] || { grep -n "$1 = " "$f" >&2; return 1; }
}

@test "AD-84 S13.5 init writes its values as active lines without a commented duplicate" {
  local q=$TMP/'q"uo\te.git'
  cp -a "$BASE_REPO" "$q"
  run_init --name demo --repo "$REPO" --base-repo "$q" --base-ref dev --no-relative-worktrees
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  # base_repo is a TOML string: " and \ are escaped
  active_once base_repo "base_repo = \"$TMP/q\\\"uo\\\\te.git\""
  active_once base_ref 'base_ref = "dev"'
  active_once relative_worktrees 'relative_worktrees = "off"'
  active_once working_dir 'working_dir = "/workspaces/project"'
  active_once name 'name = "demo"'
  # each active key stays in its section, below its explanation
  [ "$(grep -E '^(\[|[a-z])' "$PROJ/sbxctr.toml" | sed 's/ = .*//' | tr '\n' ' ')" = \
    "[project] name base_repo base_ref relative_worktrees [agent] working_dir [proxy] [broker] " ]
  [ "$(grep -B1 '^base_ref = ' "$PROJ/sbxctr.toml" | head -n 1)" = '# branch, tag, or full commit hash of base_repo' ]
}

@test "S13.1 code_dir in [project] warns that it belongs in [user] and is skipped" {
  unset SBXCTR_CODE_DIR
  write_conf '[project]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/c"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: 'code_dir' is not a key of [project]"$'\nhint: move it to [user]\n'* || \
    "$stderr" == *"$CONF:2: 'code_dir' is not a key of [project]"$'\nhint: move it to [user]' ]]
  [ ! -e "$TMP/fromfile" ]
}

@test "S13.1 a [general] header is an unknown section: warns and skips its keys" {
  unset SBXCTR_CODE_DIR
  write_conf '[general]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/c"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:1: "* ]]
  [ ! -e "$TMP/fromfile" ]
}

@test "S1 the old user file sbxctr.conf is not read" {
  unset SBXCTR_CODE_DIR
  mkdir -p "$XDG_CONFIG_HOME/sbxctr"
  printf '[user]\ncode_dir = "%s"\n' "$TMP/fromold" \
    >"$XDG_CONFIG_HOME/sbxctr/sbxctr.conf"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/fromold" ]
  [[ "$stderr" != *sbxctr.conf* ]]
}

@test "S1 an empty XDG_CONFIG_HOME means ~/.config" {
  unset SBXCTR_CODE_DIR
  export XDG_CONFIG_HOME=
  mkdir -p "$HOME/.config/sbxctr"
  printf '[user]\ncode_dir = "%s"\n' "$TMP/fromhome" \
    >"$HOME/.config/sbxctr/config.toml"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromhome/demo/mnt-workspaces/project/.git" ]
}

@test "S4 trims spaces; basic and literal strings both work" {
  unset SBXCTR_CODE_DIR
  write_conf '[user]' "  code_dir   =   \"$TMP/quoted dir\"   # note" \
    '[project]' "base_repo='$BASE_REPO'"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -d "$TMP/quoted dir/demo/mnt-workspaces/project/.git" ]
  [ -f "$TMP/quoted dir/demo/sbx-base/MANIFEST" ]
}

@test "S4 an unquoted string value warns and is skipped" {
  unset SBXCTR_CODE_DIR
  write_conf '[user]' "code_dir = $TMP/fromfile"
  run_init --name demo --repo "$REPO" --code-dir "$TMP/c"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: "*"value must be quoted"* ]]
}

@test "S4 ~/ and ~ expand to HOME" {
  unset SBXCTR_CODE_DIR
  write_conf '[user]' 'code_dir = "~/projects"'
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$HOME/projects/demo/mnt-workspaces/project/.git" ]
  write_conf '[user]' 'code_dir = "~"'
  run_init --name other --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$HOME/other/mnt-workspaces/project/.git" ]
}

@test "S4 shell syntax stays literal and never runs" {
  unset SBXCTR_CODE_DIR
  local lit='$(touch marker1)`touch marker2`$HOME'
  write_conf '[user]' "code_dir = '$TMP/lit/$lit'"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/lit/$lit/demo/mnt-workspaces/project/.git" ]
  [ ! -e "$TMP/marker1" ]
  [ ! -e "$TMP/marker2" ]
}

@test "SY-02 V7-14 init with an invalid base_repo in the user file reports it and fetches nothing" {
  unset SBXCTR_BASE_REPO
  set_user_key project base_repo noslash
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  grep -q "^sbx-base/ Error base_repo 'noslash' is invalid" <<<"$output" ||
    { echo "$output" >&2; return 1; }
  [[ $stderr != *"error: "* ]]
  [ ! -e "$PROJ/sbx-base" ]
}

@test "SY-03 V7-14 HN-05 init with a ref the repo lacks reports it with the fetch hint" {
  export SBXCTR_BASE_REF=v99
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_status "sbx-base/ Error ref 'v99' not found in $BASE_REPO"
  [[ $stderr != *"error: "* ]]
  stderr_has_line "hint: check base_repo and base_ref in $PROJ/sbxctr.toml (or --base-repo and --base-ref of init), then run 'sbxctr.sh update'"
  stderr_has_line '  # a local checkout works as well:'
}

@test "S4 CF-07 unknown keys and malformed lines warn on stderr and are skipped" {
  unset SBXCTR_CODE_DIR
  write_conf '# comment' '   # indented comment' '' '[user]' \
    "code_dir = \"$TMP/fromfile\"" 'bogus = 1' 'not a pair' \
    '[bogus]' 'code_dir = "/elsewhere"'
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/demo/mnt-workspaces/project/.git" ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:6: "* ]]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:7: "* ]]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:8: "* ]]
  [ ! -e /elsewhere ]
}

@test "S13 a sandbox_url in config.toml warns as an unknown key" {
  write_conf '[project]' "sandbox_url = \"$REPO\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: unknown key 'sandbox_url'"* ]]
}

@test "S1 a missing config.toml gives no message" {
  [ ! -e "$CONF" ]
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$stderr" != *config.toml* ]]
}

# --- init: --code-dir ---

@test "S6 --code-dir beats the environment and the file" {
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/rel/../opt"
  [ "$status" -eq 0 ]
  [ -d "$TMP/opt/demo/mnt-workspaces/project/.git" ]
  [ ! -e "$PROJ" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "OP-07 an empty --code-dir is a usage error" {
  run_init --name demo --repo "$REPO" --code-dir ''
  assert_usage_error 'init: --code-dir needs a value' init
}

@test "OP-08 OP-11 --code-dir excludes --dir and cannot be given twice" {
  run_init --dir "$TMP/x" --repo "$REPO" --code-dir "$TMP/opt"
  assert_usage_error 'init: --dir and --code-dir exclude each other' init
  run_init --code-dir "$TMP/opt" --repo "$REPO" --dir "$TMP/x"
  assert_usage_error 'init: --code-dir and --dir exclude each other' init
  run_init --name demo --repo "$REPO" --code-dir a --code-dir b
  assert_usage_error 'init: --code-dir given twice' init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

# --- init: name from the repo ---

@test "V7-14 derives the name from the repo" {
  local r
  local -A cases=(
    ["https://github.com/o/Some.Repo.git"]=some-repo
    ["https://github.com/o/tool/"]=tool
    ["git@github.com:o/My_Repo.git"]=my_repo
    ["/srv/git/local-repo"]=local-repo
    ["/srv/git/9lives"]=9lives
    ["/srv/git/_My..App-.git"]=my-app
  )
  for r in "${!cases[@]}"; do
    run_init --repo "$r" --code-dir "$TMP/c"
    [[ "$output" == *"Project folder: $TMP/c/${cases[$r]}"* ]] ||
      { echo "$r: $output" >&2; return 1; }
  done
}

@test "V7-14 an underivable name exits 2 asking for --name" {
  local r
  for r in /srv/_- "https://h/o/_.git"; do
    run_init --repo "$r"
    assert_usage_error "init: no name can be derived from '$r'" init '' 'give --name'
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 RV-15 a long derived name is cut to 31 characters without a trailing -" {
  run_init --repo "/srv/$(printf 'a%.0s' {1..30})-bbbbbb" --code-dir "$TMP/c"
  [[ "$output" == "Project folder: $TMP/c/$(printf 'a%.0s' {1..30})"$'\n'* ]]
}

# --- removed names ---

@test "OP-09 mark is a plain unknown command" {
  cd "$TMP"
  sbx mark
  assert_usage_error "unknown command 'mark'" ''
  sbx mark --force
  assert_usage_error "unknown command 'mark'" ''
  [ ! -e "$TMP/sbxctr.toml" ]
  [ ! -e "$TMP/sbxctr.conf" ]
}

# --- init --here ---

@test "V7-14 IN-03 --here with --repo fills the current folder" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -d "$HERE/mnt-home" ]
  [ -d "$HERE/mnt-workspaces/worktrees" ]
  [ "$(cat "$HERE/.hidden")" = $'mnt-home\nsbx-base\nsbx-keep\nsbx-local' ]
  [ -f "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/sbxctr.conf" ]
  [ ! -e "$HERE/.sbxctr" ]
  [ "$(git -C "$HERE/mnt-workspaces/project" log --format=%s)" = init ]
  run git -C "$HERE/mnt-workspaces/project" config --local --get worktree.useRelativePaths
  [ -z "$output" ]
  [ -f "$HERE/sbx-base/MANIFEST" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 S9 --here writes the same sbxctr.toml as init --name" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  HERE=$TMP/here/demo
  mkdir -p "$HERE"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  cmp "$PROJ/sbxctr.toml" "$HERE/sbxctr.toml"
  file_has_line "$HERE/sbxctr.toml" '[project]'
  file_has_line "$HERE/sbxctr.toml" '#runtime = "podman"'
}

@test "V7-14 AD-77 --here prints the label lines, then one status line per step in order" {
  fake_git_version 2.56.1
  run_here --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local want
  want="Project folder: $HERE
Project name:   proj
mnt-home/ Created
mnt-workspaces/worktrees/ Created
sbx-local/SHADOWS Created
.hidden Created
mnt-workspaces/project/ Cloning $REPO
mnt-workspaces/project/ Cloned $REPO
sbxctr.toml Created
sbx-base/ Fetching $BASE_REPO at v8
sbx-base/ Fetched v8
sbx-local/IMAGES.lock Checking the registry for the images of sbx-base/
sbx-local/IMAGES.lock Created

Next steps:
  # create the files/folders you want to share in mnt-home/, then:
  sbxctr.sh config mounts
  sbxctr.sh up"
  [ "$output" = "$want" ] || { diff -u <(echo "$want") <(echo "$output") >&2; return 1; }
}

@test "V7-14 OUT-01 the plain form: single spaces, no glyph, no escape code" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  no_escape "$output"
  local l
  while IFS= read -r l; do
    case $l in '' | 'Project '* | 'Next steps:' | '  '*) continue ;; esac
    [[ $l != *'  '* && $l != ' '* ]] || { echo "not plain: '$l'" >&2; return 1; }
    [[ ! $l =~ ^(✔|✘|!|-|…)\  ]] || { echo "glyph: '$l'" >&2; return 1; }
  done <<<"$output"
}

@test "V7-14 OUT-01 --console tty: glyphs and aligned object and status columns" {
  run_here --repo "$REPO" --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  local t
  t=$(tty_lines)
  grep -Eq '^ ✔ mnt-home/ +Created *$' <<<"$t" || { echo "$t" >&2; return 1; }
  grep -Eq '^ ✔ sbxctr\.toml +Created *$' <<<"$t"
  grep -Eq "^ ✔ sbx-base/ +Fetched +v8\$" <<<"$t"
  assert_tty_columns
  # captured with NO_COLOR set: glyphs, but no color
  no_color_codes
}

@test "V7-14 OUT-01 OUT-04 SBXCTR_CONSOLE=tty selects the tty form" {
  export SBXCTR_CONSOLE=tty
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  grep -Eq '^ ✔ mnt-home/ +Created *$' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
  assert_tty_columns
}

@test "V7-14 OUT-01 an existing item gets the skipped glyph or done glyph and Exists in the tty form" {
  mkdir -p "$HERE/mnt-home"
  run_here --console tty
  [ "$status" -eq 0 ]
  grep -Eq '^ (✔|-) mnt-home/ +Exists *$' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
  grep -Eq '^ - mnt-workspaces/ +Skipped +no --repo *$' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
}

@test "V7-14 OUT-01 captured tty output has no color even without NO_COLOR" {
  unset NO_COLOR
  run_here --repo "$REPO" --console tty
  [ "$status" -eq 0 ]
  [[ $output == *"✔"* ]]
  no_color_codes
}

@test "V7-14 OUT-01 the done glyph is green on a terminal without NO_COLOR; NO_COLOR keeps the glyphs plain" {
  command -v script >/dev/null || skip "script not installed"
  local cmd
  printf -v cmd 'cd %q && env -u NO_COLOR %q init --here --repo %q </dev/null 2>/dev/null' \
    "$HERE" "$SCRIPT" "$REPO"
  run run_in_tty "$cmd"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [[ $output =~ $'\e'\[32m\ ?✔ ]] || { echo "$output" >&2; return 1; }
  # auto on a terminal is tty
  [[ $output == *$'\r\e[2K'* ]]
  chmod -R u+w "$HERE"
  rm -rf "$HERE"
  mkdir -p "$HERE"
  printf -v cmd 'cd %q && NO_COLOR=1 %q init --here --repo %q </dev/null 2>/dev/null' \
    "$HERE" "$SCRIPT" "$REPO"
  run run_in_tty "$cmd"
  [ "$status" -eq 0 ]
  [[ $output == *"✔"* ]]
  no_color_codes
}

@test "V7-14 OUT-03 plain: a slow step prints its working line first, then the status line; no time on either" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  assert_status_order "mnt-workspaces/project/ Cloning $REPO" "mnt-workspaces/project/ Cloned $REPO"
  assert_status_order "sbx-base/ Fetching $BASE_REPO at v8" "sbx-base/ Fetched v8"
  [[ $output != *$'\r'* ]]
}

@test "V7-14 OUT-03 tty: the working line has no newline and is erased by the status line" {
  run_here --repo "$REPO" --console tty
  [ "$status" -eq 0 ]
  local re
  re=" … sbx-base/ +Fetching +$(cell_ere "$BASE_REPO") at v8 *"$'\r\e'"\\[2K ✔ sbx-base/ +Fetched +v8"$'\n'
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
  re=" … mnt-workspaces/project/ +Cloning +$(cell_ere "$REPO") *"$'\r\e'"\\[2K ✔ mnt-workspaces/project/ +Cloned +$(cell_ere "$REPO")"$'\n'
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
}

@test "V7-14 OUT-03 tty: stderr output of a good fetch never lands in the working line" {
  # mktemp of the fetch's work folder writes a line to stderr, inside the fetch
  cat >"$TMP/stubs/mktemp" <<'STUB'
#!/usr/bin/env bash
[[ $* != *.sbx-fetch.* ]] || echo 'stub-fetch-note' >&2
exec /usr/bin/mktemp "$@"
STUB
  chmod +x "$TMP/stubs/mktemp"
  cd "$HERE" || return 1
  # stdout and stderr in one stream, as on a terminal
  run "$SCRIPT" init --here --console tty </dev/null
  [ "$status" -eq 0 ] || { printf '%q\n' "$output" >&2; return 1; }
  # the working line ends with a newline before the note; the status line follows
  local re=" … sbx-base/ +Fetching +$(cell_ere "$BASE_REPO") at v8 *"$'\n'"stub-fetch-note"$'\n'" ✔ sbx-base/ +Fetched +v8"$'\n'
  [[ $output =~ $re ]] || { printf '%q\n' "$output" >&2; return 1; }
}

@test "OUT-04 --console beats SBXCTR_CONSOLE" {
  export SBXCTR_CONSOLE=tty
  run_here --repo "$REPO" --console plain
  [ "$status" -eq 0 ]
  output_has_line "mnt-home/ Created"
  [[ $output != *"✔"* ]]
  [[ $output != *$'\r'* ]]
}

@test "OUT-04 --console auto with captured stdout is plain; --console=value works" {
  run_here --repo "$REPO" --console=auto
  [ "$status" -eq 0 ]
  output_has_line "mnt-home/ Created"
  [[ $output != *"✔"* ]]
}

@test "OUT-04 ER-01 an invalid --console value is a usage error and changes nothing" {
  run_here --repo "$REPO" --console fancy
  assert_usage_error "init: --console 'fancy' is invalid" init '' 'use auto, tty, or plain'
  [ -z "$(ls -A "$HERE")" ]
  run_init --name demo --repo "$REPO" --console ''
  [ "$status" -eq 2 ]
  [ ! -e "$PROJ" ]
}

@test "OUT-04 an invalid SBXCTR_CONSOLE warns and uses auto" {
  export SBXCTR_CONSOLE=fancy
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  stderr_has_line "sbxctr.sh: warning: SBXCTR_CONSOLE is 'fancy'; using auto"
  [ "$(grep -c "SBXCTR_CONSOLE is 'fancy'" <<<"$stderr")" -eq 1 ]
  output_has_line "mnt-home/ Created"
}

@test "OP-08 --console given twice exits 2" {
  run_here --console plain --console tty
  assert_usage_error 'init: --console given twice' init
}

@test "OUT-05 the label lines align their values after the colon" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Project folder: $HERE" ]
  [ "${lines[1]}" = "Project name:   proj" ]
  run_init --name demo --repo "$REPO"
  [ "${lines[0]}" = "Project folder: $PROJ" ]
  [ "${lines[1]}" = "Project name:   demo" ]
}

@test "OUT-06 V7-14 --here never prints a cd line" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  lacks_line_re '^  cd '
  output_has_line "Next steps:"
}

@test "OUT-06 V7-14 the cd line appears when the current folder is not the project folder" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(grep -A1 -x 'Next steps:' <<<"$output" | sed -n 2p)" = "  cd $PROJ" ]
}

@test "OUT-07 init status lines carry no program prefix" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  no_prog_prefix
}

@test "V7-14 IN-08 --interactive prints the Clone and Base label lines before the question" {
  run_here_input y --interactive --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Project folder: $HERE" ]
  [ "${lines[1]}" = "Project name:   proj" ]
  [ "${lines[2]}" = "Clone:          $REPO into mnt-workspaces/project/" ]
  [ "${lines[3]}" = "Base:           $BASE_REPO at v8" ]
  [[ "$stderr" == *"Proceed? [y/N]"* ]]
  output_has_status "mnt-home/ Created"
}

@test "V7-14 O61 --interactive without a repo reads none (no --repo); the base comes from the options" {
  run_here_input n --interactive --base-ref dev
  [ "$status" -eq 1 ]
  output_has_line "Clone:          none (no --repo)"
  output_has_line "Base:           $BASE_REPO at dev"
  [[ "$stderr" != *base_repo* && "$stderr" != *base_ref* ]]
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 IN-08 --interactive n prints no status line and changes nothing" {
  run_here_input n --interactive --repo "$REPO"
  [ "$status" -eq 1 ]
  lacks_line_re ' (Created|Exists|Skipped|Cloning|Cloned|Fetching|Fetched)( |$)'
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 --no-relative-worktrees writes relative_worktrees = off; no relative worktrees line" {
  run_here --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ]
  [[ $output != *"relative worktrees"* ]]
  grep -qx 'relative_worktrees = "off"' "$HERE/sbxctr.toml"
  run git -C "$HERE/mnt-workspaces/project" config --local --get worktree.useRelativePaths
  [ "$status" -eq 1 ]
}

@test "V7-14 AD-78 --here takes the folder name as it is; _foo is not valid" {
  mkdir -p "$TMP/here/plain" "$TMP/here/_foo"
  HERE=$TMP/here/plain
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "Project name:   plain"
  file_has_line "$HERE/sbxctr.toml" 'name = "plain"'
  HERE=$TMP/here/_foo
  run_here --repo "$REPO"
  assert_error_hint "invalid project name '_foo'" \
    "$NAME_RULE; choose a name: sbxctr.sh init --here --name foo"
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 IN-03 --here follows symlinks to the physical folder" {
  mkdir -p "$TMP/here/real-proj"
  ln -s real-proj "$TMP/here/link"
  cd "$TMP/here/link"
  run --separate-stderr "$SCRIPT" init --here --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  output_has_line "Project folder: $TMP/here/real-proj"
  output_has_line "Project name:   real-proj"
  lacks_line_re '^  cd '
  [ -f "$TMP/here/real-proj/sbxctr.toml" ]
}

@test "V7-14 IN-03 --here with an invalid name exits 1 and creates nothing" {
  mkdir -p "$TMP/here/Bad"
  cd "$TMP/here/Bad"
  sbx init --here --repo "$REPO" </dev/null
  assert_error_hint "invalid project name 'Bad'" \
    "$NAME_RULE; choose a name: sbxctr.sh init --here --name bad"
  [ -z "$(ls -A "$TMP/here/Bad")" ]
}

@test "V7-14 OP-11 --here, --dir, and --code-dir exclude each other" {
  run_here --dir "$TMP/x"
  assert_usage_error 'init: --here and --dir exclude each other' init
  run_here --code-dir "$TMP/c"
  assert_usage_error 'init: --here and --code-dir exclude each other' init
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 O70 without --repo the next steps show the clone and working_dir with placeholders" {
  run_here
  [ "$status" -eq 0 ]
  local want
  want="
Next steps:
  # clone your repos into mnt-workspaces/, for example:
  git clone -- <repo-url> mnt-workspaces/<repo>
  # optional: set the working directory of the agent container in sbxctr.toml:
  #   [agent]
  #   working_dir = \"/workspaces/<repo>\"
  # create the files/folders you want to share in mnt-home/, then:
  sbxctr.sh config mounts
  sbxctr.sh up"
  [ "$(tail -n 10 <<<"$output")" = "$want" ] || { echo "$output" >&2; return 1; }
  [[ "$output" != *"Clone the repo later"* ]]
  [ "$(grep -c '^Next steps:$' <<<"$output")" -eq 1 ]
  [[ "$output" != *useRelativePaths* ]]
}

@test "V7-14 O70 with --repo and an existing repo folder no clone or working_dir line appears" {
  git clone -q "$REPO" "$HERE/mnt-workspaces/project"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_status "mnt-workspaces/project/ Exists"
  file_has_line "$HERE/sbxctr.toml" 'working_dir = "/workspaces/project"'
  lacks_line_re '^  (git clone|# optional|# clone)'
}

@test "V7-14 IN-05 --here refuses an existing sbxctr.toml and changes nothing" {
  printf '# mine\n' >"$HERE/sbxctr.toml"
  local before
  before=$(tree_sum "$HERE")
  run_here --repo "$REPO"
  assert_error_hint "$HERE/sbxctr.toml exists" "$HERE_RULE"
  [ "$(tree_sum "$HERE")" = "$before" ]
  [ "$(cat "$HERE/sbxctr.toml")" = '# mine' ]
}

@test "V7-14 IN-05 --here refuses an sbxctr.toml symlink too" {
  ln -s nowhere "$HERE/sbxctr.toml"
  run_here --repo "$REPO"
  [ "$status" -eq 1 ]
  assert_error_hint "$HERE/sbxctr.toml exists" "$HERE_RULE"
  [ "$(readlink "$HERE/sbxctr.toml")" = nowhere ]
  [ ! -e "$HERE/mnt-home" ]
}

@test "V7-14 IN-05 a leftover .sbxctr or sbxctr.conf does not count and stays untouched" {
  printf '# old\n' >"$HERE/.sbxctr"
  printf '# old conf\n' >"$HERE/sbxctr.conf"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -f "$HERE/sbxctr.toml" ]
  [ "$(cat "$HERE/.sbxctr")" = '# old' ]
  [ "$(cat "$HERE/sbxctr.conf")" = '# old conf' ]
}

@test "V7-14 --here dies before any change when mnt-workspaces is a file" {
  : >"$HERE/mnt-workspaces"
  run_here
  assert_runtime_error "$HERE/mnt-workspaces exists and is not a folder"
  [ "$(entries "$HERE")" = "mnt-workspaces " ]
}

@test "V7-14 IN-06 --here dies when .hidden is a folder" {
  mkdir "$HERE/.hidden"
  run_here
  assert_runtime_error "$HERE/.hidden exists and is a folder"
  [ ! -e "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/mnt-home" ]
}

@test "V7-14 --here keeps every existing item untouched" {
  mkdir -p "$HERE/mnt-home" "$HERE/mnt-workspaces/worktrees" "$HERE/sbx-local"
  : >"$HERE/mnt-home/data.txt"
  printf 'custom\n' >"$HERE/.hidden"
  printf '# sbxctr shadows\n# mine\n' >"$HERE/sbx-local/SHADOWS"
  printf 'extra\n' >"$HERE/sbx-local/notes.txt"
  git clone -q "$REPO" "$HERE/mnt-workspaces/project"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_status "mnt-home/ Exists"
  output_has_status "mnt-workspaces/worktrees/ Exists"
  output_has_status "sbx-local/SHADOWS Exists"
  output_has_status ".hidden Exists"
  output_has_status "mnt-workspaces/project/ Exists"
  output_has_status "sbxctr.toml Created"
  [[ "$output$stderr" != *Cloning* ]]
  [ "$(cat "$HERE/.hidden")" = custom ]
  [ -f "$HERE/mnt-home/data.txt" ]
  [ "$(cat "$HERE/sbx-local/SHADOWS")" = $'# sbxctr shadows\n# mine' ]
  [ "$(cat "$HERE/sbx-local/notes.txt")" = extra ]
  [ -f "$HERE/sbxctr.toml" ]
  [ -f "$HERE/sbx-base/MANIFEST" ]
}

@test "V7-14 --here creates SHADOWS in an existing sbx-local/ and keeps its files" {
  mkdir -p "$HERE/sbx-local"
  printf 'my squid\n' >"$HERE/sbx-local/squid.conf"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_status "sbx-local/SHADOWS Created"
  [ "$(cat "$HERE/sbx-local/SHADOWS")" = '# sbxctr shadows' ]
  [ "$(cat "$HERE/sbx-local/squid.conf")" = 'my squid' ]
}

@test "V7-14 --here works in a folder that already holds other files" {
  printf 'notes\n' >"$HERE/notes.txt"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(cat "$HERE/notes.txt")" = notes ]
  [ -f "$HERE/sbxctr.toml" ]
}

@test "V7-14 IN-08 --here --interactive asks Proceed after the label lines; y proceeds" {
  run_here_input y --interactive --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"Proceed? [y/N]"* ]]
  [ -f "$HERE/sbxctr.toml" ]
  [ -d "$HERE/mnt-workspaces/project/.git" ]
}

@test "V7-14 IN-08 --here --interactive n aborts after printing the label lines" {
  run_here_input n --interactive --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_line "Project folder: $HERE"
  output_has_line "Clone:          $REPO into mnt-workspaces/project/"
  [[ "$stderr" == *"sbxctr.sh: error: aborted"* ]]
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 IN-08 --here --interactive never asks for the repo" {
  run_here_input y --interactive
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"Repository (git URL or path)"* ]]
  [ ! -e "$HERE/mnt-workspaces/project" ]
  [ -f "$HERE/sbxctr.toml" ]
}

@test "V7-14 O68 --here with a failing repo clone reports it and continues" {
  local err=$TMP/here.err
  cd "$HERE"
  # stderr in a file: Git's indented lines come first on it (O68)
  run bash -c '"$1" init --here "${@:3}" 2>"$2" </dev/null' _ "$SCRIPT" "$err" --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  grep -q '^mnt-workspaces/nope/ Error ' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -q '^    .*nope\.git' "$err" || { cat "$err" >&2; return 1; }
  [ ! -e "$HERE/mnt-workspaces/nope" ]
  [ -f "$HERE/sbxctr.toml" ]
  [ -f "$HERE/sbx-base/MANIFEST" ]
}

@test "V7-14 --here with a failing fetch reports it, keeps the clone, and exits 1" {
  run_here --repo "$REPO" --base-ref v99
  [ "$status" -eq 1 ]
  output_has_status "sbx-base/ Error ref 'v99' not found in $BASE_REPO"
  output_has_status "mnt-workspaces/project/ Cloned $REPO"
  [ -d "$HERE/mnt-workspaces/project/.git" ]
  [ -f "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/sbx-base" ]
  [ "$(find "$HERE" -maxdepth 1 -name '.sbx-*' | wc -l)" -eq 0 ]
  output_has_line "Next steps:"
}

@test "V7-14 S1 a project made by --here is found from its folders" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$HERE/mnt-workspaces/project"
  sbx config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$HERE/sbxctr.toml" ]
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "local files OK 0 mounts, 0 shadows"
}

# --- the image lock (IN-A1 to IN-A3 of docs/spec-layout-v2.md, UL) ---

@test "IN-A1 init locks the images of the fetched base; the next update has nothing to do" {
  run_here
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -z "$stderr" ]
  assert_status_order "sbx-base/ Fetched v8" \
    "sbx-local/IMAGES.lock Checking the registry for the images of sbx-base/" \
    "sbx-local/IMAGES.lock Created"
  local img ref
  {
    echo '# sbxctr image lock'
    for img in agent proxy broker; do
      ref=ghcr.io/bugrasan/sbx-$img:$(head -n 1 "$HERE/sbx-base/images/$img/VERSION")
      printf 'SBX_%s_IMAGE\t%s\t%s@%s\n' "${img^^}" "$ref" "${ref%:*}" "$(stub_digest "$ref")"
    done
  } >"$TMP/want"
  assert_file_is "$TMP/want" <"$HERE/sbx-local/IMAGES.lock"
  sbx update
  [ "$status" -eq 0 ] || { echo "$output$stderr" >&2; return 1; }
}

@test "IN-A2 a failed image check of init is a failed step with exit 1; the other steps run" {
  export STUB_RESOLVE_ERR=$'warning: x\nfailed to resolve digest: connection refused'
  run_here --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_status "sbx-local/IMAGES.lock Error failed to resolve digest: connection refused"
  [ "$stderr" = "hint: run '$RUN_HINT update --images'" ] || { echo "$stderr" >&2; return 1; }
  output_has_status "sbx-base/ Fetched v8"
  output_has_line "Next steps:"
  [ ! -e "$HERE/sbx-local/IMAGES.lock" ]
}

@test "IN-A2 PV-02 a wrong setup does not end init; the hint has its fix and the project folder" {
  export STUB_PODMAN_SERVER=5.7.0
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_status "sbx-local/IMAGES.lock Error podman 5.7.0 cannot look up image digests; 6.2 or later is needed"
  [ "$stderr" = "hint: install podman 6.2 or later with the package manager of your system, then run '$RUN_HINT update --images' in $PROJ" ] ||
    { echo "$stderr" >&2; return 1; }
  output_has_line "Next steps:"
}

@test "IN-A2 a failed fetch leaves no lock and prints no lock line" {
  run_here --base-ref v99
  [ "$status" -eq 1 ]
  [[ $output != *IMAGES.lock* ]] || { echo "$output" >&2; return 1; }
  [ ! -e "$HERE/sbx-local/IMAGES.lock" ]
}

@test "IN-A3 init --here with an existing sbx-base/ or IMAGES.lock writes no lock" {
  run_here
  [ "$status" -eq 0 ]
  rm "$HERE/sbxctr.toml" "$HERE/sbx-local/IMAGES.lock"
  : >"$STUB_LOG"
  run_here
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "sbx-base/ Exists v8"
  [[ $output != *IMAGES.lock* ]]
  [ ! -e "$HERE/sbx-local/IMAGES.lock" ]
  no_compose_call
  # a lock without its base stays as it is
  chmod -R u+w "$HERE/sbx-base"
  rm -r "$HERE/sbxctr.toml" "$HERE/sbx-base"
  echo '# mine' >"$HERE/sbx-local/IMAGES.lock"
  run_here
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_status "sbx-local/IMAGES.lock Exists"
  [ "$(cat "$HERE/sbx-local/IMAGES.lock")" = '# mine' ]
}

# --- width of the tty form (OUT-11 to OUT-13, AD-82) ---

@test "OUT-12 OUT-13 init on a terminal: long clone and fetch details are cut, the hint follows the last status line" {
  command -v script >/dev/null || skip "script not installed"
  local cmd last hint long=$TMP/repos/a-long-folder-name-for-the-repo-of-this-test/and-one-more-folder
  mkdir -p "$long"
  cp -a "$REPO" "$long/demo.git"
  printf -v cmd 'cd %q && %q init --here --repo %q </dev/null' "$HERE" "$SCRIPT" "$long/demo.git"
  run run_in_cols 80 "$cmd"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # the label line of the folder is never cut (OUT-14)
  output=$(tty_lines | grep -v '^Project folder: ' | sed '/^Next steps:/,$d')
  max_columns 80
  grep -Eq '^ ✔ mnt-workspaces/demo/ +Cloned +\.\.\..*/demo\.git$' <<<"$output"
  last=$(grep -n '^ ✔ ' <<<"$output" | tail -n 1 | cut -d: -f1)
  hint=$(grep -n "^hint: use '--console plain' to see the full content\$" <<<"$output" | cut -d: -f1)
  [ "$hint" -eq $((last + 1)) ] || { echo "$output" >&2; return 1; }
}

@test "OUT-13 a cut working line that the status line erases gives no hint" {
  local long=$TMP/repos/a-long-folder-name-for-the-base-of-this-test/with-one-more-folder/and-one-more-folder-after-it
  mkdir -p "$long"
  cp -a "$BASE_REPO" "$long/base.git"
  run_here --base-repo "$long/base.git" --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ $output == *" … sbx-base/"*"..."*$'\r\e[2K'* ]] || { printf '%q\n' "$output" >&2; return 1; }
  [[ $output != *"hint: use '--console plain'"* ]]
}

@test "V7-14 OUT-14 a failed fetch of init is one Error line and one hint also when stderr has the tty form" {
  run_here --base-ref nope --console tty
  [ "$status" -eq 1 ]
  [ "$(grep -c '^ ✘ sbx-base/ ' <<<"$(tty_lines)")" -eq 1 ]
  [[ $stderr != *'error: '*'error: '* ]]
  [ "$(grep -c '^hint: ' <<<"$stderr")" -eq 1 ] || { echo "$stderr" >&2; return 1; }
}
