#!/usr/bin/env bats
# Tests of the sbxctr.sh `config` group (alias cf), version 5-toml_conf_broker:
# docs/spec-cli.md (PR, OP, ER, H, CF rules) and docs/spec-toml-config.md
# (S1, S4, S9); the group covers show, path, gen, keys, validate, policy, and
# mounts, plus the mount entry validation; no container engine needed
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

# The shared fixture still carries the old marker name until the helpers
# change; the files here follow the spec: marker sbxctr.toml, user file
# config.toml
setup() {
  setup_fixture
  rm -f "$DEMO/sbxctr.conf" "$DEMO/.sbxctr"
  printf '# test marker\n' >"$DEMO/sbxctr.toml"
  USER_CFG=$XDG_CONFIG_HOME/sbxctr/config.toml
  PROJ_CFG=$DEMO/sbxctr.toml
}

# --- local helpers ---

# ER-01: exit 2, nothing on stdout, stderr is exactly the message line and
# the see line; $1 is the message, $2 the help topic; needs
# `run --separate-stderr`
usage_err_is() {
  local want="sbxctr.sh: $1"$'\n'"see 'sbxctr.sh help${2:+ $2}'"
  [ "$status" -eq 2 ] || { echo "status $status" >&2; return 1; }
  [ -z "$output" ] || { echo "stdout: $output" >&2; return 1; }
  [ "$stderr" = "$want" ] || { printf 'stderr: %s\n' "$stderr" >&2; return 1; }
}

