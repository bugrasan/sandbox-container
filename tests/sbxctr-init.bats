#!/usr/bin/env bats
# Tests of sbxctr.sh init and the TOML config files (docs/spec-toml-config.md
# S1, S3-S6, S9); clones local bare repos, no network
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup() {
  setup_fixture
  init_fixture
}

# --- init: success ---

@test "init: --name creates the folders and clones both repos" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mounts" ]
  [ -d "$PROJ/worktrees" ]
  [ "$(cat "$PROJ/.hidden")" = mounts ]
  [ -f "$PROJ/sbxctr.conf" ]
  [ ! -e "$PROJ/.sbxctr" ]
  file_has_line "$PROJ/sbxctr.conf" '[project]'
  file_has_line "$PROJ/sbxctr.conf" '# container runtime for top-level commands: podman or docker'
  file_has_line "$PROJ/sbxctr.conf" '# runtime = "podman"'
  [ "$(git -C "$PROJ/demo" log --format=%s)" = init ]
  [ -f "$PROJ/sandbox/sbxctr.sh" ]
  [ -f "$PROJ/sandbox/local/.gitkeep" ]
}

@test "init: lists <dir>/sbxctr.conf in its summary" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$PROJ/sbxctr.conf"* ]]
  [[ "$output" != *".sbxctr"* ]]
}

@test "init: the project file has all six sections and loads cleanly" {
  local s
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  for s in '[general]' '[project]' '[container]' '[container.agent]' \
    '[container.proxy]' '[container.broker]'; do
    file_has_line "$PROJ/sbxctr.conf" "$s"
  done
  cd "$PROJ/sandbox"
  run --separate-stderr "$PROJ/sandbox/sbxctr.sh" cf show
  [ "$status" -eq 0 ]
  [[ "$stderr" != *warning* ]]
}

@test "init: creates a missing code dir" {
  export SBXCTR_CODE_DIR=$TMP/a/b/code
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/a/b/code/_demo/demo/.git" ]
}

@test "init: options work in any order" {
  run_init --repo "$REPO" --no-relative-worktrees --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
}

@test "init: seeds local/ from templates/ and links sandbox-local" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cmp "$PROJ/sandbox/templates/squid.conf" "$PROJ/sandbox/local/squid.conf"
  cmp "$PROJ/sandbox/templates/compose.mounts.yaml" \
    "$PROJ/sandbox/local/compose.mounts.yaml"
  [ -L "$PROJ/sandbox-local" ]
  [ "$(readlink "$PROJ/sandbox-local")" = sandbox/local/ ]
  [ -f "$PROJ/sandbox-local/squid.conf" ]
}

@test "init: the seeded sandbox passes cf check" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ/sandbox"
  run "$PROJ/sandbox/sbxctr.sh" cf check
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
  run git -C "$PROJ/sandbox" status --porcelain
  [ -z "$output" ]
}

@test "init: sets worktree.useRelativePaths in the repo clone" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  run git -C "$PROJ/demo" config --local --get worktree.useRelativePaths
  [ "$status" -eq 0 ]
  [ "$output" = true ]
}

@test "init: --no-relative-worktrees skips the config step" {
  run_init --name demo --repo "$REPO" --no-relative-worktrees
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
  run git -C "$PROJ/demo" config --local --get worktree.useRelativePaths
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "init: prints the summary without asking" {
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

@test "init: clones the default sandbox URL without option, env, or config" {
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

@test "init: -h shows the default sandbox URL" {
  run "$SCRIPT" init -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"default: https://github.com/bugrasan/sandbox-container;"* ]]
}

@test "init: warns about Git older than 2.48 on this machine" {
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

@test "init: prints the next steps" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cd $PROJ/sandbox"* ]]
  [[ "$output" == *"local/squid.conf"* ]]
  [[ "$output" == *"local/compose.mounts.yaml"* ]]
  [[ "$output" == *"sandbox-local/"* ]]
  [[ "$output" == *"./sbxctr.sh pm up --build"* ]]
}

# --- init --dir ---

@test "init: --dir creates the project there and ignores SBXCTR_CODE_DIR" {
  mkdir "$TMP/work"
  run_init --dir "$TMP/work/_proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/_proj/proj/.git" ]
  [ -d "$TMP/work/_proj/sandbox/.git" ]
  [ -L "$TMP/work/_proj/sandbox-local" ]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: a relative --dir is made absolute" {
  mkdir "$TMP/work"
  cd "$TMP/work"
  run "$SCRIPT" init --dir ./_rel --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/_rel/rel/.git" ]
  [[ "$output" == *"cd $TMP/work/_rel/sandbox"* ]]
}

