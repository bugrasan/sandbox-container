#!/usr/bin/env bats
# Tests of docs/spec-cli.md: PR (program name), OP
# (option parsing), ER (messages and exit codes), H (help), TL (top level),
# and VE (version), with the V7 changes of version 8; no container engine
# needed. Help texts are compared with an installed copy named sbxctr, so the
# text matches the spec word for word
# shellcheck disable=SC2030,SC2031,SC2016,SC2154,SC2086

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  mkdir -p "$TMP/outside"
  cd "$TMP/outside" || return 1
}

teardown() {
  teardown_fixture
}

# Fails and shows a diff unless $output equals the text on stdin
assert_output_is() {
  local want
  want=$(cat)
  [ "$output" = "$want" ] || {
    diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$output") >&2
    return 1
  }
}

# Runs the installed copy and requires help: exit 0, stdout only
run_help() {
  run --separate-stderr "$SCRIPT" "$@"
  [ "$status" -eq 0 ] || { echo "sbxctr $*: status $status: $stderr" >&2; return 1; }
  [ -z "$stderr" ] || { echo "sbxctr $*: stderr: $stderr" >&2; return 1; }
}

# Short help of V7-02 (replaces H-12) for the program name $1
short_help() {
  local p=$1
  cat <<EOF
Usage: $p <command> [options]

Project:
  init           create a project folder (--here: use the current folder)
  update         look for newer images, and use them after a question
  exec           run a command in a container (default: bash in agent)
  attach         open the terminal of an agent in a microVM
  keep           copy files of a container to a new folder in sbx-keep/
  doctor         check the tools and settings on this host

Sandbox (see '$p help pm'):
  pm             sandbox commands with podman (alias podman)
  dk             sandbox commands with docker (alias docker; not implemented)
  up             start the sandbox
  ps             list the containers
  stop           stop the containers
  start          start stopped containers
  down           remove the containers and their volumes
  proxy-restart  check squid.conf and restart the proxy

Config (see '$p help config'):
  config         show, generate, and validate config and policy files

Credentials (see '$p help cred'):
  cred           give the agent logins without their secrets

Other:
  completion     print or install shell completion for bash or zsh
  install        install sbxctr, its aliases, and completion
  help           show this text, or help for a group or command

Options:
  -h, --help     show this help
  -v, --version  show the version

Groups: config (alias cf), cred (alias credential), pm (alias podman)
Exit codes: 0 ok, 1 error, 2 usage
Run '$p help <group>' for the commands of a group.
EOF
}

# --- PR: program name ---

@test "PR-02 the installed copy reports sbxctr in help, version, and errors" {
  run_help -v
  [ "$output" = "sbxctr version 8" ]
  run_help -h
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr <command> [options]" ]
  run --separate-stderr "$SCRIPT" bogus
  assert_usage_error "unknown command 'bogus'" "" sbxctr
}

@test "PR-02 the project copy reports sbxctr" {
  run --separate-stderr "$SCRIPT" -v
  [ "$output" = "sbxctr version 8" ]
  run --separate-stderr "$SCRIPT" -h
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr <command> [options]" ]
  run --separate-stderr "$SCRIPT" bogus
  assert_usage_error "unknown command 'bogus'"
}

# Calls sbxctr through the link sc: errors, warnings, and the version name sbxctr,
# and hints and help name $1
check_alias() {
  ln -sf "$SCRIPT" "$TMP/bin/sc"
  run --separate-stderr "$TMP/bin/sc" -v
  [ "$output" = "sbxctr version 8" ] || { echo "$output" >&2; return 1; }
  run --separate-stderr "$TMP/bin/sc" bogus
  assert_usage_error "unknown command 'bogus'" "" "$1" || return 1
  run --separate-stderr "$TMP/bin/sc" config show --project
  assert_runtime_error "no project root found: no sbxctr.toml in $TMP/outside or above" sbxctr \
    "run '$1 init --here' in the project folder, or create a project with 'init'" || return 1
  run --separate-stderr "$TMP/bin/sc" -h
  [ "${lines[0]}" = "Usage: $1 <command> [options]" ] || { echo "$output" >&2; return 1; }
  run --separate-stderr "$TMP/bin/sc" help config show
  [[ ${lines[0]} == "Usage: $1 config show "* ]] || { echo "$output" >&2; return 1; }
}

@test "PR-02 HN-09 through an alias, only hints and help name the alias" {
  check_alias sc
  write_conf '[user]' 'hint_alias = "on"'
  check_alias sc
}

@test "PR-02 HN-09 hint_alias = off: hints and help name sbxctr too" {
  write_conf '[user]' 'hint_alias = "off"'
  check_alias sbxctr
  SBXCTR_HINT_ALIAS=on check_alias sc
  write_conf '[user]' 'hint_alias = "on"'
  SBXCTR_HINT_ALIAS=off check_alias sbxctr
}

@test "PR-02 HN-09 a warning of the config file names sbxctr, and its hint the alias" {
  ln -s "$SCRIPT" "$TMP/bin/sc"
  local value name
  for value in on off; do
    [ "$value" = on ] && name=sc || name=sbxctr
    write_conf '[user]' 'nope = "1"' "hint_alias = \"$value\""
    run --separate-stderr "$TMP/bin/sc" config show --user
    [ "$status" -eq 0 ]
    [[ $stderr == "sbxctr: warning: $CONF:2: "*$'\n'"hint: see '$name config keys' for the valid keys"* ]] ||
      { echo "$stderr" >&2; return 1; }
  done
}

