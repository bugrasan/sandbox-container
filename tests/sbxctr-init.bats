#!/usr/bin/env bats
# Tests of sbxctr.sh init, init --here, and the TOML config files; rule IDs
# in the test names come from docs/spec-cli.md (IN, OP, ER, H) and
# docs/spec-toml-config.md (S1, S3-S6, S9); clones local bare repos, no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  init_fixture
  CONF=$XDG_CONFIG_HOME/sbxctr/config.toml
  HERE=$TMP/here/_proj
  mkdir -p "$HERE"
}

# Fails unless $output is exactly the two lines of a usage error for topic $2
# (ER-01): "sbxctr.sh: <message>" and "see 'sbxctr.sh help <topic>'"
assert_usage_error() {
  local want
  want=$(printf 'sbxctr.sh: %s\nsee '"'"'sbxctr.sh help%s'"'"'' "$1" "${2:+ $2}")
  [ "$output" = "$want" ] || { echo "got: $output" >&2; return 1; }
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

@test "IN-01 --name creates the folders and clones both repos" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mounts" ]
  [ -d "$PROJ/worktrees" ]
  [ "$(cat "$PROJ/.hidden")" = mounts ]
  [ -f "$PROJ/sbxctr.toml" ]
  [ ! -e "$PROJ/.sbxctr" ]
  [ ! -e "$PROJ/sbxctr.conf" ]
  file_lacks "$PROJ/sbxctr.toml" '[project]'
  file_has_line "$PROJ/sbxctr.toml" '# container runtime for top-level commands: podman or docker'
  file_has_line "$PROJ/sbxctr.toml" '# runtime = "podman"'
  [ "$(git -C "$PROJ/demo" log --format=%s)" = init ]
  [ -f "$PROJ/sandbox/sbxctr.sh" ]
  [ -f "$PROJ/sandbox/local/.gitkeep" ]
}

@test "IN-01 the plan lists <dir>/sbxctr.toml" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "  writes $PROJ/sbxctr.toml (project root marker and config)"
  [[ "$output" != *".sbxctr"* ]]
  [[ "$output" != *"sbxctr.conf"* ]]
}

@test "IN-09 S9 the project file has the header, five sections, and loads cleanly" {
  local s
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  for s in '[general]' '[container]' '[container.agent]' \
    '[container.proxy]' '[container.broker]'; do
    file_has_line "$PROJ/sbxctr.toml" "$s"
  done
  file_has_line "$PROJ/sbxctr.toml" '# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)'
  file_has_line "$PROJ/sbxctr.toml" "# The folder that holds this file is the project root; its name without a leading '_' is the project name"
  file_has_line "$PROJ/sbxctr.toml" '# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default'
  file_has_line "$PROJ/sbxctr.toml" '# runtime = "podman"'
  file_lacks "$PROJ/sbxctr.toml" '# code_dir = '
  file_lacks "$PROJ/sbxctr.toml" '[project]'
  cd "$PROJ/sandbox"
  run --separate-stderr "$PROJ/sandbox/sbxctr.sh" config show
  [ "$status" -eq 0 ]
  [[ "$stderr" != *warning* ]]
}

@test "IN-09 S9 init writes the same file as config gen --project --dry-run" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ/sandbox"
  run --separate-stderr "$PROJ/sandbox/sbxctr.sh" config gen --project --dry-run
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | assert_file_is "$PROJ/sbxctr.toml"
}

@test "IN-01 creates a missing code dir" {
  export SBXCTR_CODE_DIR=$TMP/a/b/code
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/a/b/code/_demo/demo/.git" ]
}

@test "OP-05 init options work in any order" {
  run_init --repo "$REPO" --no-relative-worktrees --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
}

@test "IN-09 seeds local/ from templates/ and links sandbox-local" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cmp "$PROJ/sandbox/templates/squid.conf" "$PROJ/sandbox/local/squid.conf"
  cmp "$PROJ/sandbox/templates/compose.mounts.yaml" \
    "$PROJ/sandbox/local/compose.mounts.yaml"
  [ -L "$PROJ/sandbox-local" ]
  [ "$(readlink "$PROJ/sandbox-local")" = sandbox/local/ ]
  [ -f "$PROJ/sandbox-local/squid.conf" ]
}

@test "IN-09 the seeded sandbox passes config validate" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ/sandbox"
  run "$PROJ/sandbox/sbxctr.sh" config validate
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
  run git -C "$PROJ/sandbox" status --porcelain
  [ -z "$output" ]
}

@test "IN-09 sets worktree.useRelativePaths in the repo clone" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  run git -C "$PROJ/demo" config --local --get worktree.useRelativePaths
  [ "$status" -eq 0 ]
  [ "$output" = true ]
}