@test "init: --dir with a missing parent exits 1 and creates nothing" {
  run_init --dir "$TMP/nope/_demo" --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$TMP/nope"* ]]
  [ ! -e "$TMP/nope" ]
}

@test "init: --dir without a leading underscore uses the folder name as the name" {
  mkdir "$TMP/work"
  run_init --dir "$TMP/work/proj" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/work/proj/proj/.git" ]
  [ -f "$TMP/work/proj/sbxctr.conf" ]
  cd "$TMP/work/proj/sandbox"
  run "$TMP/work/proj/sandbox/sbxctr.sh" cf show
  [ "$status" -eq 0 ]
  grep -Eq '^name:[[:space:]]+proj$' <<<"$output"
}

@test "init: --dir with an invalid name exits 1" {
  run_init --dir "$TMP/Bad_Name" --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"invalid name 'Bad_Name'"* ]]
  [ ! -e "$TMP/Bad_Name" ]
}

@test "init: a project made by init is found from its folders" {
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  cd "$PROJ/demo"
  run "$PROJ/sandbox/sbxctr.sh" cf show
  [ "$status" -eq 0 ]
  grep -Eq "^project:[[:space:]]+$PROJ\$" <<<"$output"
}

@test "init: --dir with a reserved name exits 1" {
  run_init --dir "$TMP/_sandbox" --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: 'sandbox' is reserved"* ]]
  [ ! -e "$TMP/_sandbox" ]
}

# --- init: usage errors ---

@test "init: --name with --dir exits 2" {
  run_init --name demo --dir "$TMP/_demo2" --repo "$REPO"
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$PROJ" ]
  [ ! -e "$TMP/_demo2" ]
}

@test "init: missing --repo exits 2 without prompting" {
  cd "$TMP"
  run "$SCRIPT" init --name demo <&-
  [ "$status" -eq 2 ]
  assert_usage
  [[ "$output" != *"Bad file descriptor"* && "$output" != *"read error"* ]]
  [ ! -e "$PROJ" ]
}