@test "HN-09 an invalid hint_alias warns once and counts as on" {
  ln -s "$SCRIPT" "$TMP/bin/sc"
  local value
  for value in '"maybe"' false; do
    write_conf '[user]' "hint_alias = $value"
    run --separate-stderr "$TMP/bin/sc" bogus
    [ "$status" -eq 2 ]
    [ "$stderr" = "sbxctr: warning: hint_alias '${value//\"/}' is invalid; using on
hint: set hint_alias in [user] of $CONF, or SBXCTR_HINT_ALIAS, to on or off
sbxctr: error: unknown command 'bogus'
hint: see 'sc help'" ] || { echo "$stderr" >&2; return 1; }
  done
}

@test "HN-09 a config file that is not valid TOML: the hint names the alias" {
  ln -s "$SCRIPT" "$TMP/bin/sc"
  write_conf '[user]' 'hint_alias = "off"' 'x ='
  run --separate-stderr "$TMP/bin/sc" bogus
  assert_usage_error "unknown command 'bogus'" "" sc
}

@test "V7-20 RUN is PROG, also for a copy named sbxctr" {
  run --separate-stderr "$SCRIPT" config show --project
  [[ "$stderr" == *"run 'sbxctr init --here' in the project folder"* ]]
  run --separate-stderr "$SCRIPT" config show --project
  [[ "$stderr" == *"run 'sbxctr init --here' in the project folder"* ]]
}

# --- TL: top level ---

@test "TL-01 V7-02 no argument prints the short help to stdout and exits 0" {
  run_help
  short_help sbxctr | assert_output_is
}

@test "TL-01 V7-02 help, -h, and --help print the same verbatim short help" {
  local a
  for a in help -h --help; do
    run_help "$a"
    short_help sbxctr | assert_output_is
  done
}

@test "V7-02 with PROG sbxctr the short help names sbxctr" {
  run --separate-stderr "$SCRIPT" -h
  [ "$status" -eq 0 ]
  short_help sbxctr | assert_output_is
}

@test "H-12 pm and dk are command rows with their aliases" {
  run_help -h
  output_has_line "  pm             sandbox commands with podman (alias podman)"
  output_has_line "  dk             sandbox commands with docker (alias docker; not implemented)"
}

@test "TL-01 -v and --version print '<PROG> version <VERSION>' to stdout" {
  run_help -v
  [ "$output" = "sbxctr version 8" ]
  run_help --version
  [ "$output" = "sbxctr version 8" ]
}

@test "H-02 -h, --help, -v, and --version with a word fail with unexpected argument" {
  local o
  for o in -h --help -v --version; do
    run --separate-stderr "$SCRIPT" "$o" word
    assert_usage_error "unexpected argument 'word'" ""
  done
}

@test "TL-01 ER-02 an unknown word is an unknown command with exit 2" {
  run --separate-stderr "$SCRIPT" bogus
  assert_usage_error "unknown command 'bogus'" ""
  run --separate-stderr "$SCRIPT" bogus -h
  assert_usage_error "unknown command 'bogus'" ""
  no_change
}

@test "OP-09 the removed names are plain unknown commands" {
  local w
  for w in uc user-config mark sh zsh sh-file zsh-file; do
    run --separate-stderr "$SCRIPT" "$w"
    assert_usage_error "unknown command '$w'" "" || { echo "word: $w" >&2; return 1; }
  done
}

@test "OP-09 the removed cf verbs are unknown commands of the group" {
  local v
  for v in check local get set unset edit; do
    run --separate-stderr "$SCRIPT" cf "$v"
    assert_usage_error "config: unknown command '$v'" config ||
      { echo "verb: $v" >&2; return 1; }
  done
}

@test "TL-01 abbreviated or misspelled long options at the top level are unknown commands" {
  local w
  for w in --hel --ver --versio --bogus; do
    run --separate-stderr "$SCRIPT" "$w"
    assert_usage_error "unknown command '$w'" ""
  done
}

@test "V7-01 every dispatch word is accepted" {
  local w
  for w in help init update exec attach keep doctor completion install config cf pm podman dk docker \
    up ps stop start down proxy-restart; do
    run --separate-stderr "$SCRIPT" "$w" -h
    [ "$status" -eq 0 ] || { echo "word: $w: $stderr" >&2; return 1; }
  done
}

@test "TL-02 the shortcuts handle -h before config and project lookup" {
  write_conf '[user]' 'bogus = "1"'
  rm "$PROJFILE"
  local c
  for c in up ps stop start down proxy-restart; do
    SBXCTR_RUNTIME=lxc run --separate-stderr "$SCRIPT" "$c" -h
    [ "$status" -eq 0 ] || { echo "$c: $stderr" >&2; return 1; }
    [ -z "$stderr" ]
    [[ "$output" == "Usage: sbxctr $c"* ]]
  done
  no_change
}

# --- ER: messages ---

@test "ER-01 an unknown option prints exactly the error line and the hint line" {
  run --separate-stderr "$SCRIPT" config gen --bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr: error: config gen: unknown option '--bogus'
hint: see 'sbxctr help config'" ]
  [ -z "$output" ]
}

@test "ER-01 the see topic is the group, the command, or empty" {
  run --separate-stderr "$SCRIPT" pm up --bogus
  assert_usage_error "pm up: unknown option '--bogus'" pm
  run --separate-stderr "$SCRIPT" podman up --bogus
  assert_usage_error "pm up: unknown option '--bogus'" pm
  run --separate-stderr "$SCRIPT" cf show --bogus
  assert_usage_error "config show: unknown option '--bogus'" config
  run --separate-stderr "$SCRIPT" config show --bogus
  assert_usage_error "config show: unknown option '--bogus'" config
  local c
  for c in init update exec keep completion install; do
    run --separate-stderr "$SCRIPT" "$c" --bogus
    assert_usage_error "$c: unknown option '--bogus'" "$c" ||
      { echo "command: $c" >&2; return 1; }
  done
}

@test "ER-02 the unknown option is shown as typed, without a value after =" {
  run --separate-stderr "$SCRIPT" install --bogus=value
  assert_usage_error "install: unknown option '--bogus'" install
  run --separate-stderr "$SCRIPT" init -x
  assert_usage_error "init: unknown option '-x'" init
}

@test "ER-02 unknown words inside a group use the canonical group name" {
  run --separate-stderr "$SCRIPT" pm bogus
  assert_usage_error "pm: unknown command 'bogus'" pm
  run --separate-stderr "$SCRIPT" podman bogus
  assert_usage_error "pm: unknown command 'bogus'" pm
  run --separate-stderr "$SCRIPT" config bogus
  assert_usage_error "config: unknown command 'bogus'" config
  run --separate-stderr "$SCRIPT" cf bogus
  assert_usage_error "config: unknown command 'bogus'" config
}

@test "ER-02 a missing required option names the option" {
  run --separate-stderr "$SCRIPT" config gen
  assert_usage_error "config gen: --user or --project required" config
}

@test "ER-01 ER-06 usage errors never print usage text" {
  local args
  for args in "bogus" "pm bogus" "init --bogus" "pm up --bogus" "config show --user --project"; do
    run --separate-stderr "$SCRIPT" $args
    [ "$status" -eq 2 ]
    [[ "$stderr" != *Usage:* && "$output" != *Usage:* ]] ||
      { echo "usage dump for: $args" >&2; return 1; }
    [ "$(wc -l <<<"$stderr")" -eq 2 ]
  done
}

@test "ER-03 HN-01 a runtime error is an error line and a hint line, no see line" {
  cd "$TMP/outside"
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 1 ]
  [ "$(wc -l <<<"$stderr")" -eq 2 ]
  [[ "$(sed -n 2p <<<"$stderr")" == "hint: "* ]]
  [[ "$stderr" != *"see '"* ]]
  [ -z "$output" ]
}