@test "IN-09 --no-relative-worktrees skips the config step" {
  run_init --name demo --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
  run git -C "$PROJ/demo" config --local --get worktree.useRelativePaths
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "IN-01 prints the summary without asking" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$PROJ"* ]]
  [[ "$output" == *"$REPO"* ]]
  [[ "$output" == *"$SBXCTR_SANDBOX_URL"* ]]
  local v
  v=$(git --version | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
  grep -Eq "Git on this machine: .*$v" <<<"$output"
  [[ "$output" != *"absolute paths"* ]]
  [[ "$output" != *aborted* ]]
}

@test "IN-01 clones the default sandbox URL without option, env, or config" {
  local url=https://github.com/bugrasan/sandbox-container
  unset SBXCTR_SANDBOX_URL
  # Git rewrites the default URL to the local bare repo: no network
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$TMP/repos/sandbox.git.insteadOf" \
    GIT_CONFIG_VALUE_0=$url
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/sandbox/sbxctr.sh" ]
  output_has_line "  git clone -- $url $PROJ/sandbox"
}

@test "H-08 H-09 H-10 init -h prints the command help on stdout" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "${lines[0]}" = 'Usage: sbxctr.sh init [--here|--name <n>|--dir <p>] [--repo <url>] [options]' ]
  [ -z "$(sed -n 2p <<<"$output")" ]
  [ "$(sed -n 3p <<<"$output")" = 'Create a project folder with the repo and the sandbox clones.' ]
  output_has_line "Options:"
  output_has_line "$(opt_line '--here' 'use the current folder as the project folder')"
  output_has_line "$(opt_line '--name <name>' 'project name; folder is <code-dir>/_<name>')"
  output_has_line "$(opt_line '--dir <path>' 'project folder; name is its basename')"
  output_has_line "$(opt_line '--repo <url>' 'repo to clone (required unless --here)')"
  output_has_line "$(opt_line '--code-dir <path>' 'folder that holds projects; excludes --dir')"
  output_has_line "$(opt_line '--sandbox-url <url>' 'sandbox repo to clone')"
  output_has_line "$(opt_line '--no-relative-worktrees' 'skip git worktree.useRelativePaths')"
  output_has_line "$(opt_line '--interactive' 'ask for missing values and confirm the plan')"
  output_has_line "$(opt_line '-h, --help' 'show this help')"
  [ -z "$(tail -n 2 <<<"$output" | head -n 1)" ]
  [ "$(tail -n 1 <<<"$output")" = 'Exit codes: 0 ok, 1 error, 2 usage' ]
  [ "$(tail -n 3 <<<"$output" | head -n 1)" = "$(opt_line '-h, --help' 'show this help')" ]
}

@test "OP-06 UP-11 init -h wins over every other error and needs no project" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --bogus --name -h
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh init "* ]]
  run --separate-stderr "$SCRIPT" init --here --dir x --help
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh init "* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "H-04 no help text mentions the hidden --rebuild" {
  cd "$TMP"
  run "$SCRIPT" init -h
  [[ "$output" != *--rebuild* ]]
}

@test "IN-01 warns about Git older than 2.48 on this machine" {
  mkdir "$TMP/oldgit"
  cat >"$TMP/oldgit/git" <<EOF
#!/usr/bin/env bash
if [ "\$*" = --version ] || [ "\$*" = version ]; then echo "git version 2.47.1"; exit 0; fi
exec "$REAL_GIT" "\$@"
EOF
  chmod +x "$TMP/oldgit/git"
  PATH="$TMP/oldgit:$PATH" run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Git on this machine: "*"2.47.1"* ]]
  [[ "$output" == *"worktrees will use absolute paths; Git inside the container fails on them"* ]]
}

@test "IN-11 prints the next steps" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cd $PROJ/sandbox"* ]]
  [[ "$output" == *"local/squid.conf"* ]]
  [[ "$output" == *"local/compose.mounts.yaml"* ]]
  [[ "$output" == *"sandbox-local/"* ]]
  [[ "$output" == *"./sbxctr.sh pm up --build"* ]]
}

# --- init --dir ---

@test "IN-01 --dir creates the project there and ignores SBXCTR_CODE_DIR" {
  mkdir "$TMP/work"
  run_init --dir "$TMP/work/_proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/_proj/proj/.git" ]
  [ -d "$TMP/work/_proj/sandbox/.git" ]
  [ -L "$TMP/work/_proj/sandbox-local" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "IN-01 a relative --dir is made absolute" {
  mkdir "$TMP/work"
  cd "$TMP/work"
  run "$SCRIPT" init --dir ./_rel --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/_rel/rel/.git" ]
  [[ "$output" == *"cd $TMP/work/_rel/sandbox"* ]]
}

@test "IN-01 --dir with a missing parent exits 1 and creates nothing" {
  run_init --dir "$TMP/nope/_demo" --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/nope"* ]]
  [ ! -e "$TMP/nope" ]
}

@test "IN-01 --dir without a leading underscore uses the folder name as the name" {
  mkdir -p "$TMP/work"
  run_init --dir "$TMP/work/proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/proj/proj/.git" ]
  [ -f "$TMP/work/proj/sbxctr.toml" ]
  cd "$TMP/work/proj/sandbox"
  run "$TMP/work/proj/sandbox/sbxctr.sh" config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$TMP/work/proj/sbxctr.toml" ]
}

@test "IN-01 --dir with an invalid name exits 1" {
  run_init --dir "$TMP/Bad_Name" --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid name 'Bad_Name'"* ]]
  [ ! -e "$TMP/Bad_Name" ]
}

