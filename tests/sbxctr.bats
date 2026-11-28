#!/usr/bin/env bats
# Tests of sbxctr.sh (spec-sbxctr.md section 6); no container engine needed
# shellcheck disable=SC2030,SC2031

load sbxctr-helpers

setup() {
  setup_fixture
}

# --- help and version ---

@test "cli: -h exits 0 and lists init, pm, dk, and cf" {
  run "$SCRIPT" -h
  [ "$status" -eq 0 ]
  assert_usage
  [[ "$output" == *docker-compose* ]]
  [[ "$output" == *"not implemented"* ]]
}

@test "cli: -v prints version 3" {
  run "$SCRIPT" -v
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh version 3" ]
}

@test "cli: no args prints usage and exits 2" {
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  assert_usage
}

@test "cli: unknown group prints usage and exits 2" {
  run "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  assert_usage
}

@test "cli: pm bogus prints usage and exits 2" {
  run "$SCRIPT" pm bogus
  [ "$status" -eq 2 ]
  assert_usage
  no_compose_call
}

@test "cli: pm ps extra prints usage and exits 2" {
  run "$SCRIPT" pm ps extra
  [ "$status" -eq 2 ]
  assert_usage
  no_compose_call
}

@test "cli: pm up --build is accepted" {
  run "$SCRIPT" pm up --build
  [ "$status" -eq 0 ]
  [[ "$output" != *Usage* ]]
  compose_call | grep -q '^docker-compose up '
}

# --- dk ---

@test "dk: up exits 1 with not-implemented message" {
  run "$SCRIPT" dk up
  [ "$status" -eq 1 ]
  [[ "$output" == *"dk (Docker) is not implemented yet"* ]]
  no_compose_call
}

# --- project context ---

@test "context: parent folder without underscore exits 1" {
  mv "$DEMO" "$TMP/demo"
  run "$TMP/demo/sandbox/sbxctr.sh" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"parent folder 'demo' must be named _<name>"* ]]
  no_compose_call
}

@test "context: parent folder _Bad_Name exits 1" {
  mv "$DEMO" "$TMP/_Bad_Name"
  run "$TMP/_Bad_Name/sandbox/sbxctr.sh" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"parent folder '_Bad_Name' must be named _<name>"* ]]
  no_compose_call
}

@test "context: a reserved name exits 1 and skips compose" {
  local n dir=$DEMO
  for n in sandbox worktrees mounts sandbox-local; do
    mv "$dir" "$TMP/_$n"
    dir=$TMP/_$n
    run "$dir/sandbox/sbxctr.sh" pm ps
    [ "$status" -eq 1 ]
    [[ "$output" == *"sbxctr.sh: '$n' is reserved"* ]]
  done
  no_compose_call
}

@test "context: missing local/ exits 1 with mkdir and init hint" {
  rmdir "$SBX/local"
  run "$SCRIPT" pm ps
  [ "$status" -eq 1 ]
  [[ "$output" == *"mkdir $SBX/local"* ]]
  [[ "$output" == *"sbxctr.sh init"* ]]
  no_compose_call
}

@test "context: a copy outside sandbox/ exits 1 and writes nothing" {
  local copy=$DEMO/demo cmd
  rsync -a "$SBX/" "$copy/"
  for cmd in "cf show" "pm up"; do
    # shellcheck disable=SC2086
    run "$copy/sbxctr.sh" $cmd
    [ "$status" -eq 1 ]
    [[ "$output" == *"_<name>/sandbox"* ]]
    [[ "$output" != *"mkdir"* ]]
  done
  no_compose_call
  [ ! -e "$copy/local/compose.automounts.yaml" ]
  [ ! -e "$AUTO_FILE" ]
}

# --- pm: compose call and exports ---

@test "pm: ps runs docker-compose ps -a without -f options" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "ps -a" ]
}

@test "pm: ps exports SBX_NAME, AGENT_UID, and DOCKER_HOST" {
  export AGENT_UID=4242
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBX_NAME)" = demo ]
  [ "$(compose_var AGENT_UID)" = 1000 ]
  [ "$(compose_var DOCKER_HOST)" = "unix://$XDG_RUNTIME_DIR/podman/podman.sock" ]
}