# --- OP: option parsing ---

# Pins the copy installed as sbxctr to a plain version, so the tests do not
# depend on the repository version
plain_installed() {
  set_version 5 "$SCRIPT"
}

@test "OP-02 -x, clustered shorts, and -v after a command are unknown options" {
  local args
  for args in "install -x" "install -hv" "install -vh" "pm ps -v" "pm up -v" \
    "config show -v" "completion bash -v"; do
    run --separate-stderr "$SCRIPT" $args
    [ "$status" -eq 2 ] || { echo "args: $args: status $status" >&2; return 1; }
    [[ "$stderr" == *": unknown option '-"* ]] ||
      { echo "args: $args: $stderr" >&2; return 1; }
    [ -z "$output" ]
  done
}

@test "OP-03 long options accept '--opt value' and '--opt=value'" {
  plain_installed
  run "$SCRIPT" install --install-dir "$TMP/a"
  [ "$status" -eq 0 ]
  [ -x "$TMP/a/sbxctr" ]
  run "$SCRIPT" install "--install-dir=$TMP/b"
  [ "$status" -eq 0 ]
  [ -x "$TMP/b/sbxctr" ]
  run "$SCRIPT" install "--install-dir=$TMP/c" --force
  [ "$status" -eq 0 ]
}

@test "OP-04 abbreviated long options are unknown options" {
  local args
  for args in "install --install-d $TMP/x" "install --instal" "install --forc" \
    "pm up --allow-proxy-r" "init --her" "init --no" "config show --us" \
    "config show --proj" "config gen --dry" "completion bash --wri"; do
    run --separate-stderr "$SCRIPT" $args
    [ "$status" -eq 2 ] || { echo "args: $args: status $status" >&2; return 1; }
    [[ "$stderr" == *": unknown option '--"* ]] ||
      { echo "args: $args: $stderr" >&2; return 1; }
    [ -z "$output" ]
  done
  run --separate-stderr "$SCRIPT" install "--install-d=$TMP/x"
  assert_usage_error "install: unknown option '--install-d'" install
  [ ! -e "$TMP/x" ]
}

@test "OP-04 an abbreviation that is a prefix of two options is also rejected" {
  run --separate-stderr "$SCRIPT" init --re
  assert_usage_error "init: unknown option '--re'" init
  run --separate-stderr "$SCRIPT" init --n
  assert_usage_error "init: unknown option '--n'" init
}

@test "OP-05 options and operands may mix; operands are counted after parsing" {
  set_version 5 "$SCRIPT"
  run "$SCRIPT" completion --write bash
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/bash-completion/completions/sbxctr" ]
  run "$SCRIPT" completion bash --write --force
  [ "$status" -eq 0 ]
  run --separate-stderr "$SCRIPT" completion bash --write zsh
  assert_usage_error "completion: unexpected argument 'zsh'" completion sbxctr
}

@test "OP-05 POSIXLY_CORRECT and GETOPT_COMPATIBLE do not change option parsing" {
  set_version 5 "$SCRIPT"
  POSIXLY_CORRECT=1 run "$SCRIPT" completion bash --write --force
  [ "$status" -eq 0 ]
  GETOPT_COMPATIBLE=1 run "$SCRIPT" completion bash --force --write
  [ "$status" -eq 0 ]
}

@test "OP-05 options end at --, so the rest is an operand" {
  run --separate-stderr "$SCRIPT" completion -- bash
  [ "$status" -eq 0 ]
  [ -n "$output" ]
  run --separate-stderr "$SCRIPT" completion -- --write
  assert_usage_error "completion: unknown shell '--write'" completion sbxctr 'use bash or zsh'
  run --separate-stderr "$SCRIPT" config show -- -h
  assert_usage_error "config show: unexpected argument '-h'" config sbxctr
}