# ER-07 line for the working folder $1
no_project_msg() {
  printf "sbxctr.sh: no project root found: no sbxctr.toml in %s or above; run './sbxctr.sh init --here' in the project folder, or create a project with 'init'" "$1"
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

# ROWS: all keys with their defaults, in table order (HOME is the test home)
default_rows() {
  ROWS=("code_dir|$HOME/code|default"
    'sandbox_url|https://github.com/bugrasan/sandbox-container|default'
    'aliases|""|default'
    "install_dir|$HOME/.local/bin|default"
    'runtime|podman|default'
    'broker|off|default'
    'git_author|host|default'
    'git_app_name|""|default'
    'git_app_email|""|default'
    'gh_apps_token_repos|""|default'
    'gh_apps_token_perms|contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read|default'
    'broker_refresh|2700|default'
    'broker_max_runtime|4h|default'
    'broker_revoke_grace|600|default'
    'gh_apps_client_id|""|default'
    'gh_apps_installation_id|""|default'
    "gh_apps_key_file|$HOME/.config/sbxctr/gh-app.pem.age|default"
    'age_identity|""|default'
    'broker_key_timeout|120|default'
    'down_now_timeout|3|default'
    'proxy_timeout|60|default')
}

# The broker keys of the key table: name|files|sections|default|help
BROKER_KEYS=(
  'broker|user,project|general|off|GitHub token broker: on or off'
  'git_author|user,project|general,container,container.agent|host|git author in the agent: host (your git identity) or app'
  'git_app_name|user,project|general,container,container.agent||git author name when git_author is app'
  'git_app_email|user,project|general,container,container.agent||git author email when git_author is app'
  "gh_apps_token_repos|user,project|container.broker||repos the broker token may use, separated by ','; default: the repo name of origin"
  'gh_apps_token_perms|user,project|container.broker|contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read|broker token permissions as name:level pairs'
  'broker_refresh|user,project|container.broker|2700|seconds before the broker mints a new token, 300 to 3300'
  'broker_max_runtime|user,project|general,container,container.broker|4h|longest broker run, a whole number with optional s, m, h, or d; 0 for no limit'
  'broker_revoke_grace|user,project|general,container,container.broker|600|seconds the broker keeps the old token valid after a refresh, 60 to 3600 − broker_refresh − 60'
  'gh_apps_client_id|user,project|container.broker||client ID of the GitHub App'
  'gh_apps_installation_id|user,project|container.broker||installation ID of the GitHub App'
  'gh_apps_key_file|user,project|container.broker|~/.config/sbxctr/gh-app.pem.age|age-encrypted private key of the GitHub App'
  'age_identity|user,project|container.broker||age identity file for the key (empty: passphrase)'
  'broker_key_timeout|user,project|container.broker|120|seconds the broker waits for the key, 10 to 600'
  # not broker keys; kept here as the last rows of the key table
  'down_now_timeout|user,project|general|3|seconds per container for down --now, 1 to 3600'
  'proxy_timeout|user,project|general,container,container.proxy|60|seconds up and start wait for a healthy proxy, 10 to 600'
)

# Prints the broker keys that belong to section $1 as commented-out lines
broker_body() {
  local row name files secs def help
  for row in "${BROKER_KEYS[@]}"; do
    IFS='|' read -r name files secs def help <<<"$row"
    [[ ",$secs," == *",$1,"* ]] || continue
    printf '# %s\n# %s = "%s"\n' "$help" "$name" "$def"
  done
}

# The three header lines of the policy files of a project (CF-11)
policy_head() {
  printf '%-13s%s\n' 'squid.conf:' "sandbox/local/squid.conf$1" \
    'mounts file:' "sandbox/local/compose.mounts.yaml$2"
}

# Option line of a command help (H-08): two spaces, spec padded to 26,
# description from column 29
opt_line() {
  printf '  %-26s%s\n' "$1" "$2"
}

# Prints the file `config gen` must write for scope $1 (user or project),
# written out from the header and body text of spec-toml-config S9
expected_gen() {
  if [ "$1" = user ]; then
    printf '%s\n' \
      '# sbxctr config file (user); parsed, never sourced; TOML subset (see INSTRUCTIONS.md)' \
      '# Precedence: command-line option > environment variable SBXCTR_<KEY> > project sbxctr.toml > this file > default' \
      '' '[general]' \
      '# folder that holds the project folders' '# code_dir = "~/code"' \
      '# sandbox repository that init clones' \
      '# sandbox_url = "https://github.com/bugrasan/sandbox-container"' \
      '# extra command names for install and completion, comma-separated' \
      '# aliases = ""' \
      "# folder that 'install' copies sbxctr.sh to" '# install_dir = "~/.local/bin"'
  else
    printf '%s\n' \
      '# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)' \
      "# The folder that holds this file is the project root; its name without a leading '_' is the project name" \
      '# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default' \
      '' '[general]'
  fi
  printf '%s\n' '# container runtime for top-level commands: podman or docker' \
    '# runtime = "podman"'
  broker_body general
  local sec
  for sec in container container.agent container.proxy container.broker; do
    printf '\n[%s]\n' "$sec"
    broker_body "$sec"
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

@test "CF-05 keys, policy, and mounts take no scope flag" {
  local v f
  for v in keys policy mounts; do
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
  [ "${stderr##*$'\n'}" = "see 'sbxctr.sh help config'" ]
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
  run --separate-stderr "$SCRIPT" config policy --diff --diff
  usage_err_is "config policy: --diff given twice" config
  run --separate-stderr "$SCRIPT" config mounts --update --update
  usage_err_is "config mounts: --update given twice" config
}

@test "OP-10 a verb without operands fails on the first one" {
  local v
  for v in show path keys validate policy mounts; do
    run --separate-stderr "$SCRIPT" config "$v" extra
    usage_err_is "config $v: unexpected argument 'extra'" config
  done
  run --separate-stderr "$SCRIPT" config gen --user extra
  usage_err_is "config gen: unexpected argument 'extra'" config
}

@test "OP-06 -h wins over errors and touches neither config nor files" {
  printf '[general]\nruntime = podman\n' >"$PROJ_CFG"
  cd "$TMP"
  local v
  for v in show path gen keys validate policy mounts; do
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

@test "H-08 H-09 config verb help: usage, description, layout" {
  local row v usage desc
  local -a L
  local -a rows=(
    'show|config show [--user|--project]|Show effective values and where each one comes from.'
    'path|config path [--user|--project]|Print the config file paths.'
    'gen|config gen --user|--project [--dry-run|--diff|--force]|Write a commented config template.'
    'keys|config keys|List every key with sections, default, and explanation.'
    'validate|config validate [--user|--project]|Check the config files; in a project also policy, mounts, and broker.'
    'policy|config policy [--force|--diff]|Create or compare the local policy files (squid.conf, mounts).'
    'mounts|config mounts [--update|--force] [--diff]|Generate or merge local/compose.mounts.yaml from ../mounts/.'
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
  output_has_line "$(opt_line '--update' 'merge new mount folders into the file (default)')"
  output_has_line "$(opt_line '--diff' 'print a diff; write nothing')"
  output_has_line "$(opt_line '--force' 'overwrite an existing target; keep a backup')"
}

@test "H-03 config help lines have at most 80 columns" {
  local v line
  for v in "" show path gen keys validate policy mounts; do
    run "$SCRIPT" config $v -h
    while IFS= read -r line; do
      # the two path lines of the group help may be longer
      [[ $line == "  user "* || $line == "  project "* ]] && continue
      [ "${#line}" -le 80 ] || { echo "long: $line" >&2; return 1; }
    done <<<"$output"
  done
}

@test "H-07 group help of config lists the real user file path" {
  run "$SCRIPT" config -h
  [ "$status" -eq 0 ]
  output_has_line "  user     $USER_CFG"
  output_has_line '  project  <project>/sbxctr.toml (also marks the project root)'
  [[ "$output" == *"Precedence: option > env SBXCTR_<KEY> > project file > user file > default"* ]]
  output_has_line "$(printf '  %-10s%s' validate 'check the config files, policy files, mounts, and broker settings')"
  [[ "$output" != *"[project]"* && "$output" != *sbxctr.conf* ]]
}

# --- CF-10 to CF-14: config show ---

@test "CF-10 CF-11 CF-12 CF-15 show prints header, blank line, and table" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\ninstall_dir = "~/bin"\naliases = "sc,sbx"\n' >"$USER_CFG"
  default_rows
  ROWS[2]='aliases|sc,sbx|user'
  ROWS[3]="install_dir|$HOME/bin|user"
  ROWS[4]='runtime|docker|env'
  SBXCTR_RUNTIME=docker run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG" 'project:' "$PROJ_CFG"
    policy_head '' ''
    echo
    fmt_table "${ROWS[@]}"
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-12 show keeps a value that contains a pipe in the VALUE column" {
  SBXCTR_RUNTIME='a|b' run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^runtime +a\|b +env$' <<<"$output"
}

@test "CF-11 show marks a missing user file with three spaces" {
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  output_has_line "$(printf '%-13s%s' 'user:' "$USER_CFG   [missing]")"
}

@test "CF-11 CF-12 show with only defaults lists every key as default" {
  default_rows
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG   [missing]" 'project:' "$PROJ_CFG"
    policy_head '' ''
    echo
    fmt_table "${ROWS[@]}"
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-11 show outside a project prints project (none), no policy lines" {
  cd "$TMP"
  default_rows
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

@test "CF-11 show marks missing policy files and creates nothing" {
  rm "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  output_has_line "$(policy_head '   [missing]' '   [missing]' | head -n 1)"
  output_has_line "$(policy_head '   [missing]' '   [missing]' | tail -n 1)"
  [ ! -e "$SQUID_FILE" ]
  [ ! -e "$MOUNTS_FILE" ]
}

@test "CF-11 show marks outdated policy files" {
  sed -i 1d "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  output_has_line "$(policy_head '   [outdated]' '   [outdated]' | head -n 1)"
  output_has_line "$(policy_head '   [outdated]' '   [outdated]' | tail -n 1)"
}

@test "CF-11 show omits the policy lines when sandbox/local is no folder" {
  rm -r "$LOCAL"
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [[ "$output" != *"squid.conf:"* && "$output" != *"mounts file:"* ]]
}

@test "CF-12 show: origin is env, project, user, or default, in that order" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\ncode_dir = "/u"\ninstall_dir = "/u/bin"\nruntime = "docker"\n' >"$USER_CFG"
  printf '[general]\nruntime = "podman"\n' >"$PROJ_CFG"
  default_rows
  ROWS[0]='code_dir|/e|env'
  ROWS[3]='install_dir|/u/bin|user'
  ROWS[4]='runtime|podman|project'
  SBXCTR_CODE_DIR=/e run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  fmt_table "${ROWS[@]}" | assert_file_is <(printf '%s\n' "$output" | sed '1,/^$/d')
}

@test "CF-12 show: an empty value counts as unset at every level" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\naliases = "x,y"\nruntime = "docker"\n' >"$USER_CFG"
  printf '[general]\nruntime = ""\n' >"$PROJ_CFG"
  SBXCTR_RUNTIME= run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^aliases +x,y +user$' <<<"$output"
  grep -Eq '^runtime +docker +user$' <<<"$output"
}

@test "CF-12 show: an empty default prints two double quotes" {
  run "$SCRIPT" config show
  grep -Eq '^aliases +"" +default$' <<<"$output"
}

@test "CF-12 show --user lists the keys set in the user file only" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\ninstall_dir = "~/bin"\nruntime = "docker"\n' >"$USER_CFG"
  printf '[general]\ncode_dir = "/p"\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'user:' "$USER_CFG"
    echo
    fmt_table "install_dir|$HOME/bin|user" 'runtime|docker|user'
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

@test "CF-11 CF-12 show --project lists the project file keys and policy lines" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\nruntime = "docker"\n' >"$USER_CFG"
  printf '[general]\nruntime = "podman"\n' >"$PROJ_CFG"
  SBXCTR_RUNTIME=/e run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ]
  {
    printf '%-13s%s\n' 'project:' "$PROJ_CFG"
    policy_head '' ''
    echo
    fmt_table 'runtime|podman|project'
  } | assert_file_is <(printf '%s\n' "$output")
}

@test "CF-16 S3 show: a user-only key in the project file is skipped with a warning" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\ncode_dir = "/u"\n' >"$USER_CFG"
  printf '[general]\ncode_dir = "/p"\nsandbox_url = "p-url"\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr.sh: warning: $PROJ_CFG:2: 'code_dir' is a user setting; put it in $USER_CFG"$'\n'"sbxctr.sh: warning: $PROJ_CFG:3: 'sandbox_url' is a user setting; put it in $USER_CFG" ]
  grep -Eq '^code_dir +/u +user$' <<<"$output"
  grep -Eq '^sandbox_url +https://github.com/bugrasan/sandbox-container +default$' <<<"$output"
  [[ "$output" != *" project"* ]]
}

@test "CF-16 show --project lists only keys whose file scope includes the project" {
  printf '[general]\ncode_dir = "/p"\nruntime = "docker"\naliases = "a"\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ]
  fmt_table 'runtime|docker|project' | assert_file_is <(printf '%s\n' "$output" | sed '1,/^$/d')
}