@test "pm: ps exports COMPOSE_FILE starting with the base and podman files" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  local cf
  cf=$(compose_var COMPOSE_FILE)
  [[ "$cf" == "$SBX/cfg-01-compose.yaml:$SBX/cfg-01-compose-podman.yaml"* ]]
}

@test "pm: ps starts the podman user socket" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  grep -Fxq 'systemctl --user start podman.socket' "$STUB_LOG"
}

@test "pm: up writes automounts with the .claude entry" {
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  file_has_line "$AUTO_FILE" "$(entry .claude)"
}

@test "pm: up runs up -d with automounts last in COMPOSE_FILE" {
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d" ]
  [[ "$(compose_var COMPOSE_FILE)" == *":$AUTO_FILE" ]]
}

@test "pm: up --build runs up -d --build" {
  run "$SCRIPT" pm up --build
  [ "$status" -eq 0 ]
  [ "$(compose_args)" = "up -d --build" ]
}

@test "pm: up with compose.mounts.yaml removes automounts and uses it" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude
  echo stale >"$AUTO_FILE"
  run "$SCRIPT" pm up
  [ "$status" -eq 0 ]
  [ ! -e "$AUTO_FILE" ]
  [[ "$(compose_var COMPOSE_FILE)" == *":$MOUNTS_FILE" ]]
}

@test "pm: up without repo folder exits 1 and skips compose" {
  rmdir "$DEMO/demo"
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"git clone"* || "$output" == *mkdir* ]]
  no_compose_call
}

@test "pm: up without worktrees folder exits 1 and skips compose" {
  rmdir "$DEMO/worktrees"
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *mkdir* ]]
  no_compose_call
}

@test "pm: up with missing mount source exits 1 and skips compose" {
  write_mounts_file .nope
  run "$SCRIPT" pm up
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"* ]]
  no_compose_call
}

# --- squid.conf selection ---

@test "squid: shared squid.conf without a local copy" {
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBX_SQUID_CONF)" = ./squid.conf ]
}

@test "squid: local/squid.conf when present" {
  cp "$SBX/squid.conf" "$SBX/local/squid.conf"
  run "$SCRIPT" pm ps
  [ "$status" -eq 0 ]
  [ "$(compose_var SBX_SQUID_CONF)" = ./local/squid.conf ]
}

# --- pm proxy-restart ---

@test "pm: proxy-restart checks squid.conf then restarts egress-proxy" {
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 0 ]
  local p
  p=$(grep '^podman ' "$STUB_LOG")
  [[ "$p" == *"squid -k parse -f /c.conf"* ]]
  [[ "$p" == *"-v $SBX/squid.conf:/c.conf:ro"* || "$p" == *"-v $SBX/./squid.conf:/c.conf:ro"* ]]
  [ "$(compose_args)" = "restart egress-proxy" ]
}

@test "pm: proxy-restart with failing check exits 1 without restart" {
  export PODMAN_RC=1
  run "$SCRIPT" pm proxy-restart
  [ "$status" -eq 1 ]
  [[ "$output" == *"check failed; proxy not restarted"* ]]
  grep -q '^podman ' "$STUB_LOG"
  no_compose_call
}

# --- validation via cf gen ---

@test "validation: entry with a .. component exits 1" {
  mkdir "$DEMO/mounts/a" "$DEMO/mounts/b"
  write_mounts_file a/../b
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"* ]]
}

@test "validation: missing source exits 1" {
  write_mounts_file .nope
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"source missing"* ]]
}

@test "validation: symlink source exits 1" {
  mkdir "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/link"
  write_mounts_file link
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"* ]]
}

@test "validation: nested sources exit 1" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  write_mounts_file .cache .cache/uv
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*nested* ]]
}

@test "validation: duplicate source exits 1" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude .claude
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"* ]]
}

