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
  HERE=$TMP/here/_proj
  mkdir -p "$HERE"
}

teardown() {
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
  file_has_line "$PROJ/sbxctr.toml" '# runtime = "podman"'
  [ "$(git -C "$PROJ/mnt-workspaces/demo" log --format=%s)" = init ]
  [ -f "$PROJ/sbx-base/MANIFEST" ]
  output_has_line "Result:"
}

@test "V7-14 the plan creates sbxctr.toml and never names the old files" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "  create sbxctr.toml (project root marker and config)"
  output_has_line "  create sbx-local/SHADOWS"
  [[ "$output" != *".sbxctr"* ]]
  [[ "$output" != *"sbxctr.conf"* ]]
  [[ "$output" != *sandbox/* ]]
}

@test "V7-14 S13.5 the project file has the header, four sections, and loads cleanly" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(grep -E '^\[' "$PROJ/sbxctr.toml" | tr '\n' ' ')" = "[project] [agent] [proxy] [broker] " ]
  file_has_line "$PROJ/sbxctr.toml" '# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)'
  file_has_line "$PROJ/sbxctr.toml" "# The folder that holds this file is the project root; its name without a leading '_' is the project name"
  file_has_line "$PROJ/sbxctr.toml" '# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default'
  file_has_line "$PROJ/sbxctr.toml" '# runtime = "podman"'
  file_lacks "$PROJ/sbxctr.toml" '# code_dir = '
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
  printf '%s\n' "$output" | assert_file_is "$PROJ/sbxctr.toml"
}

@test "V7-14 creates a missing code dir" {
  export SBXCTR_CODE_DIR=$TMP/a/b/code
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/a/b/code/_demo/mnt-workspaces/demo/.git" ]
}

@test "OP-05 init options work in any order" {
  run_init --repo "$REPO" --no-relative-worktrees --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/demo/.git" ]
}

@test "V7-14 CM-09 a new project passes config validate" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ"
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "sbxctr.sh: local files OK (0 mounts, 0 shadows)"
}

@test "V7-14 prints the plan without asking" {
  fake_git_version 2.56.1
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$PROJ"* ]]
  [[ "$output" == *"$REPO"* ]]
  output_has_line "  fetch sbx-base/ from $BASE_REPO at v7"
  local v
  v=$(git --version | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
  grep -Eq "Git on this machine: .*$v" <<<"$output"
  [[ "$output" != *"absolute paths"* ]]
  [[ "$stderr" != *aborted* ]]
  [[ "$stderr" != *"Proceed?"* ]]
}

@test "H-08 H-09 H-10 V7-06 V7-07 init -h prints the command help on stdout" {
  cd "$TMP"
  sbx init -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "${lines[0]}" = 'Usage: sbxctr.sh init [--here|--name <n>|--dir <p>] [--repo <url>] [options]' ]
  [ -z "$(sed -n 2p <<<"$output")" ]
  [ "$(sed -n 3p <<<"$output")" = 'Create a project folder with the base snapshot and the repo.' ]
  output_has_line "Options:"
  output_has_line "$(opt_line '--here' 'use the current folder as the project folder')"
  output_has_line "$(opt_line '--name <name>' 'project name; folder is <code-dir>/_<name>')"
  output_has_line "$(opt_line '--dir <path>' 'project folder; name is its basename')"
  output_has_line "$(opt_line '--repo <url>' 'repo to clone into mnt-workspaces/<name>')"
  output_has_line "$(opt_line '--code-dir <path>' 'folder that holds projects; excludes --dir')"
  output_has_line "$(opt_line '--base-repo <repo>' 'base repo: <owner>/<name>, Git URL, or path')"
  grep -Fxq -e "$(opt_line '--base-ref <ref>' 'base branch, tag, or commit (default v7)')" \
    -e "$(opt_line '--base-ref <ref>' 'base branch, tag, or commit (default v<VERSION>)')" <<<"$output"
  grep -q -- '^  --no-relative-worktrees ' <<<"$output"
  [[ $output != *--base-source* ]]
  output_has_line "$(opt_line '--interactive' 'ask for missing values and confirm the plan')"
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

@test "V7-14 warns about Git older than 2.48 on this machine" {
  fake_git_version 2.47.3
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Git on this machine: "*"2.47.3"* ]]
  [[ "$output$stderr" == *"2.48"* ]]
}

@test "V7-14 V7-20 AD-70 prints the next steps as a command block with PROG" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  local want
  want="Next steps:
  cd $PROJ
  # put home mount sources in mnt-home/, then:
  sbxctr.sh config mounts
  sbxctr.sh up"
  [ "$(tail -n 5 <<<"$output")" = "$want" ]
  [[ "$output" != *"./sbxctr.sh"* ]]
}

# --- init --dir ---

@test "V7-14 --dir creates the project there and ignores SBXCTR_CODE_DIR" {
  mkdir "$TMP/work"
  run_init --dir "$TMP/work/_proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/_proj/mnt-workspaces/proj/.git" ]
  [ -f "$TMP/work/_proj/sbx-base/MANIFEST" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 a relative --dir is made absolute" {
  mkdir "$TMP/work"
  cd "$TMP/work"
  run "$SCRIPT" init --dir ./_rel --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/_rel/mnt-workspaces/rel/.git" ]
  [[ "$output" == *"cd $TMP/work/_rel"* ]]
}

@test "V7-14 --dir with a missing parent exits 1 and creates nothing" {
  run_init --dir "$TMP/nope/_demo" --repo "$REPO"
  assert_runtime_error "$TMP/nope missing; create it first"
  [ ! -e "$TMP/nope" ]
}

@test "V7-14 --dir without a leading underscore uses the folder name as the name" {
  mkdir -p "$TMP/work"
  run_init --dir "$TMP/work/proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/proj/mnt-workspaces/proj/.git" ]
  [ -f "$TMP/work/proj/sbxctr.toml" ]
  cd "$TMP/work/proj/mnt-workspaces"
  sbx config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$TMP/work/proj/sbxctr.toml" ]
}

@test "V7-14 --dir with an invalid name exits 1" {
  run_init --dir "$TMP/Bad_Name" --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"invalid name 'Bad_Name'"* ]]
  [ ! -e "$TMP/Bad_Name" ]
}

@test "S1 a project made by init is found from its folders by sbxctr.toml" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ/mnt-workspaces/demo"
  sbx config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$PROJ/sbxctr.toml" ]
}

@test "V7-14 --dir with a reserved name exits 1" {
  run_init --dir "$TMP/_worktrees" --repo "$REPO"
  assert_runtime_error "'worktrees' is reserved"
  [ ! -e "$TMP/_worktrees" ]
}

# --- init: usage errors ---

@test "OP-11 ER-01 --name with --dir exits 2 without a usage dump" {
  run_init --name demo --dir "$TMP/_demo2" --repo "$REPO"
  assert_usage_error 'init: --name and --dir exclude each other' init
  [ ! -e "$PROJ" ]
  [ ! -e "$TMP/_demo2" ]
  run_init --dir "$TMP/_demo2" --name demo --repo "$REPO"
  assert_usage_error 'init: --dir and --name exclude each other' init
}

@test "V7-14 ER-01 missing --repo exits 2 without prompting" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --name demo <&-
  assert_usage_error 'init: --repo required, not empty' init
  [ ! -e "$PROJ" ]
}

@test "V7-14 ER-01 no --name, no --dir, and no derivable name exits 2" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --repo "$TMP/9" <&-
  assert_usage_error "init: no name can be derived from '$TMP/9'; give --name" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 an empty --repo or --name exits 2 without reading stdin" {
  run_init_input $'demo\n'"$REPO"$'\ny' --name demo --repo ""
  [ "$status" -eq 2 ]
  [ "$output" = "sbxctr.sh: init: --repo required, not empty
see 'sbxctr.sh help init'" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
  run_init_input $'demo\n'"$REPO"$'\ny' --name "" --repo "$TMP/9"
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
  run_init --name demo --repo "$REPO" --base-ref v7 --base-ref v7
  assert_usage_error 'init: --base-ref given twice' init
  run_init --name demo --repo "$REPO" --base-repo "$BASE_REPO" --base-repo "$BASE_REPO"
  assert_usage_error 'init: --base-repo given twice' init
  run_here --here
  [ "$status" -eq 2 ]
  [[ "$stderr" == "sbxctr.sh: init: --here given twice"* ]]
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
  run_init --name demo --repo "$REPO" --base-source tag:v7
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
  run_init --name demo --repo "$REPO" --base v7
  assert_usage_error "init: unknown option '--base'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-03 long options accept --opt=value" {
  run_init --name=demo --repo="$REPO" --base-ref=dev --base-repo="$BASE_REPO" --code-dir="$TMP/eq"
  [ "$status" -eq 0 ]
  [ -d "$TMP/eq/_demo/mnt-workspaces/demo/.git" ]
  [ "$(manifest_value ref "$TMP/eq/_demo/sbx-base")" = dev ]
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
  assert_usage_error "init: --base-repo 'http://example.com/x.git' is invalid; use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path" init
  run_init --base-ref abc1234
  assert_usage_error "init: --base-ref 'abc1234' looks like a partial commit hash; use the full 40-character hash" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

# --- init: name checks ---

@test "V7-14 an invalid name exits 1 and creates nothing" {
  local n
  for n in Bad 1abc a_b "$(printf 'a%.0s' {1..41})"; do
    run_init --name "$n" --repo "$REPO"
    assert_runtime_error "invalid name '$n': use lowercase letters, digits, and '-'; start with a letter; max 40" ||
      return 1
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 worktrees is a reserved name and creates nothing" {
  run_init --name worktrees --repo "$REPO"
  assert_runtime_error "'worktrees' is reserved"
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 an existing project folder exits 1" {
  mkdir -p "$PROJ"
  run_init --name demo --repo "$REPO"
  assert_runtime_error "$PROJ exists; choose another name or remove it"
  [ -z "$(ls -A "$PROJ")" ]
}

@test "V7-14 an existing symlink as project folder exits 1" {
  mkdir -p "$SBXCTR_CODE_DIR"
  ln -s nowhere "$PROJ"
  run_init --name demo --repo "$REPO"
  assert_runtime_error "$PROJ exists; choose another name or remove it"
  [ "$(readlink "$PROJ")" = nowhere ]
}

# --- init --interactive ---

@test "V7-14 IN-08 --interactive prompts for name and repo, y proceeds" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/demo/.git" ]
  [ -f "$PROJ/sbx-base/MANIFEST" ]
  [[ "$output" == *"Git on this machine: "* ]]
}

@test "V7-14 IN-08 --interactive prompts only for what is missing" {
  run_init_input "$REPO"$'\nYES' --interactive --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/demo/.git" ]
  run_init_input "y" --interactive --dir "$TMP/_other" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/_other/mnt-workspaces/other/.git" ]
}

@test "V7-14 IN-08 --interactive prompts for an empty --name and --repo" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive --name "" --repo ""
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repository (git URL or path): "*"Sandbox name [project]: "* ]]
  [ -d "$PROJ/mnt-workspaces/demo/.git" ]
}

@test "V7-14 IN-08 --interactive n aborts without creating the folder" {
  run_init_input n --interactive --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  [[ "$output" == *"Git on this machine: "* ]]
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

@test "V7-14 IN-08 --interactive an existing folder exits 1 before the plan" {
  mkdir -p "$PROJ"
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [[ "$output" != *"Git on this machine"* ]]
  [ -z "$(ls -A "$PROJ")" ]
}

@test "V7-14 IN-08 --interactive an invalid typed name exits 1" {
  run_init_input "$REPO"$'\nBad\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *Bad* ]]
  [ ! -e "$SBXCTR_CODE_DIR/_Bad" ]
}

@test "V7-14 IN-08 --interactive an empty answer takes the derived name" {
  run_init_input "$REPO"$'\n\ny' --interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"Sandbox name [project]: "* ]]
  [ -d "$SBXCTR_CODE_DIR/_project/mnt-workspaces/project/.git" ]
}

@test "V7-14 IN-08 --interactive no name prompt when --name or --dir is given" {
  run_init_input "y" --interactive --name demo --repo "$REPO"
  [[ "$output" != *"Sandbox name"* ]]
}

# --- init: failures continue ---

@test "V7-14 a failed repo clone reports an error and continues" {
  local bad=$TMP/repos/nope.git
  run_init --name demo --repo "$bad"
  [ "$status" -eq 1 ]
  stderr_has_line "error: cloning $bad failed; clone it manually: git clone -- $bad $PROJ/mnt-workspaces/demo"
  # HN-01: the error line is followed by its hint line
  [ "$(grep -A1 '^error: cloning ' <<<"$stderr" | sed -n 2p | cut -c1-6)" = 'hint: ' ]
  [[ $(grep -E '^  \[fail\] ' <<<"$output") == *mnt-workspaces/demo/* ]] || { echo "$output" >&2; return 1; }
  [ ! -e "$PROJ/mnt-workspaces/demo" ]
  [ "$(cat "$PROJ/.hidden")" = $'mnt-home\nsbx-base\nsbx-local' ]
  [ -f "$PROJ/sbx-base/MANIFEST" ]
  [ -f "$PROJ/sbx-local/SHADOWS" ]
  output_has_line "Next steps:"
}

@test "V7-14 a failed clone and a failed fetch each print an error line" {
  run_init --name demo --repo "$TMP/repos/nope.git" --base-ref v99
  [ "$status" -eq 1 ]
  [ "$(grep -c '^error: ' <<<"$stderr")" -eq 2 ]
  grep -q '^error: cloning ' <<<"$stderr"
  stderr_has_line "error: ref 'v99' not found in $BASE_REPO"
  [ "$(grep -c '^  \[fail\] ' <<<"$output")" -eq 2 ]
  [ ! -e "$PROJ/sbx-base" ]
  output_has_line "Next steps:"
}

@test "V7-14 errors are plain with NO_COLOR or without a terminal" {
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *error* ]]
  [[ "$stderr" != *$'\e['* ]]
  unset NO_COLOR
  chmod -R u+w "$PROJ"
  rm -rf "$PROJ"
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *error* ]]
  [[ "$stderr" != *$'\e['* ]]
}

@test "V7-14 errors are red on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  cd "$TMP"
  run run_in_tty "'$SCRIPT' init --name demo --repo '$TMP/repos/nope.git' </dev/null"
  [ "$status" -eq 1 ]
  [[ "$output" == *$'\e[31m'*nope.git* ]]
}

# --- config file ---

@test "S1 S6 config.toml values are used by init" {
  unset SBXCTR_CODE_DIR
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/_demo/mnt-workspaces/demo/.git" ]
  [ -f "$TMP/fromfile/_demo/sbx-base/MANIFEST" ]
}

@test "S6 the environment beats config.toml" {
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mnt-workspaces/demo/.git" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "S6 an empty environment variable counts as unset" {
  export SBXCTR_CODE_DIR=
  write_conf '[user]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/_demo/mnt-workspaces/demo/.git" ]
}

@test "V7-14 S13 SBXCTR_BASE_REF sets the ref without --base-ref" {
  export SBXCTR_BASE_REF=dev
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "  fetch sbx-base/ from $BASE_REPO at dev"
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

@test "V7-14 SBXCTR_BASE_REF=v7 (the default) leaves base_ref commented" {
  export SBXCTR_BASE_REF=v7
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  run grep -E '^base_ref' "$PROJ/sbxctr.toml"
  [ "$status" -eq 1 ]
  grep -q '^# base_ref = "v7"$' "$PROJ/sbxctr.toml"
}

@test "V7-14 S13 --base-ref beats SBXCTR_BASE_REF" {
  export SBXCTR_BASE_REF=v99
  run_init --name demo --repo "$REPO" --base-ref v7
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "  fetch sbx-base/ from $BASE_REPO at v7"
  [ "$(manifest_value version "$PROJ/sbx-base")" = v7 ]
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
  [ -d "$TMP/fromopt/_demo/mnt-workspaces/demo/.git" ]
  [ ! -e "$PROJ" ]
  run_init --name other --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$SBXCTR_CODE_DIR/_other/mnt-workspaces/other/.git" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "S13.1 code_dir in [project] warns that it belongs in [user] and is skipped" {
  unset SBXCTR_CODE_DIR
  write_conf '[project]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/c"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: 'code_dir' belongs in [user]"* ]]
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
  [ -d "$TMP/fromhome/_demo/mnt-workspaces/demo/.git" ]
}

@test "S4 trims spaces; basic and literal strings both work" {
  unset SBXCTR_CODE_DIR
  write_conf '[user]' "  code_dir   =   \"$TMP/quoted dir\"   # note" \
    '[project]' "base_repo='$BASE_REPO'"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [ -d "$TMP/quoted dir/_demo/mnt-workspaces/demo/.git" ]
  [ -f "$TMP/quoted dir/_demo/sbx-base/MANIFEST" ]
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
  [ -d "$HOME/projects/_demo/mnt-workspaces/demo/.git" ]
  write_conf '[user]' 'code_dir = "~"'
  run_init --name other --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$HOME/_other/mnt-workspaces/other/.git" ]
}

@test "S4 shell syntax stays literal and never runs" {
  unset SBXCTR_CODE_DIR
  local lit='$(touch marker1)`touch marker2`$HOME'
  write_conf '[user]' "code_dir = '$TMP/lit/$lit'"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/lit/$lit/_demo/mnt-workspaces/demo/.git" ]
  [ ! -e "$TMP/marker1" ]
  [ ! -e "$TMP/marker2" ]
}

@test "SY-02 V7-14 init with an invalid base_repo in the user file reports it and fetches nothing" {
  unset SBXCTR_BASE_REPO
  set_user_key project base_repo noslash
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  stderr_has_line "error: base_repo 'noslash' is invalid"
  [ ! -e "$PROJ/sbx-base" ]
}

@test "SY-03 V7-14 HN-05 init with a ref the repo lacks reports it with the fetch hint" {
  export SBXCTR_BASE_REF=v99
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  stderr_has_line "error: ref 'v99' not found in $BASE_REPO"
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
  [ -d "$TMP/fromfile/_demo/mnt-workspaces/demo/.git" ]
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
  [ -d "$TMP/opt/_demo/mnt-workspaces/demo/.git" ]
  [ ! -e "$PROJ" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "OP-07 an empty --code-dir is a usage error" {
  run_init --name demo --repo "$REPO" --code-dir ''
  assert_usage_error 'init: --code-dir needs a value' init
}

@test "OP-08 OP-11 --code-dir excludes --dir and cannot be given twice" {
  run_init --dir "$TMP/_x" --repo "$REPO" --code-dir "$TMP/opt"
  assert_usage_error 'init: --dir and --code-dir exclude each other' init
  run_init --code-dir "$TMP/opt" --repo "$REPO" --dir "$TMP/_x"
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
    ["git@github.com:o/My_Repo.git"]=my-repo
    ["/srv/git/local-repo"]=local-repo
    ["/srv/git/9lives"]=lives
  )
  for r in "${!cases[@]}"; do
    run_init --repo "$r" --code-dir "$TMP/c"
    [[ "$output" == *"Project folder: $TMP/c/_${cases[$r]}"* ]] ||
      { echo "$r: $output" >&2; return 1; }
  done
}

@test "V7-14 an underivable name exits 2 asking for --name" {
  local r
  for r in /srv/9 /srv/worktrees "https://h/o/_.git"; do
    run_init --repo "$r"
    assert_usage_error "init: no name can be derived from '$r'; give --name" init
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 a long derived name is cut to 40 characters" {
  run_init --repo "/srv/$(printf 'a%.0s' {1..39})-bbbbbb" --code-dir "$TMP/c"
  [[ "$output" == "Project folder: $TMP/c/_$(printf 'a%.0s' {1..39})"$'\n'* ]]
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
  [ "$(cat "$HERE/.hidden")" = $'mnt-home\nsbx-base\nsbx-local' ]
  [ -f "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/sbxctr.conf" ]
  [ ! -e "$HERE/.sbxctr" ]
  [ "$(git -C "$HERE/mnt-workspaces/proj" log --format=%s)" = init ]
  run git -C "$HERE/mnt-workspaces/proj" config --local --get worktree.useRelativePaths
  [ -z "$output" ]
  [ -f "$HERE/sbx-base/MANIFEST" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "V7-14 S9 --here writes the same sbxctr.toml as init --name" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  HERE=$TMP/here/_demo
  mkdir -p "$HERE"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  cmp "$PROJ/sbxctr.toml" "$HERE/sbxctr.toml"
  file_has_line "$HERE/sbxctr.toml" '[project]'
  file_has_line "$HERE/sbxctr.toml" '# runtime = "podman"'
}

@test "V7-14 --here with --repo prints the plan before any change" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  local want
  want="Project folder: $HERE
Project name: proj
  create mnt-home/
  create mnt-workspaces/worktrees/
  create sbx-local/SHADOWS
  create .hidden
  create sbxctr.toml (project root marker and config)
  clone mnt-workspaces/proj/ from $REPO
  fetch sbx-base/ from $BASE_REPO at v7"
  [ "$(head -n 9 <<<"$output")" = "$want" ]
  [ "$(sed -n 10p <<<"$output" | cut -c1-21)" = 'Git on this machine: ' ]
}

@test "V7-14 --no-relative-worktrees writes relative_worktrees = off; the plan has no relative worktrees line" {
  run_here --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ]
  [[ $output != *"relative worktrees"* ]]
  grep -qx 'relative_worktrees = "off"' "$HERE/sbxctr.toml"
  run git -C "$HERE/mnt-workspaces/proj" config --local --get worktree.useRelativePaths
  [ "$status" -eq 1 ]
}

@test "V7-14 IN-03 the name of --here is the folder basename without a leading underscore" {
  mkdir -p "$TMP/here/plain"
  HERE=$TMP/here/plain
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "Project name: plain"
  [ -d "$HERE/mnt-workspaces/plain/.git" ]
}

@test "V7-14 IN-03 --here follows symlinks to the physical folder" {
  mkdir -p "$TMP/here/real-proj"
  ln -s real-proj "$TMP/here/link"
  cd "$TMP/here/link"
  run --separate-stderr "$SCRIPT" init --here --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  output_has_line "Project folder: $TMP/here/real-proj"
  output_has_line "Project name: real-proj"
  [ -f "$TMP/here/real-proj/sbxctr.toml" ]
}

@test "V7-14 IN-03 --here with an invalid or reserved name exits 1 and creates nothing" {
  mkdir -p "$TMP/here/Bad" "$TMP/here/_worktrees"
  cd "$TMP/here/Bad"
  sbx init --here --repo "$REPO" </dev/null
  assert_runtime_error "invalid name 'Bad': use lowercase letters, digits, and '-'; start with a letter; max 40"
  [ -z "$(ls -A "$TMP/here/Bad")" ]
  cd "$TMP/here/_worktrees"
  sbx init --here --repo "$REPO" </dev/null
  assert_runtime_error "'worktrees' is reserved"
  [ -z "$(ls -A "$TMP/here/_worktrees")" ]
}

@test "V7-14 IN-02 OP-11 --here excludes --name, --dir, and --code-dir" {
  run_here --name demo
  assert_usage_error 'init: --here and --name exclude each other' init
  cd "$HERE"
  sbx init --name demo --here </dev/null
  assert_usage_error 'init: --name and --here exclude each other' init
  run_here --dir "$TMP/_x"
  assert_usage_error 'init: --here and --dir exclude each other' init
  run_here --code-dir "$TMP/c"
  assert_usage_error 'init: --here and --code-dir exclude each other' init
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 AD-69 the clone block has only the clone command" {
  run_here
  [ "$status" -eq 0 ]
  [ "$(grep -A2 -x 'Clone the repo later:' <<<"$output")" = "Clone the repo later:
  git clone -- <repo-url> $HERE/mnt-workspaces/proj" ] || { echo "$output" >&2; return 1; }
  [[ "$output" != *"config worktree.useRelativePaths true"* ]]
}

@test "V7-14 IN-10 the clone commands are absent when the repo exists or --repo is given" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Clone the repo later"* ]]
  rm "$HERE/sbxctr.toml"
  run_here
  [ "$status" -eq 0 ]
  output_has_line "  keep mnt-workspaces/proj/"
  [[ "$output" != *"Clone the repo later"* ]]
}

@test "V7-14 IN-05 --here refuses an existing sbxctr.toml and changes nothing" {
  printf '# mine\n' >"$HERE/sbxctr.toml"
  local before
  before=$(tree_sum "$HERE")
  run_here --repo "$REPO"
  assert_runtime_error "$HERE/sbxctr.toml exists; init --here never overwrites it"
  [ "$(tree_sum "$HERE")" = "$before" ]
  [ "$(cat "$HERE/sbxctr.toml")" = '# mine' ]
}

@test "V7-14 IN-05 --here refuses an sbxctr.toml symlink too" {
  ln -s nowhere "$HERE/sbxctr.toml"
  run_here --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"$HERE/sbxctr.toml exists; init --here never overwrites it"* ]]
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
  git clone -q "$REPO" "$HERE/mnt-workspaces/proj"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "  keep mnt-home/"
  output_has_line "  keep mnt-workspaces/worktrees/"
  output_has_line "  keep sbx-local/SHADOWS"
  output_has_line "  keep .hidden"
  output_has_line "  keep mnt-workspaces/proj/"
  output_has_line "  create sbxctr.toml (project root marker and config)"
  [[ "$stderr" != *Cloning* ]]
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
  output_has_line "  create sbx-local/SHADOWS"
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

@test "V7-14 IN-08 --here --interactive asks Proceed after the plan; y proceeds" {
  run_here_input y --interactive --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"Proceed? [y/N] "* ]]
  [ -f "$HERE/sbxctr.toml" ]
  [ -d "$HERE/mnt-workspaces/proj/.git" ]
}

@test "V7-14 IN-08 --here --interactive n aborts after printing the plan" {
  run_here_input n --interactive --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_line "Project folder: $HERE"
  [[ "$stderr" == *"sbxctr.sh: aborted"* ]]
  [ -z "$(ls -A "$HERE")" ]
}

@test "V7-14 IN-08 --here --interactive never asks for the repo" {
  run_here_input y --interactive
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"Repository (git URL or path)"* ]]
  [ ! -e "$HERE/mnt-workspaces/proj" ]
  [ -f "$HERE/sbxctr.toml" ]
}

@test "V7-14 --here with a failing repo clone reports it and continues" {
  run_here --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *error*"nope.git"* ]]
  [ ! -e "$HERE/mnt-workspaces/proj" ]
  [ -f "$HERE/sbxctr.toml" ]
  [ -f "$HERE/sbx-base/MANIFEST" ]
}

@test "V7-14 --here with a failing fetch reports it, keeps the clone, and exits 1" {
  run_here --repo "$REPO" --base-ref v99
  [ "$status" -eq 1 ]
  stderr_has_line "error: ref 'v99' not found in $BASE_REPO"
  [ -d "$HERE/mnt-workspaces/proj/.git" ]
  [ -f "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/sbx-base" ]
  [ "$(find "$HERE" -maxdepth 1 -name '.sbx-*' | wc -l)" -eq 0 ]
  output_has_line "Next steps:"
}

@test "V7-14 S1 a project made by --here is found from its folders" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$HERE/mnt-workspaces/proj"
  sbx config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$HERE/sbxctr.toml" ]
  sbx config validate
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "sbxctr.sh: local files OK (0 mounts, 0 shadows)"
}