@test "OP-06 -h and --help anywhere before -- print the command help and exit 0" {
  local args
  for args in "init --bogus -h" "init -h --bogus" "init --here --name x -h" \
    "install --install-dir -h" "install --force --bogus --help" \
    "pm up --allow-proxy-pull -h" "pm up --bogus --help" "config gen --user --dry-run --diff -h" \
    "config show --user --project --help" "completion bash --write -h" \
    "update --help extra" "pm ps extra -h"; do
    run --separate-stderr "$SCRIPT" $args
    [ "$status" -eq 0 ] || { echo "args: $args: status $status: $stderr" >&2; return 1; }
    [ -z "$stderr" ]
    [[ "$output" == "Usage: sbxctr "* ]] || { echo "args: $args: $output" >&2; return 1; }
  done
}

@test "OP-06 -h wins before any config or project lookup and touches no file" {
  write_conf '[project]' 'bogus = "1"' 'runtime = "lxc"'
  export SBXCTR_RUNTIME=lxc SBXCTR_CODE_DIR=/nonexistent/x
  local before args
  before=$(tree_sum "$TMP")
  for args in "init -h" "init --here -h" "update -h" "exec -h" "keep -h" "completion bash -h" \
    "install -h" "config show -h" "config gen -h" "config keys -h" \
    "config validate -h" "config mounts -h" "config ca -h" "cred list -h" "cred set -h" "pm up -h" "pm ps -h" "up -h" "ps -h" \
    "dk -h" "docker -h"; do
    run --separate-stderr "$SCRIPT" $args
    [ "$status" -eq 0 ] || { echo "args: $args: $stderr" >&2; return 1; }
    [ -z "$stderr" ]
  done
  [ "$(tree_sum "$TMP")" = "$before" ]
  no_change
}

@test "OP-06 EX-03 -h after the first operand of exec belongs to the command" {
  cd "$DEMO"
  run "$SCRIPT" exec ls -h
  [ "$status" -eq 0 ]
  grep -Fxq 'podman exec -i demo.agent ls -h' "$STUB_LOG"
  : >"$STUB_LOG"
  run "$SCRIPT" exec -- ls -h
  [ "$status" -eq 0 ]
  grep -Fxq 'podman exec -i demo.agent ls -h' "$STUB_LOG"
}

@test "OP-07 a value option without a value fails with 'needs a value'" {
  local o
  for o in --name --dir --repo --code-dir; do
    run --separate-stderr "$SCRIPT" init "$o"
    assert_usage_error "init: $o needs a value" init || { echo "opt: $o" >&2; return 1; }
  done
  run --separate-stderr "$SCRIPT" install --install-dir
  assert_usage_error "install: --install-dir needs a value" install
  run --separate-stderr "$SCRIPT" exec --service
  assert_usage_error "exec: --service needs a value" exec
}

@test "OP-07 an empty --code-dir counts as missing, in both forms" {
  run --separate-stderr "$SCRIPT" init --code-dir ''
  assert_usage_error "init: --code-dir needs a value" init
  run --separate-stderr "$SCRIPT" init --code-dir= --repo x
  assert_usage_error "init: --code-dir needs a value" init
}

@test "OP-08 a repeated option is a usage error, for value options and flags" {
  run --separate-stderr "$SCRIPT" init --name a --name b
  assert_usage_error "init: --name given twice" init
  run --separate-stderr "$SCRIPT" init --repo a --repo=b
  assert_usage_error "init: --repo given twice" init
  run --separate-stderr "$SCRIPT" init --interactive --interactive
  assert_usage_error "init: --interactive given twice" init
  run --separate-stderr "$SCRIPT" pm up --allow-proxy-pull --allow-proxy-pull
  assert_usage_error "pm up: --allow-proxy-pull given twice" pm
  run --separate-stderr "$SCRIPT" up --allow-proxy-pull --allow-proxy-pull
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--allow-proxy-pull given twice"* ]]
  run --separate-stderr "$SCRIPT" install --force --force
  assert_usage_error "install: --force given twice" install
  run --separate-stderr "$SCRIPT" install --install-dir a --install-dir b
  assert_usage_error "install: --install-dir given twice" install
  run --separate-stderr "$SCRIPT" completion bash --write --write
  assert_usage_error "completion: --write given twice" completion
  run --separate-stderr "$SCRIPT" update --dry-run --dry-run
  assert_usage_error "update: --dry-run given twice" update
  run --separate-stderr "$SCRIPT" config show --user --user
  assert_usage_error "config show: --user given twice" config
  run --separate-stderr "$SCRIPT" config mounts --diff --diff
  assert_usage_error "config mounts: --diff given twice" config
}

@test "OP-10 a command without operands fails on the first one" {
  local args
  for args in "pm ps" "pm up" "pm down" "pm proxy-restart" doctor \
    "config keys" "config show" "config validate" "config mounts" "config ca" \
    "update" "install"; do
    run --separate-stderr "$SCRIPT" $args extra more
    [ "$status" -eq 2 ] || { echo "args: $args: status $status" >&2; return 1; }
    [[ "$stderr" == *": unexpected argument 'extra'"$'\n'"hint: see '"* ]] ||
      { echo "args: $args: $stderr" >&2; return 1; }
    [ -z "$output" ]
  done
  no_change
}