@test "S3 checks run in order: file scope before section, section in the user file" {
  mkdir -p "${USER_CFG%/*}"
  printf '[container]\ncode_dir = "/p"\n' >"$PROJ_CFG"
  printf '[container]\ncode_dir = "/u"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config show --project
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$PROJ_CFG:2: 'code_dir' is a user setting"* ]]
  [[ "$stderr" != *"not allowed"* ]]
  run --separate-stderr "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"$USER_CFG:2:"*"not allowed in [container]"* ]]
  [[ "$stderr" != *"is a user setting"* ]]
}

@test "S3 complete_names is an unknown key and SBXCTR_COMPLETE_NAMES is not read" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\ncomplete_names = "x"\n' >"$USER_CFG"
  SBXCTR_COMPLETE_NAMES=y run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [[ "$stderr" == "sbxctr.sh: warning: $USER_CFG:2: "* ]]
  grep -Eq '^aliases +"" +default$' <<<"$output"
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
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [[ "$output" != *"name:"* && "$output" != *"repo:"* ]]
  [[ "$output" != *"worktrees:"* && "$output" != *"mounts:"* ]]
  [[ "$output" != *"../mounts/.claude"* ]]
}

@test "CF-14 show writes nothing" {
  mkdir "$DEMO/mounts/.claude"
  local before
  before=$(tree_sum "$TMP")
  run "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$(tree_sum "$TMP")" = "$before" ]
}

@test "CF-07 show prints a TOML warning once, before the output" {
  printf '[general]\nruntime = podman\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  [ "$stderr" = "sbxctr.sh: warning: $PROJ_CFG:2: value must be quoted" ]
}

@test "S1 show reads config.toml, not sbxctr.conf in the XDG folder" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\nruntime = "docker"\n' >"${USER_CFG%/*}/sbxctr.conf"
  run "$SCRIPT" config show
  grep -Eq '^runtime +podman +default$' <<<"$output"
}

@test "S1 show: an empty XDG_CONFIG_HOME counts as unset" {
  mkdir -p "$HOME/.config/sbxctr"
  printf '[general]\nruntime = "docker"\n' >"$HOME/.config/sbxctr/config.toml"
  XDG_CONFIG_HOME= run "$SCRIPT" config show --user
  [ "$status" -eq 0 ]
  output_has_line "$(printf '%-13s%s' 'user:' "$HOME/.config/sbxctr/config.toml")"
  grep -Eq '^runtime +docker +user$' <<<"$output"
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
  mkdir -p "$DEMO/demo/deep/er"
  cd "$DEMO/demo/deep/er"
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
  [ "$stderr" = "$(no_project_msg "$SBX")" ]
}

# --- CF-40 to CF-45: config keys ---

@test "CF-44 CF-45 keys prints the first key block verbatim" {
  run --separate-stderr "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  mapfile -t lines <<<"$output"
  printf '%s\n' "${lines[@]:0:6}" | assert_file_is <(printf '%s\n' \
    code_dir '  env:       SBXCTR_CODE_DIR' '  files:     user' \
    '  sections:  general' '  default:   ~/code' \
    '  folder that holds the project folders')
  [ -z "${lines[6]}" ]
}