@test "S1 a project made by init is found from its folders by sbxctr.toml" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ/demo"
  run "$PROJ/sandbox/sbxctr.sh" config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$PROJ/sbxctr.toml" ]
}

@test "IN-01 --dir with a reserved name exits 1" {
  run_init --dir "$TMP/_sandbox" --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: 'sandbox' is reserved"* ]]
  [ ! -e "$TMP/_sandbox" ]
}

# --- init: usage errors ---

@test "OP-11 ER-01 --name with --dir exits 2 without a usage dump" {
  run_init --name demo --dir "$TMP/_demo2" --repo "$REPO"
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --name and --dir exclude each other' init
  [ ! -e "$PROJ" ]
  [ ! -e "$TMP/_demo2" ]
  run_init --dir "$TMP/_demo2" --name demo --repo "$REPO"
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --dir and --name exclude each other' init
}

@test "IN-01 ER-01 missing --repo exits 2 without prompting" {
  cd "$TMP"
  run "$SCRIPT" init --name demo <&-
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --repo required, not empty' init
  [ ! -e "$PROJ" ]
}

@test "IN-01 ER-01 no --name, no --dir, and no derivable name exits 2" {
  cd "$TMP"
  run "$SCRIPT" init --repo "$TMP/9" <&-
  [ "$status" -eq 2 ]
  assert_usage_error "init: no name can be derived from '$TMP/9'; give --name" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "IN-01 an empty --repo or --name exits 2 without reading stdin" {
  run_init_input $'demo\n'"$REPO"$'\ny' --name demo --repo ""
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --repo required, not empty' init
  [ ! -e "$SBXCTR_CODE_DIR" ]
  run_init_input $'demo\n'"$REPO"$'\ny' --name "" --repo "$TMP/9"
  [ "$status" -eq 2 ]
  [[ "$output" == *"--name"* ]]
  [[ "$output" != *"Sandbox name"* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-08 ER-02 an option given twice exits 2" {
  run_init --name demo --name other --repo "$REPO"
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --name given twice' init
  run_init --name demo --repo "$REPO" --interactive --interactive
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --interactive given twice' init
  run_init --name demo --repo "$REPO" --no-relative-worktrees --no-relative-worktrees
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --no-relative-worktrees given twice' init
  run_here --here
  [ "$status" -eq 2 ]
  [[ "$stderr" == "sbxctr.sh: init: --here given twice"* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-07 ER-02 an option without its value exits 2" {
  run_init --name demo --repo
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --repo needs a value' init
  run_init --name demo --repo "$REPO" --sandbox-url
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --sandbox-url needs a value' init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-02 ER-02 an unknown option exits 2" {
  run_init --name demo --repo "$REPO" --bogus
  [ "$status" -eq 2 ]
  assert_usage_error "init: unknown option '--bogus'" init
  run_init --name demo --repo "$REPO" -x
  [ "$status" -eq 2 ]
  assert_usage_error "init: unknown option '-x'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-02 clustered short options and -v after the command are unknown" {
  run_init --name demo --repo "$REPO" -hx
  [ "$status" -eq 2 ]
  assert_usage_error "init: unknown option '-hx'" init
  run_init --name demo --repo "$REPO" -v
  [ "$status" -eq 2 ]
  assert_usage_error "init: unknown option '-v'" init
}

@test "OP-04 an abbreviated long option is an unknown option" {
  run_init --nam demo --repo "$REPO"
  [ "$status" -eq 2 ]
  assert_usage_error "init: unknown option '--nam'" init
  run_init --name demo --rep "$REPO"
  [ "$status" -eq 2 ]
  assert_usage_error "init: unknown option '--rep'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-03 long options accept --opt=value" {
  run_init --name=demo --repo="$REPO" --sandbox-url="$SBXCTR_SANDBOX_URL" \
    --code-dir="$TMP/eq"
  [ "$status" -eq 0 ]
  [ -d "$TMP/eq/_demo/demo/.git" ]
  [ -d "$TMP/eq/_demo/sandbox/.git" ]
}

@test "OP-03 ER-02 an unknown --opt=value reports the token without the value" {
  run_init --name demo --repo "$REPO" --bogus=1
  [ "$status" -eq 2 ]
  assert_usage_error "init: unknown option '--bogus'" init
}

@test "OP-10 init takes no operands" {
  run_init --name demo --repo "$REPO" extra
  [ "$status" -eq 2 ]
  assert_usage_error "init: unexpected argument 'extra'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "OP-05 options end at --" {
  run_init --name demo --repo "$REPO" -- extra
  [ "$status" -eq 2 ]
  assert_usage_error "init: unexpected argument 'extra'" init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

# --- init: name checks ---

@test "IN-01 an invalid name exits 1 and creates nothing" {
  local n
  for n in Bad 1abc a_b "$(printf 'a%.0s' {1..41})"; do
    run_init --name "$n" --repo "$REPO"
    [ "$status" -eq 1 ]
    [[ "$output" == *"$n"* ]]
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "IN-01 a reserved name exits 1 and creates nothing" {
  local n
  for n in sandbox worktrees mounts sandbox-local; do
    run_init --name "$n" --repo "$REPO"
    [ "$status" -eq 1 ]
    [[ "$output" == *"sbxctr.sh: '$n' is reserved"* ]]
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "IN-01 an existing project folder exits 1" {
  mkdir -p "$PROJ"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [ -z "$(ls -A "$PROJ")" ]
}

@test "IN-01 an existing symlink as project folder exits 1" {
  mkdir -p "$SBXCTR_CODE_DIR"
  ln -s nowhere "$PROJ"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [ "$(readlink "$PROJ")" = nowhere ]
}

# --- init --interactive ---

@test "IN-08 --interactive prompts for name and repo, y proceeds" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
  [ -d "$PROJ/sandbox/.git" ]
  [[ "$output" == *"Git on this machine: "* ]]
}

@test "IN-08 --interactive prompts only for what is missing" {
  run_init_input "$REPO"$'\nYES' --interactive --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
  run_init_input "y" --interactive --dir "$TMP/_other" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/_other/other/.git" ]
}

@test "IN-08 --interactive prompts for an empty --name and --repo" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive --name "" --repo ""
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repository (git URL or path): "*"Sandbox name [project]: "* ]]
  [ -d "$PROJ/demo/.git" ]
}

@test "IN-08 --interactive n aborts without creating the folder" {
  run_init_input n --interactive --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  [[ "$output" == *"Git on this machine: "* ]]
  [ ! -e "$PROJ" ]
}

@test "IN-08 --interactive end of input aborts" {
  cd "$TMP"
  run "$SCRIPT" init --interactive --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  [ ! -e "$PROJ" ]
}

@test "IN-08 --interactive an existing folder exits 1 before the summary" {
  mkdir -p "$PROJ"
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [[ "$output" != *"Git on this machine"* ]]
  [ -z "$(ls -A "$PROJ")" ]
}

@test "IN-08 --interactive an invalid typed name exits 1" {
  run_init_input "$REPO"$'\nBad\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *Bad* ]]
  [ ! -e "$SBXCTR_CODE_DIR/_Bad" ]
}

# --- init: failures continue ---

@test "IN-09 a failed repo clone reports an error and continues" {
  local bad=$TMP/repos/nope.git
  run_init --name demo --repo "$bad"
  [ "$status" -eq 1 ]
  grep -i error <<<"$output" | grep -q 'nope.git'
  [[ "$output" == *"git clone"*"$bad"*"$PROJ/demo"* ]]
  [ ! -e "$PROJ/demo" ]
  [ "$(cat "$PROJ/.hidden")" = mounts ]
  [ -d "$PROJ/sandbox/.git" ]
  [ -f "$PROJ/sandbox/local/squid.conf" ]
  [ -L "$PROJ/sandbox-local" ]
}

@test "IN-01 IN-09 a failed sandbox clone reports the config policy and ln -s hints" {
  export SBXCTR_SANDBOX_URL=$TMP/repos/nope.git
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  grep -i error <<<"$output" | grep -q 'nope.git'
  [[ "$output" == *"cd $PROJ/sandbox && ./sbxctr.sh config policy"* ]]
  [[ "$output" != *"cf local"* ]]
  grep -Eq "ln -s sandbox/local/ ($PROJ/)?sandbox-local" <<<"$output"
  [ -d "$PROJ/demo/.git" ]
  [ ! -e "$PROJ/sandbox-local" ]
}

@test "IN-01 a sandbox without local/ or templates/ reports the hints" {
  make_repo "$TMP/repos/plain.git"
  export SBXCTR_SANDBOX_URL=$TMP/repos/plain.git
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cd $PROJ/sandbox && ./sbxctr.sh config policy"* ]]
  [[ "$output" != *"cf local"* ]]
  grep -Eq "ln -s sandbox/local/ ($PROJ/)?sandbox-local" <<<"$output"
  [ -d "$PROJ/sandbox/.git" ]
  [ ! -e "$PROJ/sandbox/local" ]
  [ ! -e "$PROJ/sandbox-local" ]
}

@test "IN-09 errors are plain with NO_COLOR or without a terminal" {
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$output" == *error* ]]
  [[ "$output" != *$'\e['* ]]
  unset NO_COLOR
  rm -rf "$PROJ"
  run_init --name demo --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$output" == *error* ]]
  [[ "$output" != *$'\e['* ]]
}

@test "IN-09 errors are red on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script not installed"
  unset NO_COLOR
  cd "$TMP"
  run run_in_tty "'$SCRIPT' init --name demo --repo '$TMP/repos/nope.git' </dev/null"
  [ "$status" -eq 1 ]
  [[ "$output" == *$'\e[31m'*nope.git* ]]
}

# --- config file ---

@test "S1 S6 config.toml values are used by init" {
  unset SBXCTR_CODE_DIR SBXCTR_SANDBOX_URL
  write_conf '[general]' "code_dir = \"$TMP/fromfile\"" \
    "sandbox_url = \"$TMP/repos/sandbox.git\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/_demo/demo/.git" ]
  [ -d "$TMP/fromfile/_demo/sandbox/.git" ]
}

@test "S6 the environment beats config.toml" {
  write_conf '[general]' "code_dir = \"$TMP/fromfile\"" \
    "sandbox_url = \"$TMP/nope.git\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$PROJ/sandbox/.git" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "S6 an empty environment variable counts as unset" {
  export SBXCTR_CODE_DIR=
  write_conf '[general]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/_demo/demo/.git" ]
}

@test "S6 --sandbox-url beats the environment" {
  export SBXCTR_SANDBOX_URL=$TMP/nope.git
  run_init --name demo --repo "$REPO" --sandbox-url "$TMP/repos/sandbox.git"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/sandbox/sbxctr.sh" ]
  [[ "$output" != *"nope.git"* ]]
}

@test "S6 --sandbox-url beats the environment and the file" {
  export SBXCTR_SANDBOX_URL=$TMP/nope.git
  write_conf '[general]' "sandbox_url = \"$TMP/nope2.git\""
  run_init --name demo --repo "$REPO" --sandbox-url "$TMP/repos/sandbox.git"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/sandbox/sbxctr.sh" ]
}

@test "S6 code_dir precedence is option, then env, then file" {
  write_conf '[general]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/fromopt"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromopt/_demo/demo/.git" ]
  [ ! -e "$PROJ" ]
  run_init --name other --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$SBXCTR_CODE_DIR/_other/other/.git" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "S2 a [project] header is an unknown section: warns and skips its keys" {
  unset SBXCTR_CODE_DIR
  write_conf '[project]' "code_dir = \"$TMP/fromfile\""
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" \
    --code-dir "$TMP/c" </dev/null
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:1: "* ]]
  [ ! -e "$TMP/fromfile" ]
  run --separate-stderr "$SCRIPT" init --name other --repo "$REPO" </dev/null
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:1: "* ]]
  [ ! -e "$TMP/fromfile" ]
}

@test "S1 the old user file sbxctr.conf is not read" {
  unset SBXCTR_CODE_DIR
  mkdir -p "$XDG_CONFIG_HOME/sbxctr"
  printf '[general]\ncode_dir = "%s"\n' "$TMP/fromold" \
    >"$XDG_CONFIG_HOME/sbxctr/sbxctr.conf"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [ ! -e "$TMP/fromold" ]
  [[ "$stderr" != *sbxctr.conf* ]]
}

@test "S1 an empty XDG_CONFIG_HOME means ~/.config" {
  unset SBXCTR_CODE_DIR
  export XDG_CONFIG_HOME=
  mkdir -p "$HOME/.config/sbxctr"
  printf '[general]\ncode_dir = "%s"\n' "$TMP/fromhome" \
    >"$HOME/.config/sbxctr/config.toml"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromhome/_demo/demo/.git" ]
}

@test "S4 trims spaces; basic and literal strings both work" {
  unset SBXCTR_CODE_DIR SBXCTR_SANDBOX_URL
  write_conf '[general]' "  code_dir   =   \"$TMP/quoted dir\"   # note" \
    "sandbox_url='$TMP/repos/sandbox.git'"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/quoted dir/_demo/demo/.git" ]
  [ -d "$TMP/quoted dir/_demo/sandbox/.git" ]
}

@test "S4 an unquoted string value warns and is skipped" {
  unset SBXCTR_CODE_DIR
  write_conf '[general]' "code_dir = $TMP/fromfile"
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" \
    --code-dir "$TMP/c" </dev/null
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: "*"value must be quoted"* ]]
}

@test "S4 ~/ and ~ expand to HOME" {
  unset SBXCTR_CODE_DIR
  write_conf '[general]' 'code_dir = "~/projects"'
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$HOME/projects/_demo/demo/.git" ]
  write_conf '[general]' 'code_dir = "~"'
  run_init --name other --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$HOME/_other/other/.git" ]
}

@test "S4 shell syntax stays literal and never runs" {
  unset SBXCTR_SANDBOX_URL
  write_conf '[general]' \
    "sandbox_url = '\$(touch $TMP/marker1)\`touch $TMP/marker2\`\$HOME'"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"\$(touch $TMP/marker1)\`touch $TMP/marker2\`\$HOME"* ]]
  [ ! -e "$TMP/marker1" ]
  [ ! -e "$TMP/marker2" ]
  [ -d "$PROJ/demo/.git" ]
}

@test "S4 CF-07 unknown keys and malformed lines warn on stderr and are skipped" {
  unset SBXCTR_CODE_DIR
  write_conf '# comment' '   # indented comment' '' '[general]' \
    "code_dir = \"$TMP/fromfile\"" 'bogus = 1' 'not a pair' \
    '[bogus]' 'code_dir = "/elsewhere"'
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/_demo/demo/.git" ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:6: "* ]]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:7: "* ]]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:8: "* ]]
  [ ! -e /elsewhere ]
}

@test "S1 a missing config.toml gives no message" {
  [ ! -e "$CONF" ]
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [[ "$stderr" != *config.toml* ]]
}

# --- init: --code-dir ---

@test "S6 --code-dir beats the environment and the file" {
  write_conf '[general]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/rel/../opt"
  [ "$status" -eq 0 ]
  [ -d "$TMP/opt/_demo/demo/.git" ]
  [ ! -e "$PROJ" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "OP-07 an empty --code-dir is a usage error" {
  run_init --name demo --repo "$REPO" --code-dir ''
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --code-dir needs a value' init
}

@test "OP-08 OP-11 --code-dir excludes --dir and cannot be given twice" {
  run_init --dir "$TMP/_x" --repo "$REPO" --code-dir "$TMP/opt"
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --dir and --code-dir exclude each other' init
  run_init --code-dir "$TMP/opt" --repo "$REPO" --dir "$TMP/_x"
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --code-dir and --dir exclude each other' init
  run_init --name demo --repo "$REPO" --code-dir a --code-dir b
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --code-dir given twice' init
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

# --- init: name from the repo ---

@test "IN-01 derives the name from the repo" {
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
    [[ "$output" == *"Project folder: $TMP/c/_${cases[$r]}"* ]]
  done
}

@test "IN-01 an underivable name exits 2 asking for --name" {
  local r
  for r in /srv/9 /srv/sandbox "https://h/o/_.git"; do
    run_init --repo "$r"
    [ "$status" -eq 2 ]
    assert_usage_error "init: no name can be derived from '$r'; give --name" init
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "IN-01 a long derived name is cut to 40 characters" {
  run_init --repo "/srv/$(printf 'a%.0s' {1..39})-bbbbbb" --code-dir "$TMP/c"
  [[ "$output" == *"Project folder: $TMP/c/_$(printf 'a%.0s' {1..39})"$'\n'* ]]
}

@test "IN-08 --interactive an empty answer takes the derived name" {
  run_init_input "$REPO"$'\n\ny' --interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"Sandbox name [project]: "* ]]
  [ -d "$SBXCTR_CODE_DIR/_project/project/.git" ]
}

@test "IN-08 --interactive no name prompt when --name or --dir is given" {
  run_init_input "y" --interactive --name demo --repo "$REPO"
  [[ "$output" != *"Sandbox name"* ]]
}

# --- removed names ---

@test "OP-09 mark is a plain unknown command" {
  cd "$TMP"
  run "$SCRIPT" mark
  [ "$status" -eq 2 ]
  assert_usage_error "unknown command 'mark'" ''
  run "$SCRIPT" mark --force
  [ "$status" -eq 2 ]
  assert_usage_error "unknown command 'mark'" ''
  [ ! -e "$TMP/sbxctr.toml" ]
  [ ! -e "$TMP/sbxctr.conf" ]
}

# --- init --here ---

@test "IN-03 IN-09 --here with --repo fills the current folder" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$HERE/mounts" ]
  [ -d "$HERE/worktrees" ]
  [ "$(cat "$HERE/.hidden")" = mounts ]
  [ -f "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/sbxctr.conf" ]
  [ ! -e "$HERE/.sbxctr" ]
  [ "$(git -C "$HERE/proj" log --format=%s)" = init ]
  run git -C "$HERE/proj" config --local --get worktree.useRelativePaths
  [ "$output" = true ]
  [ -d "$HERE/sandbox/.git" ]
  cmp "$HERE/sandbox/templates/squid.conf" "$HERE/sandbox/local/squid.conf"
  cmp "$HERE/sandbox/templates/compose.mounts.yaml" \
    "$HERE/sandbox/local/compose.mounts.yaml"
  [ -L "$HERE/sandbox-local" ]
  [ "$(readlink "$HERE/sandbox-local")" = sandbox/local/ ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "IN-09 --here writes the same sbxctr.toml as init --name" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  cmp "$PROJ/sbxctr.toml" "$HERE/sbxctr.toml"
  file_lacks "$HERE/sbxctr.toml" '[project]'
  file_has_line "$HERE/sbxctr.toml" '# runtime = "podman"'
}

@test "IN-07 --here prints the plan before any change" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  local want
  want="Project folder: $HERE
Project name: proj
  create mounts/
  create worktrees/
  create .hidden
  create sbxctr.toml (project root marker and config)
  clone proj/ from $REPO
  clone sandbox/ from $SBXCTR_SANDBOX_URL
  create sandbox/local/ files (missing ones)
  create sandbox-local symlink"
  [ "$(head -n 10 <<<"$output")" = "$want" ]
  output_has_line "relative worktrees: git -C $HERE/proj config worktree.useRelativePaths true"
  grep -q '^Git on this machine: ' <<<"$output"
}

@test "IN-07 --no-relative-worktrees says skipped in the --here plan" {
  run_here --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ]
  output_has_line "relative worktrees: skipped"
  run git -C "$HERE/proj" config --local --get worktree.useRelativePaths
  [ "$status" -eq 1 ]
}

@test "IN-03 the name of --here is the folder basename without a leading underscore" {
  mkdir -p "$TMP/here/plain"
  HERE=$TMP/here/plain
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "Project name: plain"
  [ -d "$HERE/plain/.git" ]
}

@test "IN-03 --here follows symlinks to the physical folder" {
  mkdir -p "$TMP/here/real-proj"
  ln -s real-proj "$TMP/here/link"
  cd "$TMP/here/link"
  run --separate-stderr "$SCRIPT" init --here --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  output_has_line "Project folder: $TMP/here/real-proj"
  output_has_line "Project name: real-proj"
  [ -f "$TMP/here/real-proj/sbxctr.toml" ]
}

@test "IN-03 --here with an invalid or reserved name exits 1 and creates nothing" {
  mkdir -p "$TMP/here/Bad" "$TMP/here/_sandbox"
  cd "$TMP/here/Bad"
  run "$SCRIPT" init --here --repo "$REPO" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: invalid name 'Bad'"* ]]
  [ -z "$(ls -A "$TMP/here/Bad")" ]
  cd "$TMP/here/_sandbox"
  run "$SCRIPT" init --here --repo "$REPO" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: 'sandbox' is reserved"* ]]
  [ -z "$(ls -A "$TMP/here/_sandbox")" ]
}

@test "IN-02 OP-11 --here excludes --name, --dir, and --code-dir" {
  run_here --name demo
  [ "$status" -eq 2 ]
  output=$stderr assert_usage_error 'init: --here and --name exclude each other' init
  cd "$HERE"
  run "$SCRIPT" init --name demo --here </dev/null
  [ "$status" -eq 2 ]
  assert_usage_error 'init: --name and --here exclude each other' init
  run_here --dir "$TMP/_x"
  [ "$status" -eq 2 ]
  output=$stderr assert_usage_error 'init: --here and --dir exclude each other' init
  run_here --code-dir "$TMP/c"
  [ "$status" -eq 2 ]
  output=$stderr assert_usage_error 'init: --here and --code-dir exclude each other' init
  [ -z "$(ls -A "$HERE")" ]
}

@test "IN-04 --here without --repo needs none and clones only the sandbox" {
  run_here
  [ "$status" -eq 0 ]
  [ ! -e "$HERE/proj" ]
  [ -d "$HERE/sandbox/.git" ]
  [ -f "$HERE/sbxctr.toml" ]
  [ -L "$HERE/sandbox-local" ]
  [ -f "$HERE/sandbox/local/squid.conf" ]
}

@test "IN-07 IN-10 --here without --repo skips the repo and prints the clone commands" {
  run_here
  [ "$status" -eq 0 ]
  output_has_line "  skip proj/ (no --repo; see the commands below)"
  [[ "$output" != *"  clone proj/"* ]]
  local want
  want="Clone the repo later:
  git clone -- <repo-url> $HERE/proj
  git -C $HERE/proj config worktree.useRelativePaths true"
  [[ "$output" == *"$want"* ]]
  # the clone commands come after the folder steps and before Next steps
  [[ "$output" == *"Clone the repo later:"*"Next steps:"* ]]
}

@test "IN-10 --no-relative-worktrees omits the second clone command" {
  run_here --no-relative-worktrees
  [ "$status" -eq 0 ]
  output_has_line "Clone the repo later:"
  output_has_line "  git clone -- <repo-url> $HERE/proj"
  [[ "$output" != *"git -C $HERE/proj config worktree.useRelativePaths true"* ]]
}

@test "IN-10 the clone commands are absent when proj/ exists or --repo is given" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Clone the repo later"* ]]
  rm "$HERE/sbxctr.toml"
  run_here
  [ "$status" -eq 0 ]
  output_has_line "  keep proj/"
  [[ "$output" != *"Clone the repo later"* ]]
}