@test "OP-11 exclusive options fail together and name both" {
  run --separate-stderr "$SCRIPT" config show --user --project
  assert_usage_error "config show: --user and --project exclude each other" config
  run --separate-stderr "$SCRIPT" config show --project --user
  assert_usage_error "config show: --project and --user exclude each other" config
  run --separate-stderr "$SCRIPT" config gen --user --dry-run --diff
  assert_usage_error "config gen: --dry-run and --diff exclude each other" config
  run --separate-stderr "$SCRIPT" config mounts --update --force
  assert_usage_error "config mounts: --update and --force exclude each other" config
  run --separate-stderr "$SCRIPT" init --here --code-dir x
  assert_usage_error "init: --here and --code-dir exclude each other" init
  run --separate-stderr "$SCRIPT" init --dir d --code-dir c
  assert_usage_error "init: --dir and --code-dir exclude each other" init
}

@test "OP-11 with three exclusive options the first two given in order are named" {
  run --separate-stderr "$SCRIPT" init --here --dir d --code-dir c
  assert_usage_error "init: --here and --dir exclude each other" init
  run --separate-stderr "$SCRIPT" init --name n --code-dir c --here --dir d
  assert_usage_error "init: --code-dir and --here exclude each other" init
  run --separate-stderr "$SCRIPT" config gen --user --force --diff --dry-run
  assert_usage_error "config gen: --force and --diff exclude each other" config
}

# --- H: help routing ---

@test "H-01 H-06 V7-03 pm help: help pm, pm, pm -h, podman, and podman --help are identical" {
  local form
  for form in "help pm" "pm" "pm -h" "pm --help" "help podman" "podman" "podman -h" "podman --help"; do
    run_help $form
    assert_output_is <<'EOF'
Usage: sbxctr pm <command> [options]            alias: podman

Run the sandbox with rootless Podman.
Each command also works at top level: sbxctr up, sbxctr ps, ...
The top-level form follows the runtime key (podman or docker).

Commands:
  up             start the sandbox
  ps             list the containers
  stop           stop the containers
  start          start stopped containers
  down           remove the containers and their volumes
  proxy-restart  check squid.conf and restart the proxy

Options:
  --allow-proxy-restart
                 up: make the shared proxy new although others use it
  --allow-proxy-pull
                 up: pull a newer image for the shared proxy
  --allow-all-hosts
                 proxy-restart: open all public hosts until the proxy stops
  --now          stop, down: stop fast, per-container timeout (default 3 s)
  -h, --help     show this help

Exit codes: 0 ok, 1 error, 2 usage
EOF
  done
}

# Group help of config (H-07 as changed by V7-04) with user file $1
config_group_help() {
  cat <<EOF
Usage: sbxctr config <command> [options]        alias: cf

Manage the TOML config files and the local files of the project.

Files:
  user     $1
  project  <project>/sbxctr.toml (also marks the project root)

Precedence: option > env SBXCTR_<KEY> > project file > user file > default

Commands:
  show      show effective values and where each one comes from
  gen       write a commented config template
  keys      list every key with sections, default, and explanation
  validate  check the config and the mounts
  mounts    merge the folders of mnt-home/ into mounts of sbxctr.toml
  ca        show the CA of the proxy, and create a missing one

Options:
  --user       use the user file (show, gen, validate)
  --project    use the project file (show, gen, validate)
  --dry-run    gen: print the template to stdout; write nothing
  --diff       gen, mounts: print a diff; write nothing
  --force      gen, mounts: overwrite; keep a backup
  --update     mounts: add new sources, and remove missing ones (default)
  --replace    ca: make a new CA
  -h, --help   show this help

Read commands (show, validate) default to both scopes.
The write command gen needs --user or --project.
Exit codes: 0 ok, 1 error, 2 usage
Run 'sbxctr config <command> -h' for the options of one command.
EOF
}

@test "H-01 H-07 V7-04 config help: help config, config, config -h, cf, and cf --help are identical" {
  local form
  for form in "help config" "config" "config -h" "config --help" "help cf" "cf" "cf -h" "cf --help"; do
    run_help $form
    config_group_help "$XDG_CONFIG_HOME/sbxctr/config.toml" | assert_output_is
  done
}

@test "H-07 the user file line shows ~/.config when XDG_CONFIG_HOME is empty or unset" {
  XDG_CONFIG_HOME= run_help config -h
  config_group_help "$HOME/.config/sbxctr/config.toml" | assert_output_is
  unset XDG_CONFIG_HOME
  run_help config -h
  config_group_help "$HOME/.config/sbxctr/config.toml" | assert_output_is
  XDG_CONFIG_HOME=$TMP/other run_help cf -h
  config_group_help "$TMP/other/sbxctr/config.toml" | assert_output_is
}

# Compares the layout of H-08 once, on "help <words>"; the forms
# "<words> -h" and "<words> --help" share print_cmd_help and must give the
# same text, exit 0, and empty stderr; args: typed words, usage, description,
# then one "spec|description" per option; the order of the option lines is
# free, -h, --help is last
check_cmd_help() {
  local words=$1 usage=$2 desc=$3 o form want got ref
  shift 3
  want=$(
    printf 'Usage: sbxctr %s\n\n%s\n\nOptions:\n' "$usage" "$desc"
    for o in "$@"; do printf '%-28s%s\n' "  ${o%%|*}" "${o#*|}"; done
    printf '%-28s%s\n' '  -h, --help' 'show this help'
    printf '\nExit codes: 0 ok, 1 error, 2 usage\n'
  )
  run_help help $words
  got=$output
  ref=$output
  [ "$(wc -l <<<"$got")" -eq "$(wc -l <<<"$want")" ] || {
    diff -u <(echo "$want") <(echo "$got") >&2
    echo "form: help $words" >&2
    return 1
  }
  [ "$(sed -n 1,5p <<<"$got")" = "$(sed -n 1,5p <<<"$want")" ] &&
    [ "$(tail -n 3 <<<"$got")" = "$(tail -n 3 <<<"$want")" ] &&
    [ "$(sed 1,5d <<<"$got" | head -n -3 | LC_ALL=C sort)" = \
      "$(sed 1,5d <<<"$want" | head -n -3 | LC_ALL=C sort)" ] || {
    diff -u <(echo "$want") <(echo "$got") >&2
    echo "form: help $words" >&2
    return 1
  }
  for form in "$words -h" "$words --help"; do
    run_help $form
    [ "$output" = "$ref" ] || {
      diff -u <(echo "$ref") <(echo "$output") >&2
      echo "form: $form" >&2
      return 1
    }
  done
}

