#!/usr/bin/env bats
# Tests of the sbxctr.sh `config` group (alias cf), version 8:
# docs/spec-cli.md (PR, OP, ER, H, CF rules, with V7-04 and V7-09 to V7-13)
# and docs/spec-toml-config.md (S1, S3, S4, S13); the group covers show,
# path, gen, keys, validate, and mounts, plus the mount entry validation; the
# base, shadow, and invariant parts of validate (CM-09) are in
# tests/sbxctr-shadow.bats; no container engine needed
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  # config show lists the env value; no test of this file fetches
  unset SBXCTR_BASE_REPO
  USER_CFG=$XDG_CONFIG_HOME/sbxctr/config.toml
  PROJ_CFG=$DEMO/sbxctr.toml
}

teardown() {
  teardown_fixture
}

# --- local helpers ---

# ER-01: exit 2, nothing on stdout, stderr is exactly the error line and
# the hint line; $1 is the message, $2 the help topic; needs
# `run --separate-stderr`
usage_err_is() {
  local want="sbxctr.sh: error: $1"$'\n'"hint: ${3:-see 'sbxctr.sh help${2:+ $2}'}"
  [ "$status" -eq 2 ] || { echo "status $status" >&2; return 1; }
  [ -z "$output" ] || { echo "stdout: $output" >&2; return 1; }
  [ "$stderr" = "$want" ] || { printf 'stderr: %s\n' "$stderr" >&2; return 1; }
}

# ER-07 lines for the working folder $1 (V7-20: the hint names PROG; HN-03:
# the next step moves to the hint line)
no_project_msg() {
  printf "sbxctr.sh: error: no project root found: no sbxctr.toml in %s or above\nhint: run 'sbxctr.sh init --here' in the project folder, or create a project with 'init'" "$1"
}