@test "IN-04 --here honors --sandbox-url" {
  make_repo "$TMP/repos/other.git" "$SBX"
  run_here --repo "$REPO" --sandbox-url "$TMP/repos/other.git"
  [ "$status" -eq 0 ]
  output_has_line "  clone sandbox/ from $TMP/repos/other.git"
  [ "$(git -C "$HERE/sandbox" remote get-url origin)" = "$TMP/repos/other.git" ]
}

@test "IN-05 --here refuses an existing sbxctr.toml and changes nothing" {
  printf '# mine\n' >"$HERE/sbxctr.toml"
  local before
  before=$(tree_sum "$HERE")
  run_here --repo "$REPO"
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: $HERE/sbxctr.toml exists; init --here never overwrites it" ]
  [ "$(tree_sum "$HERE")" = "$before" ]
  [ "$(cat "$HERE/sbxctr.toml")" = '# mine' ]
}

@test "IN-05 --here refuses an sbxctr.toml symlink too" {
  ln -s nowhere "$HERE/sbxctr.toml"
  run_here --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"$HERE/sbxctr.toml exists; init --here never overwrites it"* ]]
  [ "$(readlink "$HERE/sbxctr.toml")" = nowhere ]
  [ ! -e "$HERE/mounts" ]
}

@test "IN-05 a leftover .sbxctr or sbxctr.conf does not count and stays untouched" {
  printf '# old\n' >"$HERE/.sbxctr"
  printf '# old conf\n' >"$HERE/sbxctr.conf"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -f "$HERE/sbxctr.toml" ]
  [ "$(cat "$HERE/.sbxctr")" = '# old' ]
  [ "$(cat "$HERE/sbxctr.conf")" = '# old conf' ]
}