@test "CF-40 CF-44 keys prints one block per key in table order" {
  run "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  mapfile -t lines <<<"$output"
  local -a want=(code_dir sandbox_url aliases install_dir runtime)
  local -a files=(user user user user 'user, project')
  local -a secs=(general general general general general)
  local -a defs=('~/code' 'https://github.com/bugrasan/sandbox-container' '""' '~/.local/bin' podman)
  local -a helps=('' '' '' '' 'container runtime for top-level commands: podman or docker')
  local row n f s d h
  for row in "${BROKER_KEYS[@]}"; do
    IFS='|' read -r n f s d h <<<"$row"
    want+=("$n") files+=("${f/,/, }") secs+=("${s//,/, }") defs+=("${d:-\"\"}") helps+=("$h")
  done
  local i k up
  [ "${#lines[@]}" -eq $((${#want[@]} * 7 - 1)) ]
  for i in "${!want[@]}"; do
    k=${want[i]}
    up=${k^^}
    [ "${lines[i * 7]}" = "$k" ]
    [ "${lines[i * 7 + 1]}" = "  env:       SBXCTR_$up" ]
    [ "${lines[i * 7 + 2]}" = "  files:     ${files[i]}" ]
    [ "${lines[i * 7 + 3]}" = "  sections:  ${secs[i]}" ]
    [ "${lines[i * 7 + 4]}" = "  default:   ${defs[i]}" ]
    if [ -n "${helps[i]}" ]; then [ "${lines[i * 7 + 5]}" = "  ${helps[i]}" ]; else [[ "${lines[i * 7 + 5]}" == "  "[a-z]* ]]; fi
    if ((i < ${#want[@]} - 1)); then [ -z "${lines[i * 7 + 6]}" ]; fi
  done
}

@test "CF-43 keys no longer prints section.key lines" {
  run "$SCRIPT" config keys
  [ "$status" -eq 0 ]
  [[ "$output" != *general.code_dir* && "$output" != *project.* ]]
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

@test "CF-34 gen --user writes the user file and prints wrote" {
  [ ! -e "${USER_CFG%/*}" ]
  run --separate-stderr "$SCRIPT" config gen --user
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: wrote $USER_CFG" ]
  [ -z "$stderr" ]
}

@test "CF-38 S9 gen --user writes the user header and the body with every key" {
  run "$SCRIPT" config gen --user
  [ "$status" -eq 0 ]
  expected_gen user | assert_file_is "$USER_CFG"
  [[ "$(sed -n 1p "$USER_CFG")" == '# sbxctr config file (user); parsed, never sourced;'* ]]
  file_has_line "$USER_CFG" '# code_dir = "~/code"'
  file_has_line "$USER_CFG" '# aliases = ""'
  file_has_line "$USER_CFG" '# install_dir = "~/.local/bin"'
  file_has_line "$USER_CFG" '# runtime = "podman"'
  file_has_line "$USER_CFG" '[container.broker]'
  file_lacks "$USER_CFG" '[project]'
}

@test "CF-38 S9 gen --project --force writes the project header and the body" {
  run "$SCRIPT" config gen --project --force
  [ "$status" -eq 0 ]
  expected_gen project | assert_file_is "$PROJ_CFG"
  [ "$(sed -n 3p "$PROJ_CFG")" = '# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default' ]
  file_lacks "$PROJ_CFG" '[project]'
}

@test "CF-38 S9 gen --user and gen --project differ by the user-only keys" {
  run "$SCRIPT" config gen --user
  run "$SCRIPT" config gen --project --force
  local k
  for k in code_dir sandbox_url aliases install_dir; do
    grep -q "^# $k = " "$USER_CFG"
    file_lacks "$PROJ_CFG" "# $k = "
  done
  file_has_line "$PROJ_CFG" '# runtime = "podman"'
  # one line per key and allowed section: general 13, container 6,
  # container.agent 3, container.proxy 1, container.broker 10; the project
  # file lacks the 4 user-only keys
  [ "$(grep -c '^# [a-z_]* = ' "$USER_CFG")" -eq 33 ]
  [ "$(grep -c '^# [a-z_]* = ' "$PROJ_CFG")" -eq 29 ]
}

@test "CF-38 gen --dry-run prints the body of its scope" {
  run "$SCRIPT" config gen --project --dry-run
  [ "$status" -eq 0 ]
  expected_gen project | assert_file_is <(printf '%s\n' "$output")
  run "$SCRIPT" config gen --user --dry-run
  [ "$status" -eq 0 ]
  expected_gen user | assert_file_is <(printf '%s\n' "$output")
}

@test "S9 a generated file has no active key and validates clean" {
  run "$SCRIPT" config gen --user
  run "$SCRIPT" config gen --project --force
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ -z "$(grep -Ev '^(#.*|\[[a-z.]+\]|)$' "$USER_CFG")" ]
  [ -z "$(grep -Ev '^(#.*|\[[a-z.]+\]|)$' "$PROJ_CFG")" ]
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
  [ "$stderr" = "sbxctr.sh: $USER_CFG exists; use --force to replace it (a backup is kept)" ]
  [ "$(cat "$USER_CFG")" = mine ]
  rm "$USER_CFG"
  ln -s "$TMP/nowhere" "$USER_CFG"
  run --separate-stderr "$SCRIPT" config gen --user
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: $USER_CFG exists; use --force to replace it (a backup is kept)" ]
  [ -L "$USER_CFG" ]
}

@test "CF-34 gen --project without a mode flag fails: the project file exists" {
  run --separate-stderr "$SCRIPT" config gen --project
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: $PROJ_CFG exists; use --force to replace it (a backup is kept)" ]
  [ "$(cat "$PROJ_CFG")" = '# test marker' ]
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
  [ "$(cat "$PROJ_CFG")" = '# test marker' ]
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
  [ "$(cat "$PROJ_CFG")" = '# test marker' ]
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
  output_has_line "saved $bak"
  output_has_line "sbxctr.sh: wrote $USER_CFG"
  [ "$(cat "$bak")" = mine ]
  [ "$(cat "$USER_CFG.bak")" = older ]
  expected_gen user | assert_file_is "$USER_CFG"
}

@test "CF-37 gen --force: two runs in the same second keep both backups" {
  stub_date 20260101T000000Z
  mkdir -p "${USER_CFG%/*}"
  echo one >"$USER_CFG"
  run "$SCRIPT" config gen --user --force
  output_has_line "saved $USER_CFG.bak-20260101T000000Z"
  echo two >"$USER_CFG"
  run "$SCRIPT" config gen --user --force
  [ "$status" -eq 0 ]
  output_has_line "saved $USER_CFG.bak-20260101T000000Z-1"
  [ "$(cat "$USER_CFG.bak-20260101T000000Z")" = one ]
  [ "$(cat "$USER_CFG.bak-20260101T000000Z-1")" = two ]
}

@test "CF-37 gen --force without a target writes it and makes no backup" {
  run "$SCRIPT" config gen --user --force
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: wrote $USER_CFG" ]
  [ -z "$(find "${USER_CFG%/*}" -name '*.bak*')" ]
}

@test "CF-37 gen --force removes a dangling symlink without a backup" {
  mkdir -p "${USER_CFG%/*}"
  ln -s "$TMP/nowhere" "$USER_CFG"
  run "$SCRIPT" config gen --user --force
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: wrote $USER_CFG" ]
  [ -f "$USER_CFG" ] && [ ! -L "$USER_CFG" ]
  [ -z "$(find "${USER_CFG%/*}" -name '*.bak*')" ]
}

@test "CF-37 gen --project --force saves the project file and keeps the marker" {
  run "$SCRIPT" config gen --project --force
  [ "$status" -eq 0 ]
  local bak
  bak=$(backup_of "$PROJ_CFG")
  [ "$(cat "$bak")" = '# test marker' ]
  output_has_line "saved $bak"
  output_has_line "sbxctr.sh: wrote $PROJ_CFG"
}

# --- CF-50 to CF-54: config validate (replaces cf check) ---

@test "CF-52 CF-53 validate in a project: user, project, and local files" {
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  printf '%s\n' "sbxctr.sh: $USER_CFG not found; nothing to check" \
    "sbxctr.sh: $PROJ_CFG OK" 'sbxctr.sh: local files OK (0 mounts)' |
    assert_file_is <(printf '%s\n' "$output")
}

@test "CF-52 validate prints OK for an existing clean user file" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\nruntime = "podman"\n' >"$USER_CFG"
  run "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: $USER_CFG OK" ]
}

@test "CF-54 validate --user needs no project and ignores the policy files" {
  cd "$TMP"
  run "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: $USER_CFG not found; nothing to check" ]
  cd "$SBX"
  rm "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [[ "$output" != *local* ]]
}

@test "CF-50 validate outside a project checks the user file only" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [ "$output" = "sbxctr.sh: $USER_CFG not found; nothing to check" ]
  [ -z "$stderr" ]
}

@test "CF-50 validate --project checks the project and its policy files" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\nruntime = podman\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config validate --project
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  printf '%s\n' "sbxctr.sh: $PROJ_CFG OK" 'sbxctr.sh: local files OK (0 mounts)' |
    assert_file_is <(printf '%s\n' "$output")
}

@test "CF-50 validate --project outside a project dies with ER-07" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config validate --project
  [ "$status" -eq 1 ]
  [ "$stderr" = "$(no_project_msg "$TMP")" ]
}

@test "CF-52 validate reports a parser problem once as an error, exit 1" {
  printf '[general]\nruntime = podman\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: $PROJ_CFG:2: value must be quoted" ]
  [[ "$output" != *"$PROJ_CFG OK"* ]]
}

@test "CF-51 validate runs every check: a user file error, then the rest" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\nruntime = podman\ncode_dir = [1]\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"error: $USER_CFG:2: value must be quoted"* ]]
  [[ "$stderr" == *"error: $USER_CFG:3: arrays are not supported yet"* ]]
  [[ "$stderr" != *warning* ]]
  output_has_line "sbxctr.sh: $PROJ_CFG OK"
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}

@test "CF-52 validate flags the removed [project] section" {
  mkdir -p "${USER_CFG%/*}"
  printf '[project]\nruntime = "docker"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config validate --user
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"error: $USER_CFG:1:"* ]]
}

@test "CF-55 validate: a user-only key in the project file is an error, exit 1" {
  printf '[general]\ncode_dir = "/p"\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: $PROJ_CFG:2: 'code_dir' is a user setting; put it in $USER_CFG" ]
  [[ "$output" != *"$PROJ_CFG OK"* ]]
}

@test "CF-55 validate --project reports it once; the same key in the user file is fine" {
  mkdir -p "${USER_CFG%/*}"
  printf '[general]\ncode_dir = "/u"\n' >"$USER_CFG"
  printf '[general]\naliases = "a"\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config validate --project
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: error: $PROJ_CFG:2: 'aliases' is a user setting; put it in $USER_CFG" ]
  run --separate-stderr "$SCRIPT" config validate --user
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "CF-53 a TOML error does not stop the mount validation errors" {
  printf '[general]\nruntime = podman\n' >"$PROJ_CFG"
  write_mounts_file .nope
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"error: $PROJ_CFG:2: value must be quoted"* ]]
  [[ "$output" == *"source missing"*".nope"* ]]
}

@test "CF-53 validate: the seeded templates are OK with 0 mounts and no warning" {
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
  [[ "$output" != *warning* ]]
}

@test "CF-53 validate: counts the enabled mounts" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude >"$MOUNTS_FILE.tmp"
  uncommented "$MOUNTS_FILE.tmp" .copilot >"$MOUNTS_FILE"
  rm "$MOUNTS_FILE.tmp"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (2 mounts)"
}

@test "CF-53 validate: a missing local file exits 1 with the config policy hint" {
  local f
  for f in squid.conf compose.mounts.yaml; do
    seed_local
    rm "$LOCAL/$f"
    run "$SCRIPT" config validate
    [ "$status" -eq 1 ]
    [[ "$output" == *"local/$f missing; create it with './sbxctr.sh config policy'"* ]]
    [[ "$output" != *"local files OK"* ]]
    [ ! -e "$LOCAL/$f" ]
  done
}

@test "CF-53 validate: a project without sandbox/local dies after the TOML checks" {
  rm -r "$LOCAL"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  output_has_line "sbxctr.sh: $PROJ_CFG OK"
  [[ "$output" != *"local files OK"* ]]
}

@test "CF-53 validate: a local file without the version line is outdated" {
  sed -i 1d "$SQUID_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf; see './sbxctr.sh config policy --diff'"* ]]
  [[ "$output" != *"compose.mounts.yaml is older"* ]]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}

@test "CF-53 validate: a local file with a lower version is outdated" {
  sed -i '1s/.*/# sbxctr-template: 0/' "$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/compose.mounts.yaml is older than templates/compose.mounts.yaml; see './sbxctr.sh config policy --diff'"* ]]
  [[ "$output" != *"squid.conf is older"* ]]
}

@test "CF-53 validate: a local file with a higher version is not outdated" {
  sed -i '1s/.*/# sbxctr-template: 99/' "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *"older than"* ]]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}

@test "CF-53 validate: a malformed version line counts as missing" {
  sed -i '1s/.*/# sbxctr-template: 1 extra/' "$SQUID_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf"* ]]
}

@test "CF-02 CF-53 cf check is gone" {
  run --separate-stderr "$SCRIPT" cf check
  usage_err_is "config: unknown command 'check'" config
}

# --- mount entry validation (through config validate) ---

@test "validation: entry with a .. component exits 1" {
  mkdir "$DEMO/mounts/a" "$DEMO/mounts/b"
  write_mounts_file a/../b
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"a/../b"* ]]
  [[ "$output" != *"local files OK"* ]]
}

@test "validation: absolute source or target exits 1" {
  mkdir "$DEMO/mounts/a"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - "../mounts/a:/home/vscode//abs"\n'
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"/abs"* ]]
}

@test "validation: a backslash in a source exits 1" {
  mkdir "$DEMO/mounts/a"
  write_mounts_file 'a\b'
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*'a\b'* ]]
}

@test "validation: missing source exits 1" {
  write_mounts_file .nope
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"source missing"*".nope"* ]]
}