@test "validation: unchecked line warns and exits 0" {
  mkdir "$DEMO/mounts/.claude"
  {
    printf 'services:\n  agent:\n    environment:\n    volumes:\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf gen
  [ "$status" -eq 0 ]
  [[ "$output" == *"sbxctr.sh: warning: "*"compose.mounts.yaml:3: line not checked: "*"environment:"* ]]
}

@test "validation: mode :ro,z and a trailing comment are checked entries" {
  mkdir "$DEMO/mounts/.cache" "$DEMO/mounts/.claude"
  printf 'services:\n  agent:\n    volumes:\n%s\n%s\n' \
    '      - "../mounts/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mounts/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  run "$SCRIPT" cf gen
  [ "$status" -eq 0 ]
  [[ "$output" != *"not checked"* ]]
}

@test "validation: mode :xx exits 1" {
  mkdir "$DEMO/mounts/.claude"
  printf 'services:\n  agent:\n    volumes:\n%s\n' \
    '      - "../mounts/.claude:/home/vscode/.claude:xx"' >"$MOUNTS_FILE"
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: invalid mode ':xx'"* ]]
}

@test "validation: unquoted entry with a comment keeps its plain target" {
  mkdir "$DEMO/mounts/a" "$DEMO/mounts/b"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - ../mounts/a:/home/vscode/x  # note\n'
    entry b x
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: duplicate target 'x'"* ]]
}

@test "validation: loose line with a duplicate target exits 1" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/other"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - type: bind\n        source: ../mounts/other\n'
    printf '        target: /home/vscode/.claude\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"line not checked: "*"target: /home/vscode/.claude"* ]]
  [[ "$output" == *"sbxctr.sh: error: duplicate target '.claude'"* ]]
}

@test "validation: loose line with a nested target exits 1" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - "../mounts/.cache/uv:/home/vscode/.cache/uv:bad mode"\n'
    entry .cache
  } >"$MOUNTS_FILE"
  run "$SCRIPT" cf gen
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: nested targets"* ]]
}

# --- cf gen ---

@test "cf gen: writes automounts and reports the mount count" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  run "$SCRIPT" cf gen
  [ "$status" -eq 0 ]
  [[ "$output" == *"wrote local/compose.automounts.yaml (2 mounts)"* ]]
  diff -u <(generated "$AUTO_HEADER" .claude .copilot) "$AUTO_FILE"
}

# --- cf mounts ---

@test "cf mounts: creates the file with sorted candidates" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.cache"
  echo '{}' >"$DEMO/mounts/.claude.json"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  diff -u <(generated "$MOUNTS_HEADER" .cache .claude .claude.json) "$MOUNTS_FILE"
}

@test "cf mounts: existing file without a flag exits 1" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts
  [ "$status" -eq 1 ]
  [[ "$output" == *"exists; use --force to overwrite or --update to merge"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts: --force rewrites the file" {
  mkdir "$DEMO/mounts/.claude"
  printf '# old\nservices:\n  agent:\n    volumes: []\n' >"$MOUNTS_FILE"
  run "$SCRIPT" cf mounts --force
  [ "$status" -eq 0 ]
  diff -u <(generated "$MOUNTS_HEADER" .claude) "$MOUNTS_FILE"
}

@test "cf mounts: --force with --update exits 2" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --force --update
  [ "$status" -eq 2 ]
  [[ "$output" == *sbxctr.sh* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts: unknown option prints usage and exits 2" {
  run "$SCRIPT" cf mounts --bogus
  [ "$status" -eq 2 ]
  assert_usage
  [ ! -e "$MOUNTS_FILE" ]
}

@test "cf mounts: skips a top-level symlink with a warning" {
  mkdir "$DEMO/mounts/.claude" "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/link"
  run "$SCRIPT" cf mounts
  [ "$status" -eq 0 ]
  [[ "$output" == *warning*link* ]]
  diff -u <(generated "$MOUNTS_HEADER" .claude) "$MOUNTS_FILE"
}

# --- cf mounts --update ---

# User file: comments, a manual nested entry, and an entry whose source is gone
update_fixture() {
  mkdir -p "$DEMO/mounts/.claude" "$DEMO/mounts/.cache/uv" "$DEMO/mounts/.copilot"
  {
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .gone
    entry .cache/uv
    printf '# end\n'
  } >"$MOUNTS_FILE"
}

@test "cf mounts --update: keeps comments and manual entries" {
  update_fixture
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  file_has_line "$MOUNTS_FILE" '# my comment'
  file_has_line "$MOUNTS_FILE" '      # keep me'
  file_has_line "$MOUNTS_FILE" "$(entry .claude)"
  file_has_line "$MOUNTS_FILE" "$(entry .cache/uv)"
}

@test "cf mounts --update: does not add a parent of a listed entry" {
  update_fixture
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  file_lacks "$MOUNTS_FILE" "$(entry .cache)"
  [[ "$output" != *"added: .cache"* ]]
}

@test "cf mounts --update: adds a new candidate after the last entry" {
  update_fixture
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"added: .copilot"* ]]
  diff -u <(
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  ) "$MOUNTS_FILE"
}