@test "IN-06 --here dies before any change when mounts is a file" {
  : >"$HERE/mounts"
  run_here
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"$HERE/mounts exists and is not a folder"* ]]
  [ ! -e "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/worktrees" ]
}

@test "IN-06 --here dies when .hidden is a folder" {
  mkdir "$HERE/.hidden"
  run_here
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"$HERE/.hidden exists and is a folder"* ]]
  [ ! -e "$HERE/sbxctr.toml" ]
}

@test "IN-06 --here keeps every existing item untouched" {
  mkdir -p "$HERE/mounts" "$HERE/worktrees"
  : >"$HERE/mounts/data.txt"
  printf 'custom\n' >"$HERE/.hidden"
  git clone -q "$REPO" "$HERE/proj"
  git clone -q "$SBXCTR_SANDBOX_URL" "$HERE/sandbox"
  mkdir -p "$HERE/sandbox/local"
  printf 'my squid\n' >"$HERE/sandbox/local/squid.conf"
  printf 'my mounts\n' >"$HERE/sandbox/local/compose.mounts.yaml"
  ln -s sandbox/local/ "$HERE/sandbox-local"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "  keep mounts/"
  output_has_line "  keep worktrees/"
  output_has_line "  keep .hidden"
  output_has_line "  keep proj/"
  output_has_line "  keep sandbox/"
  output_has_line "  keep sandbox/local/ files"
  output_has_line "  keep sandbox-local symlink"
  output_has_line "  create sbxctr.toml (project root marker and config)"
  [[ "$stderr" != *Cloning* ]]
  [ "$(cat "$HERE/.hidden")" = custom ]
  [ -f "$HERE/mounts/data.txt" ]
  [ "$(cat "$HERE/sandbox/local/squid.conf")" = 'my squid' ]
  [ "$(cat "$HERE/sandbox/local/compose.mounts.yaml")" = 'my mounts' ]
  [ "$(readlink "$HERE/sandbox-local")" = sandbox/local/ ]
  [ -f "$HERE/sbxctr.toml" ]
}