# Rows KEY|VALUE|SCOPE as the table of config show (CF-12): columns padded to
# the widest cell plus two, the last column unpadded
fmt_table() {
  local -a k v s
  local r a b c i w1=0 w2=0
  for r in 'KEY|VALUE|SCOPE' "$@"; do
    IFS='|' read -r a b c <<<"$r"
    k+=("$a") v+=("$b") s+=("$c")
    if ((${#a} > w1)); then w1=${#a}; fi
    if ((${#b} > w2)); then w2=${#b}; fi
  done
  for i in "${!k[@]}"; do
    printf '%-*s%-*s%s\n' $((w1 + 2)) "${k[i]}" $((w2 + 2)) "${v[i]}" "${s[i]}"
  done
}

# The key table of spec-toml-config S13.2 in table order, a key of several
# sections once per section: name|env|files|section|default|help (help
# without the Markdown backticks of the spec)
GH_PERMS=contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read
KEY_TABLE=(
  'code_dir|SBXCTR_CODE_DIR|user|user|~/code|folder that holds the project folders'
  "install_dir|SBXCTR_INSTALL_DIR|user|user|~/.local/bin|folder that 'install' copies sbxctr.sh to"
  'aliases|SBXCTR_ALIASES|user|user||extra command names for install and completion, comma-separated'
  'hints|SBXCTR_HINTS|user|user|on|print a hint line after each error and warning: on or off'
  'name|none|project|project|none, required|project name, used for the containers'
  'runtime|SBXCTR_RUNTIME|user,project|project|podman|container runtime for top-level commands: podman or docker'
  'base_repo|SBXCTR_BASE_REPO|user,project|project|bugrasan/sandbox-container|Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path'
  'base_ref|SBXCTR_BASE_REF|user,project|project|v8|branch, tag, or full commit hash of base_repo'
  'stale_shadow|SBXCTR_STALE_SHADOW|user,project|project|refuse|up with a stale shadow: refuse or warn'
  'relative_worktrees|SBXCTR_RELATIVE_WORKTREES|user,project|project|on|up sets worktree.useRelativePaths in mnt-workspaces/ repos: on or off'
  'down_now_timeout|SBXCTR_DOWN_NOW_TIMEOUT|user,project|project|3|seconds per container for down --now, 1 to 3600'
  "working_dir|SBXCTR_AGENT_WORKING_DIR|project|agent||the agent's working directory, inside /workspaces (empty: the image default)"
  'git_author|SBXCTR_GIT_AUTHOR|user,project|agent|none|git identity in the agent: none, host (your global git identity), or app'
  'git_app_name|SBXCTR_GIT_APP_NAME|user,project|agent||git author name when git_author is app'
  'git_app_email|SBXCTR_GIT_APP_EMAIL|user,project|agent||git author email when git_author is app'
  'base_image|SBXCTR_BASE_IMAGE|user,project|agent||base image for building the agent (empty: the Dockerfile default)'
  'image|SBX_AGENT_IMAGE|user,project|agent|ghcr.io/bugrasan/sbx-agent:1|image name of the service (Compose image)'
  'image|SBX_PROXY_IMAGE|user,project|proxy|ghcr.io/bugrasan/sbx-proxy:1|image name of the service (Compose image)'
  'build|SBXCTR_AGENT_BUILD|user,project|agent||folder with a Dockerfile; set, the service is built (Compose build)'
  'build|SBXCTR_PROXY_BUILD|user,project|proxy||folder with a Dockerfile; set, the service is built (Compose build)'
  'pull_policy|SBXCTR_AGENT_PULL_POLICY|user,project|agent|missing|Compose pull policy: always, never, missing, build, daily, weekly, every_<d>'
  'pull_policy|SBXCTR_PROXY_PULL_POLICY|user,project|proxy|missing|Compose pull policy: always, never, missing, build, daily, weekly, every_<d>'
  'proxy_timeout|SBXCTR_PROXY_TIMEOUT|user,project|proxy|60|seconds up and start wait for a healthy proxy, 10 to 600'
  'enabled|SBXCTR_BROKER_ENABLED|user,project|broker|off|GitHub token broker: on or off'
  'gh_apps_client_id|SBXCTR_GH_APPS_CLIENT_ID|user,project|broker||client ID of the GitHub App'
  'gh_apps_installation_id|SBXCTR_GH_APPS_INSTALLATION_ID|user,project|broker||installation ID of the GitHub App'
  "gh_apps_token_repos|none|project|broker||repos the broker token may use, separated by ','; required when the broker is on"
  'gh_apps_key_file|SBXCTR_GH_APPS_KEY_FILE|user,project|broker|~/.config/sbxctr/gh-app.pem.age|age-encrypted private key of the GitHub App'
  'age_identity|SBXCTR_AGE_IDENTITY|user,project|broker||age identity file for the key (empty: passphrase)'
  'image|SBX_BROKER_IMAGE|user,project|broker|ghcr.io/bugrasan/sbx-broker:1|image name of the service (Compose image)'
  'build|SBXCTR_BROKER_BUILD|user,project|broker||folder with a Dockerfile; set, the service is built (Compose build)'
  'pull_policy|SBXCTR_BROKER_PULL_POLICY|user,project|broker|missing|Compose pull policy: always, never, missing, build, daily, weekly, every_<d>'
  "gh_apps_token_perms|SBXCTR_GH_APPS_TOKEN_PERMS|user,project|broker|$GH_PERMS|broker token permissions as name:level pairs"
  'broker_refresh|SBXCTR_BROKER_REFRESH|user,project|broker|2700|seconds before the broker mints a new token, 300 to 3300'
  'broker_max_runtime|SBXCTR_BROKER_MAX_RUNTIME|user,project|broker|4h|longest broker run, a whole number with optional s, m, h, or d; 0 for no limit'
  'broker_revoke_grace|SBXCTR_BROKER_REVOKE_GRACE|user,project|broker|600|seconds the broker keeps the old token valid after a refresh, 60 to 3600 − broker_refresh − 60'
  'broker_key_timeout|SBXCTR_BROKER_KEY_TIMEOUT|user,project|broker|120|seconds the broker waits for the key, 10 to 600'
)

# ROWS: all keys with their defaults as config show prints them, in table
# order; ~ is the test home; project.name is that of the fixture, or the
# default with any $1 (outside a project); a required key without a value
# is ""
default_rows() {
  local row name env files sec def help
  ROWS=()
  for row in "${KEY_TABLE[@]}"; do
    IFS='|' read -r name env files sec def help <<<"$row"
    def=${def/#\~/$HOME}
    [ "$def" != 'none, required' ] || def=''
    ROWS+=("$sec.$name|${def:-\"\"}|default")
  done
  [ -n "${1-}" ] || set_row project.name demo project
}

# Sets the row of key $1 (<section>.<key>, V7-21) in ROWS to value $2 and
# scope $3
set_row() {
  local i
  for i in "${!ROWS[@]}"; do
    [[ ${ROWS[i]} != "$1|"* ]] || ROWS[i]="$1|$2|$3"
  done
}

# Prints the commented-out keys of section $1 for file scope $2 (user or
# project), as the body of spec-toml-config S13.5; <name> is demo, and the
# line of the key name is active
gen_body() {
  local row name env files sec def help
  for row in "${KEY_TABLE[@]}"; do
    IFS='|' read -r name env files sec def help <<<"$row"
    [[ $sec == "$1" && ",$files," == *",$2,"* ]] || continue
    if [ "$name" = name ]; then
      printf '# %s\nname = "demo"\n' "$help"
      continue
    fi
    # S13.5: an example value, as the default is empty
    [ "$name" != working_dir ] || def='/workspaces/<repo>'
    printf '# %s\n#%s = "%s"\n' "$help" "$name" "$def"
  done
}

# The CM-08 lines of config show for the fixture's base: one per base file,
# then the base version
base_lines() {
  local f
  for f in acceptance.sh compose.broker.yaml compose.mounts.yaml \
    compose.podman.yaml compose.yaml squid.conf; do
    printf '%-21s%s\n' "$f:" "sbx-base/$f"
  done
  printf '%-21s%s\n' base: "v8 ($(manifest_value source), ${FIX_COMMIT:0:7})"
}

# Shadows compose.mounts.yaml (SH-02) unless it is, so a test may write the
# local file without an untracked override (SH-06)
shadow_mounts() {
  [ -f "$MOUNTS_FILE" ] || make_shadow compose.mounts.yaml
}

# Option line of a command help (H-08): two spaces, spec padded to 26,
# description from column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
}

# Prints the file `config gen` must write for scope $1 (user or project),
# written out from the headers of spec-toml-config S9 and the bodies of S13.5
expected_gen() {
  if [ "$1" = user ]; then
    printf '%s\n' \
      '# sbxctr config file (user); parsed, never sourced; TOML subset (see INSTRUCTIONS.md)' \
      '# Precedence: command-line option > environment variable SBXCTR_<KEY> > project sbxctr.toml > this file > default'
  else
    printf '%s\n' \
      '# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)' \
      "# The folder that holds this file is the project root; the key name in [project] is the project name" \
      '# Home mounts are configured separately in sbx-local/compose.mounts.yaml, not here' \
      '# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default'
  fi
  local sec secs=(project agent proxy broker)
  [ "$1" != user ] || secs=(user "${secs[@]}")
  for sec in "${secs[@]}"; do
    printf '\n[%s]\n' "$sec"
    gen_body "$sec" "$1"
  done
}

# --- CF-01, CF-02: group, alias, verbs ---

@test "CF-01 bare config and cf print the same group help, exit 0" {
  run "$SCRIPT" config
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Usage: sbxctr.sh config <command> [options]        alias: cf" ]
  local want=$output
  run "$SCRIPT" cf
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
}

@test "CF-01 cf is the same group as config; messages use config" {
  run "$SCRIPT" config path
  local want=$output
  run "$SCRIPT" cf path
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  run --separate-stderr "$SCRIPT" cf gen
  usage_err_is "config gen: --user or --project required" config
}

@test "CF-01 an unknown verb is config: unknown command, exit 2" {
  run --separate-stderr "$SCRIPT" config bogus
  usage_err_is "config: unknown command 'bogus'" config
  run --separate-stderr "$SCRIPT" cf bogus
  usage_err_is "config: unknown command 'bogus'" config
}

@test "CF-02 OP-09 get, set, unset, edit, check, and local are unknown verbs" {
  local v
  for v in get set unset edit check local; do
    run --separate-stderr "$SCRIPT" config "$v"
    usage_err_is "config: unknown command '$v'" config
  done
}

@test "OP-09 uc, user-config, and mark are unknown commands" {
  local v
  for v in uc user-config mark; do
    run --separate-stderr "$SCRIPT" "$v" show
    usage_err_is "unknown command '$v'" ''
  done
}

@test "CF-05 V7-09 keys and mounts take no scope flag" {
  local v f
  for v in keys mounts; do
    for f in --user --project; do
      run --separate-stderr "$SCRIPT" config "$v" "$f"
      usage_err_is "config $v: unknown option '$f'" config
    done
  done
}

@test "CF-04 --user and --project exclude each other" {
  local v
  for v in show path gen validate; do
    run --separate-stderr "$SCRIPT" config "$v" --user --project
    usage_err_is "config $v: --user and --project exclude each other" config
  done
}

@test "CF-03 flags come after the verb" {
  run --separate-stderr "$SCRIPT" config --user show
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [ "${stderr##*$'\n'}" = "hint: see 'sbxctr.sh help config'" ]
}

# --- OP: option parsing in the config verbs ---

@test "ER-01 OP-02 an unknown option prints two lines and no usage text" {
  run --separate-stderr "$SCRIPT" config gen --bogus
  usage_err_is "config gen: unknown option '--bogus'" config
  run --separate-stderr "$SCRIPT" config show -x
  usage_err_is "config show: unknown option '-x'" config
  run --separate-stderr "$SCRIPT" config show -v
  usage_err_is "config show: unknown option '-v'" config
}

@test "OP-04 an abbreviated long option is an unknown option" {
  run --separate-stderr "$SCRIPT" config gen --user --dry
  usage_err_is "config gen: unknown option '--dry'" config
  run --separate-stderr "$SCRIPT" config show --proj
  usage_err_is "config show: unknown option '--proj'" config
  run --separate-stderr "$SCRIPT" config mounts --upd
  usage_err_is "config mounts: unknown option '--upd'" config
}

@test "OP-08 a repeated flag is a usage error" {
  run --separate-stderr "$SCRIPT" config show --user --user
  usage_err_is "config show: --user given twice" config
  run --separate-stderr "$SCRIPT" config gen --user --force --force
  usage_err_is "config gen: --force given twice" config
  run --separate-stderr "$SCRIPT" config mounts --diff --diff
  usage_err_is "config mounts: --diff given twice" config
  run --separate-stderr "$SCRIPT" config mounts --update --update
  usage_err_is "config mounts: --update given twice" config
}

@test "OP-10 a verb without operands fails on the first one" {
  local v
  for v in show path keys validate mounts; do
    run --separate-stderr "$SCRIPT" config "$v" extra
    usage_err_is "config $v: unexpected argument 'extra'" config
  done
  run --separate-stderr "$SCRIPT" config gen --user extra
  usage_err_is "config gen: unexpected argument 'extra'" config
}

@test "OP-06 -h wins over errors and touches neither config nor files" {
  write_proj '[project]' 'runtime = podman'
  cd "$TMP"
  local v
  for v in show path gen keys validate mounts; do
    run --separate-stderr "$SCRIPT" config "$v" --bogus -h
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    [[ "${lines[0]}" == "Usage: sbxctr.sh config $v"* ]]
  done
  run "$SCRIPT" config gen --user --force --dry-run --help
  [ "$status" -eq 0 ]
  [ ! -e "$USER_CFG" ]
}

# --- H-08, H-09, H-10: help of the config verbs ---

@test "H-08 H-09 V7-06 config verb help: usage, description, layout" {
  local row v usage desc
  local -a L
  local -a rows=(
    'show|config show [--user|--project]|Show effective values and where each one comes from.'
    'path|config path [--user|--project]|Print the config file paths.'
    'gen|config gen --user|--project [--dry-run|--diff|--force]|Write a commented config template.'
    'keys|config keys|List every key with sections, default, and explanation.'
    'validate|config validate [--user|--project]|Check the config files; in a project also base, shadows, and mounts.'
    'mounts|config mounts [options]|Choose mnt-home/ entries for sbx-local/compose.mounts.yaml.'
  )
  for row in "${rows[@]}"; do
    # the usage text of gen holds '|', so split off verb and description
    v=${row%%|*}
    desc=${row##*|}
    usage=${row#*|}
    usage=${usage%|*}
    run "$SCRIPT" config "$v" -h
    [ "$status" -eq 0 ]
    mapfile -t L <<<"$output"
    [ "${L[0]}" = "Usage: sbxctr.sh $usage" ]
    [ -z "${L[1]}" ]
    [ "${L[2]}" = "$desc" ]
    [ -z "${L[3]}" ]
    [ "${L[4]}" = "Options:" ]
    [ "${L[-1]}" = "Exit codes: 0 ok, 1 error, 2 usage" ]
    [ -z "${L[-2]}" ]
    [ "${L[-3]}" = "$(opt_line '-h, --help' 'show this help')" ]
  done
}

@test "H-10 config option descriptions are verbatim, from column 29" {
  run "$SCRIPT" config gen -h
  output_has_line "$(opt_line '--user' 'use the user file')"
  output_has_line "$(opt_line '--project' 'use the project file')"
  output_has_line "$(opt_line '--diff' 'print a diff; write nothing')"
  output_has_line "$(opt_line '--force' 'overwrite an existing target; keep a backup')"
  run "$SCRIPT" config show -h
  output_has_line "$(opt_line '--user' 'use the user file')"
  output_has_line "$(opt_line '--project' 'use the project file')"
  run "$SCRIPT" config mounts -h
  output_has_line "$(opt_line '--update' 'merge; ask before adding candidates (default)')"
  output_has_line "$(opt_line '--add-all' 'add all candidates without prompts')"
  output_has_line "$(opt_line '--remove-all' 'remove mounts; keep mnt-home/ files')"
  output_has_line "$(opt_line '--diff' 'print a diff; write nothing')"
  output_has_line "$(opt_line '--force' 'overwrite an existing target; keep a backup')"
}

@test "OUT-04 H-10 every config command lists --console" {
  local v
  for v in show path gen keys validate mounts; do
    run "$SCRIPT" config "$v" -h
    output_has_line "$(opt_line '--console <form>' 'output form: auto, tty, or plain')" ||
      { echo "config $v: $output" >&2; return 1; }
  done
}

# --- output conventions of the config commands (OUT-01, OUT-04, OUT-08) ---

@test "OUT-04 config gen, mounts, and validate refuse an invalid --console value" {
  local v
  for v in "gen --user" mounts validate; do
    # shellcheck disable=SC2086
    run --separate-stderr "$SCRIPT" config $v --console always
    usage_err_is "config ${v%% *}: --console 'always' is invalid" config 'use auto, tty, or plain' ||
      { echo "config $v" >&2; return 1; }
  done
  [ ! -e "$USER_CFG" ]
  [ ! -e "$MOUNTS_FILE" ]
}

@test "OUT-01 OUT-10 config gen --console tty prints the Written line with the done glyph" {
  run --separate-stderr "$SCRIPT" config gen --user --console tty
  [ "$status" -eq 0 ]
  grep -Eq "^ ✔ $(cell_ere "$USER_CFG")  +Written *\$" <<<"$output" || { echo "$output" >&2; return 1; }
  no_color_codes
}

@test "OUT-01 OUT-10 config mounts --console tty: Shadowed and Written lines line up" {
  mkdir "$DEMO/mnt-home/.claude"
  run --separate-stderr "$SCRIPT" config mounts --add-all --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^ ✔ compose\.mounts\.yaml +Shadowed +sbx-local/compose\.mounts\.yaml$' <<<"$(tty_lines)" ||
    { echo "$output" >&2; return 1; }
  grep -Eq '^ ✔ compose\.mounts\.yaml +Written +1 mounts$' <<<"$(tty_lines)"
  assert_tty_columns
}

@test "OUT-10 config mounts with SBXCTR_CONSOLE=plain prints plain status lines" {
  export SBXCTR_CONSOLE=plain
  run --separate-stderr "$SCRIPT" config mounts
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "compose.mounts.yaml Written 0 mounts"
  no_prog_prefix
}

@test "OUT-08 CM-09 validate --console tty: OK lines with the done glyph, aligned" {
  run --separate-stderr "$SCRIPT" config validate --console tty
  [ "$status" -eq 0 ]
  local t
  t=$(tty_lines)
  grep -Eq "^ - $(cell_ere "$USER_CFG") +Skipped +not found\$" <<<"$t" || { echo "$t" >&2; return 1; }
  grep -Eq "^ ✔ $(cell_ere "$PROJ_CFG") +OK *\$" <<<"$t"
  grep -Eq '^ ✔ local files +OK +0 mounts, 0 shadows$' <<<"$t"
  assert_tty_columns
}

@test "OUT-08 CM-09 validate: an error is a status line with the error glyph on stdout, exit 1" {
  write_mounts_file .nope
  run --separate-stderr "$SCRIPT" config validate --console tty
  [ "$status" -eq 1 ]
  grep -Eq '^ ✘ .+ +Error +.*source missing' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
  no_hint
  lacks_line_re '^sbxctr\.sh: error: ' "$stderr"
}

@test "OUT-08 OUT-07 validate status lines carry no program prefix" {
  write_mounts_file .nope
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  no_prog_prefix
  output_has_error "source missing: mnt-home/.nope" "create it, or remove the entry"
}

# Sets up a validate run whose error has a two-line detail: a repo list with
# a newline ("one", "two")
multiline_detail() {
  write_proj '[broker]' 'enabled = "on"' 'gh_apps_token_repos = "one\ntwo"'
}

@test "OUT-01 OUT-08 validate --console tty: a multi-line detail keeps its later lines, under the details column" {
  multiline_detail
  run --separate-stderr "$SCRIPT" config validate --console tty
  [ "$status" -eq 1 ]
  local first next pre pad
  first=$(grep -E "^ ✘ settings +Error +gh_apps_token_repos 'one\$" <<<"$output") ||
    { printf '%q\n' "$output" >&2; return 1; }
  next=$(grep -A1 -F -- "$first" <<<"$output" | tail -n 1)
  pre=${first%%gh_apps_token_repos*}
  printf -v pad '%*s' "${#pre}" ''
  [[ $next == "${pad}two' is invalid" ]] ||
    { printf '%q\n' "$output" >&2; return 1; }
  # the first status line after the detail
  grep -A9 -F -- "$first" <<<"$output" | sed 1d | grep -m1 '^ [^ ]' | grep -Eq '^ ✘ settings +Error +key file'
}

@test "OUT-01 OUT-08 validate plain: a multi-line detail indents its later lines under the details" {
  multiline_detail
  run --separate-stderr "$SCRIPT" config validate --console plain
  [ "$status" -eq 1 ]
  local want
  printf -v want '%s\n%15s%s' "settings Error gh_apps_token_repos 'one" '' \
    "two' is invalid"$'\n'"hint: use repo names separated by ','"
  [[ $output == *"$want"* ]] || { printf '%q\n' "$output" >&2; return 1; }
}

@test "H-03 config help lines have at most 80 columns" {
  local v line
  for v in "" show path gen keys validate mounts; do
    run "$SCRIPT" config $v -h
    while IFS= read -r line; do
      # the two path lines of the group help may be longer
      [[ $line == "  user "* || $line == "  project "* ]] && continue
      [ "${#line}" -le 80 ] || { echo "long: $line" >&2; return 1; }
    done <<<"$output"
  done
}

@test "H-07 V7-04 group help of config lists the real user file path" {
  run "$SCRIPT" config -h
  [ "$status" -eq 0 ]
  output_has_line "  user     $USER_CFG"
  output_has_line '  project  <project>/sbxctr.toml (also marks the project root)'
  [[ "$output" == *"Precedence: option > env SBXCTR_<KEY> > project file > user file > default"* ]]
  output_has_line "$(printf '  %-10s%s' validate 'check the config, base, shadows, mounts, and broker settings')"
  [[ "$output" != *"[project]"* && "$output" != *sbxctr.conf* ]]
}

# --- CF-10 to CF-14: config show ---

@test "CF-10 CF-11 CF-12 CF-15 CM-08 show prints header, base lines, blank line, and table" {
  mkdir -p "${USER_CFG%/*}"
  printf '[user]\ninstall_dir = "~/bin"\naliases = "sc,sbx"\n' >"$USER_CFG"
  default_rows
  set_row user.aliases sc,sbx user
  set_row user.install_dir "$HOME/bin" user
  set_row project.runtime docker env
  SBXCTR_RUNTIME=docker run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG" 'project:' "$PROJ_CFG"
    base_lines
    echo
    fmt_table "${ROWS[@]}"
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-12 show keeps a value that contains a pipe in the VALUE column" {
  SBXCTR_RUNTIME='a|b' run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^project\.runtime +a\|b +env$' <<<"$output"
}

@test "CF-11 show marks a missing user file with three spaces" {
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  output_has_line "$(printf '%-13s%s' 'user:' "$USER_CFG   [missing]")"
}

@test "CF-11 CF-12 S13 V7-21 show with only defaults lists every key as default" {
  default_rows
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG   [missing]" 'project:' "$PROJ_CFG"
    base_lines
    echo
    fmt_table "${ROWS[@]}"
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-11 CM-08 show outside a project prints project (none), no base lines" {
  cd "$TMP"
  default_rows '<name>'
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG   [missing]" 'project:' '(none)'
    echo
    fmt_table "${ROWS[@]}"
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-06 S1 .sbxctr and sbxctr.conf are no project marker" {
  rm "$PROJ_CFG"
  printf '# old\n' >"$DEMO/.sbxctr"
  printf '# old\n' >"$DEMO/sbxctr.conf"
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  output_has_line "$(printf '%-13s%s' 'project:' '(none)')"
  [[ "$output" != *"squid.conf:"* ]]
}

@test "CM-08 show without sbx-base/ omits the base lines and creates nothing" {
  base_unlock
  rm -r "$BASE"
  local before
  before=$(tree_sum "$DEMO")
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [[ "$output" != *"squid.conf:"* && "$output" != *"base:"* ]]
  [ "$(tree_sum "$DEMO")" = "$before" ]
}

@test "CF-12 show: origin is env, project, user, or default, in that order" {
  mkdir -p "${USER_CFG%/*}"
  printf '[user]\ncode_dir = "/u"\ninstall_dir = "/u/bin"\n[project]\nruntime = "docker"\n' >"$USER_CFG"
  write_proj '[project]' 'runtime = "podman"'
  default_rows
  set_row user.code_dir /e env
  set_row user.install_dir /u/bin user
  set_row project.runtime podman project
  SBXCTR_CODE_DIR=/e run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  fmt_table "${ROWS[@]}" | assert_file_is <(printf '%s\n' "$output" | sed '1,/^$/d')
}

@test "CF-12 show: an empty value counts as unset at every level" {
  mkdir -p "${USER_CFG%/*}"
  printf '[user]\naliases = "x,y"\n[project]\nruntime = "docker"\n' >"$USER_CFG"
  write_proj '[project]' 'runtime = ""'
  SBXCTR_RUNTIME= run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^user\.aliases +x,y +user$' <<<"$output"
  grep -Eq '^project\.runtime +docker +user$' <<<"$output"
}

@test "CF-12 show: an empty default prints two double quotes" {
  run "$SCRIPT" config show
  grep -Eq '^user\.aliases +"" +default$' <<<"$output"
}

@test "CF-12 show --user lists the keys set in the user file only" {
  mkdir -p "${USER_CFG%/*}"
  printf '[user]\ninstall_dir = "~/bin"\n[project]\nruntime = "docker"\n' >"$USER_CFG"
  write_proj '[project]' 'stale_shadow = "warn"'
  run --separate-stderr "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG"
    echo
    fmt_table "user.install_dir|$HOME/bin|user" 'project.runtime|docker|user'
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-12 show --user with no keys set prints the header row only" {
  run --separate-stderr "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG   [missing]"
    echo
    fmt_table
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-11 CF-12 CM-08 show --project lists the project file keys and base lines" {
  mkdir -p "${USER_CFG%/*}"
  printf '[project]\nruntime = "docker"\n' >"$USER_CFG"
  write_proj '[agent]' 'working_dir = "/workspaces/demo"' '[project]' 'runtime = "podman"'
  SBXCTR_RUNTIME=/e run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'project:' "$PROJ_CFG"
    base_lines
    echo
    fmt_table 'project.name|demo|project' 'project.runtime|podman|project' 'agent.working_dir|/workspaces/demo|project'
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-16 S13.1 show: [user] in the project file warns once and its keys are skipped" {
  mkdir -p "${USER_CFG%/*}"
  printf '[user]\ncode_dir = "/u"\n' >"$USER_CFG"
  write_proj '[user]' 'code_dir = "/p"' 'aliases = "a"'
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr.sh: warning: $PROJ_CFG:1: [user] is allowed in the user file only
hint: move it to $USER_CFG" ]
  grep -Eq '^user\.code_dir +/u +user$' <<<"$output"
  grep -Eq '^user\.aliases +"" +default$' <<<"$output"
  [ "$(grep -c ' project$' <<<"$output")" -eq 1 ]
  grep -Eq '^project\.name +demo +project$' <<<"$output"
}

@test "CF-16 S13.2 show: a project-only key in the user file is skipped with a warning" {
  mkdir -p "${USER_CFG%/*}"
  printf '[agent]\nworking_dir = "/workspaces/x"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr.sh: warning: $USER_CFG:2: 'working_dir' is a project setting
hint: put it in the sbxctr.toml of the project" ]
  grep -Eq '^agent\.working_dir +"" +default$' <<<"$output"
}

@test "CF-16 S13 show --project lists only keys whose file scope includes the project" {
  write_proj '[project]' 'runtime = "docker"' '[agent]' 'image = "x:1"' '[broker]' 'enabled = "on"'
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ]
  fmt_table 'project.name|demo|project' 'project.runtime|docker|project' 'agent.image|x:1|project' 'broker.enabled|on|project' |
    assert_file_is <(printf '%s\n' "$output" | sed '1,/^$/d')
}

@test "S3 S13 checks run in order: file scope before section" {
  mkdir -p "${USER_CFG%/*}"
  write_proj '[project]' 'code_dir = "/p"'
  printf '[project]\ncode_dir = "/u"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJ_CFG:2: 'code_dir' is a user setting"* ]]
  [[ "$stderr" != *"is not a key of"* ]]
  run --separate-stderr "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$USER_CFG:2: 'code_dir' is not a key of [project]"$'\n'"hint: move it to [user]" ]]
  [[ "$stderr" != *"is a user setting"* ]]
}

@test "S3 complete_names is an unknown key and SBXCTR_COMPLETE_NAMES is not read" {
  mkdir -p "${USER_CFG%/*}"
  printf '[user]\ncomplete_names = "x"\n' >"$USER_CFG"
  SBXCTR_COMPLETE_NAMES=y run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [[ "$stderr" == "sbxctr.sh: warning: $USER_CFG:2: "* ]]
  grep -Eq '^user\.aliases +"" +default$' <<<"$output"
  [[ "$output" != *complete_names* ]]
}

@test "CF-06 show --project outside a project dies with ER-07" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "$(no_project_msg "$TMP")" ]
}

@test "CF-14 show prints no name, repo, worktrees, or mount list" {
  mkdir "$DEMO/mnt-home/.claude"
  write_mounts_file .claude
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [[ "$output" != *"name:"* && "$output" != *"repo:"* ]]
  [[ "$output" != *"worktrees:"* && "$output" != *"mounts:"* ]]
  [[ "$output" != *"../mnt-home/.claude"* ]]
}

@test "CF-14 show writes nothing" {
  mkdir "$DEMO/mnt-home/.claude"
  local before
  before=$(tree_sum "$TMP")
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$(tree_sum "$TMP")" = "$before" ]
}

@test "CF-07 show prints a TOML warning once, before the output" {
  write_proj '[project]' 'runtime = podman'
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr.sh: warning: $PROJ_CFG:2: value must be quoted
hint: put the value in double quotes" ]
}

@test "S1 show reads config.toml, not sbxctr.conf in the XDG folder" {
  mkdir -p "${USER_CFG%/*}"
  printf '[project]\nruntime = "docker"\n' >"${USER_CFG%/*}/sbxctr.conf"
  run "$SCRIPT" config show
  grep -Eq '^project\.runtime +podman +default$' <<<"$output"
}

@test "S1 show: an empty XDG_CONFIG_HOME counts as unset" {
  mkdir -p "$HOME/.config/sbxctr"
  printf '[project]\nruntime = "docker"\n' >"$HOME/.config/sbxctr/config.toml"
  XDG_CONFIG_HOME= run "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  output_has_line "$(printf '%-13s%s' 'user:' "$HOME/.config/sbxctr/config.toml")"
  grep -Eq '^project\.runtime +docker +user$' <<<"$output"
}

# --- CF-20 to CF-22: config path ---

@test "CF-20 path prints the user and project lines with width 9" {
  run --separate-stderr "$SCRIPT" config path
  [ "$status" -eq 0 ]
  printf '%-9s%s\n%-9s%s\n' 'user:' "$USER_CFG" 'project:' "$PROJ_CFG" |
    assert_file_is <(printf '%s\n' "$output")
}

@test "CF-20 path outside a project prints project (none)" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config path
  [ "$status" -eq 0 ]
  printf '%-9s%s\n%-9s%s\n' 'user:' "$USER_CFG" 'project:' '(none)' |
    assert_file_is <(printf '%s\n' "$output")
}

@test "CF-21 CF-22 path --user prints the bare path, file or not" {
  [ ! -e "$USER_CFG" ]
  run --separate-stderr "$SCRIPT" config path --user
  [ "$status" -eq 0 ]
  [ "$output" = "$USER_CFG" ]
  run --separate-stderr "$SCRIPT" config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$PROJ_CFG" ]
}

@test "CF-21 path --project works from a subfolder of the project" {
  mkdir -p "$WS/demo/deep/er"
  cd "$WS/demo/deep/er"
  run "$SCRIPT" config path --project
  [ "$status" -eq 0 ]
  [ "$output" = "$PROJ_CFG" ]
}

@test "CF-21 path --project outside a project dies with ER-07" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config path --project
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "$(no_project_msg "$TMP")" ]
}