# Option line of --console (OUT-04)
CONSOLE_OPT='--console <form>|output form: auto, tty, or plain'

@test "H-08 H-09 H-10 V7-06 V7-07 help of init, update, and exec" {
  check_cmd_help init \
    'init [--here|--dir <p>] [--name <n>] [--repo <url>] [options]' \
    'Create a project folder with the repo.' \
    '--here|use the current folder as the project folder' \
    '--name <name>|project name; new folder: <code-dir>/<name>' \
    '--dir <path>|new project folder; name: --name, else its basename' \
    '--repo <url>|repo to clone into mnt-workspaces/<repo>' \
    '--code-dir <path>|folder that holds projects; excludes --dir' \
    '--no-relative-worktrees|skip git worktree.useRelativePaths' \
    '--interactive|ask for missing values and confirm the inputs' "$CONSOLE_OPT"
  check_cmd_help update 'update [--dry-run] [--yes]' \
    'Show newer images, then ask and apply.' \
    '-y, --yes|apply the changes without the question' \
    '--dry-run|update: change nothing; gen: print to stdout' "$CONSOLE_OPT"
  check_cmd_help exec 'exec [--service agent|proxy] [--] [<command>...]' \
    'Run a command in a running container of this project (default: bash).' \
    '--service <name>|service: agent (default) or proxy' \
    '--|end of options; the rest is the command'
}

@test "H-08 the exec help matches the spec example word for word" {
  run_help exec -h
  assert_output_is <<'EOF'
Usage: sbxctr exec [--service agent|proxy] [--] [<command>...]

Run a command in a running container of this project (default: bash).

Options:
  --service <name>          service: agent (default) or proxy
  --                        end of options; the rest is the command
  -h, --help                show this help

Exit codes: 0 ok, 1 error, 2 usage
EOF
}

@test "H-08 H-09 H-10 help of help and dk" {
  check_cmd_help help 'help [<group> | <command>]' \
    'Show the short help, or help for a group or command.'
  check_cmd_help dk dk 'Docker runtime; not implemented yet.'
}

@test "H-13 H-14 help of completion, verbatim, options in the given order" {
  local form
  for form in "completion -h" "completion --help" "help completion"; do
    run_help $form
    assert_output_is <<'EOF'
Usage: sbxctr completion bash|zsh [--aliases <list>] [--write [--force]]

Print the shell completion script, or install it with --write.

Options:
  --aliases <list>          extra command names, comma-separated (key aliases)
  --write                   install into the user completion folder
  --force                   allow tagged builds and replace existing targets
  --console <form>          output form: auto, tty, or plain
  -h, --help                show this help

Exit codes: 0 ok, 1 error, 2 usage
EOF
  done
}

@test "H-13 H-14 help of install, verbatim, options in the given order" {
  local form
  for form in "install -h" "install --help" "help install"; do
    run_help $form
    assert_output_is <<'EOF'
Usage: sbxctr install [--install-dir <dir>] [--aliases <list>] [options]

Install sbxctr, its aliases, and shell completion.

Options:
  --install-dir <dir>       target folder (default: install_dir key)
  --aliases <list>          extra command names, comma-separated (key aliases)
  --completion <list>       shells for completion, comma-separated: bash, zsh
  --no-completion           install no shell completion
  --force                   allow tagged builds and replace existing targets
  --console <form>          output form: auto, tty, or plain
  -h, --help                show this help

Exit codes: 0 ok, 1 error, 2 usage
EOF
  done
}

@test "ISSUE-13 H-13 H-14 the --force help of completion and install allows tagged builds" {
  local c form want
  want=$(printf '  %-26s%s' --force 'allow tagged builds and replace existing targets')
  for c in completion install; do
    for form in "$c -h" "help $c"; do
      run_help $form
      output_has_line "$want" || { echo "form: $form" >&2; return 1; }
    done
  done
  # The --force of the config commands keeps its own text
  run_help config gen -h
  output_has_line "$(printf '  %-26s%s' --force 'overwrite an existing target; keep a backup')"
}

@test "H-13 with PROG sbxctr the completion and install usage lines have 72 columns" {
  local c line
  for c in completion install; do
    run --separate-stderr "$SCRIPT" "$c" -h
    [ "$status" -eq 0 ]
    line=$(sed -n 1p <<<"$output")
    [ "${#line}" -eq 72 ] || { echo "$line: ${#line}" >&2; return 1; }
  done
}