@test "cf mounts --update: removes an entry whose source is gone" {
  update_fixture
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed: .gone"* ]]
  file_lacks "$MOUNTS_FILE" '.gone'
}

@test "cf mounts --update: keeps entries with a comment or a mode" {
  mkdir "$DEMO/mounts/.cache" "$DEMO/mounts/.claude"
  printf 'services:\n  agent:\n    volumes:\n%s\n%s\n' \
    '      - "../mounts/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mounts/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" != *added:* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --update: a loose line covers its source and its parent" {
  mkdir -p "$DEMO/mounts/.claude" "$DEMO/mounts/.cache/uv"
  printf 'services:\n  agent:\n    volumes:\n%s\n%s\n' \
    '      - "../mounts/.cache/uv:/home/vscode/.cache/uv:bad mode"' \
    '      - {type: bind, source: ../mounts/.claude, target: /home/vscode/.claude}' \
    >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update --diff
  [ "$status" -eq 0 ]
  [[ "$output" != *added:* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --update: fills an empty volumes: [] list" {
  mkdir "$DEMO/mounts/.claude"
  printf 'services:\n  agent:\n    volumes: []\n' >"$MOUNTS_FILE"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 0 ]
  diff -u <(printf 'services:\n  agent:\n    volumes:\n'; entry .claude) "$MOUNTS_FILE"
  run "$SCRIPT" cf gen
  [ "$status" -eq 0 ]
}

@test "cf mounts --update: without the file exits 1" {
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh"* ]]
  [ ! -e "$MOUNTS_FILE" ]
}

@test "cf mounts --update: file without volumes: list exits 1" {
  mkdir "$DEMO/mounts/.claude"
  printf 'services:\n  agent:\n' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot update: no volumes: list; use --force"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

# --- cf mounts --diff ---

@test "cf mounts --diff --update: shows the merge and writes nothing" {
  update_fixture
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --update --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  [[ "$output" == *"--- a/local/compose.mounts.yaml"* ]]
  [[ "$output" == *"+++ b/local/compose.mounts.yaml"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --diff: shows the --force result and writes nothing" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  write_mounts_file .claude
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" cf mounts --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "cf mounts --diff: does not create a missing file" {
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" cf mounts --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .claude)"
  [ ! -e "$MOUNTS_FILE" ]
}

# --- cf show ---

@test "cf show: prints the name and the mount list" {
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  output_has_line "name:        demo"
  output_has_line "  ../mounts/.claude -> /home/vscode/.claude"
}

@test "cf show: writes nothing" {
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  [[ "$output" == *"name:"* ]]
  [ -z "$(ls -A "$SBX/local")" ]
}

@test "cf show: marks a missing repo folder" {
  rmdir "$DEMO/demo"
  run "$SCRIPT" cf show
  [ "$status" -eq 0 ]
  grep -Eq '^repo: .*\[missing\]' <<<"$output"
  if grep -Eq '^worktrees: .*\[missing\]' <<<"$output"; then return 1; fi
}

# --- compose files ---

@test "compose: config resolves repo, worktrees, mounts, HOME, and working_dir" {
  [ -n "$REAL_COMPOSE" ] || skip "docker-compose not installed"
  mkdir "$DEMO/mounts/.claude"
  generated "$AUTO_HEADER" .claude >"$AUTO_FILE"
  cd "$SBX"
  run env SBX_NAME=demo SBX_SQUID_CONF=./squid.conf "$REAL_COMPOSE" \
    -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml \
    -f local/compose.automounts.yaml config
  [ "$status" -eq 0 ]
  [[ "$output" == *"source: $DEMO/demo"$'\n'* ]]
  [[ "$output" == *"source: $DEMO/worktrees"$'\n'* ]]
  [[ "$output" == *"source: $DEMO/mounts/.claude"$'\n'* ]]
  [[ "$output" == *"HOME: /home/vscode"* ]]
  [[ "$output" == *"working_dir: /workspaces/demo"* ]]
}

# --- init ---

@test "init: creates the folders and clones both repos" {
  init_fixture
  run_init demo "$REPO" y
  [ "$status" -eq 0 ]
  [ -d "$PROJ/mounts" ]
  [ -d "$PROJ/worktrees" ]
  [ -d "$PROJ/demo/.git" ]
  [ -d "$PROJ/sandbox/.git" ]
  [ -d "$PROJ/sandbox/local" ]
}

@test "init: writes .hidden and the sandbox-local symlink" {
  init_fixture
  run_init demo "$REPO" y
  [ "$status" -eq 0 ]
  [ "$(cat "$PROJ/.hidden")" = mounts ]
  [ -L "$PROJ/sandbox-local" ]
  [ "$(readlink "$PROJ/sandbox-local")" = sandbox/local/ ]
  [ -d "$PROJ/sandbox-local/" ]
}

@test "init: recommends worktree.useRelativePaths" {
  init_fixture
  run_init demo "$REPO" y
  [ "$status" -eq 0 ]
  [[ "$output" == *"git -C $PROJ/demo config worktree.useRelativePaths true"* ]]
}

@test "init: prints the next steps" {
  init_fixture
  run_init demo "$REPO" y
  [ "$status" -eq 0 ]
  [[ "$output" == *"cd $PROJ/sandbox"* ]]
  [[ "$output" == *"./sbxctr.sh cf mounts"* ]]
  [[ "$output" == *"./sbxctr.sh pm up --build"* ]]
}

@test "init: answer n aborts without creating the folder" {
  init_fixture
  run_init demo "$REPO" n
  [ "$status" -eq 1 ]
  [[ "$output" == *aborted* ]]
  [ ! -e "$PROJ" ]
}

@test "init: invalid name exits 1" {
  init_fixture
  run_init Bad "$REPO" y
  [ "$status" -eq 1 ]
  [[ "$output" == *"Sandbox name"* ]]
  [ ! -e "$SBX_CODE_DIR/_Bad" ]
}

@test "init: a reserved name exits 1 and creates nothing" {
  init_fixture
  local n
  for n in sandbox worktrees mounts sandbox-local; do
    run_init "$n" "$REPO" y
    [ "$status" -eq 1 ]
    [[ "$output" == *"sbxctr.sh: '$n' is reserved"* ]]
    [[ "$output" != *"Repository to sandbox"* ]]
  done
  [ ! -e "$SBX_CODE_DIR" ]
}

@test "init: existing project folder exits 1 before asking for the repo" {
  init_fixture
  mkdir -p "$PROJ"
  run_init demo
  [ "$status" -eq 1 ]
  [[ "$output" == *"$PROJ exists; choose another name or remove it"* ]]
  [[ "$output" != *"Repository to sandbox"* ]]
}

@test "init: failed repo clone prints the manual command and continues" {
  init_fixture
  local bad=$TMP/repos/nope.git
  run_init demo "$bad" y
  [ "$status" -eq 1 ]
  [[ "$output" == *"error: cloning $bad failed; clone it manually: git clone $bad $PROJ/demo"* ]]
  [ -d "$PROJ/sandbox/.git" ]
}