@test "IN-06 IN-09 --here copies only the missing local file" {
  git clone -q "$SBXCTR_SANDBOX_URL" "$HERE/sandbox"
  printf 'my squid\n' >"$HERE/sandbox/local/squid.conf"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "  create sandbox/local/ files (missing ones)"
  [ "$(cat "$HERE/sandbox/local/squid.conf")" = 'my squid' ]
  cmp "$HERE/sandbox/templates/compose.mounts.yaml" \
    "$HERE/sandbox/local/compose.mounts.yaml"
}

@test "IN-06 --here works in a folder that already holds other files" {
  printf 'notes\n' >"$HERE/notes.txt"
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  [ "$(cat "$HERE/notes.txt")" = notes ]
  [ -f "$HERE/sbxctr.toml" ]
}

@test "IN-08 --here --interactive asks Proceed after the plan; y proceeds" {
  run_here_input y --interactive --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"Proceed? [y/N] "* ]]
  [ -f "$HERE/sbxctr.toml" ]
  [ -d "$HERE/proj/.git" ]
}

@test "IN-08 --here --interactive n aborts after printing the plan" {
  run_here_input n --interactive --repo "$REPO"
  [ "$status" -eq 1 ]
  output_has_line "Project folder: $HERE"
  [[ "$stderr" == *"sbxctr.sh: aborted"* ]]
  [ -z "$(ls -A "$HERE")" ]
}