@test "H-08 H-09 H-10 V7-06 help of the config commands" {
  local user='--user|use the user file' project='--project|use the project file'
  check_cmd_help 'config show' 'config show [--user|--project]' \
    'Show effective values and where each one comes from.' "$user" "$project" "$CONSOLE_OPT"
  check_cmd_help 'config gen' \
    'config gen --user|--project [--dry-run|--diff|--force]' \
    'Write a commented config template.' "$user" "$project" \
    '--dry-run|update: change nothing; gen: print to stdout' \
    '--diff|print a diff; write nothing' \
    '--force|overwrite an existing target; keep a backup' "$CONSOLE_OPT"
  check_cmd_help 'config keys' 'config keys' \
    'List every key with sections, default, and explanation.' "$CONSOLE_OPT"
  check_cmd_help 'config validate' 'config validate [--user|--project]' \
    'Check the config files; in a project also the mounts.' \
    "$user" "$project" "$CONSOLE_OPT"
  check_cmd_help 'config mounts' 'config mounts [--update|--force] [--diff]' \
    'Merge the folders of mnt-home/ into mounts of sbxctr.toml.' \
    '--update|add new sources, and remove missing ones (default)' \
    '--force|make the list new; keep a backup' \
    '--diff|print a diff; write nothing' "$CONSOLE_OPT"
  check_cmd_help 'cred list' 'cred list [--check]' \
    'List the credential files, and which are enabled.' \
    '--check|decrypt the age file, and show what is stored' "$CONSOLE_OPT"
  check_cmd_help 'cred set' 'cred set <credential>' \
    'Store the secret of a credential in the age file.' "$CONSOLE_OPT"
  check_cmd_help 'config ca' 'config ca [--replace]' \
    'Show the CA of the proxy, and create a missing one.' \
    '--replace|make a new CA, valid for 100 days' "$CONSOLE_OPT"
}

@test "OUT-04 H-10 every command except help, dk, and exec lists --console" {
  local want words
  want=$(printf '  %-26s%s' '--console <form>' 'output form: auto, tty, or plain')
  for words in init update keep "config mounts" "config ca" "cred set" "cred list" "config gen" "config validate" \
    install completion doctor "config show" \
    "config keys" up ps stop start down proxy-restart "pm up"; do
    # shellcheck disable=SC2086
    run_help help $words
    output_has_line "$want" || { echo "help $words: $output" >&2; return 1; }
    [ "$(sed -n '/^Options:$/,/^$/p' <<<"$output" | tail -n 2 | head -n 1)" = \
      "$(printf '  %-26s%s' '-h, --help' 'show this help')" ] || { echo "help $words: -h not last" >&2; return 1; }
  done
  for words in exec dk help; do
    # shellcheck disable=SC2086
    run_help help $words
    [[ $output != *--console* ]] || { echo "help $words lists --console" >&2; return 1; }
  done
}

@test "OUT-04 every command refuses an invalid --console value, before it looks for a project" {
  local words topic
  mkdir -p "$TMP/no-project"
  cd "$TMP/no-project"
  for words in init update keep "config mounts" "config ca" "cred set" "cred list" "config validate" install doctor "config show" "config keys" \
    up ps stop start down proxy-restart \
    "pm up" "pm ps" "pm stop" "pm start" "pm down" "pm proxy-restart"; do
    topic=${words%% *}
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $words --console always
    assert_usage_error "$words: --console 'always' is invalid" "$topic" '' \
      'use auto, tty, or plain' ||
      { echo "$words" >&2; return 1; }
  done
}

@test "OUT-04 the old option --progress and the exempt commands with --console are unknown options" {
  local c
  mkdir -p "$TMP/no-project"
  cd "$TMP/no-project"
  for c in init update up "config show"; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" $c --progress plain
    assert_usage_error "$c: unknown option '--progress'" "${c%% *}"
  done
  for c in exec help; do
    run --separate-stderr "$SCRIPT" $c --console plain
    [ "$status" -eq 2 ]
    [[ $stderr == "sbxctr: error: $c: unknown option '--console'"* ]]
  done
}