@test "CF-21 path --user needs no project and honors XDG_CONFIG_HOME" {
  cd "$TMP"
  XDG_CONFIG_HOME=$TMP/xdg-other run "$SCRIPT" config path --user
  [ "$status" -eq 0 ]
  [ "$output" = "$TMP/xdg-other/sbxctr/config.toml" ]
  XDG_CONFIG_HOME= run "$SCRIPT" config path --user
  [ "$output" = "$HOME/.config/sbxctr/config.toml" ]
}

@test "S1 path: project discovery needs a regular file sbxctr.toml" {
  rm "$PROJ_CFG"
  mkdir "$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config path --project
  [ "$status" -eq 1 ]
  [ "$stderr" = "$(no_project_msg "$DEMO")" ]
}

# --- CF-40 to CF-45: config keys ---

@test "CF-44 CF-45 keys prints the first key block verbatim" {
  run --separate-stderr "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  mapfile -t lines <<<"$output"
  printf '%s\n' "${lines[@]:0:6}" | assert_file_is <(printf '%s\n' \
    code_dir '  env:       SBXCTR_CODE_DIR' '  files:     user' \
    '  section:   user' '  default:   ~/code' \
    '  folder that holds the project folders')
  [ -z "${lines[6]}" ]
}

@test "CF-40 CF-44 S13 V7-21 keys prints one block per key and section in table order" {
  run "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  mapfile -t lines <<<"$output"
  local -a want=() envs=() files=() secs=() defs=() helps=()
  local row n v f s d h
  for row in "${KEY_TABLE[@]}"; do
    IFS='|' read -r n v f s d h <<<"$row"
    want+=("$n") envs+=("$v") files+=("${f/,/, }") secs+=("$s") defs+=("${d:-\"\"}") helps+=("$h")
  done
  local i k
  [ "${#lines[@]}" -eq $((${#want[@]} * 7 - 1)) ] || { echo "lines: ${#lines[@]}" >&2; return 1; }
  for i in "${!want[@]}"; do
    k=${want[i]}
    [ "${lines[i * 7]}" = "$k" ] || { echo "block $i: ${lines[i * 7]}" >&2; return 1; }
    [ "${lines[i * 7 + 1]}" = "  env:       ${envs[i]}" ] || { echo "$k: ${lines[i * 7 + 1]}" >&2; return 1; }
    [ "${lines[i * 7 + 2]}" = "  files:     ${files[i]}" ]
    [ "${lines[i * 7 + 3]}" = "  section:   ${secs[i]}" ] || { echo "$k: ${lines[i * 7 + 3]}" >&2; return 1; }
    [ "${lines[i * 7 + 4]}" = "  default:   ${defs[i]}" ] ||
      { echo "$k: ${lines[i * 7 + 4]}" >&2; return 1; }
    [ "${lines[i * 7 + 5]}" = "  ${helps[i]}" ] || { echo "$k: ${lines[i * 7 + 5]}" >&2; return 1; }
    if ((i < ${#want[@]} - 1)); then [ -z "${lines[i * 7 + 6]}" ]; fi
  done
}

@test "WS-07 S13.3 the key name has no env name: keys prints none, and no variable sets it" {
  run "$SCRIPT" config keys
  [[ $output == *$'\n\nname\n  env:       none\n  files:     project\n  section:   project\n  default:   none, required\n'* ]] ||
    { echo "$output" >&2; return 1; }
  name=x NAME=x none=x SBXCTR_NAME=x SBXCTR_PROJECT_NAME=x run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^project\.name +demo +project$' <<<"$output"
}

@test "WS-07 WS-02 config show without a name prints an empty name and working_dir" {
  : >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  grep -Eq '^project\.name +"" +default$' <<<"$output"
  grep -Eq '^agent\.working_dir +"" +default$' <<<"$output"
}

@test "CF-43 keys no longer prints section.key lines" {
  run "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  [[ "$output" != *user.code_dir* && "$output" != *project.base_ref* ]]
}

@test "CF-40 keys works outside a project and writes nothing" {
  cd "$TMP"
  local before
  before=$(tree_sum "$TMP")
  run "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  [ "$(tree_sum "$TMP")" = "$before" ]
}

# --- CF-30 to CF-37: config gen ---

@test "CF-30 gen without a scope is config gen: --user or --project required" {
  run --separate-stderr "$SCRIPT" config gen
  usage_err_is "config gen: --user or --project required" config
  run --separate-stderr "$SCRIPT" config gen --dry-run
  usage_err_is "config gen: --user or --project required" config
}

@test "CF-31 --dry-run, --diff, and --force exclude each other" {
  run --separate-stderr "$SCRIPT" config gen --user --dry-run --diff
  usage_err_is "config gen: --dry-run and --diff exclude each other" config
  run --separate-stderr "$SCRIPT" config gen --user --force --dry-run
  usage_err_is "config gen: --force and --dry-run exclude each other" config
  run --separate-stderr "$SCRIPT" config gen --project --diff --force
  usage_err_is "config gen: --diff and --force exclude each other" config
}

@test "OP-11 gen names the first two clashing options in command-line order" {
  run --separate-stderr "$SCRIPT" config gen --user --diff --force --dry-run
  usage_err_is "config gen: --diff and --force exclude each other" config
  run --separate-stderr "$SCRIPT" config gen --dry-run --user --force --diff
  usage_err_is "config gen: --dry-run and --force exclude each other" config
}

@test "CF-34 OUT-10 gen --user writes the user file and prints the Written line" {
  [ ! -e "${USER_CFG%/*}" ]
  run --separate-stderr "$SCRIPT" config gen --user
  [ "$status" -eq 0 ]
  [ "$output" = "$USER_CFG Written" ]
  [ -z "$stderr" ]
}

@test "CF-38 S9 S13.5 gen --user writes the user header and the body with every key" {
  run "$SCRIPT" config gen --user
  [ "$status" -eq 0 ]
  expected_gen user | assert_file_is "$USER_CFG"
  [[ "$(sed -n 1p "$USER_CFG")" == '# sbxctr config file (user); parsed, never sourced;'* ]]
  file_has_line "$USER_CFG" '#code_dir = "~/code"'
  file_has_line "$USER_CFG" '#base_repo = "bugrasan/sandbox-container"'
  file_has_line "$USER_CFG" '#aliases = ""'
  file_has_line "$USER_CFG" '#install_dir = "~/.local/bin"'
  file_has_line "$USER_CFG" '#runtime = "podman"'
  file_has_line "$USER_CFG" '[broker]'
  file_has_line "$USER_CFG" '[project]'
  file_lacks "$USER_CFG" '[general]'
  file_lacks "$USER_CFG" sandbox_url
}

@test "CF-38 S9 S13.5 gen --project --force writes the project header and the body" {
  run "$SCRIPT" config gen --project --force
  [ "$status" -eq 0 ]
  expected_gen project | assert_file_is "$PROJ_CFG"
  [ "$(sed -n 4p "$PROJ_CFG")" = '# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default' ]
  file_lacks "$PROJ_CFG" '[user]'
}

@test "S13.5 AD-84 gen writes keys as #<key> and explanations as '# <text>'" {
  local scope
  for scope in --user --project; do
    run "$SCRIPT" config gen "$scope" --dry-run
    [ "$status" -eq 0 ]
    grep -Eq '^#[a-z][a-z0-9_]* = "' <<<"$output"
    # no key line with a blank after '#'
    lacks_line_re '^# [a-z][a-z0-9_]* = "'
    # no other line than a key, a '# ' text, a section, a name, or a blank
    lacks_line_re '^#([^a-z ]|$)|^#[a-z][a-z0-9_]*( [^=]|$)|^[^#[n]'
  done
}

# The keys of [broker] in the order of S13.2: what a user must set comes first
BROKER_ORDER="enabled gh_apps_client_id gh_apps_installation_id gh_apps_token_repos \
gh_apps_key_file age_identity image build pull_policy gh_apps_token_perms \
broker_refresh broker_max_runtime broker_revoke_grace broker_key_timeout "

@test "S13.2 config gen lists the [broker] keys in the order of the key table" {
  run "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  [ "$(section_lines "$output" broker | sed -n 's/^#\([a-z_]*\) = .*/\1/p' | tr '\n' ' ')" = "$BROKER_ORDER" ]
  # the user file has no gh_apps_token_repos
  run "$SCRIPT" config gen --user --dry-run
  [ "$status" -eq 0 ]
  [ "$(section_lines "$output" broker | sed -n 's/^#\([a-z_]*\) = .*/\1/p' | tr '\n' ' ')" = "${BROKER_ORDER/gh_apps_token_repos /}" ]
}

@test "S13.2 config keys lists the [broker] keys in the order of the key table" {
  run "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  [ "$(awk '/^[a-z]/ { k = $1 } $1 == "section:" && $2 == "broker" { printf "%s ", k }' <<<"$output")" = "$BROKER_ORDER" ]
  output_has_line '  GitHub token broker: on or off'
  [[ $output != *"was broker"* ]]
}

@test "CF-38 S13.5 gen --user and gen --project differ by the scope-only keys" {
  run "$SCRIPT" config gen --user
  run "$SCRIPT" config gen --project --force
  local k
  for k in code_dir aliases install_dir hints; do
    grep -q "^#$k = " "$USER_CFG"
    file_lacks "$PROJ_CFG" "#$k = "
  done
  file_has_line "$PROJ_CFG" '#working_dir = "/workspaces/<repo>"'
  file_lacks "$USER_CFG" '#working_dir = '
  file_has_line "$PROJ_CFG" '#gh_apps_token_repos = ""'
  file_lacks "$USER_CFG" gh_apps_token_repos
  file_has_line "$PROJ_CFG" '#runtime = "podman"'
  file_has_line "$USER_CFG" '#runtime = "podman"'
  # one line per key and section of the file's scope
  local row n v f s d h nu=0 np=0
  for row in "${KEY_TABLE[@]}"; do
    IFS='|' read -r n v f s d h <<<"$row"
    [[ ,$f, != *,user,* ]] || nu=$((nu + 1))
    [[ ,$f, != *,project,* ]] || np=$((np + 1))
  done
  [ "$(grep -c '^#[a-z_]* = ' "$USER_CFG")" -eq "$nu" ]
  [ "$(grep -Ec '^#?[a-z_]* = ' "$PROJ_CFG")" -eq "$np" ]
}

@test "CF-38 gen --dry-run prints the body of its scope" {
  run "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  expected_gen project | assert_file_is <(printf '%s\n' "$output")
  run "$SCRIPT" config gen --user --dry-run
  [ "$status" -eq 0 ]
  expected_gen user | assert_file_is <(printf '%s\n' "$output")
}

@test "S9 S13.5 a generated file has no active key except name and validates clean" {
  run "$SCRIPT" config gen --user
  run "$SCRIPT" config gen --project --force
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ -z "$(grep -Ev '^(#.*|\[[a-z.]+\])?$' "$USER_CFG")" ]
  [ "$(grep -Ev '^(#.*|\[[a-z.]+\])?$' "$PROJ_CFG")" = 'name = "demo"' ]
}

@test "WS-07 S13.5 gen --project --force keeps the current valid name" {
  mv "$DEMO" "$TMP/_other"
  cd "$TMP/_other"
  printf '[project]\nname = "0my_app"\n' >sbxctr.toml
  run "$SCRIPT" config gen --project --force
  [ "$status" -eq 0 ]
  file_has_line sbxctr.toml 'name = "0my_app"'
  file_has_line sbxctr.toml '#working_dir = "/workspaces/<repo>"'
}

@test "WS-07 S13.5 gen --project without a valid name writes the suggestion" {
  mv "$DEMO" "$TMP/My.App"
  cd "$TMP/My.App"
  local toml
  for toml in '# none' '[project]\nname = ""' '[project]\nname = "Bad Name"' '[project]\nname = Bad'; do
    printf "$toml\n" >sbxctr.toml
    run --separate-stderr "$SCRIPT" config gen --project --dry-run
    [ "$status" -eq 0 ]
    [ -z "$stderr" ] || { echo "$toml: $stderr" >&2; return 1; }
    output_has_line 'name = "my-app"' || { echo "$toml: $output" >&2; return 1; }
  done
}

@test "WS-07 S13.5 gen --project without a name and a suggestion leaves name commented out" {
  mv "$DEMO" "$TMP/___"
  cd "$TMP/___"
  : >sbxctr.toml
  run --separate-stderr "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  output_has_line '# project name, used for the containers'
  output_has_line '#name = ""'
  output_has_line '#working_dir = "/workspaces/<repo>"'
  lacks_line_re '^name'
}

@test "CF-34 gen --user creates the missing config folder" {
  XDG_CONFIG_HOME=$TMP/new/xdg run "$SCRIPT" config gen --user
  [ "$status" -eq 0 ]
  [ -f "$TMP/new/xdg/sbxctr/config.toml" ]
}

@test "CF-34 gen refuses an existing target, also a dangling symlink" {
  mkdir -p "${USER_CFG%/*}"
  echo mine >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config gen --user
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: $USER_CFG exists
hint: use --force to replace it (a backup is kept)" ]
  [ "$(cat "$USER_CFG")" = mine ]
  rm "$USER_CFG"
  ln -s "$TMP/nowhere" "$USER_CFG"
  run --separate-stderr "$SCRIPT" config gen --user
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: $USER_CFG exists
hint: use --force to replace it (a backup is kept)" ]
  [ -L "$USER_CFG" ]
}

@test "CF-34 gen --project without a mode flag fails: the project file exists" {
  run --separate-stderr "$SCRIPT" config gen --project
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: $PROJ_CFG exists
hint: use --force to replace it (a backup is kept)" ]
  cmp "$PROJ_CFG" "$FIXTURE/project/sbxctr.toml"
}

@test "CF-32 gen --project outside a project dies with ER-07 in every mode" {
  cd "$TMP"
  local m
  for m in "" --dry-run --diff --force; do
    run --separate-stderr "$SCRIPT" config gen --project $m
    [ "$status" -eq 1 ]
    [ -z "$output" ]
    [ "$stderr" = "$(no_project_msg "$TMP")" ]
  done
}

@test "CF-35 gen --dry-run prints the content and writes nothing" {
  local before
  before=$(tree_sum "$TMP")
  run --separate-stderr "$SCRIPT" config gen --user --dry-run
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  expected_gen user | assert_file_is <(printf '%s\n' "$output")
  [ "$(tree_sum "$TMP")" = "$before" ]
  [ ! -e "${USER_CFG%/*}" ]
}

@test "CF-35 gen --dry-run ignores an existing target and leaves it alone" {
  mkdir -p "${USER_CFG%/*}"
  echo mine >"$USER_CFG"
  run "$SCRIPT" config gen --user --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" != *wrote* && "$output" != *exists* ]]
  [ "$(cat "$USER_CFG")" = mine ]
  run "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  expected_gen project | assert_file_is <(printf '%s\n' "$output")
  cmp "$PROJ_CFG" "$FIXTURE/project/sbxctr.toml"
}

@test "CF-35 gen --dry-run does not touch a dangling symlink" {
  mkdir -p "${USER_CFG%/*}"
  ln -s "$TMP/nowhere" "$USER_CFG"
  run "$SCRIPT" config gen --user --dry-run
  [ "$status" -eq 0 ]
  [ -L "$USER_CFG" ]
  [ ! -e "$TMP/nowhere" ]
}

@test "CF-36 gen --diff of a missing target compares with an empty file" {
  local n
  n=$(expected_gen user | wc -l)
  run --separate-stderr "$SCRIPT" config gen --user --diff
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "--- $USER_CFG" ]
  [ "${lines[1]}" = "+++ $USER_CFG (template)" ]
  [ "${lines[2]}" = "@@ -0,0 +1,$n @@" ]
  [ ! -e "${USER_CFG%/*}" ]
}

@test "CF-36 gen --diff prints no differences for an equal file" {
  run "$SCRIPT" config gen --user
  run --separate-stderr "$SCRIPT" config gen --user --diff
  [ "$status" -eq 0 ]
  [ "$output" = "no differences" ]
}

@test "CF-36 gen --diff shows changes, exits 0, and writes nothing" {
  run "$SCRIPT" config gen --user
  echo '# mine' >>"$USER_CFG"
  local before
  before=$(tree_sum "${USER_CFG%/*}")
  run "$SCRIPT" config gen --user --diff
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "--- $USER_CFG" ]
  [ "${lines[1]}" = "+++ $USER_CFG (template)" ]
  output_has_line "-# mine"
  [ "$(tree_sum "${USER_CFG%/*}")" = "$before" ]
}

@test "CF-36 gen --project --diff compares the project file" {
  run "$SCRIPT" config gen --project --diff
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "--- $PROJ_CFG" ]
  [ "${lines[1]}" = "+++ $PROJ_CFG (template)" ]
  output_has_line "-# test marker"
  cmp "$PROJ_CFG" "$FIXTURE/project/sbxctr.toml"
}

@test "CF-36 gen --project --diff stays quiet when cmp exits before it reads the template" {
  printf '#!/bin/sh\nexit 1\n' >"$TMP/stubs/cmp"
  chmod +x "$TMP/stubs/cmp"
  # A runner that ignores SIGPIPE turns the template's write into EPIPE
  run bash -c 'trap "" PIPE; exec "$@"' _ "$SCRIPT" config gen --project --diff
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "--- $PROJ_CFG" ]
  [[ $output != *"Broken pipe"* ]]
}

@test "CF-37 gen --force saves the old file with a timestamp and replaces it" {
  mkdir -p "${USER_CFG%/*}"
  echo mine >"$USER_CFG"
  echo older >"$USER_CFG.bak"
  run "$SCRIPT" config gen --user --force
  [ "$status" -eq 0 ]
  local bak
  bak=$(backup_of "$USER_CFG")
  assert_status_order "$bak Saved backup of $USER_CFG" "$USER_CFG Written"
  [ "$(cat "$bak")" = mine ]
  [ "$(cat "$USER_CFG.bak")" = older ]
  expected_gen user | assert_file_is "$USER_CFG"
}

@test "CF-37 gen --force: two runs in the same second keep both backups" {
  stub_date 20260101T000000Z
  mkdir -p "${USER_CFG%/*}"
  echo one >"$USER_CFG"
  run "$SCRIPT" config gen --user --force
  output_has_line "$USER_CFG.bak-20260101T000000Z Saved backup of $USER_CFG"
  echo two >"$USER_CFG"
  run "$SCRIPT" config gen --user --force
  [ "$status" -eq 0 ]
  output_has_line "$USER_CFG.bak-20260101T000000Z-1 Saved backup of $USER_CFG"
  [ "$(cat "$USER_CFG.bak-20260101T000000Z")" = one ]
  [ "$(cat "$USER_CFG.bak-20260101T000000Z-1")" = two ]
}

@test "CF-37 gen --force without a target writes it and makes no backup" {
  run "$SCRIPT" config gen --user --force
  [ "$status" -eq 0 ]
  [ "$output" = "$USER_CFG Written" ]
  [ -z "$(find "${USER_CFG%/*}" -name '*.bak*')" ]
}

@test "CF-37 gen --force removes a dangling symlink without a backup" {
  mkdir -p "${USER_CFG%/*}"
  ln -s "$TMP/nowhere" "$USER_CFG"
  run "$SCRIPT" config gen --user --force
  [ "$status" -eq 0 ]
  [ "$output" = "$USER_CFG Written" ]
  [ -f "$USER_CFG" ] && [ ! -L "$USER_CFG" ]
  [ -z "$(find "${USER_CFG%/*}" -name '*.bak*')" ]
}

@test "CF-37 gen --project --force saves the project file and keeps the marker" {
  run "$SCRIPT" config gen --project --force
  [ "$status" -eq 0 ]
  local bak
  bak=$(backup_of "$PROJ_CFG")
  cmp "$bak" "$FIXTURE/project/sbxctr.toml"
  assert_status_order "$bak Saved backup of $PROJ_CFG" "$PROJ_CFG Written"
}

# --- CF-50 to CF-54: config validate (replaces cf check) ---

@test "CF-52 V7-11 validate in a project: user, project, and local files" {
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  printf '%s\n' "$USER_CFG Skipped not found" \
    "$PROJ_CFG OK" 'local files OK 0 mounts, 0 shadows' |
    assert_file_is <(printf '%s\n' "$output")
}

@test "CF-52 validate prints OK for an existing clean user file" {
  mkdir -p "${USER_CFG%/*}"
  printf '[project]\nruntime = "podman"\n' >"$USER_CFG"
  run "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [ "$output" = "$USER_CFG OK" ]
}

@test "CF-54 validate --user needs no project and ignores the base and local files" {
  cd "$TMP"
  run "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [ "$output" = "$USER_CFG Skipped not found" ]
  cd "$DEMO"
  remove_base squid.conf
  write_mounts_file .nope
  run "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [[ "$output" != *local* && "$output" != *error* && "$output" != *Error* ]]
}

@test "CF-50 validate outside a project checks the user file only" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [ "$output" = "$USER_CFG Skipped not found" ]
  [ -z "$stderr" ]
}

@test "CF-50 V7-11 validate --project checks the project and its local files" {
  mkdir -p "${USER_CFG%/*}"
  printf '[project]\nruntime = podman\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config validate --project
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  printf '%s\n' "$PROJ_CFG OK" 'local files OK 0 mounts, 0 shadows' |
    assert_file_is <(printf '%s\n' "$output")
}

@test "CF-50 validate --project outside a project dies with ER-07" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config validate --project
  [ "$status" -eq 1 ]
  [ "$stderr" = "$(no_project_msg "$TMP")" ]
}

@test "CF-52 validate reports a parser problem once as an error, exit 1" {
  write_proj '[project]' 'runtime = podman'
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "$PROJ_CFG:2: value must be quoted"
  [ "$(error_count)" -eq 1 ]
  lacks_line_re '^sbxctr\.sh: error: ' "$stderr"
  no_hint
  [[ "$output" != *"$PROJ_CFG OK"* ]]
}

@test "WS-07 O99 validate reports a missing name as an error with the fix" {
  mv "$DEMO" "$TMP/My.App"
  cd "$TMP/My.App"
  : >sbxctr.toml
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_status "sbxctr.toml Error [project] name is not set in $TMP/My.App/sbxctr.toml" \
    "add name = \"my-app\" under [project]"
  # no other check fails because of the missing name
  [ "$(error_count)" -eq 1 ] || { echo "$output" >&2; return 1; }
  [ -z "$stderr" ]
}

@test "WS-07 validate reports an invalid name once, without follow-up errors" {
  write_proj '[project]' 'name = "Bad Name"'
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_status "sbxctr.toml Error [project] name 'Bad Name' is invalid" \
    "use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31; set name = \"bad-name\" under [project]"
  [ "$(error_count)" -eq 1 ] || { echo "$output" >&2; return 1; }
  [ -z "$stderr" ]
}

@test "WS-07 CM-09 validate without a name still checks a working_dir that is set" {
  printf '[agent]\nworking_dir = "/workspaces/nowhere"\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "mnt-workspaces/nowhere missing" \
    "clone the repo there, or set [agent] working_dir in sbxctr.toml"
  [ "$(error_count)" -eq 2 ] || { echo "$output" >&2; return 1; }
}

@test "CF-51 validate runs every check: a user file error, then the rest" {
  mkdir -p "${USER_CFG%/*}"
  printf '[project]\nruntime = podman\n[user]\ncode_dir = [1]\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "$USER_CFG:2: value must be quoted"
  output_has_error "$USER_CFG:4: arrays are not supported yet"
  [[ "$stderr" != *warning* ]]
  output_has_status "$PROJ_CFG OK"
  output_has_status "local files OK 0 mounts, 0 shadows"
}

@test "CF-52 S13.1 validate flags the removed [general] section" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\nruntime = "docker"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config validate --user
  [ "$status" -eq 1 ]
  output_has_error_start "$USER_CFG:1:"
}

# Runs config validate on a project file with the lines $3..., and fails unless
# line 3 is an error with the text $1 and the hint $2, and the only one
proj_line_error() {
  local want=$1 hint=$2
  shift 2
  write_proj "$@"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ] || { echo "status $status" >&2; return 1; }
  output_has_status "$PROJ_CFG:3 Error $want" "$hint" || return 1
  [ "$(error_count)" -eq 1 ] || { echo "$output" >&2; return 1; }
}

@test "CM-09 O99 validate names the fix of an unknown or duplicate section or key" {
  local see="see '$RUN_HINT config keys' for the valid keys, or remove the" one='remove one of them'
  proj_line_error "unknown key 'bogus'" "$see unknown key" '[project]' '# x' 'bogus = "1"'
  proj_line_error "invalid key 'Bad'" "$see line" '[project]' '# x' 'Bad = "1"'
  proj_line_error "unknown section [nope]; skipping its keys" \
    "move the keys you need to a section listed by '$RUN_HINT config keys', then remove the unknown section" \
    '[project]' 'name = "demo"' '[nope]'
  proj_line_error "duplicate key 'base_ref' in [project]; the first value stays" "$one" \
    '[project]' 'base_ref = "v8"' 'base_ref = "v8"'
  proj_line_error "section [agent] appears twice" "$one" '[agent]' '# x' '[agent]'
}

@test "CM-09 HN-01 other commands print the same texts as warnings with hints" {
  write_proj '[project]' 'bogus = "1"'
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  warned "$PROJ_CFG:2: unknown key 'bogus'" \
    "see '$RUN_HINT config keys' for the valid keys, or remove the unknown key"
}

@test "CF-55 validate: a user-only key in the project file is an error, exit 1" {
  write_proj '[project]' 'code_dir = "/p"'
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "$PROJ_CFG:2: 'code_dir' is a user setting" "put it in $USER_CFG"
  [ "$(error_count)" -eq 1 ]
  [[ "$output" != *"$PROJ_CFG OK"* ]]
}

@test "CF-55 validate --project reports it once; the same key in the user file is fine" {
  mkdir -p "${USER_CFG%/*}"
  printf '[user]\ncode_dir = "/u"\n' >"$USER_CFG"
  write_proj '[project]' 'aliases = "a"'
  run --separate-stderr "$SCRIPT" config validate --project
  [ "$status" -eq 1 ]
  output_has_error "$PROJ_CFG:2: 'aliases' is a user setting" "put it in $USER_CFG"
  [ "$(error_count)" -eq 1 ]
  run --separate-stderr "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "CF-53 a TOML error does not stop the mount validation errors" {
  write_proj '[project]' 'runtime = podman'
  write_mounts_file .nope
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "$PROJ_CFG:2: value must be quoted"
  [[ "$output" == *"source missing"*".nope"* ]]
}

@test "CF-53 CM-09 validate: a fresh project is OK with 0 mounts, 0 shadows, and no warning" {
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_status "local files OK 0 mounts, 0 shadows"
  [[ "$output" != *warning* ]]
}

@test "CF-53 CM-09 validate: counts the enabled mounts and the shadows" {
  mkdir "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.copilot"
  shadow_mounts
  uncommented "$BASE/compose.mounts.yaml" .claude >"$MOUNTS_FILE.tmp"
  uncommented "$MOUNTS_FILE.tmp" .copilot >"$MOUNTS_FILE"
  rm "$MOUNTS_FILE.tmp"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_status "local files OK 2 mounts, 1 shadows"
}

@test "CF-53 CM-02 validate: a project without sbx-base/ dies after the TOML checks" {
  base_unlock
  rm -r "$BASE"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_status "$PROJ_CFG OK"
  [[ "$output" != *"local files OK"* ]]
  [ "$(tail -n 2 <<<"$stderr")" = "sbxctr.sh: error: $BASE missing
hint: run 'sbxctr.sh update --base'" ]
}

@test "CF-02 CF-53 cf check is gone" {
  run --separate-stderr "$SCRIPT" cf check
  usage_err_is "config: unknown command 'check'" config
}

# --- mount entry validation (through config validate) ---

@test "validation: entry with a .. component exits 1" {
  mkdir "$DEMO/mnt-home/a" "$DEMO/mnt-home/b"
  write_mounts_file a/../b
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "*"a/../b"* ]]
  [[ "$output" != *"local files OK"* ]]
}

@test "validation: absolute source or target exits 1" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/a"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - "../mnt-home/a:/home/vscode//abs"\n'
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "*"/abs"* ]]
}

@test "validation: a backslash in a source exits 1" {
  mkdir "$DEMO/mnt-home/a"
  write_mounts_file 'a\b'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "*'a\b'* ]]
}

@test "validation: missing source exits 1" {
  write_mounts_file .nope
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "source missing: mnt-home/.nope" "create it, or remove the entry"
}

@test "validation: symlink source exits 1" {
  mkdir "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$DEMO/mnt-home/link"
  write_mounts_file link
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "source mnt-home/link is a symlink" "use the real file or folder"
}

@test "validation: a symlinked parent of a source exits 1" {
  mkdir -p "$TMP/elsewhere/uv"
  ln -s "$TMP/elsewhere" "$DEMO/mnt-home/.cache"
  write_mounts_file .cache/uv
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "*"mnt-home/.cache"*"symlink"* || "$output" == *"mnt-home/.cache"*" Error "*"symlink"* ]]
}

@test "validation: nested sources exit 1" {
  mkdir -p "$DEMO/mnt-home/.cache/uv"
  write_mounts_file .cache .cache/uv
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *" Error "*nested* ]]
}

@test "validation: duplicate source exits 1" {
  mkdir "$DEMO/mnt-home/.claude"
  write_mounts_file .claude .claude
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "duplicate source '.claude'" "remove one of them"
}

@test "validation: all errors are reported before exit 1" {
  mkdir "$DEMO/mnt-home/.claude"
  write_mounts_file .nope1 .claude .claude .nope2
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "source missing: mnt-home/.nope1" \
    "create it, or remove the entry"
  output_has_error "source missing: mnt-home/.nope2" \
    "create it, or remove the entry"
  output_has_error "duplicate source '.claude'" "remove one of them"
}

@test "validation: commented entries are ignored" {
  shadow_mounts
  {
    printf 'services:\n  agent:\n    volumes:\n'
    commented_entry .nope
    commented_entry .nope
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* && "$output" != *error* ]]
  output_has_status "local files OK 0 mounts, 1 shadows"
}

@test "validation: unchecked line warns and exits 0 (OUT-08 O69)" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.claude"
  {
    printf 'services:\n  agent:\n    environment:\n    volumes:\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  # O69: a Warning status line with the old text as details, not on stderr
  grep -Eq '^[^ ]*compose\.mounts\.yaml:3 Warning line not checked: +environment:$' <<<"$output" ||
    { echo "$output" >&2; return 1; }
  lacks_line_re 'warning: '
  [ "$(error_count)" -eq 0 ]
  output_has_status "local files OK 1 mounts, 1 shadows"
}

@test "validation: mode :ro,z and a trailing comment are checked entries" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.cache" "$DEMO/mnt-home/.claude"
  printf 'services:\n  agent:\n    volumes:\n%s\n%s\n' \
    '      - "../mnt-home/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mnt-home/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *"not checked"* ]]
  output_has_status "local files OK 2 mounts, 1 shadows"
}

@test "validation: mode :xx exits 1" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.claude"
  printf 'services:\n  agent:\n    volumes:\n%s\n' \
    '      - "../mnt-home/.claude:/home/vscode/.claude:xx"' >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error_start "invalid mode ':xx'"
}

@test "validation: unquoted entry with a comment keeps its plain target" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/a" "$DEMO/mnt-home/b"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - ../mnt-home/a:/home/vscode/x  # note\n'
    entry b x
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_error "duplicate target 'x'" "remove one of them"
}

@test "validation: loose line with a duplicate target exits 1 (O69)" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/other"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - type: bind\n        source: ../mnt-home/other\n'
    printf '        target: /home/vscode/.claude\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  grep -Eq '^[^ ]*compose\.mounts\.yaml:[0-9]+ Warning line not checked: +target: /home/vscode/\.claude$' <<<"$output" ||
    { echo "$output" >&2; return 1; }
  output_has_error_start "duplicate target '.claude'"
}

@test "validation: loose line with a nested target exits 1" {
  shadow_mounts
  mkdir -p "$DEMO/mnt-home/.cache/uv"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - "../mnt-home/.cache/uv:/home/vscode/.cache/uv:bad mode"\n'
    entry .cache
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  grep -A1 -E " Error nested targets '.*' and '.*'\$" <<<"$output" |
    grep -Fxq 'hint: remove one of them'
}

# --- CF-07: TOML warnings of the other verbs ---

@test "CF-07 mounts prints a TOML config warning once" {
  write_proj '[project]' 'runtime = podman'
  run --separate-stderr "$SCRIPT" config mounts
  [ "$status" -eq 0 ]
  [ "$(grep -c "sbxctr.toml:2: value must be quoted" <<<"$stderr")" -eq 1 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $PROJ_CFG:2: value must be quoted"* ]]
}

# --- CF-70 to CF-75: config mounts ---

@test "CF-76 mounts without a terminal require an explicit bulk choice" {
  mkdir "$DEMO/mnt-home/.claude"
  run --separate-stderr "$SCRIPT" config mounts
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = \
    "sbxctr.sh: error: mount selection needs a terminal"$'\n'"hint: run 'sbxctr.sh config mounts --add-all' or 'sbxctr.sh config mounts --remove-all'" ]
  [ ! -e "$MOUNTS_FILE" ]
  [ -z "$(shadow_records)" ]
}

@test "CF-76 mounts with no sources explains how to add them" {
  run --separate-stderr "$SCRIPT" config mounts
  [ "$status" -eq 0 ]
  output_has_line "compose.mounts.yaml Written 0 mounts"
  output_has_line "hint: create files or folders in mnt-home/, then rerun 'sbxctr.sh config mounts'"
}

@test "CF-76 generated project TOML points to the mounts file" {
  run "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  output_has_line '# Home mounts are configured separately in sbx-local/compose.mounts.yaml, not here'
}

@test "CF-76 mounts prompts for each candidate and keeps removed sources on disk" {
  mkdir "$DEMO/mnt-home/.add" "$DEMO/mnt-home/.keep" "$DEMO/mnt-home/.remove"
  shadow_mounts
  write_mounts_file .keep .remove
  run --separate-stderr run_in_tty_input $'a\n\nr\n' "'$SCRIPT' config mounts --console plain"
  output=${output//$'\r'/}
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  [[ "$output" == *"mnt-home/.add [a]dd/[K]eep/[r]emove?"* ]]
  [[ "$output" == *".add Added"* ]]
  [[ "$output" == *".remove Disabled"* ]]
  file_has_line "$MOUNTS_FILE" "$(entry .add)"
  file_has_line "$MOUNTS_FILE" "$(entry .keep)"
  file_has_line "$MOUNTS_FILE" "$(commented_entry .remove)"
  [ -d "$DEMO/mnt-home/.remove" ]
}

@test "CF-76 mounts --add-all adds candidates without prompting" {
  mkdir "$DEMO/mnt-home/.claude"
  run --separate-stderr "$SCRIPT" config mounts --add-all
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  file_has_line "$MOUNTS_FILE" "$(entry .claude)"
  [[ "$output" != *"mnt-home/.claude ["* ]]
}

@test "CF-76 mounts --remove-all disables entries but leaves source files" {
  mkdir "$DEMO/mnt-home/.claude"
  shadow_mounts
  write_mounts_file .claude
  run --separate-stderr "$SCRIPT" config mounts --remove-all
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line ".claude Disabled"
  file_has_line "$MOUNTS_FILE" "$(commented_entry .claude)"
  [ -d "$DEMO/mnt-home/.claude" ]
}

@test "CF-76 mounts --add-all and --remove-all exclude each other" {
  run --separate-stderr "$SCRIPT" config mounts --add-all --remove-all
  usage_err_is "config mounts: --add-all and --remove-all exclude each other" config
  [ ! -e "$MOUNTS_FILE" ]
}

@test "CF-73 SH-07 mounts --force: uncomments a base line and appends new entries in order" {
  mkdir "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.foo" "$DEMO/mnt-home/.bar"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  {
    uncommented "$BASE/compose.mounts.yaml" .claude
    entry .bar
    entry .foo
  } | assert_file_is "$MOUNTS_FILE"
  [ "$(shadow_records | cut -f1)" = compose.mounts.yaml ]
  cmp "$BASE/compose.mounts.yaml" "$LOCAL/.ancestor/compose.mounts.yaml"
}

@test "CF-73 OUT-10 mounts --force prints the Written line with the mount count" {
  mkdir "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.copilot"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  output_has_line "compose.mounts.yaml Written 2 mounts"
  [[ $output != *"sbxctr.sh: wrote"* ]]
}

@test "CF-73 mounts --force: a matching line needs the same source, not a prefix" {
  echo '{}' >"$DEMO/mnt-home/.claude.json"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  uncommented "$BASE/compose.mounts.yaml" .claude.json |
    assert_file_is "$MOUNTS_FILE"
  file_has_line "$MOUNTS_FILE" "$(commented_entry .claude)"
}

@test "CF-73 V7-13 mounts --force: without candidates writes the base file" {
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  cmp "$BASE/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "CF-70 mounts --add-all merges every candidate like --update without prompting" {
  update_fixture
  run "$SCRIPT" config mounts --add-all
  [ "$status" -eq 0 ]
  output_has_line ".gone Disabled"
  output_has_line ".copilot Added"
  {
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    commented_entry .gone
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --add-all leaves an up-to-date file as it is" {
  mkdir "$DEMO/mnt-home/.claude"
  write_mounts_file .claude
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --add-all
  [ "$status" -eq 0 ]
  [[ "$output" != *added:* && "$output" != *" Added"* && "$output" != *disabled:* && "$output" != *" Disabled"* && "$output" != *enabled:* && "$output" != *" Enabled"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-72 V7-13 SH-07 mounts --update without the file shadows it first, then merges" {
  mkdir "$DEMO/mnt-home/.claude"
  run --separate-stderr "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  assert_status_order "compose.mounts.yaml Shadowed sbx-local/compose.mounts.yaml" \
    "compose.mounts.yaml Written 1 mounts"
  no_prog_prefix
  # OUT-10 V7-13: the Enabled line is on stdout; stderr stays empty
  output_has_line ".claude Enabled"
  [ -z "$stderr" ]
  uncommented "$BASE/compose.mounts.yaml" .claude | assert_file_is "$MOUNTS_FILE"
  [ "$(shadow_records | cut -f1)" = compose.mounts.yaml ]
  cmp "$BASE/compose.mounts.yaml" "$LOCAL/.ancestor/compose.mounts.yaml"
}

@test "CF-73 mounts --force: rewrites the file and saves the old one with a timestamp" {
  mkdir "$DEMO/mnt-home/.claude"
  shadow_mounts
  printf '# old\nservices:\n  agent:\n    volumes: []\n' >"$MOUNTS_FILE"
  cp "$MOUNTS_FILE" "$TMP/old.yaml"
  stub_date 20260101T000000Z
  touch "$MOUNTS_FILE.bak-20260101T000000Z"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  output_has_line "sbx-local/compose.mounts.yaml.bak-20260101T000000Z-1 Saved backup of sbx-local/compose.mounts.yaml"
  [ ! -s "$MOUNTS_FILE.bak-20260101T000000Z" ]
  cmp "$TMP/old.yaml" "$MOUNTS_FILE.bak-20260101T000000Z-1"
  uncommented "$BASE/compose.mounts.yaml" .claude |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-71 mounts: --update and --force exclude each other, in either order" {
  shadow_mounts
  local before
  before=$(checksum "$MOUNTS_FILE")
  run --separate-stderr "$SCRIPT" config mounts --force --update
  usage_err_is "config mounts: --force and --update exclude each other" config
  run --separate-stderr "$SCRIPT" config mounts --update --force
  usage_err_is "config mounts: --update and --force exclude each other" config
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-75 mounts: unknown option exits 2 with two lines" {
  run --separate-stderr "$SCRIPT" config mounts --bogus
  usage_err_is "config mounts: unknown option '--bogus'" config
  [ ! -e "$MOUNTS_FILE" ]
}

@test "CF-75 mounts outside a project dies with ER-07" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config mounts
  [ "$status" -eq 1 ]
  [ "$stderr" = "$(no_project_msg "$TMP")" ]
}

@test "CF-73 mounts --force: skips a symlink and a name with ':' with a warning" {
  mkdir "$DEMO/mnt-home/.claude" "$TMP/elsewhere" "$DEMO/mnt-home/a:b"
  ln -s "$TMP/elsewhere" "$DEMO/mnt-home/link"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  [[ "$output" == *warning*link* ]]
  [[ "$output" == *warning*a:b* ]]
  uncommented "$BASE/compose.mounts.yaml" .claude |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-73 WS-06 mounts --force: a missing mnt-home/ folder warns and adds nothing" {
  rmdir "$DEMO/mnt-home"
  run --separate-stderr "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  stderr_has_line "sbxctr.sh: warning: mnt-home/ missing: $DEMO/mnt-home"
  cmp "$BASE/compose.mounts.yaml" "$MOUNTS_FILE"
}

# --- config mounts: nested template examples ---

# Template with the .cache/uv and .config/gh lines enabled
nested_enabled() {
  uncommented "$BASE/compose.mounts.yaml" .cache/uv >"$TMP/step.yaml"
  uncommented "$TMP/step.yaml" .config/gh
}

@test "CF-73 mounts --force: enables the deeper template lines .config/gh and .cache/uv" {
  mkdir -p "$DEMO/mnt-home/.config/gh" "$DEMO/mnt-home/.cache/uv"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  output_has_line ".config/gh Enabled"
  output_has_line ".cache/uv Enabled"
  [[ "$output" != *added:* && "$output" != *" Added"* ]]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
  file_has_line "$MOUNTS_FILE" '      - "../mnt-home/.config/gh:/home/vscode/.config/gh:ro"'
  file_lacks "$MOUNTS_FILE" '../mnt-home/.config:'
  file_lacks "$MOUNTS_FILE" '../mnt-home/.cache:'
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_status "local files OK 2 mounts, 1 shadows"
}

@test "CF-73 mounts --force: a folder without the template's deeper path is skipped" {
  mkdir -p "$DEMO/mnt-home/.cache/pip"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: skipping .cache: the base file lists only deeper paths (.cache/uv)"* ]]
  [[ "$output" != *added:* && "$output" != *" Added"* && "$output" != *enabled:* && "$output" != *" Enabled"* ]]
  cmp "$BASE/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "CF-73 mounts --force over an existing file: enables the deeper lines" {
  shadow_mounts
  mkdir -p "$DEMO/mnt-home/.config/gh" "$DEMO/mnt-home/.cache/uv"
  run "$SCRIPT" config mounts --force --add-all
  [ "$status" -eq 0 ]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: enables the deeper lines, skips .cache without uv" {
  mkdir -p "$DEMO/mnt-home/.config/gh" "$DEMO/mnt-home/.cache"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  output_has_line ".config/gh Enabled"
  [[ "$output" == *"warning: skipping .cache: the base file lists only deeper paths (.cache/uv)"* ]]
  [[ "$output" != *added:* && "$output" != *" Added"* ]]
  uncommented "$BASE/compose.mounts.yaml" .config/gh |
    assert_file_is "$MOUNTS_FILE"
  mkdir "$DEMO/mnt-home/.cache/uv"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  output_has_line ".cache/uv Enabled"
  nested_enabled | assert_file_is "$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  [[ "$output" != *enabled:* && "$output" != *" Enabled"* && "$output" != *added:* && "$output" != *" Added"* ]]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
}

# --- config mounts --update ---

# User file: comments, a manual nested entry, and an entry whose source is gone
update_fixture() {
  shadow_mounts
  mkdir -p "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.cache/uv" "$DEMO/mnt-home/.copilot"
  {
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .gone
    entry .cache/uv
    printf '# end\n'
  } >"$MOUNTS_FILE"
}

@test "CF-70 mounts --update: disables a gone source and adds a new one" {
  update_fixture
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  output_has_line ".gone Disabled"
  output_has_line ".copilot Added"
  lacks_line_re '^\.cache[^ ]* Added'
  [[ "$output" != *"added:"* ]]
  {
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    commented_entry .gone
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: re-enables a disabled entry when its source is back" {
  update_fixture
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  file_has_line "$MOUNTS_FILE" "$(commented_entry .gone)"
  mkdir "$DEMO/mnt-home/.gone"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  output_has_line ".gone Enabled"
  [[ "$output" != *"added:"* && "$output" != *" Added"* ]]
  {
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .gone
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: enables template lines and appends after them" {
  mkdir "$DEMO/mnt-home/.copilot" "$DEMO/mnt-home/.foo"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  output_has_line ".copilot Enabled"
  output_has_line ".foo Added"
  {
    uncommented "$BASE/compose.mounts.yaml" .copilot
    entry .foo
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: keeps an entry with a comment or a mode" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.cache" "$DEMO/mnt-home/.claude"
  printf 'services:\n  agent:\n    volumes:\n%s\n%s\n' \
    '      - "../mnt-home/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mnt-home/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  [[ "$output" != *added:* && "$output" != *" Added"* && "$output" != *disabled:* && "$output" != *" Disabled"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-70 mounts --update: disables an entry with a mode in place" {
  shadow_mounts
  printf 'services:\n  agent:\n    volumes:\n%s\n' \
    '    - "../mnt-home/.x:/home/vscode/.x:ro"  # keep' >"$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  output_has_line ".x Disabled"
  printf 'services:\n  agent:\n    volumes:\n%s\n' \
    '    # - "../mnt-home/.x:/home/vscode/.x:ro"  # keep' |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: new lines use the indentation of entry lines" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.foo"
  printf 'services:\n  agent:\n    volumes:\n%s\n' \
    '        # - "../mnt-home/.claude:/home/vscode/.claude"' >"$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  printf 'services:\n  agent:\n    volumes:\n%s\n%s\n' \
    '        - "../mnt-home/.claude:/home/vscode/.claude"' \
    '        - "../mnt-home/.foo:/home/vscode/.foo"' |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 O69 mounts --update: a loose line covers its source and its parent" {
  shadow_mounts
  mkdir -p "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.cache/uv"
  printf 'services:\n  agent:\n    volumes:\n%s\n%s\n' \
    '      - "../mnt-home/.cache/uv:/home/vscode/.cache/uv:bad mode"' \
    '      - {type: bind, source: ../mnt-home/.claude, target: /home/vscode/.claude}' \
    >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  # O69: commands other than config validate keep the stderr warning
  grep -Eq '^sbxctr\.sh: warning: [^ ]*compose\.mounts\.yaml:[0-9]+: line not checked: ' <<<"$output" ||
    { echo "$output" >&2; return 1; }
  lacks_line_re ' Warning '
  [[ "$output" != *added:* && "$output" != *" Added"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-70 mounts --update: fills an empty volumes: [] list" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.claude"
  printf 'services:\n  agent:\n    volumes: []\n' \
    >"$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 0 ]
  output_has_line ".claude Added"
  {
    printf 'services:\n  agent:\n    volumes:\n'
    entry .claude
  } | assert_file_is "$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_status "local files OK 1 mounts, 1 shadows"
}

@test "CF-70 mounts --update: file without volumes: list exits 1" {
  shadow_mounts
  mkdir "$DEMO/mnt-home/.claude"
  printf 'services:\n  agent:\n' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 1 ]
  [[ "$output" == *"volumes:"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-70 mounts --update: validates the result and exits 1 on errors" {
  mkdir -p "$DEMO/mnt-home/.cache/uv"
  write_mounts_file .cache .cache/uv
  run "$SCRIPT" config mounts --update --add-all
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*nested* ]]
  file_has_line "$MOUNTS_FILE" "$(entry .cache/uv)"
}

# --- config mounts --diff ---

@test "CF-74 mounts --update --diff: shows the merge and writes nothing" {
  update_fixture
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --update --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  output_has_line "-$(entry .gone)"
  output_has_line "+$(commented_entry .gone)"
  output_has_line "--- a/sbx-local/compose.mounts.yaml"
  output_has_line "+++ b/sbx-local/compose.mounts.yaml"
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-70 CF-74 mounts --diff without a mode shows the --update merge" {
  update_fixture
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  output_has_line "-$(entry .gone)"
  output_has_line "+$(commented_entry .gone)"
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-74 mounts --force --diff: shows the --force result and writes nothing" {
  mkdir "$DEMO/mnt-home/.claude" "$DEMO/mnt-home/.copilot"
  write_mounts_file .claude
  local before
  before=$(tree_sum "$LOCAL")
  run "$SCRIPT" config mounts --force --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  output_has_line "+# Modes: ro, rw, z, Z (comma-separated); sources may hold credentials"
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "CF-74 V7-13 mounts --force --diff: does not create a missing file or a record" {
  mkdir "$DEMO/mnt-home/.claude"
  run "$SCRIPT" config mounts --force --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .claude)"
  [ ! -e "$MOUNTS_FILE" ]
  [ -z "$(shadow_records)" ]
}

@test "CF-74 V7-13 mounts --diff without the file shows the merge against the base" {
  mkdir "$DEMO/mnt-home/.claude"
  run "$SCRIPT" config mounts --diff
  [ "$status" -eq 0 ]
  output_has_line "--- a/sbx-local/compose.mounts.yaml"
  output_has_line "+++ b/sbx-local/compose.mounts.yaml"
  output_has_line "-$(commented_entry .claude)"
  output_has_line "+$(entry .claude)"
  [ ! -e "$MOUNTS_FILE" ]
  [ -z "$(shadow_records)" ]
}

# --- CF-08, CF-09: diff direction and color ---

# Runs the command string $1 on a pty and strips the carriage returns the pty
# adds, so output_has_line works; skips when script is missing
run_tty_clean() {
  command -v script >/dev/null || return 125
  run run_in_tty "$1"
  # macOS script writes VEOF to the pty at EOF; XNU echoes "^D" and two
  # backspaces, which a real terminal overwrites, so drop the exact artifact
  output=${output//$'\r'/}
  output=${output//'^D'$'\b\b'/}
}

# Stub diff that prints a header and exits 2, as a failing diff would
stub_failing_diff() {
  printf '#!/usr/bin/env bash\nprintf -- "--- x\\n+++ y\\n"\nexit 2\n' >"$TMP/stubs/diff"
  chmod +x "$TMP/stubs/diff"
}

@test "CF-08 V7-10 gen and mounts keep their diff labels" {
  run "$SCRIPT" config gen --user --diff
  output_has_line "--- $USER_CFG"
  output_has_line "+++ $USER_CFG (template)"
  update_fixture
  run "$SCRIPT" config mounts --diff
  output_has_line "--- a/sbx-local/compose.mounts.yaml"
  output_has_line "+++ b/sbx-local/compose.mounts.yaml"
  output_has_line "-$(entry .gone)"
  output_has_line "+$(commented_entry .gone)"
}

@test "CF-09 V7-10 mounts --diff on a terminal colors headers, hunks, and lines" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  update_fixture
  run_tty_clean "'$SCRIPT' config mounts --diff"
  [ "$status" -eq 0 ]
  output_has_line $'\e[1m--- a/sbx-local/compose.mounts.yaml\e[0m'
  output_has_line $'\e[1m+++ b/sbx-local/compose.mounts.yaml\e[0m'
  output_has_line $'\e[31m-'"$(entry .gone)"$'\e[0m'
  output_has_line $'\e[32m+'"$(entry .copilot)"$'\e[0m'
  grep -q $'^\e\\[36m@@' <<<"$output"
}

@test "CF-09 gen --diff and mounts --diff on a terminal are colored" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  run "$SCRIPT" config gen --user
  echo '# mine' >>"$USER_CFG"
  run_tty_clean "'$SCRIPT' config gen --user --diff"
  [ "$status" -eq 0 ]
  output_has_line $'\e[1m--- '"$USER_CFG"$'\e[0m'
  output_has_line $'\e[1m+++ '"$USER_CFG"$' (template)\e[0m'
  output_has_line $'\e[31m-# mine\e[0m'
  update_fixture
  run_tty_clean "'$SCRIPT' config mounts --diff"
  [ "$status" -eq 0 ]
  output_has_line $'\e[31m-'"$(entry .gone)"$'\e[0m'
  output_has_line $'\e[32m+'"$(commented_entry .gone)"$'\e[0m'
}

@test "CF-09 context lines, no-newline notes, and a removed '-- x' line stay right" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  mkdir -p "${USER_CFG%/*}"
  printf '%s\n%s' "$("$SCRIPT" config gen --user --dry-run)" '-- x' >"$USER_CFG"
  run_tty_clean "'$SCRIPT' config gen --user --diff"
  [ "$status" -eq 0 ]
  output_has_line $'\e[31m--- x\e[0m'
  output_has_line $'\e[1m--- '"$USER_CFG"$'\e[0m'
  output_has_line '\ No newline at end of file'
  ! grep -q $'^ .*\e' <<<"$output"
}

@test "CF-09 no color when NO_COLOR is set, also empty, even on a terminal" {
  command -v script >/dev/null || skip "script missing"
  update_fixture
  NO_COLOR=1 run_tty_clean "'$SCRIPT' config mounts --diff"
  [ "$status" -eq 0 ]
  output_has_line "-$(entry .gone)"
  [[ "$output" != *$'\e'* ]]
  NO_COLOR= run_tty_clean "'$SCRIPT' config mounts --diff"
  output_has_line "-$(entry .gone)"
  [[ "$output" != *$'\e'* ]]
}

@test "CF-09 no color when the output is captured, pipe or harness" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  update_fixture
  run "$SCRIPT" config mounts --diff
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\e'* ]]
  run_tty_clean "'$SCRIPT' config mounts --diff | cat"
  output_has_line "-$(entry .gone)"
  [[ "$output" != *$'\e'* ]]
  run_tty_clean "x=\$('$SCRIPT' config mounts --diff); printf '%s\n' \"\$x\""
  [[ "$output" != *$'\e'* ]]
}

@test "CF-09 the color filter does not hide a diff status above 1" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  update_fixture
  stub_failing_diff
  run "$SCRIPT" config mounts --diff
  [ "$status" -ne 0 ]
  run_tty_clean "'$SCRIPT' config mounts --diff"
  [ "$status" -ne 0 ]
}

# --- broker_revoke_grace (CFG-22; spec-toml-config key table) ---

# Prints the lines of the template $1 that sit in section $2 ("" is the part
# before the first header)
section_lines() {
  awk -v sec="$2" '
    /^\[.*\]$/ { cur = substr($0, 2, length($0) - 2); next }
    cur == sec' <<<"$1"
}

@test "revoke grace: show lists the key after broker_max_runtime with default 600" {
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^broker\.broker_revoke_grace +600 +default$' <<<"$output"
  local keys
  keys=$(awk '/^broker\.broker_(max_runtime|revoke_grace|refresh) / { print $1 }' <<<"$output" | tr '\n' ' ')
  [ "$keys" = "broker.broker_refresh broker.broker_max_runtime broker.broker_revoke_grace " ]
}

@test "revoke grace: show reads user and project files and env, project before user" {
  mkdir -p "${USER_CFG%/*}"
  printf '[broker]\nbroker_revoke_grace = "120"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^broker\.broker_revoke_grace +120 +user$' <<<"$output"
  write_proj '[broker]' 'broker_revoke_grace = "180"'
  run --separate-stderr "$SCRIPT" config show
  grep -Eq '^broker\.broker_revoke_grace +180 +project$' <<<"$output"
  SBXCTR_BROKER_REVOKE_GRACE=240 run --separate-stderr "$SCRIPT" config show
  grep -Eq '^broker\.broker_revoke_grace +240 +env$' <<<"$output"
}

@test "revoke grace: S13.1 only [broker] is accepted" {
  mkdir -p "${USER_CFG%/*}"
  printf '[broker]\nbroker_revoke_grace = "300"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ -z "$stderr" ] || { echo "$stderr" >&2; return 1; }
  grep -Eq '^broker\.broker_revoke_grace +300 +user$' <<<"$output"
}

@test "revoke grace: S13.1 [project], [agent], and [proxy] warn and are skipped" {
  local sec
  mkdir -p "${USER_CFG%/*}"
  for sec in project agent proxy; do
    printf '[%s]\nbroker_revoke_grace = "300"\n' "$sec" >"$USER_CFG"
    run "$SCRIPT" config show
    [ "$status" -eq 0 ]
    [[ $output == *"$USER_CFG:2: 'broker_revoke_grace' is not a key of [$sec]"$'\nhint: move it to [broker]\n'* ]] || {
      echo "[$sec]: $output" >&2
      return 1
    }
    grep -Eq '^broker\.broker_revoke_grace +600 +default$' <<<"$output"
  done
}

@test "revoke grace: keys describes the key with files, sections, and default" {
  run "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  local block
  block=$(awk '/^broker_revoke_grace$/ { f = 1 } f { if ($0 == "") exit; print }' <<<"$output")
  mapfile -t lines <<<"$block"
  [ "${lines[0]}" = broker_revoke_grace ]
  [ "${lines[1]}" = "  env:       SBXCTR_BROKER_REVOKE_GRACE" ]
  [ "${lines[2]}" = "  files:     user, project" ]
  [ "${lines[3]}" = "  section:   broker" ]
  [ "${lines[4]}" = "  default:   600" ]
  [[ ${lines[5]} == "  "*seconds* ]]
  [ "${#lines[@]}" -eq 6 ]
  [ "$(grep -n '^broker_revoke_grace$' <<<"$output" | cut -d: -f1)" -gt "$(grep -n '^broker_max_runtime$' <<<"$output" | cut -d: -f1)" ]
}

@test "revoke grace: gen lists the key commented out in [broker] only" {
  local scope tpl sec
  for scope in --user --project; do
    run "$SCRIPT" config gen "$scope" --dry-run
    [ "$status" -eq 0 ]
    tpl=$output
    for sec in broker; do
      [[ $(section_lines "$tpl" "$sec") == *$'\n#broker_revoke_grace = "600"'* ]] || {
        echo "$scope [$sec]: no commented broker_revoke_grace" >&2
        return 1
      }
    done
    for sec in project agent proxy; do
      [[ $(section_lines "$tpl" "$sec") != *broker_revoke_grace* ]] || {
        echo "$scope [$sec]: broker_revoke_grace must not be there" >&2
        return 1
      }
    done
    [ "$(grep -c '^#broker_revoke_grace = "600"$' <<<"$tpl")" -eq 1 ]
    ! grep -q '^broker_revoke_grace' <<<"$tpl"
  done
}

# --- console form and width (OUT-04, OUT-11 to OUT-14, AD-82) ---

CUT_HINT="hint: use '--console plain' to see the full content"

# Moves the user config to a path of more than 120 columns
long_config_home() {
  local d=$TMP/a-very-long-folder-name-to-fill-the-line
  d+=/another-very-long-folder-name-to-fill-the-line/and-one-more-folder
  export XDG_CONFIG_HOME=$d
  USER_CFG=$d/sbxctr/config.toml
  mkdir -p "${USER_CFG%/*}"
}

# Runs function $1 of the script with the arguments $2..., then prints
# variable WRAP; only the functions are loaded, not the main program
wrap_text() {
  bash -c 'eval "$(sed -n "/^con_wrap() {/,/^}/p" "$1")"; shift; con_wrap "$@"; printf "%s\n" "$WRAP"' \
    _ "$SCRIPT" "$@"
}

@test "OUT-04 auto: TERM=dumb takes the plain form on a terminal; tty beats it" {
  command -v script >/dev/null || skip "script missing"
  run_tty_clean "TERM=dumb '$SCRIPT' config validate"
  output_has_line "$PROJ_CFG OK"
  no_escape "$output"
  run_tty_clean "TERM=dumb '$SCRIPT' config validate --console tty"
  grep -q '^ .*✔' <<<"$output"
}

@test "OUT-04 auto: stdout and stderr each pick by their own stream" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  mkdir -p "${USER_CFG%/*}"
  printf '[nope]\n' >"$USER_CFG"
  # stdout is a file: plain; stderr is the terminal: color
  run_tty_clean "'$SCRIPT' config gen --user --force >'$TMP/out'; '$SCRIPT' bogus"
  no_escape "$(<"$TMP/out")"
  grep -q '^.* Written$' "$TMP/out"
  printf '[nope]\n' >"$USER_CFG"
  run_tty_clean "'$SCRIPT' config show 2>&1 >'$TMP/out'"
  [[ $output == *$'\e[38;5;208m'* ]]
  # stderr is a file: plain, a line each for warning and hint; stdout is the terminal: glyphs
  run_tty_clean "'$SCRIPT' config gen --user --force 2>'$TMP/err'"
  [[ $output == *✔* ]]
  long_config_home
  printf '[nope]\n' >"$USER_CFG"
  run_tty_clean "'$SCRIPT' config keys >/dev/null; '$SCRIPT' config show 2>'$TMP/err'"
  no_escape "$(<"$TMP/err")"
  [ "$(wc -l <"$TMP/err")" -eq 2 ]
}

@test "OUT-11 OUT-12 config show on a terminal: W is the width, from 80 to 120" {
  command -v script >/dev/null || skip "script missing"
  long_config_home
  local c w
  for c in 60:80 100:100 200:120 0:120; do
    w=${c#*:}
    run run_in_cols "${c%:*}" "'$SCRIPT' config show"
    [ "$status" -eq 0 ]
    max_columns "$w"
    # the header line is exactly W wide, so W is not smaller
    [ "$(tty_lines | awk '/^user:/ { print length($0) }')" -eq "$w" ] ||
      { echo "$c: $output" >&2; return 1; }
    # the path keeps its end and its mark, KEY and SCOPE stay whole
    tty_lines | grep -Eq '^user: +\.\.\..*/sbxctr/config\.toml   \[missing\]$'
    tty_lines | grep -Eq '^broker\.gh_apps_token_perms +contents:write.*\.\.\. +default$' ||
      [ "$w" -eq 120 ]
    [ "$(tty_lines | grep -Fxc "$CUT_HINT")" -eq 1 ]
    [ "$(tty_lines | tail -n 1)" = "$CUT_HINT" ]
  done
}

@test "OUT-11 OUT-12 --console tty in a pipe has 120 columns; plain has no limit" {
  long_config_home
  run --separate-stderr "$SCRIPT" config show --console tty
  max_columns 120
  output_has_line "$CUT_HINT"
  run --separate-stderr "$SCRIPT" config show
  output_has_line "user:        $USER_CFG   [missing]"
  [[ $output != *"$CUT_HINT"* ]]
}

@test "OUT-13 no cut hint with hints off, and none when nothing is cut" {
  long_config_home
  SBXCTR_HINTS=off run --separate-stderr "$SCRIPT" config show --console tty
  [[ $output == *"user:        ..."* ]]
  [[ $output != *hint:* ]]
  # a short path on every system, also below the long temp folder of macOS
  XDG_CONFIG_HOME=$(mktemp -d /tmp/sbx.XXXXXX)
  mkdir "$XDG_CONFIG_HOME/sbxctr"
  printf '[broker]\ngh_apps_token_perms = "contents:read"\n' >"$XDG_CONFIG_HOME/sbxctr/config.toml"
  run --separate-stderr "$SCRIPT" config show --user --console tty
  rm -r "$XDG_CONFIG_HOME"
  output_has_line "user:        $XDG_CONFIG_HOME/sbxctr/config.toml"
  [[ $output != *hint:* ]]
}

@test "OUT-12 OUT-13 config path cuts paths at the start" {
  long_config_home
  run --separate-stderr "$SCRIPT" config path --console tty
  max_columns 120
  grep -Eq '^user:    \.\.\..*/config\.toml$' <<<"$output"
  [ "${lines[-1]}" = "$CUT_HINT" ]
  run --separate-stderr "$SCRIPT" config path --user --console tty
  [[ ${lines[0]} == ...*/config.toml ]]
  [ "${#lines[0]}" -eq 120 ]
  # captured, as in $(sbxctr config path --user), it is whole
  [ "$("$SCRIPT" config path --user)" = "$USER_CFG" ]
}

@test "OUT-12 config keys: the explanation wraps under itself, a long default is cut" {
  command -v script >/dev/null || skip "script missing"
  run run_in_cols 80 "'$SCRIPT' config keys"
  max_columns 80
  tty_lines | grep -Eq '^  default:   contents:write.*\.\.\.$'
  tty_lines | grep -A1 '^  Git repo of sbx-base/' | tail -n 1 | grep -Eq '^  [^ ]'
  [ "$(tty_lines | tr -s ' \n' ' ' | grep -c 'https:// or ssh:// URL, git@host:path, or path')" -eq 1 ]
  [ "$(tty_lines | tail -n 1)" = "$CUT_HINT" ]
}

@test "OUT-12 OUT-13 validate: no line over W, error details wrap, the cut hint is last" {
  command -v script >/dev/null || skip "script missing"
  long_config_home
  printf '[user]\n' >"$USER_CFG"
  write_mounts_file .nope-with-a-long/name
  run run_in_cols 80 "'$SCRIPT' config validate"
  [ "$status" -eq 1 ]
  max_columns 80
  tty_lines | grep -Eq '^ ✔ \.\.\..*/config\.toml +OK$'
  # the whole text of the error is there, on two lines
  [[ $(tty_lines | tr -s ' \n' ' ') == *"source missing: mnt-home/.nope-with-a-long/name hint: create it, or remove the entry"* ]]
  ! tty_lines | grep -q 'source missing.*name$'
  [ "$(tty_lines | tail -n 1)" = "$CUT_HINT" ]
  [ "$(tty_lines | grep -Fc "$CUT_HINT")" -eq 1 ]
}

@test "OUT-12 validate: a wrapped detail goes on under the details column" {
  write_mounts_file .nope-with-a-long-name/and-more .nope
  command -v script >/dev/null || skip "script missing"
  run run_in_cols 80 "'$SCRIPT' config validate"
  local first next pre
  first=$(tty_lines | grep -m1 'source missing')
  next=$(tty_lines | grep -m1 -A1 'source missing' | tail -n 1)
  pre=${first%%source missing*} pre=${pre/✘/x}
  [[ $next =~ ^(\ +)[^\ ] ]]
  [ "${#BASH_REMATCH[1]}" -eq "${#pre}" ] || { echo "$output" >&2; return 1; }
}

@test "OUT-13 the cut hint comes before the error of a command that fails later" {
  long_config_home
  printf '[user]\n' >"$USER_CFG"
  chmod -R u+w "$BASE"
  rm -rf "$BASE"
  run "$SCRIPT" config validate --console tty
  [ "$status" -eq 1 ]
  [ "$(grep -Fc "$CUT_HINT" <<<"$output")" -eq 1 ]
  [ "$(grep -Fn "$CUT_HINT" <<<"$output" | cut -d: -f1)" -lt \
    "$(grep -n 'error: ' <<<"$output" | cut -d: -f1)" ]
}

@test "OUT-14 an error and its hint wrap on a terminal, inside one color" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  # the message names the folder, and a word wider than W stays whole
  cd /
  run run_in_cols 80 "'$SCRIPT' config path --project"
  [ "$status" -eq 1 ]
  max_columns 80
  tty_lines | grep -Eq '^'$'\e''\[31msbxctr\.sh: error: no project root found: '
  [ "$(grep -o $'\e\\[36mhint: ' <<<"$output" | wc -l)" -eq 1 ]
  tty_lines | grep -Eq '^  [^ ].*'$'\e''\[0m$'
  [[ $output == *"'sbxctr.sh init --here'"* ]]
}

@test "OUT-14 wrapping: quoted text is never broken, apostrophes and unclosed quotes are plain" {
  [ "$(wrap_text "run 'one two three' now" 12 2)" = $'run\n  \'one two three\'\n  now' ]
  [ "$(wrap_text "use it ('one two three'), then go" 12 2)" = $'use it\n  (\'one two three\'),\n  then go' ]
  [ "$(wrap_text "the agent's old file isn't here" 12 2)" = $'the agent\'s\n  old file\n  isn\'t here' ]
  [ "$(wrap_text "an 'open quote goes on" 12 2)" = $'an \'open\n  quote goes\n  on' ]
  [ "$(wrap_text "a verylongwordhere b" 8 2)" = $'a\n  verylongwordhere\n  b' ]
  # only the first line wraps; the later ones are commands
  [ "$(wrap_text $'one two three\n  a command that is long' 9 2)" = $'one two\n  three\n  a command that is long' ]
  # with break (the details of a table) a quote wider than the cell breaks
  [ "$(wrap_text "run 'one two three' now" 12 0 break)" = $'run \'one two\nthree\' now' ]
}

@test "S13.4 config show: a leading ~ in the env value of every path key is the home folder" {
  local row
  SBXCTR_CODE_DIR='~' SBXCTR_INSTALL_DIR='~/b' SBXCTR_GH_APPS_KEY_FILE='~/k.age' \
    SBXCTR_AGE_IDENTITY='~/id' sbx config show
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  for row in "user.code_dir $HOME" "user.install_dir $HOME/b" \
    "broker.gh_apps_key_file $HOME/k.age" "broker.age_identity $HOME/id"; do
    grep -Eq "^${row/ / +} +env\$" <<<"$output" || { echo "$row: $output" >&2; return 1; }
  done
}

# Makes config file $1 unreadable; root reads every file, so skip then
lock_file() {
  chmod 0000 "$1"
  [ ! -r "$1" ] || skip "root can read every file"
}

@test "S13.1 an unreadable user file: commands fail with a hint, validate reports it, --project ignores it" {
  local f=$HOME/.config/sbxctr/config.toml c
  write_conf '[user]' 'hints = "on"'
  lock_file "$f"
  for c in 'config show' ps; do
    sbx $c
    [ "$status" -eq 1 ]
    [ "$stderr" = "sbxctr.sh: error: cannot read $f
hint: make it readable for your user, for example 'chmod u+r $f'" ] || { echo "$c: $stderr" >&2; return 1; }
  done
  for c in 'config validate' 'config validate --user'; do
    sbx $c
    [ "$status" -eq 1 ]
    output_has_status "$f Error cannot read the file" "make it readable for your user, for example 'chmod u+r $f'"
    [ -z "$stderr" ] || { echo "$c: $stderr" >&2; return 1; }
  done
  sbx config validate --project
  [ "$status" -eq 0 ] || { echo "$output$stderr" >&2; return 1; }
  output_has_line "$DEMO/sbxctr.toml OK"
}

@test "S13.1 an unreadable sbxctr.toml: commands fail with a hint, validate reports only that" {
  local f=$DEMO/sbxctr.toml
  lock_file "$f"
  sbx ps
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: cannot read $f
hint: make it readable for your user, for example 'chmod u+r $f'" ] || { echo "$stderr" >&2; return 1; }
  sbx config validate --project
  [ "$status" -eq 1 ]
  [ "$output" = "$f Error cannot read the file
hint: make it readable for your user, for example 'chmod u+r $f'" ] || { echo "$output" >&2; return 1; }
  [ -z "$stderr" ]
}