@test "IN-08 --here --interactive never asks for the repo" {
  run_here_input y --interactive
  [ "$status" -eq 0 ]
  [[ "$stderr" != *"Repository (git URL or path)"* ]]
  [ ! -e "$HERE/proj" ]
  [ -f "$HERE/sbxctr.toml" ]
}

@test "IN-09 --here with a failing repo clone reports it and continues" {
  run_here --repo "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *error*"nope.git"* ]]
  [ ! -e "$HERE/proj" ]
  [ -f "$HERE/sbxctr.toml" ]
  [ -d "$HERE/sandbox/.git" ]
  [ -L "$HERE/sandbox-local" ]
}

@test "IN-09 --here with a failing sandbox clone reports the config policy hint" {
  run_here --repo "$REPO" --sandbox-url "$TMP/repos/nope.git"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"cd $HERE/sandbox && ./sbxctr.sh config policy"* ]]
  [ -d "$HERE/proj/.git" ]
  [ -f "$HERE/sbxctr.toml" ]
  [ ! -e "$HERE/sandbox-local" ]
}

@test "IN-11 --here prints the next steps" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  output_has_line "Next steps:"
  [[ "$output" == *"cd $HERE/sandbox"* ]]
  [[ "$output" == *"./sbxctr.sh pm up --build"* ]]
}

@test "IN-12 S1 a project made by --here is found from its folders" {
  run_here --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$HERE/proj"
  run "$HERE/sandbox/sbxctr.sh" config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$HERE/sbxctr.toml" ]
  cd "$HERE/sandbox"
  run "$HERE/sandbox/sbxctr.sh" config validate
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}