@test "validation: symlink source exits 1" {
  mkdir "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/link"
  write_mounts_file link
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"symlink"* ]]
}

@test "validation: a symlinked parent of a source exits 1" {
  mkdir -p "$TMP/elsewhere/uv"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/.cache"
  write_mounts_file .cache/uv
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*"mounts/.cache"*"symlink"* ]]
}

@test "validation: nested sources exit 1" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  write_mounts_file .cache .cache/uv
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error:"*nested* ]]
}

@test "validation: duplicate source exits 1" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude .claude
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: duplicate source '.claude'"* ]]
}

@test "validation: all errors are reported before exit 1" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .nope1 .claude .claude .nope2
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"source missing: mounts/.nope1"* ]]
  [[ "$output" == *"source missing: mounts/.nope2"* ]]
  [[ "$output" == *"duplicate source '.claude'"* ]]
}

@test "validation: commented entries are ignored" {
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    commented_entry .nope
    commented_entry .nope
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *warning* && "$output" != *error* ]]
  output_has_line "sbxctr.sh: local files OK (0 mounts)"
}

@test "validation: unchecked line warns and exits 0" {
  mkdir "$DEMO/mounts/.claude"
  {
    template_version_line
    printf 'services:\n  agent:\n    environment:\n    volumes:\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" == *"sbxctr.sh: warning: "*"compose.mounts.yaml:4: line not checked: "*"environment:"* ]]
  output_has_line "sbxctr.sh: local files OK (1 mounts)"
}

@test "validation: mode :ro,z and a trailing comment are checked entries" {
  mkdir "$DEMO/mounts/.cache" "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '      - "../mounts/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mounts/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  [[ "$output" != *"not checked"* ]]
  output_has_line "sbxctr.sh: local files OK (2 mounts)"
}

@test "validation: mode :xx exits 1" {
  mkdir "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' "$(template_version_line)" \
    '      - "../mounts/.claude:/home/vscode/.claude:xx"' >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: invalid mode ':xx'"* ]]
}

@test "validation: unquoted entry with a comment keeps its plain target" {
  mkdir "$DEMO/mounts/a" "$DEMO/mounts/b"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - ../mounts/a:/home/vscode/x  # note\n'
    entry b x
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: duplicate target 'x'"* ]]
}

@test "validation: loose line with a duplicate target exits 1" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/other"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - type: bind\n        source: ../mounts/other\n'
    printf '        target: /home/vscode/.claude\n'
    entry .claude
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"line not checked: "*"target: /home/vscode/.claude"* ]]
  [[ "$output" == *"sbxctr.sh: error: duplicate target '.claude'"* ]]
}

@test "validation: loose line with a nested target exits 1" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    printf '      - "../mounts/.cache/uv:/home/vscode/.cache/uv:bad mode"\n'
    entry .cache
  } >"$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 1 ]
  [[ "$output" == *"sbxctr.sh: error: nested targets"* ]]
}

# --- CF-07: TOML warnings of the other verbs ---

@test "CF-07 policy prints a TOML config warning once" {
  printf '[general]\nruntime = podman\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config policy
  [ "$status" -eq 0 ]
  [ "$(grep -c "sbxctr.toml:2: value must be quoted" <<<"$stderr")" -eq 1 ]
  [[ "$stderr" == *"sbxctr.sh: warning: $PROJ_CFG:2: value must be quoted"* ]]
}

# --- CF-61 to CF-63: config policy (replaces cf local) ---