@test "OUT-04 an invalid SBXCTR_CONSOLE warns once before an early usage error" {
  export SBXCTR_CONSOLE=loud
  run --separate-stderr "$SCRIPT" bogus
  [ "$status" -eq 2 ]
  [ "$stderr" = "sbxctr: warning: SBXCTR_CONSOLE is 'loud'; using auto
hint: set SBXCTR_CONSOLE to auto, tty, or plain
sbxctr: error: unknown command 'bogus'
hint: see 'sbxctr help'" ]
  run --separate-stderr "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr: warning: SBXCTR_CONSOLE is 'loud'; using auto
hint: set SBXCTR_CONSOLE to auto, tty, or plain" ]
}

# Option line of --now (V7-07)
NOW_OPT='--now|stop fast; per-container timeout, default 3 s'

@test "H-08 H-09 H-10 V7-06 help of the pm commands" {
  check_cmd_help 'pm up' 'pm up [--allow-proxy-restart] [--allow-proxy-pull]' 'Start the sandbox.' \
    '--allow-proxy-restart|make the shared proxy new although others use it' \
    '--allow-proxy-pull|pull a newer image for the shared proxy' "$CONSOLE_OPT"
  check_cmd_help 'pm ps' 'pm ps' 'List the containers.' "$CONSOLE_OPT"
  check_cmd_help 'pm stop' 'pm stop [--now]' 'Stop the containers.' "$NOW_OPT" "$CONSOLE_OPT"
  check_cmd_help 'pm start' 'pm start' \
    'Start stopped containers.' "$CONSOLE_OPT"
  check_cmd_help 'pm down' 'pm down [--now]' 'Remove the containers and their volumes.' \
    "$NOW_OPT" "$CONSOLE_OPT"
  check_cmd_help 'pm proxy-restart' 'pm proxy-restart [--allow-all-hosts]' \
    'Check squid.conf with squid and restart the proxy.' \
    '--allow-all-hosts|open all public hosts until the proxy stops' "$CONSOLE_OPT"
}

@test "H-08 H-09 V7-06 the top-level shortcuts show their name without pm" {
  check_cmd_help up 'up [--allow-proxy-restart] [--allow-proxy-pull]' 'Start the sandbox.' \
    '--allow-proxy-restart|make the shared proxy new although others use it' \
    '--allow-proxy-pull|pull a newer image for the shared proxy' "$CONSOLE_OPT"
  check_cmd_help ps ps 'List the containers.' "$CONSOLE_OPT"
  check_cmd_help stop 'stop [--now]' 'Stop the containers.' "$NOW_OPT" "$CONSOLE_OPT"
  check_cmd_help start 'start' \
    'Start stopped containers.' "$CONSOLE_OPT"
  check_cmd_help down 'down [--now]' 'Remove the containers and their volumes.' \
    "$NOW_OPT" "$CONSOLE_OPT"
  check_cmd_help proxy-restart 'proxy-restart [--allow-all-hosts]' \
    'Check squid.conf with squid and restart the proxy.' \
    '--allow-all-hosts|open all public hosts until the proxy stops' "$CONSOLE_OPT"
}

@test "H-09 aliases are shown as config and pm in the command help" {
  run_help cf show -h
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr config show [--user|--project]" ]
  run_help help cf show
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr config show [--user|--project]" ]
  run_help podman up --help
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr pm up [--allow-proxy-restart] [--allow-proxy-pull]" ]
  run_help help podman up
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr pm up [--allow-proxy-restart] [--allow-proxy-pull]" ]
  run_help help pm up
  [ "$(sed -n 1p <<<"$output")" = "Usage: sbxctr pm up [--allow-proxy-restart] [--allow-proxy-pull]" ]
  run_help help config gen
  [[ "$output" == "Usage: sbxctr config gen "* ]]
}

# Every invocation that prints help, as one string per line
all_help_calls() {
  local c
  printf '%s\n' '' -h --help help 'help help' 'help dk' 'help docker' \
    'help init' 'help update' 'help exec' 'help keep' 'help doctor' 'help completion' 'help install' \
    'help pm' 'help podman' 'help podman ps' 'help config' 'help cf' pm podman config cf \
    'init -h' 'update -h' 'exec -h' 'keep -h' 'doctor -h' 'completion -h' 'install -h' 'dk -h'
  for c in up ps stop start down proxy-restart; do
    printf '%s\n' "$c -h" "pm $c -h" "help $c" "help pm $c" "podman $c --help"
  done
  for c in show gen keys validate mounts ca; do
    printf '%s\n' "config $c -h" "cf $c --help" "help config $c" "help cf $c"
  done
}

# One child bash runs every help call (a DEBUG trap in the test body would
# slow each line); prints one line per violation, then "COUNT <n>"
@test "H-01 H-03 H-04 H-11 every help call: stdout only, exit 0, at most 80 columns" {
  local out
  out=$(SCRIPT=$SCRIPT CALLS=$(all_help_calls) ERRF=$TMP/help-stderr bash <<'CHILD'
n=0
while IFS= read -r call; do
  # shellcheck disable=SC2086
  stdout=$("$SCRIPT" $call 2>"$ERRF")
  st=$?
  n=$((n + 1))
  [ "$st" -eq 0 ] || echo "call '$call': exit status $st"
  [ ! -s "$ERRF" ] || echo "call '$call': stderr: $(cat "$ERRF")"
  [[ $stdout == "Usage: sbxctr "* ]] ||
    echo "call '$call': stdout does not start with 'Usage: sbxctr ': $stdout"
  while IFS= read -r line; do
    # The two path lines of the config group help depend on $HOME and XDG
    [[ $line == "  user "* || $line == "  project "* ]] && continue
    ((${#line} <= 80)) ||
      echo "call '$call': ${#line} columns: $line"
  done <<<"$stdout"
done <<<"$CALLS"
echo "COUNT $n"
CHILD
  )
  local count=${out##*$'\n'}
  out=${out%"$count"}
  [ -z "$out" ] || { printf '%s' "$out" >&2; return 1; }
  [[ $count == "COUNT "* ]] && ((${count#COUNT } > 50))
}

@test "H-03 the exempt path lines of the config help may exceed 80 columns" {
  local long=$TMP/$(printf 'x%.0s' {1..70})
  XDG_CONFIG_HOME=$long run_help config -h
  grep -Fxq "  user     $long/sbxctr/config.toml" <<<"$output"
  local line
  while IFS= read -r line; do
    [[ $line == "  user "* ]] && continue
    ((${#line} <= 80)) || { echo "$line" >&2; return 1; }
  done <<<"$output"
}

@test "H-01 help forms of a group command and of the command are the same text" {
  local a b
  run_help config show -h
  a=$output
  run_help help config show
  b=$output
  [ "$a" = "$b" ]
  run_help pm ps -h
  a=$output
  run_help help pm ps
  b=$output
  [ "$a" = "$b" ]
}

@test "H-01 help of a group and of the group commands never needs a project" {
  rm "$PROJFILE"
  run_help pm
  run_help config
  run_help config mounts -h
  run_help pm up -h
  no_change
}

# --- H-11: help topics ---

@test "H-11 an unknown topic fails with 'help: unknown topic'" {
  run --separate-stderr "$SCRIPT" help bogus
  assert_usage_error "help: unknown topic 'bogus'" ""
  run --separate-stderr "$SCRIPT" help pm bogus
  [ "$status" -eq 2 ]
  [[ "$stderr" == "sbxctr: error: help: unknown topic '"*"'"$'\n'"hint: see 'sbxctr help'" ]]
  run --separate-stderr "$SCRIPT" help uc
  assert_usage_error "help: unknown topic 'uc'" ""
  run --separate-stderr "$SCRIPT" help mark
  assert_usage_error "help: unknown topic 'mark'" ""
}