@test "init: no --name, no --dir, and no derivable name exits 2" {
  cd "$TMP"
  run "$SCRIPT" init --repo "$TMP/9" <&-
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: an empty --repo or --name exits 2 without reading stdin" {
  run_init_input $'demo\n'"$REPO"$'\ny' --name demo --repo ""
  [ "$status" -eq 2 ]
  assert_usage
  [[ "$output" == *"--repo required"* ]]
  [[ "$output" != *"Repository (git URL or path)"* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
  run_init_input $'demo\n'"$REPO"$'\ny' --name "" --repo "$TMP/9"
  [ "$status" -eq 2 ]
  assert_usage
  [[ "$output" == *"--name"* ]]
  [[ "$output" != *"Sandbox name"* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: an option given twice exits 2" {
  run_init --name demo --name other --repo "$REPO"
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: an option without its value exits 2" {
  run_init --name demo --repo
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: an unknown option exits 2" {
  run_init --name demo --repo "$REPO" --bogus
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

# --- init: name checks ---

@test "init: an invalid name exits 1 and creates nothing" {
  local n
  for n in Bad 1abc a_b "$(printf 'a%.0s' {1..41})"; do
    run_init --name "$n" --repo "$REPO"
    [ "$status" -eq 1 ]
    [[ "$output" == *"$n"* ]]
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: a reserved name exits 1 and creates nothing" {
  local n
  for n in sandbox worktrees mounts sandbox-local; do
    run_init --name "$n" --repo "$REPO"
    [ "$status" -eq 1 ]
    [[ "$output" == *"sbxctr.sh: '$n' is reserved"* ]]
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: an existing project folder exits 1" {
  mkdir -p "$PROJ"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [ -z "$(ls -A "$PROJ")" ]
}

@test "init: an existing symlink as project folder exits 1" {
  mkdir -p "$SBXCTR_CODE_DIR"
  ln -s nowhere "$PROJ"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [ "$(readlink "$PROJ")" = nowhere ]
}

# --- init --interactive ---

@test "init --interactive: prompts for name and repo, y proceeds" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
  [ -d "$PROJ/sandbox/.git" ]
  [[ "$output" == *"Git on this machine: "* ]]
}

@test "init --interactive: prompts only for what is missing" {
  run_init_input "$REPO"$'\nYES' --interactive --name demo
  [ "$status" -eq 0 ]
  [ -d "$PROJ/demo/.git" ]
  run_init_input "y" --interactive --dir "$TMP/_other" --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/_other/other/.git" ]
}

@test "init --interactive: prompts for an empty --name and --repo" {
  run_init_input "$REPO"$'\ndemo\ny' --interactive --name "" --repo ""
  [ "$status" -eq 0 ]
  [[ "$output" == *"Repository (git URL or path): "*"Sandbox name [project]: "* ]]
  [ -d "$PROJ/demo/.git" ]
}

@test "init --interactive: n aborts without creating the folder" {
  run_init_input n --interactive --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  [[ "$output" == *"Git on this machine: "* ]]
  [ ! -e "$PROJ" ]
}

@test "init --interactive: end of input aborts" {
  cd "$TMP"
  run "$SCRIPT" init --interactive --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  [ ! -e "$PROJ" ]
}

@test "init --interactive: an existing folder exits 1 before the summary" {
  mkdir -p "$PROJ"
  run_init_input "$REPO"$'\ndemo\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [[ "$output" != *"Git on this machine"* ]]
  [ -z "$(ls -A "$PROJ")" ]
}

@test "init --interactive: an invalid typed name exits 1" {
  run_init_input "$REPO"$'\nBad\ny' --interactive
  [ "$status" -eq 1 ]
  [[ "$output" == *Bad* ]]
  [ ! -e "$SBXCTR_CODE_DIR/_Bad" ]
}

# --- init: failures continue ---

@test "init: a failed repo clone reports an error and continues" {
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

@test "init: a failed sandbox clone reports the cf local and ln -s hints" {
  export SBXCTR_SANDBOX_URL=$TMP/repos/nope.git
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  grep -i error <<<"$output" | grep -q 'nope.git'
  [[ "$output" == *"cd $PROJ/sandbox && ./sbxctr.sh cf local"* ]]
  grep -Eq "ln -s sandbox/local/ ($PROJ/)?sandbox-local" <<<"$output"
  [ -d "$PROJ/demo/.git" ]
  [ ! -e "$PROJ/sandbox-local" ]
}

@test "init: a sandbox without local/ or templates/ reports the hints" {
  make_repo "$TMP/repos/plain.git"
  export SBXCTR_SANDBOX_URL=$TMP/repos/plain.git
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cd $PROJ/sandbox && ./sbxctr.sh cf local"* ]]
  grep -Eq "ln -s sandbox/local/ ($PROJ/)?sandbox-local" <<<"$output"
  [ -d "$PROJ/sandbox/.git" ]
  [ ! -e "$PROJ/sandbox/local" ]
  [ ! -e "$PROJ/sandbox-local" ]
}

@test "init: errors are plain with NO_COLOR or without a terminal" {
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

@test "init: errors are red on a terminal without NO_COLOR" {
  command -v script >/dev/null || skip "script (util-linux) not installed"
  unset NO_COLOR
  cd "$TMP"
  run script -qefc "'$SCRIPT' init --name demo --repo '$TMP/repos/nope.git' </dev/null" /dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *$'\e[31m'*nope.git* ]]
}

# --- config file ---

@test "config: file values are used by init" {
  unset SBXCTR_CODE_DIR SBXCTR_SANDBOX_URL
  write_conf '[general]' "code_dir = \"$TMP/fromfile\"" \
    "sandbox_url = \"$TMP/repos/sandbox.git\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/_demo/demo/.git" ]
  [ -d "$TMP/fromfile/_demo/sandbox/.git" ]
}

@test "config: the environment beats the file" {
  write_conf '[general]' "code_dir = \"$TMP/fromfile\"" \
    "sandbox_url = \"$TMP/nope.git\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$PROJ/sandbox/.git" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "config: an empty environment variable counts as unset" {
  export SBXCTR_CODE_DIR=
  write_conf '[general]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromfile/_demo/demo/.git" ]
}

@test "config: --sandbox-url beats the environment" {
  export SBXCTR_SANDBOX_URL=$TMP/nope.git
  run_init --name demo --repo "$REPO" --sandbox-url "$TMP/repos/sandbox.git"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/sandbox/sbxctr.sh" ]
  [[ "$output" != *"nope.git"* ]]
}

@test "config: --sandbox-url beats the environment and the file" {
  export SBXCTR_SANDBOX_URL=$TMP/nope.git
  write_conf '[general]' "sandbox_url = \"$TMP/nope2.git\""
  run_init --name demo --repo "$REPO" --sandbox-url "$TMP/repos/sandbox.git"
  [ "$status" -eq 0 ]
  [ -f "$PROJ/sandbox/sbxctr.sh" ]
}

@test "config: code_dir precedence is option, then env, then file" {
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

@test "config: code_dir in [project] of the user file warns and is ignored" {
  unset SBXCTR_CODE_DIR
  write_conf '[project]' "code_dir = \"$TMP/fromfile\""
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" \
    --code-dir "$TMP/c" </dev/null
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: "* ]]
  [ ! -e "$TMP/fromfile" ]
  run --separate-stderr "$SCRIPT" init --name other --repo "$REPO" </dev/null
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: "* ]]
  [ ! -e "$TMP/fromfile" ]
}

@test "config: an empty XDG_CONFIG_HOME means ~/.config" {
  unset SBXCTR_CODE_DIR
  export XDG_CONFIG_HOME=
  mkdir -p "$HOME/.config/sbxctr"
  printf '[general]\ncode_dir = "%s"\n' "$TMP/fromhome" \
    >"$HOME/.config/sbxctr/sbxctr.conf"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/fromhome/_demo/demo/.git" ]
}

@test "config: trims spaces; basic and literal strings both work" {
  unset SBXCTR_CODE_DIR SBXCTR_SANDBOX_URL
  write_conf '[general]' "  code_dir   =   \"$TMP/quoted dir\"   # note" \
    "sandbox_url='$TMP/repos/sandbox.git'"
  run_init --name demo --repo "$REPO"
  [ "$status" -eq 0 ]
  [ -d "$TMP/quoted dir/_demo/demo/.git" ]
  [ -d "$TMP/quoted dir/_demo/sandbox/.git" ]
}

@test "config: an unquoted string value warns and is skipped" {
  unset SBXCTR_CODE_DIR
  write_conf '[general]' "code_dir = $TMP/fromfile"
  cd "$TMP"
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" \
    --code-dir "$TMP/c" </dev/null
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $CONF:2: "*"value must be quoted"* ]]
}

@test "config: ~/ and ~ expand to HOME" {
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

@test "config: shell syntax stays literal and never runs" {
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

@test "config: unknown keys and malformed lines warn on stderr and are skipped" {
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

@test "config: a missing file gives no message" {
  [ ! -e "$CONF" ]
  run --separate-stderr "$SCRIPT" init --name demo --repo "$REPO" </dev/null
  [ "$status" -eq 0 ]
  [[ "$stderr" != *sbxctr.conf* ]]
}

# --- init: --code-dir ---

@test "init: --code-dir beats the environment and the file" {
  write_conf '[general]' "code_dir = \"$TMP/fromfile\""
  run_init --name demo --repo "$REPO" --code-dir "$TMP/rel/../opt"
  [ "$status" -eq 0 ]
  [ -d "$TMP/opt/_demo/demo/.git" ]
  [ ! -e "$PROJ" ]
  [ ! -e "$TMP/fromfile" ]
}

@test "init: an empty --code-dir is a usage error" {
  run_init --name demo --repo "$REPO" --code-dir ''
  [ "$status" -eq 2 ]
  [[ "$output" == *"--code-dir needs a value"* ]]
}

@test "init: --code-dir excludes --dir and cannot be given twice" {
  run_init --dir "$TMP/_x" --repo "$REPO" --code-dir "$TMP/opt"
  [ "$status" -eq 2 ]
  assert_usage
  [[ "$output" == *"--code-dir and --dir exclude each other"* ]]
  run_init --name demo --repo "$REPO" --code-dir a --code-dir b
  [ "$status" -eq 2 ]
  [[ "$output" == *"--code-dir given twice"* ]]
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

# --- init: name from the repo ---

@test "init: derives the name from the repo" {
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

@test "init: an underivable name exits 2 asking for --name" {
  local r
  for r in /srv/9 /srv/sandbox "https://h/o/_.git"; do
    run_init --repo "$r"
    [ "$status" -eq 2 ]
    assert_usage
    [[ "$output" == *"--name"* ]]
  done
  [ ! -e "$SBXCTR_CODE_DIR" ]
}

@test "init: a long derived name is cut to 40 characters" {
  run_init --repo "/srv/$(printf 'a%.0s' {1..39})-bbbbbb" --code-dir "$TMP/c"
  [[ "$output" == *"Project folder: $TMP/c/_$(printf 'a%.0s' {1..39})"$'\n'* ]]
}

@test "init --interactive: an empty answer takes the derived name" {
  run_init_input "$REPO"$'\n\ny' --interactive
  [ "$status" -eq 0 ]
  [[ "$output" == *"Sandbox name [project]: "* ]]
  [ -d "$SBXCTR_CODE_DIR/_project/project/.git" ]
}

@test "init --interactive: no name prompt when --name or --dir is given" {
  run_init_input "y" --interactive --name demo --repo "$REPO"
  [[ "$output" != *"Sandbox name"* ]]
}