@test "CF-63 policy creates missing local files from the templates" {
  rm "$SQUID_FILE" "$MOUNTS_FILE"
  run "$SCRIPT" config policy
  [ "$status" -eq 0 ]
  output_has_line "created local/squid.conf"
  output_has_line "created local/compose.mounts.yaml"
  cmp "$TEMPLATES/squid.conf" "$SQUID_FILE"
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "CF-63 policy keeps existing files and creates only the missing one" {
  echo '# mine' >>"$SQUID_FILE"
  rm "$MOUNTS_FILE"
  local before
  before=$(checksum "$SQUID_FILE")
  run "$SCRIPT" config policy
  [ "$status" -eq 0 ]
  output_has_line "kept local/squid.conf"
  output_has_line "created local/compose.mounts.yaml"
  [ "$(checksum "$SQUID_FILE")" = "$before" ]
  [ -z "$(find "$LOCAL" -name '*.bak*')" ]
}

@test "CF-63 policy warns about an outdated kept file" {
  sed -i 1d "$SQUID_FILE"
  run "$SCRIPT" config policy
  [ "$status" -eq 0 ]
  output_has_line "kept local/squid.conf"
  [[ "$output" == *"local/squid.conf is older than templates/squid.conf"* ]]
  [[ "$output" != *"compose.mounts.yaml is older"* ]]
}

@test "CF-63 policy --force overwrites and saves the old file with a timestamp" {
  echo '# mine' >>"$SQUID_FILE"
  cp "$SQUID_FILE" "$TMP/old.conf"
  echo older >"$SQUID_FILE.bak"
  run "$SCRIPT" config policy --force
  [ "$status" -eq 0 ]
  local bak
  bak=$(backup_of "$SQUID_FILE")
  output_has_line "saved local/${bak##*/}"
  output_has_line "wrote local/squid.conf"
  cmp "$TMP/old.conf" "$bak"
  [ "$(cat "$SQUID_FILE.bak")" = older ]
  cmp "$TEMPLATES/squid.conf" "$SQUID_FILE"
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "CF-63 policy --force: two runs in the same second keep both backups" {
  stub_date 20260101T000000Z
  echo '# one' >>"$SQUID_FILE"
  run "$SCRIPT" config policy --force
  [ "$status" -eq 0 ]
  output_has_line "saved local/squid.conf.bak-20260101T000000Z"
  echo '# two' >>"$SQUID_FILE"
  run "$SCRIPT" config policy --force
  [ "$status" -eq 0 ]
  output_has_line "saved local/squid.conf.bak-20260101T000000Z-1"
  [ "$(tail -n 1 "$SQUID_FILE.bak-20260101T000000Z")" = '# one' ]
  [ "$(tail -n 1 "$SQUID_FILE.bak-20260101T000000Z-1")" = '# two' ]
  cmp "$TEMPLATES/squid.conf" "$SQUID_FILE"
}

@test "CF-63 CF-08 policy --diff goes local to template and writes nothing" {
  echo 'acl mine dstdomain -n .mine.example' >>"$SQUID_FILE"
  rm "$MOUNTS_FILE"
  local before
  before=$(tree_sum "$LOCAL")
  run "$SCRIPT" config policy --diff
  [ "$status" -eq 0 ]
  output_has_line "--- a/local/squid.conf"
  output_has_line "+++ b/templates/squid.conf"
  output_has_line "-acl mine dstdomain -n .mine.example"
  output_has_line "--- a/local/compose.mounts.yaml"
  output_has_line "+++ b/templates/compose.mounts.yaml"
  output_has_line "+services:"
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "CF-63 policy --diff output applies to local/ with patch -p1" {
  command -v patch >/dev/null || skip "patch missing"
  echo 'acl mine dstdomain -n .mine.example' >>"$SQUID_FILE"
  run "$SCRIPT" config policy --diff
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | patch -p1 -s
  cmp "$TEMPLATES/squid.conf" "$SQUID_FILE"
}

@test "CF-61 policy --force --diff: same as --diff, writes nothing" {
  echo '# mine' >>"$SQUID_FILE"
  local before
  before=$(tree_sum "$LOCAL")
  run "$SCRIPT" config policy --force --diff
  [ "$status" -eq 0 ]
  output_has_line "-# mine"
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "CF-63 ER-01 policy: unknown option exits 2 and writes nothing" {
  rm "$SQUID_FILE"
  run --separate-stderr "$SCRIPT" config policy --bogus
  usage_err_is "config policy: unknown option '--bogus'" config
  [ ! -e "$SQUID_FILE" ]
}

@test "CF-62 policy outside a project dies with ER-07" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" config policy
  [ "$status" -eq 1 ]
  [ "$stderr" = "$(no_project_msg "$TMP")" ]
}

# --- CF-70 to CF-75: config mounts (default --update) ---

@test "CF-73 mounts --force: uncomments a template line and appends new entries in order" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.foo" "$DEMO/mounts/.bar"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  {
    uncommented "$TEMPLATES/compose.mounts.yaml" .claude
    entry .bar
    entry .foo
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-73 mounts --force prints wrote with the mount count" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: wrote local/compose.mounts.yaml (2 mounts)"
}

@test "CF-73 mounts --force: a matching line needs the same source, not a prefix" {
  rm "$MOUNTS_FILE"
  echo '{}' >"$DEMO/mounts/.claude.json"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude.json |
    assert_file_is "$MOUNTS_FILE"
  file_has_line "$MOUNTS_FILE" "$(commented_entry .claude)"
}

@test "CF-73 mounts --force: without candidates writes the template" {
  rm "$MOUNTS_FILE"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "CF-70 mounts without a flag merges like --update" {
  update_fixture
  run "$SCRIPT" config mounts
  [ "$status" -eq 0 ]
  [[ "$output" == *"disabled: .gone"* ]]
  [[ "$output" == *"added: .copilot"* ]]
  {
    template_version_line
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    commented_entry .gone
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts without a flag leaves an up-to-date file as it is" {
  mkdir "$DEMO/mounts/.claude"
  write_mounts_file .claude
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts
  [ "$status" -eq 0 ]
  [[ "$output" != *added:* && "$output" != *disabled:* && "$output" != *enabled:* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-72 mounts without a flag and without the file exits 1" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude"
  run --separate-stderr "$SCRIPT" config mounts
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: local/compose.mounts.yaml missing; create it with './sbxctr.sh config policy'" ]
  [ ! -e "$MOUNTS_FILE" ]
}

@test "CF-72 mounts --update without the file exits 1 with the policy hint" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude"
  run --separate-stderr "$SCRIPT" config mounts --update
  [ "$status" -eq 1 ]
  [ "$stderr" = "sbxctr.sh: local/compose.mounts.yaml missing; create it with './sbxctr.sh config policy'" ]
  [ ! -e "$MOUNTS_FILE" ]
}

@test "CF-73 mounts --force: rewrites the file and saves the old one with a timestamp" {
  mkdir "$DEMO/mounts/.claude"
  printf '# old\nservices:\n  agent:\n    volumes: []\n' >"$MOUNTS_FILE"
  cp "$MOUNTS_FILE" "$TMP/old.yaml"
  stub_date 20260101T000000Z
  touch "$MOUNTS_FILE.bak-20260101T000000Z"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  output_has_line "saved local/compose.mounts.yaml.bak-20260101T000000Z-1"
  [ ! -s "$MOUNTS_FILE.bak-20260101T000000Z" ]
  cmp "$TMP/old.yaml" "$MOUNTS_FILE.bak-20260101T000000Z-1"
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-71 mounts: --update and --force exclude each other, in either order" {
  local before
  before=$(checksum "$MOUNTS_FILE")
  run --separate-stderr "$SCRIPT" config mounts --force --update
  usage_err_is "config mounts: --force and --update exclude each other" config
  run --separate-stderr "$SCRIPT" config mounts --update --force
  usage_err_is "config mounts: --update and --force exclude each other" config
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-75 mounts: unknown option exits 2 with two lines" {
  rm "$MOUNTS_FILE"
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
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude" "$TMP/elsewhere" "$DEMO/mounts/a:b"
  ln -s "$TMP/elsewhere" "$DEMO/mounts/link"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  [[ "$output" == *warning*link* ]]
  [[ "$output" == *warning*a:b* ]]
  uncommented "$TEMPLATES/compose.mounts.yaml" .claude |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-73 mounts --force: a missing mounts/ folder warns and adds nothing" {
  rm "$MOUNTS_FILE"
  rmdir "$DEMO/mounts"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  [[ "$output" == *warning*mounts/* ]]
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

# --- config mounts: nested template examples ---

# Template with the .cache/uv and .config/gh lines enabled
nested_enabled() {
  uncommented "$TEMPLATES/compose.mounts.yaml" .cache/uv >"$TMP/step.yaml"
  uncommented "$TMP/step.yaml" .config/gh
}

@test "CF-73 mounts --force: enables the deeper template lines .config/gh and .cache/uv" {
  rm "$MOUNTS_FILE"
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.cache/uv"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  output_has_line "enabled: .config/gh"
  output_has_line "enabled: .cache/uv"
  [[ "$output" != *added:* ]]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
  file_has_line "$MOUNTS_FILE" '      - "../mounts/.config/gh:/home/vscode/.config/gh:ro"'
  file_lacks "$MOUNTS_FILE" '../mounts/.config:'
  file_lacks "$MOUNTS_FILE" '../mounts/.cache:'
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (2 mounts)"
}

@test "CF-73 mounts --force: a folder without the template's deeper path is skipped" {
  rm "$MOUNTS_FILE"
  mkdir -p "$DEMO/mounts/.cache/pip"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning: skipping .cache: the template lists only deeper paths (.cache/uv)"* ]]
  [[ "$output" != *added:* && "$output" != *enabled:* ]]
  cmp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

@test "CF-73 mounts --force over an existing file: enables the deeper lines" {
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.cache/uv"
  run "$SCRIPT" config mounts --force
  [ "$status" -eq 0 ]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: enables the deeper lines, skips .cache without uv" {
  mkdir -p "$DEMO/mounts/.config/gh" "$DEMO/mounts/.cache"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  output_has_line "enabled: .config/gh"
  [[ "$output" == *"warning: skipping .cache: the template lists only deeper paths (.cache/uv)"* ]]
  [[ "$output" != *added:* ]]
  uncommented "$TEMPLATES/compose.mounts.yaml" .config/gh |
    assert_file_is "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.cache/uv"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  output_has_line "enabled: .cache/uv"
  nested_enabled | assert_file_is "$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" != *enabled:* && "$output" != *added:* ]]
  nested_enabled | assert_file_is "$MOUNTS_FILE"
}

# --- config mounts --update ---

# User file: comments, a manual nested entry, and an entry whose source is gone
update_fixture() {
  mkdir -p "$DEMO/mounts/.claude" "$DEMO/mounts/.cache/uv" "$DEMO/mounts/.copilot"
  {
    template_version_line
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .gone
    entry .cache/uv
    printf '# end\n'
  } >"$MOUNTS_FILE"
}

@test "CF-70 mounts --update: disables a gone source and adds a new one" {
  update_fixture
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"disabled: .gone"* ]]
  [[ "$output" == *"added: .copilot"* ]]
  [[ "$output" != *"added: .cache"* ]]
  {
    template_version_line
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
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  file_has_line "$MOUNTS_FILE" "$(commented_entry .gone)"
  mkdir "$DEMO/mounts/.gone"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"enabled: .gone"* ]]
  [[ "$output" != *"added:"* ]]
  {
    template_version_line
    printf '# my comment\nservices:\n  agent:\n    volumes:\n      # keep me\n'
    entry .claude
    entry .gone
    entry .cache/uv
    entry .copilot
    printf '# end\n'
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: enables template lines and appends after them" {
  mkdir "$DEMO/mounts/.copilot" "$DEMO/mounts/.foo"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"enabled: .copilot"* ]]
  [[ "$output" == *"added: .foo"* ]]
  {
    uncommented "$TEMPLATES/compose.mounts.yaml" .copilot
    entry .foo
  } | assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: keeps an entry with a comment or a mode" {
  mkdir "$DEMO/mounts/.cache" "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '      - "../mounts/.cache:/home/vscode/.cache"  # build caches' \
    '      - "../mounts/.claude:/home/vscode/.claude:ro,z"' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" != *added:* && "$output" != *disabled:* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-70 mounts --update: disables an entry with a mode in place" {
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' \
    "$(template_version_line)" \
    '    - "../mounts/.x:/home/vscode/.x:ro"  # keep' >"$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"disabled: .x"* ]]
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' \
    "$(template_version_line)" \
    '    # - "../mounts/.x:/home/vscode/.x:ro"  # keep' |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: new lines use the indentation of entry lines" {
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.foo"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n' \
    "$(template_version_line)" \
    '        # - "../mounts/.claude:/home/vscode/.claude"' >"$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '        - "../mounts/.claude:/home/vscode/.claude"' \
    '        - "../mounts/.foo:/home/vscode/.foo"' |
    assert_file_is "$MOUNTS_FILE"
}

@test "CF-70 mounts --update: a loose line covers its source and its parent" {
  mkdir -p "$DEMO/mounts/.claude" "$DEMO/mounts/.cache/uv"
  printf '%s\nservices:\n  agent:\n    volumes:\n%s\n%s\n' \
    "$(template_version_line)" \
    '      - "../mounts/.cache/uv:/home/vscode/.cache/uv:bad mode"' \
    '      - {type: bind, source: ../mounts/.claude, target: /home/vscode/.claude}' \
    >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"line not checked"* ]]
  [[ "$output" != *added:* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-70 mounts --update: fills an empty volumes: [] list" {
  mkdir "$DEMO/mounts/.claude"
  printf '%s\nservices:\n  agent:\n    volumes: []\n' "$(template_version_line)" \
    >"$MOUNTS_FILE"
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 0 ]
  [[ "$output" == *"added: .claude"* ]]
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    entry .claude
  } | assert_file_is "$MOUNTS_FILE"
  run "$SCRIPT" config validate
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: local files OK (1 mounts)"
}

@test "CF-70 mounts --update: file without volumes: list exits 1" {
  mkdir "$DEMO/mounts/.claude"
  printf 'services:\n  agent:\n' >"$MOUNTS_FILE"
  local before
  before=$(checksum "$MOUNTS_FILE")
  run "$SCRIPT" config mounts --update
  [ "$status" -eq 1 ]
  [[ "$output" == *"volumes:"* ]]
  [ "$(checksum "$MOUNTS_FILE")" = "$before" ]
}

@test "CF-70 mounts --update: validates the result and exits 1 on errors" {
  mkdir -p "$DEMO/mounts/.cache/uv"
  write_mounts_file .cache .cache/uv
  run "$SCRIPT" config mounts --update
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
  output_has_line "--- a/local/compose.mounts.yaml"
  output_has_line "+++ b/local/compose.mounts.yaml"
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
  mkdir "$DEMO/mounts/.claude" "$DEMO/mounts/.copilot"
  write_mounts_file .claude
  local before
  before=$(tree_sum "$LOCAL")
  run "$SCRIPT" config mounts --force --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .copilot)"
  output_has_line "+# Modes: ro, rw, z, Z (comma-separated); sources may hold credentials"
  [ "$(tree_sum "$LOCAL")" = "$before" ]
}

@test "CF-74 mounts --force --diff: does not create a missing file" {
  rm "$MOUNTS_FILE"
  mkdir "$DEMO/mounts/.claude"
  run "$SCRIPT" config mounts --force --diff
  [ "$status" -eq 0 ]
  output_has_line "+$(entry .claude)"
  [ ! -e "$MOUNTS_FILE" ]
}

@test "CF-72 CF-74 mounts --diff without the file exits 1 (default is --update)" {
  rm "$MOUNTS_FILE"
  run "$SCRIPT" config mounts --diff
  [ "$status" -eq 1 ]
  [[ "$output" == *"local/compose.mounts.yaml missing; create it with './sbxctr.sh config policy'"* ]]
  [ ! -e "$MOUNTS_FILE" ]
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

# Local policy files that differ from the templates: squid.conf has an extra
# line, compose.mounts.yaml is missing
diff_fixture() {
  echo 'acl mine dstdomain -n .mine.example' >>"$SQUID_FILE"
  rm "$MOUNTS_FILE"
}

# Stub diff that prints a header and exits 2, as a failing diff would
stub_failing_diff() {
  printf '#!/usr/bin/env bash\nprintf -- "--- x\\n+++ y\\n"\nexit 2\n' >"$TMP/stubs/diff"
  chmod +x "$TMP/stubs/diff"
}

@test "CF-08 policy --diff of a missing local file diffs /dev/null under the local label" {
  rm "$SQUID_FILE"
  run "$SCRIPT" config policy --diff
  [ "$status" -eq 0 ]
  output_has_line "--- a/local/squid.conf"
  output_has_line "+++ b/templates/squid.conf"
  grep -Eq '^@@ -0,0 \+1,[0-9]+ @@' <<<"$output"
  [[ "$output" != *$'\n-'[!-]* ]]
}

@test "CF-08 gen and mounts keep their diff labels" {
  run "$SCRIPT" config gen --user --diff
  output_has_line "--- $USER_CFG"
  output_has_line "+++ $USER_CFG (template)"
  update_fixture
  run "$SCRIPT" config mounts --diff
  output_has_line "--- a/local/compose.mounts.yaml"
  output_has_line "+++ b/local/compose.mounts.yaml"
  output_has_line "-$(entry .gone)"
  output_has_line "+$(commented_entry .gone)"
}

@test "CF-09 policy --diff on a terminal without NO_COLOR is colored" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  diff_fixture
  run_tty_clean "'$SCRIPT' config policy --diff"
  [ "$status" -eq 0 ]
  output_has_line $'\e[1m--- a/local/squid.conf\e[0m'
  output_has_line $'\e[1m+++ b/templates/squid.conf\e[0m'
  output_has_line $'\e[31m-acl mine dstdomain -n .mine.example\e[0m'
  output_has_line $'\e[1m--- a/local/compose.mounts.yaml\e[0m'
  output_has_line $'\e[1m+++ b/templates/compose.mounts.yaml\e[0m'
  output_has_line $'\e[32m+services:\e[0m'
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
  printf '%s\n' "$(cat "$TEMPLATES/squid.conf")" '-- x' >"$SQUID_FILE"
  printf '%s' "$(cat "$TEMPLATES/compose.mounts.yaml")" >"$MOUNTS_FILE"
  run_tty_clean "'$SCRIPT' config policy --diff"
  [ "$status" -eq 0 ]
  output_has_line $'\e[31m--- x\e[0m'
  output_has_line $'\e[1m--- a/local/squid.conf\e[0m'
  grep -Fq '\ No newline at end of file' <<<"$output"
  output_has_line '\ No newline at end of file'
  ! grep -q $'^ .*\e' <<<"$output"
}

@test "CF-09 no color when NO_COLOR is set, also empty, even on a terminal" {
  command -v script >/dev/null || skip "script missing"
  diff_fixture
  NO_COLOR=1 run_tty_clean "'$SCRIPT' config policy --diff"
  [ "$status" -eq 0 ]
  output_has_line "-acl mine dstdomain -n .mine.example"
  [[ "$output" != *$'\e'* ]]
  NO_COLOR= run_tty_clean "'$SCRIPT' config policy --diff"
  output_has_line "-acl mine dstdomain -n .mine.example"
  [[ "$output" != *$'\e'* ]]
}

@test "CF-09 no color when the output is captured, pipe or harness" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  diff_fixture
  run "$SCRIPT" config policy --diff
  [ "$status" -eq 0 ]
  [[ "$output" != *$'\e'* ]]
  run_tty_clean "'$SCRIPT' config policy --diff | cat"
  output_has_line "-acl mine dstdomain -n .mine.example"
  [[ "$output" != *$'\e'* ]]
  run_tty_clean "x=\$('$SCRIPT' config policy --diff); printf '%s\n' \"\$x\""
  [[ "$output" != *$'\e'* ]]
}

@test "CF-09 the color filter does not hide a diff status above 1" {
  command -v script >/dev/null || skip "script missing"
  unset NO_COLOR
  diff_fixture
  stub_failing_diff
  run "$SCRIPT" config policy --diff
  [ "$status" -ne 0 ]
  run_tty_clean "'$SCRIPT' config policy --diff"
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
  grep -Eq '^broker_revoke_grace +600 +default$' <<<"$output"
  local keys
  keys=$(awk '/^broker_(max_runtime|revoke_grace|refresh) / { print $1 }' <<<"$output" | tr '\n' ' ')
  [ "$keys" = "broker_refresh broker_max_runtime broker_revoke_grace " ]
}

@test "revoke grace: show reads user and project files and env, project before user" {
  mkdir -p "${USER_CFG%/*}"
  printf '[container.broker]\nbroker_revoke_grace = "120"\n' >"$USER_CFG"
  run --separate-stderr "$SCRIPT" config show
  [ "$status" -eq 0 ]
  grep -Eq '^broker_revoke_grace +120 +user$' <<<"$output"
  printf '[general]\nbroker_revoke_grace = "180"\n' >"$PROJ_CFG"
  run --separate-stderr "$SCRIPT" config show
  grep -Eq '^broker_revoke_grace +180 +project$' <<<"$output"
  SBXCTR_BROKER_REVOKE_GRACE=240 run --separate-stderr "$SCRIPT" config show
  grep -Eq '^broker_revoke_grace +240 +env$' <<<"$output"
}

@test "revoke grace: [general], [container], and [container.broker] are accepted" {
  local sec
  mkdir -p "${USER_CFG%/*}"
  for sec in general container container.broker; do
    printf '[%s]\nbroker_revoke_grace = "300"\n' "$sec" >"$USER_CFG"
    run --separate-stderr "$SCRIPT" config show
    [ "$status" -eq 0 ]
    [ -z "$stderr" ] || { echo "[$sec]: $stderr" >&2; return 1; }
    grep -Eq '^broker_revoke_grace +300 +user$' <<<"$output" || {
      echo "[$sec]: $output" >&2
      return 1
    }
  done
}

@test "revoke grace: [container.agent] and [container.proxy] warn and are skipped" {
  local sec
  mkdir -p "${USER_CFG%/*}"
  for sec in container.agent container.proxy; do
    printf '[%s]\nbroker_revoke_grace = "300"\n' "$sec" >"$USER_CFG"
    run "$SCRIPT" config show
    [ "$status" -eq 0 ]
    [[ $output == *"key 'broker_revoke_grace' is not allowed in [$sec]"* ]] || {
      echo "[$sec]: $output" >&2
      return 1
    }
    grep -Eq '^broker_revoke_grace +600 +default$' <<<"$output"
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
  [ "${lines[3]}" = "  sections:  general, container, container.broker" ]
  [ "${lines[4]}" = "  default:   600" ]
  [[ ${lines[5]} == "  "*seconds* ]]
  [ "${#lines[@]}" -eq 6 ]
  [ "$(grep -n '^broker_revoke_grace$' <<<"$output" | cut -d: -f1)" -gt "$(grep -n '^broker_max_runtime$' <<<"$output" | cut -d: -f1)" ]
}

@test "revoke grace: gen lists the key commented out in its three sections only" {
  local scope tpl sec
  for scope in --user --project; do
    run "$SCRIPT" config gen "$scope" --dry-run
    [ "$status" -eq 0 ]
    tpl=$output
    for sec in general container container.broker; do
      [[ $(section_lines "$tpl" "$sec") == *$'\n# broker_revoke_grace = "600"'* ]] || {
        echo "$scope [$sec]: no commented broker_revoke_grace" >&2
        return 1
      }
    done
    for sec in container.agent container.proxy; do
      [[ $(section_lines "$tpl" "$sec") != *broker_revoke_grace* ]] || {
        echo "$scope [$sec]: broker_revoke_grace must not be there" >&2
        return 1
      }
    done
    [ "$(grep -c '^# broker_revoke_grace = "600"$' <<<"$tpl")" -eq 3 ]
    ! grep -q '^broker_revoke_grace' <<<"$tpl"
  done
}
