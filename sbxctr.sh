#!/usr/bin/env bash
# sbxctr.sh – sandbox control: set up a project folder (init), fetch its base
# snapshot (update), shadow base files (shadow, diff), run the sandbox with
# rootless Podman (pm), manage config files (config), and print completion
# Messages and generated code contain literal $(...) and backticks on purpose
# shellcheck disable=SC2016

# Refuse to be sourced: `. sbxctr.sh` would leak options and `exit` into the
# calling shell; plain POSIX syntax keeps this block parseable by bash and zsh.
# The errors before the start have the form of ER-01 and HN-01, but no color,
# and they ignore the key hints, as no setting is read yet
# shellcheck disable=SC2317
if [ -n "${ZSH_VERSION-}" ]; then
  printf '%s\n' 'sbxctr.sh: error: run this file as a command with bash; do not source it' \
    'hint: load zsh completion with: eval "$(sbxctr completion zsh)"' >&2
  return 2 2>/dev/null || exit 2
elif (return 0 2>/dev/null); then
  printf '%s\n' 'sbxctr.sh: error: run this file as a command with bash; do not source it' \
    'hint: load bash completion with: eval "$(sbxctr completion bash)"' >&2
  return 2
fi
# Namerefs and other features of later bash versions need 4.3; macOS ships 3.2.
# This check runs before any later syntax is parsed (MAC-01)
readonly BASH_MIN=4.3
if ((BASH_VERSINFO[0] < ${BASH_MIN%.*} ||
  (BASH_VERSINFO[0] == ${BASH_MIN%.*} && BASH_VERSINFO[1] < ${BASH_MIN#*.}))); then
  printf '%s\n' "sbxctr.sh: error: bash $BASH_MIN or later is needed; this is bash $BASH_VERSION" \
    'hint: install a newer bash; on macOS: brew install bash' >&2
  exit 2
fi
set -euo pipefail
shopt -s extglob

readonly VERSION=9-dev
readonly PROG=${0##*/}
# How a user runs this script in hints; a project holds no copy (V7-20)
readonly RUN=$PROG

# Both variables change getopt parsing (operand order, exit codes of -T)
unset POSIXLY_CORRECT GETOPT_COMPATIBLE
# util-linux getopt parses every command line; BSD getopt exits 0 on -T
getopt_rc=0
getopt -T >/dev/null 2>&1 || getopt_rc=$?
if [ "$getopt_rc" -ne 4 ]; then
  printf '%s\n' "$PROG: error: util-linux getopt not found: 'getopt -T' must exit 4" \
    'hint: install util-linux getopt:' \
    '  # Linux: the package util-linux' \
    '  # macOS, then put "$(brew --prefix gnu-getopt)/bin" first on PATH:' \
    '  brew install gnu-getopt' >&2
  exit 1
fi
unset getopt_rc

readonly DEFAULT_BASE_REPO=bugrasan/sandbox-container
# The project name (WS-07): the characters of a Compose project name
readonly NAME_RE='^[a-z0-9][a-z0-9_-]{0,30}$'
readonly NAME_HINT="use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31"
# The local mounts file that 'config mounts' writes (SH-07)
readonly MOUNTS_YAML=sbx-local/compose.mounts.yaml
readonly ENTRY_RE='^[[:space:]]*-[[:space:]]+"?\.\./mnt-home/([^":]+):/home/vscode/([^":]+)(:[a-zA-Z,]+)?"?[[:space:]]*(#.*)?$'
readonly COMMENTED_RE='^([[:space:]]*)#[[:space:]]*(-[[:space:]]+.*)$'
readonly MODE_RE='^(ro|rw|z|Z)(,(ro|rw|z|Z))*$'
readonly LOOSE_SRC_RE="\.\./mnt-home/([^\"':,[:space:]]+)"
readonly LOOSE_TGT_RE="/home/vscode/([^\"':,[:space:]]+)"
readonly IGNORED_RE='^[[:space:]]*((#.*)?|(services|agent|volumes):[[:space:]]*(\[\])?[[:space:]]*(#.*)?)$'
readonly VOLUMES_RE='^([[:space:]]*)volumes:[[:space:]]*(\[\])?[[:space:]]*(#.*)?$'

CANDIDATES=() ENTRY_SRC=() ENTRY_TGT=() ENTRY_MODE=() LOOSE_TGT=()
PROBLEMS=() RESULT=()
MOUNT_ADD_ALL=0 MOUNT_REMOVE_ALL=0
declare -A MOUNT_SELECTION=()
INIT_FAILED=0

# --- console form, width, and color (OUT-04, OUT-11 to OUT-14, AD-82) ---

# Form (plain or tty) and width W of stdout [1] and stderr [2]. console_mode
# sets them once, in the script's own shell, as $(...) would hide a terminal
CON_FORM=() CON_W=()
# 1 after con_cut cut a cell, 2 after cut_hint told the user (OUT-13)
CON_CUT=0
# Results of con_cut and con_wrap
CUT='' WRAP=''

# OUT-04, OUT-11: sets CON_FORM and CON_W from the option --console, else
# SBXCTR_CONSOLE. An invalid option is a usage error, an invalid env value
# warns; both print after the forms are set, as printing needs them
console_mode() {
  local v=${SBXCTR_CONSOLE:-auto} bad=0 fd size
  ! opt_set --console || v=${OPTS[--console]}
  if [[ $v != @(auto|tty|plain) ]]; then bad=1 v=auto; fi
  for fd in 1 2; do
    CON_FORM[fd]=$v CON_W[fd]=120
    if [ "$v" = auto ]; then
      if [ -t "$fd" ] && [ "${TERM-}" != dumb ]; then CON_FORM[fd]='tty'
      else CON_FORM[fd]='plain'; fi
    fi
    if [ "${CON_FORM[fd]}" = plain ] || [ ! -t "$fd" ]; then continue; fi
    # stty asks its stdin; the size is "<rows> <columns>", 0 when unknown
    { size=$(stty size 2>/dev/null) || size=''; } <&"$fd"
    size=${size##* }
    [[ $size =~ ^[1-9][0-9]*$ ]] || continue
    CON_W[fd]=$((size < 80 ? 80 : size > 120 ? 120 : size))
  done
  ((bad)) || return 0
  ! opt_set --console || uerr "--console '${OPTS[--console]}' is invalid" 'use auto, tty, or plain'
  warn "SBXCTR_CONSOLE is '$SBXCTR_CONSOLE'; using auto" \
    'set SBXCTR_CONSOLE to auto, tty, or plain'
}

# Succeeds when stream $1 (1 or 2) has the tty form; an early usage error
# comes before parse_opts has set the forms
con_tty() {
  ((${#CON_FORM[@]})) || console_mode
  [ "${CON_FORM[$1]}" = tty ]
}

# OUT-04: succeeds when stream $1 (1 or 2) gets color
con_color() { con_tty "$1" && [ -t "$1" ] && [ -z "${NO_COLOR+set}" ]; }

# Prints line $3 on stream $1, in color $2 (SGR code) if the stream gets color
con_put() {
  local s=$3
  if con_color "$1"; then s=$'\e['$2'm'$s$'\e[0m'; fi
  printf '%s\n' "$s" >&"$1"
}

# OUT-14: prints message $1 on stderr, wrapped in the tty form, in color $2
# if given; the codes go around the wrapped text, so no length counts them
con_err() {
  # con_tty can warn, and so set WRAP, on its first call
  if con_tty 2; then con_wrap "$1" "${CON_W[2]}" 2; else WRAP=$1; fi
  if [ -n "${2-}" ]; then con_put 2 "$2" "$WRAP"; else printf '%s\n' "$WRAP" >&2; fi
}

# OUT-12: sets CUT to table cell $1; in the tty form cut to $2 columns: a path
# at its start, as its end tells paths apart, other text at its end
con_cut() {
  CUT=$1
  { con_tty 1 && ((${#1} > $2)); } || return 0
  ((CON_CUT)) || CON_CUT=1
  if [[ $1 == [/~]* || ( $1 == */* && $1 != *[[:blank:]]* ) ]]; then
    CUT=...${1:${#1}-$2+3}
  else
    CUT=${1:0:$2-3}...
  fi
}

# OUT-13: prints the one hint about cut cells, below the table; commands
# call it after their last table line and before every exit after a table
cut_hint() {
  { ((CON_CUT == 1)) && hints_on; } || return 0
  CON_CUT=2
  con_put 1 36 "hint: use '--console plain' to see the full content"
}

# OUT-14: sets WRAP to text $1 with its first line wrapped at blanks to $2
# columns; new lines start with $3 spaces. Text in single quotes stays in one
# line, also when it is longer; only with $4 = break (the details of a table,
# which must not be wider than the table) it breaks then
con_wrap() {
  local rest=${1%%$'\n'*} tail pad w p unit='' line='' out='' open=0 more=1 first=1
  # a quote opens after a blank, '(', or the line start, and closes before a
  # blank, punctuation, or the line end; others are apostrophes
  local opens="(^|\\()'(.*)\$" closes="'([],.;:!?) ]|\$)"
  local -a parts
  WRAP=$1
  ((${#rest} > $2)) || return 0
  tail=${1#"$rest"}
  printf -v pad '%*s' "$3" ''
  while ((more)); do
    w=${rest%% *}
    if [ "$w" = "$rest" ]; then more=0 rest=''; else rest=${rest#* }; fi
    if ((open)); then
      [[ ! $w =~ $closes ]] || open=0
    # an unclosed quote is plain text
    elif [[ $w =~ $opens && ! ${BASH_REMATCH[2]} =~ $closes && $rest =~ $closes ]]; then
      open=1
    fi
    unit+=$w
    if ((open)); then unit+=' '; continue; fi
    parts=("$unit") unit=''
    if [ "${4-}" = break ] && ((${#parts[0]} > $2)); then read -ra parts <<<"${parts[0]}"; fi
    for p in "${parts[@]}"; do
      if ((first)); then line=$p first=0
      elif ((${#line} + 1 + ${#p} <= $2)); then line+=" $p"
      else out+=$line$'\n' line=$pad$p
      fi
    done
  done
  WRAP=$out$line$tail
}

# --- help and option parsing ---

# Words and topic that uerr prints; parse_opts and the group dispatchers set them
CMD_NAME='' SEE=''

# Prints the error $* in the one form of all error lines (O106), red by the
# rule of OUT-04; the program name tells it apart from the output of podman,
# Compose, and Git
err_line() { con_err "$PROG: error: $*" 31; }

# ER-01: prints usage error $1 and its hint, no usage text, then exits 2. The
# hint is $2, else the help topic; $1 is never split at a step as in die, as
# it often quotes what the user typed
uerr() {
  # the switch is read first, so its warning comes before the error line
  hints_on || true
  err_line "${CMD_NAME:+$CMD_NAME: }$1"
  print_hint "${2:-see '$PROG help${SEE:+ $SEE}'}"
  exit 2
}

short_help() {
  cat <<HELP
Usage: $PROG <command> [options]

Project:
  init           create a project folder (--here: use the current folder)
  update         update the base snapshot and the image lock, after a question
  shadow         copy a base file to sbx-local/ to edit it (--ack: accept)
  diff           3-way diff of a shadow, its ancestor, and the base file
  exec           run a command in a container (default: bash in agent)
  keep           copy files of a container to a new folder in sbx-keep/
  doctor         check the tools and settings on this host

Sandbox (see '$PROG help pm'):
  pm             sandbox commands with podman (alias podman)
  dk             sandbox commands with docker (alias docker; not implemented)
  build          build the local images
  up             start the sandbox (--build: build first)
  ps             list the containers
  stop           stop the containers
  start          start stopped containers
  down           remove the containers and their volumes
  proxy-restart  check squid.conf and restart the proxy
  broker-restart restart the GitHub token broker (needs [broker] enabled)
  broker-check   check the broker and gh in the agent (needs [broker] enabled)
  test           run the acceptance tests

Config (see '$PROG help config'):
  config         show, generate, and validate config and policy files

Other:
  completion     print or install shell completion for bash or zsh
  install        install sbxctr.sh, the sbxctr link, aliases, and completion
  help           show this text, or help for a group or command

Options:
  -h, --help     show this help
  -v, --version  show the version

Groups: config (alias cf), pm (alias podman)
Exit codes: 0 ok, 1 error, 2 usage
Run '$PROG help <group>' for the commands of a group.
HELP
}

pm_help() {
  cat <<HELP
Usage: $PROG pm <command> [options]            alias: podman

Run the sandbox with rootless Podman and docker-compose.
Each command also works at top level: $PROG up, $PROG ps, ...
The top-level form follows the runtime key (podman or docker).

Commands:
  build          build the local images
  up             start the sandbox
  ps             list the containers
  stop           stop the containers
  start          start stopped containers
  down           remove the containers and their volumes
  proxy-restart  check squid.conf and restart the proxy
  broker-restart restart the GitHub token broker (needs [broker] enabled)
  broker-check   check the broker and gh in the agent (needs [broker] enabled)
  test           run the acceptance tests

Options:
  --build        up: build the images first
  --unsafe       up: start despite failed invariant checks
  --max-runtime  up, start, broker-restart: broker run time (e.g. 2h)
  --revoke-grace up, start, broker-restart: old-token grace, seconds
  --now          down: stop fast, per-container timeout (default 3 s)
  -h, --help     show this help

Exit codes: 0 ok, 1 error, 2 usage
HELP
}

config_help() {
  cat <<HELP
Usage: $PROG config <command> [options]        alias: cf

Manage the TOML config files and the local files of the project.

Files:
  user     $(user_config_path)
  project  <project>/sbxctr.toml (also marks the project root)

Precedence: option > env SBXCTR_<KEY> > project file > user file > default

Commands:
  show      show effective values and where each one comes from
  path      print the config file paths
  gen       write a commented config template
  keys      list every key with sections, default, and explanation
  validate  check the config, base, shadows, mounts, and broker settings
  mounts    choose entries for sbx-local/compose.mounts.yaml

Options:
  --user       use the user file (show, path, gen, validate)
  --project    use the project file (show, path, gen, validate)
  --dry-run    gen: print the template to stdout; write nothing
  --diff       gen, mounts: print a diff; write nothing
  --force      gen, mounts: overwrite; keep a backup
  --update     mounts: merge the file; ask before adding candidates (default)
  --add-all    mounts: add every mnt-home/ entry without prompts
  --remove-all mounts: remove all mount entries; keep source files
  -h, --help   show this help

Read commands (show, path, validate) default to both scopes.
The write command gen needs --user or --project.
Exit codes: 0 ok, 1 error, 2 usage
Run '$PROG config <command> -h' for the options of one command.
HELP
}

# Sets CI_USAGE, CI_DESC, and CI_OPTS ("<spec>|<description>" per option) of
# command $1, in canonical words: init, config show, pm up, or up. The option
# specs are also the source of the getopt options (see parse_opts)
cmd_info() {
  local force='overwrite an existing target; keep a backup'
  local user='--user|use the user file' project='--project|use the project file'
  local diff='--diff|print a diff; write nothing'
  local rt='--max-runtime <dur>|broker run time, this run only (e.g. 2h)'
  local grace='--revoke-grace <sec>|seconds to keep the old token, this run only'
  # OUT-04: every command except help, dk, exec, and diff
  local con='--console <form>|output form: auto, tty, or plain'
  CI_OPTS=()
  case $1 in
    init)
      CI_USAGE='init [--here|--dir <p>] [--name <n>] [--repo <url>] [options]'
      CI_DESC='Create a project folder with the base snapshot and the repo.'
      CI_OPTS=('--here|use the current folder as the project folder'
        '--name <name>|project name; new folder: <code-dir>/<name>'
        '--dir <path>|new project folder; name: --name, else its basename'
        '--repo <url>|repo to clone into mnt-workspaces/<repo>'
        '--code-dir <path>|folder that holds projects; excludes --dir'
        '--base-repo <repo>|base repo: <owner>/<name>, Git URL, or path'
        "--base-ref <ref>|base branch, tag, or commit (default v$VERSION)"
        '--no-relative-worktrees|skip git worktree.useRelativePaths'
        '--interactive|ask for missing values and confirm the inputs' "$con") ;;
    update)
      CI_USAGE='update [--base] [--images] [--dry-run] [--yes]'
      CI_DESC='Show new versions of the base snapshot and the images, then ask and apply.'
      CI_OPTS=('--base|only the base snapshot sbx-base/; needs no registry'
        '--images|only sbx-local/IMAGES.lock, for the installed base'
        '--dry-run|update: change nothing; gen: print to stdout'
        '-y, --yes|apply the changes without the question' "$con") ;;
    shadow)
      CI_USAGE='shadow [--ack] <file>'
      CI_DESC='Copy a base file to sbx-local/ to edit it, or accept a changed base.'
      CI_OPTS=('--ack|accept the current base file as the new ancestor' "$con") ;;
    diff)
      CI_USAGE='diff <file>'
      CI_DESC='Show a 3-way merge of the shadow, its ancestor, and the base file.' ;;
    exec)
      CI_USAGE='exec [--service agent|proxy|broker] [--] [<command>...]'
      CI_DESC='Run a command in a running container of this project (default: bash).'
      CI_OPTS=('--service <name>|service: agent (default), proxy, or broker'
        '--|end of options; the rest is the command') ;;
    keep)
      CI_USAGE='keep [--service agent|proxy|broker] [--force] <path>...'
      CI_DESC='Copy files and folders of a container to a new folder in sbx-keep/.
A path is absolute, or relative to the home folder of the agent.
A copy can hold credentials.'
      CI_OPTS=('--service <name>|service: agent (default), proxy, or broker'
        '--force|allow folders that also hold files of the image' "$con") ;;
    completion)
      CI_USAGE='completion bash|zsh [--aliases <list>] [--write [--force]]'
      CI_DESC='Print the shell completion script, or install it with --write.'
      CI_OPTS=('--aliases <list>|extra command names, comma-separated (key aliases)'
        '--write|install into the user completion folder'
        '--force|allow tagged builds and replace existing targets' "$con") ;;
    install)
      CI_USAGE='install [--install-dir <dir>] [--aliases <list>] [options]'
      CI_DESC='Install sbxctr.sh, the sbxctr and alias links, and shell completion.'
      CI_OPTS=('--install-dir <dir>|target folder (default: install_dir key)'
        '--aliases <list>|extra command names, comma-separated (key aliases)'
        '--completion <list>|shells for completion, comma-separated: bash, zsh'
        '--no-completion|install no shell completion'
        '--force|allow tagged builds and replace existing targets' "$con") ;;
    help)
      CI_USAGE='help [<group> | <command>]'
      CI_DESC='Show the short help, or help for a group or command.' ;;
    doctor)
      CI_USAGE=doctor
      CI_DESC='Check the tools and settings on this host; starts nothing.
Exit 1 if a required check fails.'
      CI_OPTS=("$con") ;;
    dk)
      CI_USAGE=dk
      CI_DESC='Docker runtime; not implemented yet.' ;;
    'config show')
      CI_USAGE='config show [--user|--project]'
      CI_DESC='Show effective values and where each one comes from.'
      CI_OPTS=("$user" "$project" "$con") ;;
    'config path')
      CI_USAGE='config path [--user|--project]'
      CI_DESC='Print the config file paths.'
      CI_OPTS=("$user" "$project" "$con") ;;
    'config gen')
      CI_USAGE='config gen --user|--project [--dry-run|--diff|--force]'
      CI_DESC='Write a commented config template.'
      CI_OPTS=("$user" "$project"
        '--dry-run|update: change nothing; gen: print to stdout' "$diff"
        "--force|$force" "$con") ;;
    'config keys')
      CI_USAGE='config keys'
      CI_DESC='List every key with sections, default, and explanation.'
      CI_OPTS=("$con") ;;
    'config validate')
      CI_USAGE='config validate [--user|--project]'
      CI_DESC='Check the config files; in a project also base, shadows, and mounts.'
      CI_OPTS=("$user" "$project" "$con") ;;
    'config mounts')
      CI_USAGE='config mounts [options]'
      CI_DESC='Choose mnt-home/ entries for sbx-local/compose.mounts.yaml.'
      CI_OPTS=('--update|merge; ask before adding candidates (default)'
        '--add-all|add all candidates without prompts'
        '--remove-all|remove mounts; keep mnt-home/ files'
        "--force|$force" "$diff" "$con") ;;
    build | 'pm build')
      CI_USAGE="$1 [--pull]"
      CI_DESC='Build the local images.'
      CI_OPTS=('--pull|pull newer base images' "$con") ;;
    up | 'pm up')
      CI_USAGE="$1 [--build] [--unsafe] [options]"
      CI_DESC='Start the sandbox.'
      CI_OPTS=('--build|build the images first'
        '--unsafe|start despite failed invariant checks' "$rt" "$grace" "$con") ;;
    ps | 'pm ps') CI_USAGE=$1 CI_DESC='List the containers.' CI_OPTS=("$con") ;;
    stop | 'pm stop') CI_USAGE=$1 CI_DESC='Stop the containers.' CI_OPTS=("$con") ;;
    start | 'pm start')
      CI_USAGE="$1 [--max-runtime <dur>] [--revoke-grace <sec>]"
      CI_DESC='Start stopped containers.'
      CI_OPTS=("$rt" "$grace" "$con") ;;
    down | 'pm down')
      CI_USAGE="$1 [--now]"
      CI_DESC='Remove the containers and their volumes.'
      CI_OPTS=('--now|stop fast; per-container timeout, default 3 s' "$con") ;;
    proxy-restart | 'pm proxy-restart')
      CI_USAGE=$1 CI_DESC='Check squid.conf with squid and restart the proxy.'
      CI_OPTS=("$con") ;;
    broker-restart | 'pm broker-restart')
      CI_USAGE="$1 [--max-runtime <dur>] [--revoke-grace <sec>]"
      CI_DESC='Restart the token broker and load the GitHub App key (needs [broker] enabled).'
      CI_OPTS=("$rt" "$grace" "$con") ;;
    broker-check | 'pm broker-check')
      CI_USAGE=$1
      CI_DESC='Check the broker, the token, and gh in the agent (needs [broker] enabled).
Report only; exit 1 if a check fails.'
      CI_OPTS=("$con") ;;
    test | 'pm test') CI_USAGE=$1 CI_DESC='Run the acceptance tests.' CI_OPTS=("$con") ;;
    *) die "internal error: no help for '$1'" ;;
  esac
}

print_cmd_help() {
  local o
  cmd_info "$1"
  printf 'Usage: %s %s\n\n%s\n\nOptions:\n' "$PROG" "$CI_USAGE" "$CI_DESC"
  for o in ${CI_OPTS[@]+"${CI_OPTS[@]}"}; do
    printf '%-28s%s\n' "  ${o%%|*}" "${o#*|}"
  done
  printf '%-28s%s\n' '  -h, --help' 'show this help'
  printf '\nExit codes: 0 ok, 1 error, 2 usage\n'
}

# Value options whose empty value counts as missing (OP-07)
readonly NONEMPTY_OPTS=' --code-dir --install-dir '

# Results of parse_opts: option -> value (1 for flags), the options in
# command-line order, and the operands
declare -A OPTS=()
GIVEN=() ARGS=()

# Parses the arguments $3... of command $1 (canonical words; $2 is the topic
# of the 'see' line) with getopt, using the option specs of cmd_info; a spec
# "-y, --yes" also takes the short form, which counts as the long one. Sets
# OPTS, GIVEN, and ARGS. -h or --help before '--' prints the help and exits 0
# before anything else is checked
parse_opts() {
  local display=$1 tok name val i o longs='' parsed expect=0 stop=0 optstr=''
  local -A takes=() seen=() long=()
  local -a args
  CMD_NAME=$display SEE=$2
  shift 2
  args=("$@")
  [ "$display" != exec ] || stop=1
  cmd_info "$display"
  # hidden option (UP-09): parsed, but absent from help and completion
  [ "$display" != update ] || CI_OPTS+=('--rebuild|hidden')
  for o in ${CI_OPTS[@]+"${CI_OPTS[@]}"}; do
    [ "${o%%|*}" != -- ] || continue
    if [[ $o == -[a-z],\ * ]]; then
      name=${o#*, }
      long[${o:0:2}]=${name%%[ |]*} o=$name
    fi
    name=${o%%[ |]*}
    if [[ ${o%%|*} == *' <'* ]]; then takes[$name]=1; else takes[$name]=0; fi
    longs+=${longs:+,}${name#--}
    [ "${takes[$name]}" = 0 ] || longs+=:
  done
  for tok in ${args[@]+"${args[@]}"}; do
    case $tok in
      -h | --help) print_cmd_help "$display"; exit 0 ;;
    esac
    if ((expect)); then expect=0; continue; fi
    case $tok in
      --) break ;;
      --*=*) ;;
      --*) if [ "${takes[$tok]-}" = 1 ]; then expect=1; fi ;;
      -?*) ;;
      *) if ((stop)); then break; fi ;;
    esac
  done
  for ((i = 0; i < ${#args[@]}; i++)); do
    tok=${args[i]}
    if [[ $tok == -[a-z] && -n ${long[$tok]-} ]]; then
      tok=${long[$tok]} args[i]=$tok
    fi
    case $tok in
      --) break ;;
      --*)
        name=${tok%%=*}
        [ -n "${takes[$name]+x}" ] || uerr "unknown option '$name'"
        [ -z "${seen[$name]+x}" ] || uerr "$name given twice"
        seen[$name]=1
        if [ "${takes[$name]}" = 1 ]; then
          if [[ $tok == *=* ]]; then val=${tok#*=}
          elif ((i + 1 < ${#args[@]})); then i=$((i + 1)); val=${args[i]}
          else uerr "$name needs a value"
          fi
          if [[ -z $val && $NONEMPTY_OPTS == *" $name "* ]]; then uerr "$name needs a value"; fi
        elif [[ $tok == *=* ]]; then
          uerr "$name takes no value"
        fi ;;
      -?*) uerr "unknown option '$tok'" ;;
      *) if ((stop)); then break; fi ;;
    esac
  done
  # A leading + stops at the first operand (exec)
  ((!stop)) || optstr=+
  parsed=$(getopt -o "$optstr" -l "$longs" -n "$PROG $display" \
    -- ${args[@]+"${args[@]}"}) || uerr "cannot parse the arguments"
  eval "set -- $parsed"
  OPTS=() GIVEN=() ARGS=()
  while (($#)); do
    [ "$1" != -- ] || { shift; break; }
    GIVEN+=("$1")
    if [ "${takes[$1]}" = 1 ]; then OPTS[$1]=$2; shift 2; else OPTS[$1]=1; shift; fi
  done
  ARGS=("$@")
  case $display in
    exec | keep | completion | help | shadow | diff) ;;
    *) [ ${#ARGS[@]} -eq 0 ] || uerr "unexpected argument '${ARGS[0]}'" ;;
  esac
  case $display in
    up | start | broker-restart | 'pm up' | 'pm start' | 'pm broker-restart') check_run_opts ;;
  esac
  # OUT-04: an invalid --console is a usage error before any change; help
  # never needs the form, and completion takes the option only with --write
  case $display in
    help | completion) ;;
    *) console_mode ;;
  esac
}

opt_set() { [ -n "${OPTS[$1]+x}" ]; }

# Checks the values of --max-runtime and --revoke-grace as the CLI sees them;
# the range of the grace needs broker_refresh and is checked with the settings
check_run_opts() {
  local v
  if opt_set --max-runtime; then
    v=${OPTS[--max-runtime]}
    [[ $v == 0 || ( $v =~ ^[0-9]+[smhd]$ && ! $v =~ ^0+[smhd]$ ) ]] ||
      uerr "--max-runtime '$v' is invalid" \
        'use a nonzero whole number with s, m, h, or d (e.g. 2h), or 0 for no limit'
  fi
  if opt_set --revoke-grace; then
    v=${OPTS[--revoke-grace]}
    [[ $v =~ ^[0-9]+$ ]] || uerr "--revoke-grace '$v' is invalid" 'use whole seconds (e.g. 600)'
  fi
}

# Fails when two given options exclude each other; each argument is a pair
# "<a> <b>". The first clash in command-line order is named (OP-11)
excl() {
  local i j p a b
  for ((j = 1; j < ${#GIVEN[@]}; j++)); do
    for ((i = 0; i < j; i++)); do
      for p; do
        read -r a b <<<"$p"
        if [[ ${GIVEN[i]} == "$a" && ${GIVEN[j]} == "$b" ||
          ${GIVEN[i]} == "$b" && ${GIVEN[j]} == "$a" ]]; then
          uerr "${GIVEN[i]} and ${GIVEN[j]} exclude each other"
        fi
      done
    done
  done
}

group_cmds() {
  case $1 in
    config) echo 'show path gen keys validate mounts' ;;
    pm) echo 'build up ps stop start down proxy-restart broker-restart broker-check test' ;;
  esac
}

help_main() {
  local a b g
  parse_opts help '' "$@"
  [ ${#ARGS[@]} -le 2 ] || uerr "unexpected argument '${ARGS[2]}'"
  a=${ARGS[0]-} b=${ARGS[1]-}
  if [ ${#ARGS[@]} -eq 0 ]; then short_help; return; fi
  case $a in
    config | cf | pm | podman)
      case $a in cf) g=config ;; podman) g=pm ;; *) g=$a ;; esac
      if [ -z "$b" ]; then
        "${g}_help"
      elif [[ " $(group_cmds "$g") " == *" $b "* ]]; then
        print_cmd_help "$g $b"
      else
        uerr "unknown topic '$b'"
      fi ;;
    init | update | shadow | diff | exec | keep | completion | install | doctor | help | dk | docker | \
      build | up | ps | stop | start | down | proxy-restart | broker-restart | broker-check | test)
      [ -z "$b" ] || uerr "unknown topic '$b'"
      print_cmd_help "${a/docker/dk}" ;;
    *) uerr "unknown topic '$a'" ;;
  esac
}

# --- errors and hints (HN, AD-68) ---

# HN-04: the hint of an error without a specific next step
default_hint() {
  echo "run '$RUN config validate' to check the project, or '$RUN help${SEE:+ $SEE}' for the command"
}

# HN-02: the hint switch, on or off; empty until hints_on first reads it.
# ERR_MSG and ERR_HINT are the parts of a message that split_message sets
HINTS='' ERR_MSG='' ERR_HINT=''

# Succeeds unless hints are off (HN-02): env SBXCTR_HINTS, then [user] hints
# of the user file, read quietly when CONF lacks it (not every command
# loads the user file). Quietly matters: a warning would ask for its hint,
# and so call this function again without end. An invalid value warns once
hints_on() {
  local v=${SBXCTR_HINTS:-} f='' fix=SBXCTR_HINTS
  # without a home folder there is no user file to read or to name
  [ -z "${XDG_CONFIG_HOME:-${HOME-}}" ] || f=$(user_config_path)
  # a path with ~ in the file must not end a usage error without HOME
  local HOME=${HOME-}
  local -A ucf=()
  if [ -z "$HINTS" ]; then
    [ -n "$v" ] || v=${CONF[user.hints]:-}
    if [ -z "$v" ] && [ -n "$f" ]; then
      WARN_MODE=quiet parse_config_file "$f" ucf user 2>/dev/null || true
      v=${ucf[user.hints]:-}
    fi
    case ${v:-on} in
      on | off) HINTS=${v:-on} ;;
      *) HINTS=on
        [ -z "$f" ] || fix="hints in [user] of $f, or $fix,"
        # also while other warnings are held, as this one comes first
        WARN_MODE=now check_warn settings "hints '$v' is invalid; using on" \
          "set $fix to on or off" ;;
    esac
  fi
  [ "$HINTS" = on ]
}

# Prints hint $1 (HN-01: "hint: " and its first line; later lines come
# indented) on stderr, cyan by the rule of con_color (HN-06); nothing for an
# empty hint or with hints off
print_hint() {
  { [ -n "$1" ] && hints_on; } || return 0
  con_err "hint: $1" 36
}

# HN-03: splits message $1 at its last '; run', '; use', or '; see' into
# ERR_MSG (what failed) and ERR_HINT (the step); the last, as a value the
# user gave comes before the step. No such step leaves ERR_MSG whole
split_message() {
  ERR_MSG=${1%; @(run|use|see)[ :]*} ERR_HINT=''
  [ "$ERR_MSG" = "$1" ] || ERR_HINT=${1:${#ERR_MSG}+2}
}

# O99: the fix of a required tool that is missing
readonly TOOL_FIX="install it; '$RUN doctor' lists the required tools"

# Prints problem $1 with its fix $2, if any, as one list entry: \x1f, which
# no message holds, separates them until split_fix
join_fix() { printf '%s\n' "$1${2:+$'\x1f'$2}"; }

# Splits the entry $1 of join_fix into ERR_MSG and ERR_HINT; an entry
# without a fix is split at its step, as split_message does
split_fix() {
  if [[ $1 == *$'\x1f'* ]]; then ERR_MSG=${1%$'\x1f'*} ERR_HINT=${1##*$'\x1f'}
  else split_message "$1"
  fi
}

# HN-07: prints the entries $2... (join_fix) as lines of kind $1 (error or
# warning) on stderr, each with its hint; entries in a row with the same
# hint print it once, below the last. An error without a step gets the
# default hint (HN-04)
print_messages() {
  local kind=$1 color=31 hint='' e ERR_MSG ERR_HINT
  shift
  (($#)) || return 0
  [ "$kind" != warning ] || color='38;5;208'
  # both can warn on their first call, so they come before the first line
  con_tty 2 || true
  hints_on || true
  # OUT-03: a message never lands in an open tty working line
  st_close
  for e; do
    split_fix "$e"
    [ -n "$ERR_HINT" ] || [ "$kind" = warning ] || ERR_HINT=$(default_hint)
    [ "$hint" = "$ERR_HINT" ] || print_hint "$hint"
    hint=$ERR_HINT
    con_err "$PROG: $kind: $ERR_MSG" "$color"
  done
  print_hint "$hint"
}

# Prints error $1 and its hint, then exits 1 (HN-01): the hint is $2 (then
# $1 stays whole), else the step split off $1 (HN-03), else the default
# hint. With DIE_WHOLE set (a caller that captures the message) it prints
# $1 as one line, with $2 joined as join_fix does
DIE_WHOLE=''
die() {
  if [ -n "$DIE_WHOLE" ]; then
    echo "$PROG: $(join_fix "$1" "${2-}")" >&2
    exit 1
  fi
  st_abort
  ERR_MSG=$1 ERR_HINT=''
  [ -n "${2-}" ] || split_message "$1"
  # the switch is read first, so its warning comes before the error line
  hints_on || true
  err_line "$ERR_MSG"
  print_hint "${2:-${ERR_HINT:-$(default_hint)}}"
  exit 1
}

# HN-07: how warn prints: now, hold (collect in WARNS until warn_flush, so
# that a hint shared by warnings in a row comes once), or quiet (nothing)
WARN_MODE=now WARNS=()

# Prints warning $1 with its hint $2 (HN-01: what to do in this case)
warn() {
  case $WARN_MODE in
    quiet) ;;
    hold) WARNS+=("$1"$'\x1f'"$2") ;;
    *) print_messages warning "$1"$'\x1f'"$2" ;;
  esac
}

# Both leave quiet as it is
warn_hold() { [ "$WARN_MODE" = quiet ] || WARN_MODE=hold; }
warn_flush() {
  [ "$WARN_MODE" != quiet ] || return 0
  WARN_MODE=now
  print_messages warning ${WARNS[@]+"${WARNS[@]}"}
  WARNS=()
}

# --- status lines (OUT-01 to OUT-05 of docs/spec-cli.md, AD-77) ---

# Widths of the object and status columns of the tty form (OUT-01); they only
# grow: st_cols declares the objects and words a command knows up front
ST_OW=0 ST_SW=0
# Width that the details of the lines known so far need, set by st_need
ST_DETS=0
# Hold mode buffers tty lines until st_flush, so a command whose objects are
# known only at its end still lines up its columns; plain lines never wait
ST_HOLD=0 ST_BUF=()
# The DRY-RUN MODE prefix (OUT-10, CM-05); an open tty working line (OUT-03),
# and whether it has a cut cell, which counts only when the line stays;
# ST_MUTE=1 drops status lines (a --diff run changes nothing)
ST_DRY='' ST_WORK=0 ST_WORK_CUT=0 ST_MUTE=0
# The details with indented later lines, that st_det sets, and the line and
# the details column of st_row
ST_DET='' ST_ROW='' ST_COL=0
# OUT-08: the hint of the last printed line, until st_hint prints it
ST_HINT=''

# Widens the tty columns for objects $@; the words after '--' are status words
st_cols() {
  local a words=0
  for a; do
    if [ "$a" = -- ]; then words=1; continue; fi
    if ((words)); then
      ((${#a} <= ST_SW)) || ST_SW=${#a}
    else
      a=$ST_DRY$a
      ((${#a} <= ST_OW)) || ST_OW=${#a}
    fi
  done
}

# OUT-12: reserves width for details $1 and hint $2: that of their longest
# line, at most 40 columns, less the dry-run prefix, which else would leave
# so little for the object that file names look the same
st_need() {
  local l max=$((40 - ${#ST_DRY}))
  local -a ls
  mapfile -t ls <<<"$1${2:+$'\n'hint: $2}"
  for l in "${ls[@]}"; do
    ((${#l} <= ST_DETS)) || ST_DETS=$((${#l} < max ? ${#l} : max))
  done
}

# OUT-01, OUT-12: sets ST_ROW to the tty line of kind $1 (ok, skip, warn,
# err) with glyph $2, object $3 (with its prefix), word $4, and details $5,
# at most W columns wide: the object leaves the width of st_need for details;
# the details of warn and err wrap, as they say what is wrong, others are
# cut. Sets ST_COL to the details column, also for a line without details
st_row() {
  local g=$2 ow col max l out=''
  local -a ls
  st_need "$5"
  ((${#3} <= ST_OW)) || ST_OW=${#3}
  ((${#4} <= ST_SW)) || ST_SW=${#4}
  # a line is ' <glyph> ', the object, 2 blanks, the word, 2 blanks, details
  ow=$((CON_W[1] - ST_SW - (ST_DETS ? ST_DETS + 7 : 5)))
  ((ow < ST_OW)) || ow=$ST_OW
  con_cut "${3#"$ST_DRY"}" $((ow - ${#ST_DRY}))
  CUT=$ST_DRY$CUT
  printf -v ST_ROW ' %s %s%*s  %s' "$g" "$CUT" $((ow - ${#CUT})) '' "$4"
  col=$((ow + ST_SW + 7)) ST_COL=$col
  [ -n "$5" ] || return 0
  max=$((CON_W[1] - ow - ST_SW - 7))
  mapfile -t ls <<<"$5"
  for l in "${ls[@]}"; do
    case $1 in
      warn | err) con_wrap "$l" "$max" 0 break; out+=$'\n'$WRAP ;;
      *) con_cut "$l" "$max"; out+=$'\n'$CUT ;;
    esac
  done
  st_det "${out#$'\n'}" "$col"
  printf -v ST_ROW '%s%*s  %s' "$ST_ROW" $((ST_SW - ${#4})) '' "$ST_DET"
}

# Prints the tty status line of kind $1 (ok, skip, warn, err), object $2
# (with its prefix), word $3, and details $4; it erases an open working line.
# A hint $5 will need the details column, so the line leaves room for it
st_tty() {
  local g c
  case $1 in
    ok) g=✔ c=32 ;;
    warn) g=! c=33 ;;
    err) g=✘ c=31 ;;
    *) g=- c='' ;;
  esac
  st_need '' "$5"
  if [ -n "$c" ] && con_color 1; then g=$'\e['$c'm'$g$'\e[0m'; fi
  st_row "$1" "$g" "$2" "$3" "$4"
  if ((ST_WORK)); then ST_ROW=$'\r\e[2K'$ST_ROW ST_WORK=0; fi
  printf '%s\n' "$ST_ROW"
}

# OUT-01: one status line of kind $1 (ok, skip, warn, err) for object $2 with
# status word $3, optional details $4, and, for warn and err, hint $5
# (OUT-08); buffered in tty hold mode
st_line() {
  local o=$ST_DRY$2
  ((!ST_MUTE)) || return 0
  if ((ST_HOLD)) && con_tty 1; then
    ST_BUF+=("$1"$'\x1f'"$o"$'\x1f'"$3"$'\x1f'"${4-}"$'\x1f'"${5-}")
    return
  fi
  st_print "$1" "$o" "$3" "${4-}" "${5-}"
  # in hold mode the next line may have the same hint (HN-07)
  ((ST_HOLD)) || st_hint
}

# Prints a status line, arguments as st_tty, and keeps its hint for st_hint;
# another hint of the line before comes first (HN-07)
st_print() {
  [ "$5" = "$ST_HINT" ] || st_hint
  if con_tty 1; then st_tty "$@"
  else
    # later lines of the details start under the details, as in the tty form
    st_det "$4" $((${#2} + ${#3} + 2))
    printf '%s %s%s\n' "$2" "$3" "${4:+ $ST_DET}"
  fi
  ST_HINT=$5
}

# OUT-08: prints the kept hint, if any, on stdout: in the tty form wrapped in
# the details column, else as it is. Quoted commands stay whole; when one is
# wider than the details column, the hint starts further left, as the
# terminal would break the command at its edge
st_hint() {
  local h=$ST_HINT pad l col=$ST_COL
  local -a ls
  ST_HINT=''
  { [ -n "$h" ] && hints_on; } || return 0
  h="hint: $h"
  if con_tty 1; then
    con_wrap "$h" $((CON_W[1] - col)) 0
    mapfile -t ls <<<"$WRAP"
    for l in "${ls[@]}"; do
      ((${#l} <= CON_W[1] - col)) || col=$((CON_W[1] - ${#l}))
    done
    # 3 is the column of the object; only a command wider than W is too wide
    ((col >= 3)) || col=3
    st_det "$WRAP" "$col"
    printf -v pad '%*s' "$col" ''
    h=$pad$ST_DET
  fi
  con_put 1 36 "$h"
}

# OUT-01: sets ST_DET to details $1 with each line after the first indented
# by $2 spaces, so that a multi-line detail goes on under the details column
st_det() {
  local pad
  printf -v pad '%*s' "$2" ''
  ST_DET=${1//$'\n'/$'\n'$pad}
}

# A line of other text among status lines (a title), in order in hold mode
st_text() {
  if con_tty 1 && ((ST_HOLD)); then
    ST_BUF+=(text$'\x1f'"$1")
  else
    st_hint
    printf '%s\n' "$1"
  fi
}

# Starts hold mode: more lines follow until st_flush or st_end
st_hold() { ST_HOLD=1; }

# Splits held entry $1 into k, o, w, d, and h of the caller at its \x1f marks;
# parameter expansion, unlike read, keeps the newlines of the details
st_split() {
  local e=$1
  k=${e%%$'\x1f'*}
  e=${e#*$'\x1f'}
  o=${e%%$'\x1f'*}
  e=${e#*$'\x1f'}
  w=${e%%$'\x1f'*}
  e=${e#*$'\x1f'}
  d=${e%%$'\x1f'*}
  h=${e#*$'\x1f'}
}

# Ends hold mode: prints the held lines with the widths of all of them, and
# the hint of the last line
st_flush() {
  local e k o w d h
  ST_HOLD=0
  for e in ${ST_BUF[@]+"${ST_BUF[@]}"}; do
    st_split "$e"
    [ "$k" != text ] || continue
    st_cols "${o#"$ST_DRY"}" -- "$w"
    st_need "$d" "$h"
  done
  for e in ${ST_BUF[@]+"${ST_BUF[@]}"}; do
    st_split "$e"
    if [ "$k" = text ]; then st_hint; printf '%s\n' "$o"
    else st_print "$k" "$o" "$w" "$d" "$h"
    fi
  done
  ST_BUF=()
  st_hint
}

# OUT-03: the working line of a slow step, object $1, -ing word $2, details
# $3; plain prints a line, tty leaves it open for the status line to erase
# TODO: a later --verbose or --debug could show the elapsed time (O77)
st_work() {
  local o=$ST_DRY$1 cut=$CON_CUT
  st_hint
  if ! con_tty 1; then
    printf '%s %s%s\n' "$o" "$2" "${3:+ $3}"
    return
  fi
  # held lines come first, then hold mode goes on
  ((${#ST_BUF[@]} == 0)) || { st_flush; ST_HOLD=1; }
  st_cols "$1" -- "$2"
  CON_CUT=0
  st_row work … "$o" "$2" "${3-}"
  printf '%s' "$ST_ROW"
  ST_WORK=1 ST_WORK_CUT=$CON_CUT CON_CUT=$cut
}

# OUT-03: ends an open tty working line before any other output, in the
# script's own shell (a subshell's stdout may be captured), with a newline,
# so it stays as a line of its own as in the plain form
st_close() {
  ((ST_WORK)) && [ "$BASHPID" = "$$" ] || return 0
  printf '\n'
  ST_WORK=0
  ((CON_CUT)) || CON_CUT=$ST_WORK_CUT
}

# Ends the status lines of a command: the held ones, then the hint of OUT-13
st_end() { st_flush; cut_hint; }

# Before an error exit in the script's own shell: prints the held warnings
# and ends an open working line and the status lines, so that they come
# before the error
st_abort() {
  [ "$BASHPID" = "$$" ] || return 0
  [ "$WARN_MODE" != hold ] || warn_flush
  st_close
  st_end
}

# OUT-05: label lines "<Label>: <value>" for the pairs $1 $2 ...; the values
# start one space after the colon of the longest label
st_labels() {
  local i w=0
  local -a a=("$@")
  for ((i = 0; i < ${#a[@]}; i += 2)); do ((${#a[i]} <= w)) || w=${#a[i]}; done
  for ((i = 0; i < ${#a[@]}; i += 2)); do
    printf '%s:%*s%s\n' "${a[i]}" $((w - ${#a[i]} + 1)) '' "${a[i + 1]}"
  done
}

# Sets PROJECT_DIR to the first folder at or above $PWD that holds a file sbxctr.toml
find_root_quiet() {
  local dir
  dir=$(pwd -P)
  until [ -f "$dir/sbxctr.toml" ]; do
    [ "$dir" != / ] || return 1
    dir=$(dirname "$dir")
  done
  PROJECT_DIR=$dir
}

# Like find_root_quiet, but dies: for commands that need a project
find_root() {
  find_root_quiet ||
    die "no project root found: no sbxctr.toml in $(pwd -P) or above; run '$RUN init --here' in the project folder, or create a project with 'init'"
}

PCONF_LOADED=0
# Finds the project root and loads its sbxctr.toml settings once
load_project_config() {
  find_root
  ((!PCONF_LOADED)) || return 0
  PCONF_LOADED=1
  parse_config_file "$PROJECT_DIR/sbxctr.toml" PCONF
}

# WS-07: sets NAME from [project] name of the loaded project file, its only
# source (no env name, no folder name). A missing or invalid name fails with
# the problem in NAME_ERR and the hint in NAME_FIX
read_name() {
  NAME=${PCONF[project.name]-} NAME_ERR='' NAME_FIX=''
  if [ -z "$NAME" ]; then
    NAME_ERR="[project] name is not set in $PROJECT_DIR/sbxctr.toml"
    NAME_FIX=$(suggest_name "${PROJECT_DIR##*/}")
    NAME_FIX="add name = \"${NAME_FIX:-<name>}\" under [project]"
  elif [[ ! $NAME =~ $NAME_RE ]]; then
    NAME_ERR="[project] name '$NAME' is invalid"
    NAME_FIX=$(suggest_name "$NAME")
    NAME_FIX="$NAME_HINT; set name = \"${NAME_FIX:-<name>}\" under [project]"
  fi
  [ -z "$NAME_ERR" ]
}

# Like read_name, but dies: for commands that need the name
project_name() {
  read_name || die "$NAME_ERR" "$NAME_FIX"
}

# RV-15: prints a valid project name made from $1 (a folder name or the last
# part of a repo URL); prints nothing when no character is left
suggest_name() {
  local n=${1,,}
  n=${n//[^a-z0-9_-]/-}
  n=${n//+(-)/-}
  n=${n##+([^a-z0-9])}
  n=${n:0:31}
  echo "${n%-}"
}

# Sets the folder variables of the layout (LY-01) and runs from the root
# (CM-01); needs no sbx-base/, so update can fetch a missing one, and no
# valid name (WS-07)
project_paths() {
  load_project_config
  BASE_DIR=$PROJECT_DIR/sbx-base
  LOCAL_DIR=$PROJECT_DIR/sbx-local
  MOUNTS_DIR=$PROJECT_DIR/mnt-home
  WS_DIR=$PROJECT_DIR/mnt-workspaces
  cd "$PROJECT_DIR"
}

# Every project command needs the project name (WS-07) and the base snapshot
# (CM-02); with $1 = lax, an invalid name and a MANIFEST it cannot read are
# left to the caller (config validate)
load_context() {
  project_paths
  [ "${1-}" = lax ] || project_name
  [ -d "$BASE_DIR" ] || die "$BASE_DIR missing; run '$RUN update --base'"
  [ -f "$BASE_DIR/MANIFEST" ] || die "$BASE_DIR/MANIFEST missing; run '$RUN update --base'"
  [ "${1-}" = lax ] || load_manifest
}

# CM-11: a copied project folder has the same project name, so its commands
# would hit the containers of the original. Each container remembers the folder
# it was started from: if that is another folder that still exists, stop. If
# that folder is gone, the project was moved, and the containers are its own.
check_container_folder() {
  local dirs dir
  command -v podman >/dev/null || die "podman not found"
  # macOS: a stopped Podman machine gets its own message, not a failed lookup
  [ "$OS" != Darwin ] || machine_socket
  dirs=$(podman ps -a --filter "label=com.docker.compose.project=$NAME" \
    --format '{{.Label "com.docker.compose.project.working_dir"}}') ||
    die "cannot list the containers of '$NAME'"
  while IFS= read -r dir; do
    # the label holds <project folder>/sbx-base or <project folder>/sbx-local
    dir=${dir%/*}
    [[ ! -d $dir || $dir -ef $PROJECT_DIR ]] ||
      die "the name '$NAME' is in use by $dir" \
        "set another [project] name in $PROJECT_DIR/sbxctr.toml"
  done <<<"$dirs"
}

# --- base snapshot (MF, SY) and shadows (SH) ---

# Names that are never base files and never shadows (LY-04)
readonly RESERVED_NAMES=' MANIFEST SHADOWS IMAGES.lock .ancestor images '
readonly SHA_RE='^[0-9a-f]{64}$'

# Prints the lowercase hex sha256 of file $1
sha256_of() {
  local s
  s=$(sha256sum <"$1") || die "cannot hash $1"
  echo "${s%% *}"
}

# Succeeds when $1 may name a base file: one plain name, not reserved
plain_name() {
  [[ -n $1 && $1 != . && $1 != .. && $1 != */* && $1 != *[$'\t\n']* ]] &&
    [[ $RESERVED_NAMES != *" $1 "* ]]
}

# Succeeds when $1 is a file path below images/ (MF-01, LY-02): hashed in
# MANIFEST, but never a base file, so never shadowed or resolved
image_path() {
  local c
  local -a parts
  [[ $1 == images/?* && $1 != *[$'\t\n']* && $1 != */ ]] || return 1
  IFS=/ read -ra parts <<<"${1#images/}"
  for c in "${parts[@]}"; do
    [[ -n $c && $c != . && $c != .. ]] || return 1
  done
}

# Reads the MANIFEST file $1 (MF-01, MF-02); $2 names it in messages. Sets
# M_FORMAT, M_VERSION, M_SOURCE, M_REF, M_COMMIT, M_FILES (name -> sha256),
# and M_NAMES (sorted); on a problem sets M_ERR and its fix M_FIX (O99) and
# fails. The format is checked first, since a newer format may change
# everything else; its message names its own step
read_manifest() {
  local file=$1 label=$2 line rec a b err='' r
  local -A seen=()
  M_FORMAT='' M_VERSION='' M_SOURCE='' M_REF='' M_COMMIT='' M_ERR=''
  M_FILES=() M_NAMES=() M_FIX="run '$RUN update --base'"
  while IFS= read -r line || [ -n "$line" ]; do
    [[ -z $line || $line == '#'* ]] && continue
    IFS=$'\t' read -r rec a b <<<"$line"
    case $rec in
      file)
        if [[ ! $a =~ $SHA_RE ]] || ! { plain_name "$b" || image_path "$b"; }; then
          err=${err:-"$label has an invalid file record: $line"}
        elif [ -n "${M_FILES[$b]+x}" ]; then
          err=${err:-"$label lists the file $b twice"}
        else
          M_FILES[$b]=$a
        fi ;;
      format | version | source | ref | commit)
        [ -z "${seen[$rec]+x}" ] || err=${err:-"$label lists $rec twice"}
        seen[$rec]=1
        printf -v "M_${rec^^}" '%s' "$a" ;;
    esac
  done <"$file"
  [ -n "$M_FORMAT" ] || { M_ERR="$label has no format record"; return 1; }
  [[ $M_FORMAT =~ ^[0-9]+$ ]] || { M_ERR="$label has an invalid format '$M_FORMAT'"; return 1; }
  if [ "${M_FORMAT##+(0)}" != 1 ]; then
    M_ERR="$label has format $M_FORMAT; this sbxctr.sh supports 1"
    M_FIX='install a newer sbxctr.sh'
    return 1
  fi
  [ -z "$err" ] || { M_ERR=$err; return 1; }
  for r in version commit source; do
    [ -n "${seen[$r]+x}" ] || { M_ERR="$label has no $r record"; return 1; }
  done
  if ((${#M_FILES[@]})); then
    mapfile -t M_NAMES < <(printf '%s\n' "${!M_FILES[@]}" | LC_ALL=C sort)
  fi
}
declare -A M_FILES=()
M_NAMES=()

# Reads sbx-base/MANIFEST or dies (CM-02, MF-02)
load_manifest() {
  read_manifest "$BASE_DIR/MANIFEST" sbx-base/MANIFEST || die "$M_ERR" "$M_FIX"
}

# MF-06: prints how the base version of the read MANIFEST differs from
# VERSION, with the step to take as its fix (join_fix); nothing when they
# match or have no order
# (only a release tag of the default repo has the numbers of sbxctr, and a
# tagged build such as 8-my_tag is no number)
base_version_text() {
  local v fix="run '$RUN update --base'"
  [[ $VERSION =~ ^[0-9]+$ ]] || return 0
  [ "$M_SOURCE" = "$(base_url "$DEFAULT_BASE_REPO")" ] || return 0
  [[ $M_VERSION =~ ^v[0-9]+$ ]] || return 0
  v=$((10#${M_VERSION#v}))
  if ((v > VERSION)); then
    join_fix "$M_VERSION is newer than sbxctr $VERSION" 'install a newer sbxctr'
  elif ((v < VERSION)); then
    # update fetches base_ref, so another ref would keep the old version
    [ "$(setting base_ref "v$VERSION")" = "v$VERSION" ] ||
      fix="set base_ref = \"v$VERSION\" or remove it, then $fix"
    join_fix "$M_VERSION is older than sbxctr $VERSION" "$fix"
  fi
}

# MF-06: up warns about another base version and goes on
warn_base_version() {
  local t
  t=$(base_version_text)
  [ -n "$t" ] || return 0
  split_fix "$t"
  warn "sbx-base/ $ERR_MSG" "$ERR_HINT"
}

# Sets BASE_FILES to the base files in sbx-base/: the regular files
# directly in it, without MANIFEST, sorted
list_base_files() {
  BASE_FILES=()
  [ -d "$BASE_DIR" ] || return 0
  mapfile -t BASE_FILES < <(find "$BASE_DIR" -mindepth 1 -maxdepth 1 -type f \
    ! -name MANIFEST -printf '%f\n' | LC_ALL=C sort)
}

# Sets IMAGE_FILES to the files below sbx-base/images/ as "images/<path>",
# sorted; MANIFEST records them, but they are never base files (LY-02), so
# only the MANIFEST check of config validate lists them (CM-09 step 1)
list_image_files() {
  IMAGE_FILES=()
  [ -d "$BASE_DIR/images" ] || return 0
  mapfile -t IMAGE_FILES < <(find "$BASE_DIR/images" -type f -printf 'images/%P\n' |
    LC_ALL=C sort)
}

# Sets EFF to the absolute path of the effective file for base file name $1
# (RS-01) and EFF_REL to it relative to the root; dies when neither exists
resolve() {
  if [ -f "$LOCAL_DIR/$1" ]; then EFF_REL=sbx-local/$1
  elif [ -f "$BASE_DIR/$1" ]; then EFF_REL=sbx-base/$1
  else die "$1 missing in sbx-base/ and sbx-local/; run '$RUN update --base'"
  fi
  EFF=$PROJECT_DIR/$EFF_REL
}

# Reads sbx-local/SHADOWS (SH-01) into SH_NAMES (sorted) and SH_REC
# (name -> source, commit, and ancestor sha256, tab-separated); lines that
# are not records go to SH_BAD as "<n>: <line>"
read_shadows() {
  local f=$LOCAL_DIR/SHADOWS line n=0 name src commit hash rest
  SH_NAMES=() SH_REC=() SH_BAD=()
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    [[ -z $line || $line == '#'* ]] && continue
    IFS=$'\t' read -r name src commit hash rest <<<"$line"
    if [[ -z $rest && $hash =~ $SHA_RE && -n $commit && -n $src ]] && plain_name "$name"; then
      SH_REC[$name]=$src$'\t'$commit$'\t'$hash
    else
      SH_BAD+=("$n: $line")
    fi
  done <"$f"
  if ((${#SH_REC[@]})); then
    mapfile -t SH_NAMES < <(printf '%s\n' "${!SH_REC[@]}" | LC_ALL=C sort)
  fi
}
declare -A SH_REC=()
SH_NAMES=() SH_BAD=()

# Writes SH_REC to sbx-local/SHADOWS, sorted by name, through a temp file
write_shadows() {
  local f=$LOCAL_DIR/SHADOWS n
  mkdir -p "$LOCAL_DIR"
  {
    echo '# sbxctr shadows'
    for n in "${!SH_REC[@]}"; do printf '%s\t%s\n' "$n" "${SH_REC[$n]}"; done |
      LC_ALL=C sort
  } >"$f.new"
  mv -f "$f.new" "$f"
  read_shadows
}

# Prints the ancestor sha256 of the record of shadow $1
shadow_hash() {
  echo "${SH_REC[$1]##*$'\t'}"
}

# Succeeds when shadow $1 is stale (SH-04): its ancestor differs from the
# base file $2 (default sbx-base/<f>), or that file does not exist
is_stale() {
  local base=${2:-$BASE_DIR/$1}
  [ -f "$base" ] || return 0
  [ "$(sha256_of "$base")" != "$(shadow_hash "$1")" ]
}

# Prints the shadows whose local file exists (SH-05: the others are ignored)
live_shadows() {
  local n
  for n in ${SH_NAMES[@]+"${SH_NAMES[@]}"}; do
    [ ! -f "$LOCAL_DIR/$n" ] || echo "$n"
  done
}

# Prints the base files that sbx-local/ overrides without a record (SH-06)
untracked_overrides() {
  local f
  list_base_files
  for f in ${BASE_FILES[@]+"${BASE_FILES[@]}"}; do
    [ -f "$LOCAL_DIR/$f" ] && [ -z "${SH_REC[$f]+x}" ] && echo "$f"
  done
  return 0
}

# SH-06: the problem of an untracked override $1 with its fix (join_fix)
untracked_text() {
  join_fix "sbx-local/$1 overrides the base without a SHADOWS record" \
    "remove it, or move it away, run '$RUN shadow $1', and copy your changes back"
}

# The record of a new or acknowledged shadow $1: source and commit from
# MANIFEST (a -dirty version marks the commit), the sha256 of the ancestor
shadow_record() {
  local commit=$M_COMMIT
  [[ $M_VERSION != *-dirty ]] || commit+=-dirty
  SH_REC[$1]=$M_SOURCE$'\t'$commit$'\t'$(sha256_of "$LOCAL_DIR/.ancestor/$1")
  write_shadows
}

# Copies the base file $1 to sbx-local/.ancestor/ and writes its record
set_ancestor() {
  mkdir -p "$LOCAL_DIR/.ancestor"
  rm -f -- "$LOCAL_DIR/.ancestor/$1"
  cp -- "$BASE_DIR/$1" "$LOCAL_DIR/.ancestor/$1"
  chmod 0644 "$LOCAL_DIR/.ancestor/$1"
  shadow_record "$1"
}

# SH-02: copies base file $1 to sbx-local/ and sbx-local/.ancestor/ and
# records it; a leftover record or ancestor is replaced. Needs read_shadows:
# an existing local file without a record gets the SH-06 text
make_shadow() {
  local f=$1
  if [ -e "$LOCAL_DIR/$f" ] || [ -L "$LOCAL_DIR/$f" ]; then
    if [ -z "${SH_REC[$f]+x}" ]; then
      split_fix "$(untracked_text "$f")"
      die "$ERR_MSG" "$ERR_HINT"
    fi
    die "sbx-local/$f exists" "edit it, or run '$RUN shadow --ack $f' after an update"
  fi
  set_ancestor "$f"
  cp -- "$BASE_DIR/$f" "$LOCAL_DIR/$f"
  chmod 0644 "$LOCAL_DIR/$f"
  st_line ok "$f" Shadowed "sbx-local/$f"
}

# Dies unless $1 names a base file (SH-02)
require_base_file() {
  { plain_name "$1" && [ -f "$BASE_DIR/$1" ]; } ||
    die "'$1' is not a base file; see 'ls $BASE_DIR'"
}

# The one file operand of shadow and diff (V7-19)
one_file_operand() {
  ((${#ARGS[@]})) || uerr "file required"
  ((${#ARGS[@]} == 1)) || uerr "unexpected argument '${ARGS[1]}'"
}

shadow_main() {
  local f
  parse_opts shadow shadow "$@"
  one_file_operand
  f=${ARGS[0]}
  load_config
  load_context
  read_shadows
  if ! opt_set --ack; then
    require_base_file "$f"
    make_shadow "$f"
    cut_hint
    # OUT-06, OUT-10 SH-02: the next step as a command block
    printf '\nNext steps:\n  # edit sbx-local/%s, then:\n  %s up\n' "$f" "$RUN"
    return
  fi
  { plain_name "$f" && [ -n "${SH_REC[$f]+x}" ]; } || die "$f is not shadowed"
  if [ -f "$BASE_DIR/$f" ]; then
    set_ancestor "$f"
    st_line ok "$f" Acknowledged "$M_VERSION"
  else
    unset "SH_REC[$f]"
    write_shadows
    rm -f -- "$LOCAL_DIR/.ancestor/$f"
    st_line warn "$f" Extra 'no longer in the base' \
      "remove sbx-local/$f if you do not need it"
  fi
}

# DF-01 to DF-04: a 3-way merge of the shadow, its ancestor, and the base
# file; only local files, so it works offline
diff_main() {
  local f base rc=0
  parse_opts diff diff "$@"
  one_file_operand
  f=${ARGS[0]}
  load_config
  load_context
  read_shadows
  { plain_name "$f" && [ -n "${SH_REC[$f]+x}" ] && [ -f "$LOCAL_DIR/$f" ] &&
    [ -f "$LOCAL_DIR/.ancestor/$f" ]; } || die "$f is not shadowed"
  command -v git >/dev/null || die "git not found"
  base=sbx-base/$f
  # a removed base file compares as an empty file
  [ -f "$base" ] || base=/dev/null
  git merge-file -p --diff3 -L "sbx-local/$f" -L ancestor -L "sbx-base/$f" \
    "sbx-local/$f" "sbx-local/.ancestor/$f" "$base" || rc=$?
  ((rc <= 127)) || die "git merge-file failed for $f"
  ((rc == 0)) || exit 1
}

# Prints the SY-02 problem of base_repo value $1, if any; $2 is the name in
# the message (default base_repo; init passes its option)
base_repo_problem() {
  local v=$1
  # a tab or newline would break the source record of MANIFEST (MF-01)
  if [[ $v != *[[:cntrl:]]* ]]; then
    [[ $v =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$ && ${v#*/} != . &&
      ${v#*/} != .. ]] && return 0
    [[ $v =~ ^(https|ssh)://[^[:space:]]+$ ]] && return 0
    [[ $v =~ ^git@[A-Za-z0-9.-]+:[^[:space:]]+$ ]] && return 0
    [[ $v == /* || $v == \~/* ]] && return 0
  fi
  echo "${2:-base_repo} '$v' is invalid; use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path"
}

# Prints the SY-01 problem of base_ref value $1, if any; $2 as above. Only
# a partial hash is refused here; any other unknown ref fails the fetch
base_ref_problem() {
  [[ ! $1 =~ ^[0-9a-f]{7,39}$ ]] ||
    echo "${2:-base_ref} '$1' looks like a partial commit hash; use the full 40-character hash"
}

# Prints the Git URL of valid base_repo value $1 (SY-02): a shorthand is a
# GitHub https URL, ~/ is $HOME, anything else is used as it is
base_url() {
  local v=$1
  if [[ $v != *:* && $v != /* && $v != \~/* ]]; then
    echo "https://github.com/$v.git"
  elif [[ $v == \~/* ]]; then
    echo "$HOME/${v#\~/}"
  else
    echo "$v"
  fi
}

# Succeeds when local path $1 is inside, equals, or contains a folder the
# agent can write, mnt-workspaces/ or mnt-home/ of root $2 (SY-02, AD-75)
agent_writable() {
  local p d w
  p=$(realpath -m -- "$1")
  for d in mnt-workspaces mnt-home; do
    w=$(realpath -m -- "$2/$d")
    [[ ${p%/}/ == "${w%/}"/* || ${w%/}/ == "${p%/}"/* ]] && return 0
  done
  return 1
}

# Checks base_repo $1 and base_ref $2 (SY-01, SY-02) for the project root
# PROJECT_DIR and sets BASE_URL and BASE_REF; dies on a problem
check_base_source() {
  local p
  p=$(base_repo_problem "$1")
  [ -z "$p" ] || die "$p"
  p=$(base_ref_problem "$2")
  [ -z "$p" ] || die "$p"
  BASE_URL=$(base_url "$1") BASE_REF=$2
  p=$(base_writable_problem "$BASE_URL")
  [ -z "$p" ] || die "$p"
}

# Prints the first line of file $1 without "gitdir: " (with $2 = gitdir)
# and trailing blanks, made absolute against folder $3; fails without one
git_link() {
  local line=''
  IFS= read -r line 2>/dev/null <"$1" || [ -n "$line" ] || return 1
  if [ -n "${2-}" ]; then
    [[ $line == "gitdir: "* ]] || return 1
    line=${line#gitdir: }
  fi
  line=${line%%+([[:space:]])}
  [ -n "$line" ] || return 1
  [[ $line == /* ]] || line=$3/$line
  realpath -m -- "$line"
}

# SY-02, AD-75: the folders Git reads for local repo $1, found without
# running Git in it (SY-03), one per line: the repo (also a bare one), the
# target of a .git symlink, the gitdir of a .git file (relative to the
# repo), and the commondir of either (relative to its folder)
repo_git_dirs() {
  local r g d
  local -a dirs
  r=$(realpath -m -- "$1")
  dirs=("$r")
  g=$r/.git
  # a .git folder can hold a commondir as well
  if [ -L "$g" ]; then
    g=$(realpath -m -- "$g")
    dirs+=("$g")
  elif [ -d "$g" ]; then
    dirs+=("$g")
  fi
  if [ -f "$g" ] && g=$(git_link "$g" gitdir "$r"); then dirs+=("$g"); fi
  for d in "${dirs[@]}"; do
    echo "$d"
    [ ! -f "$d/commondir" ] || git_link "$d/commondir" '' "$d" || true
  done
}

# Prints the AD-75 problem of base URL $1, if any: a local repo that the
# agent can write in the project PROJECT_DIR, by its path or by a folder
# that Git reads for it (repo_git_dirs)
base_writable_problem() {
  local d
  [[ $1 == /* ]] || return 0
  while IFS= read -r d; do
    if agent_writable "$d" "$PROJECT_DIR"; then
      echo "base_repo $1 is writable by the agent; use a checkout outside mnt-workspaces/ and mnt-home/"
      return 0
    fi
  done < <(repo_git_dirs "$1")
}

# Sets BASE_URL and BASE_REF from the keys base_repo and base_ref (SY-01)
load_base_source() {
  check_base_source "$(setting base_repo "$DEFAULT_BASE_REPO")" \
    "$(setting base_ref "v$VERSION")"
}

# The temp folders of a fetch (SY-06), removed on any exit
FETCH_WORK='' FETCH_NEW=''
cleanup_fetch() {
  local d
  for d in "$FETCH_WORK" "$FETCH_NEW"; do
    { [ -n "$d" ] && [ -d "$d" ]; } || continue
    chmod -R u+w "$d" 2>/dev/null || true
    rm -rf -- "$d"
  done
  FETCH_WORK='' FETCH_NEW=''
}

# Host Git for a fetch (SY-03): never an fsmonitor hook of a source repo;
# the -c value also reaches the upload-pack that reads a local source
fetch_git() {
  git -c core.fsmonitor=false "$@"
}

# HN-05: the hint block of a fetch error for the project root PROJECT_DIR
fetch_hint() {
  printf '%s\n' "check base_repo and base_ref in $PROJECT_DIR/sbxctr.toml (or --base-repo and --base-ref of init), then run '$RUN update'" \
    '  # a local checkout works as well:' \
    '  # base_repo = "/path/to/sandbox-container"' \
    '  # base_ref = "<branch>"'
}

# O54: prints the last 5 non-blank lines of Git's output on stdin, indented
# by 4 spaces; init shows them below the error line of a clone or fetch
git_tail() {
  sed '/^[[:space:]]*$/d' | tail -n 5 | sed 's/^/    /'
}

# Dies with the SY-05 message for ref $1 and the fetch hint; the Git error
# is in FETCH_WORK. With FETCH_TAIL=1 (init) Git's last lines come before it
FETCH_TAIL=0
fetch_failed() {
  local line=''
  IFS= read -r line <"$FETCH_WORK/git.err" || true
  ((!FETCH_TAIL)) || git_tail <"$FETCH_WORK/git.err" >&2
  die "cannot fetch $1 from $BASE_URL: ${line:-git failed}" "$(fetch_hint)"
}

# Resolves BASE_REF in BASE_URL with ls-remote (SY-03 step 1, MF-03) and
# sets M_COMMIT and M_VERSION: a branch, then a tag (peeled), then a full
# ref; a 40-hex ref is the commit itself. BASE_FULL_REF is the listed ref
# name (empty for a hash), for the fallback fetch of fetch_commit
BASE_FULL_REF=''
resolve_base_ref() {
  local ref=$BASE_REF out s r k
  local -A refs=()
  BASE_FULL_REF=''
  out=$(fetch_git ls-remote "$BASE_URL" 2>"$FETCH_WORK/git.err") ||
    fetch_failed "$ref"
  while IFS=$'\t' read -r s r; do
    [ -z "$r" ] || refs[$r]=$s
  done <<<"$out"
  if [[ $ref =~ ^[0-9a-f]{40}$ ]]; then
    M_COMMIT=$ref M_VERSION=${ref:0:7}
    return
  fi
  [ -n "$ref" ] || die "ref '' not found in $BASE_URL" "$(fetch_hint)"
  if [ -n "${refs[refs/heads/$ref]+x}" ]; then
    M_COMMIT=${refs[refs/heads/$ref]} M_VERSION=$ref+${refs[refs/heads/$ref]:0:7}
    BASE_FULL_REF=refs/heads/$ref
    return
  fi
  if [ -n "${refs[refs/tags/$ref]+x}" ]; then r=refs/tags/$ref
  elif [ -n "${refs[$ref]+x}" ]; then r=$ref
  else die "ref '$ref' not found in $BASE_URL" "$(fetch_hint)"
  fi
  BASE_FULL_REF=$r
  # an annotated tag is listed twice; <tag>^{} names its commit
  k="$r^{}"
  M_COMMIT=${refs[$k]:-${refs[$r]}}
  # a full ref gets the version of the branch or tag it names
  case $r in
    refs/tags/*) M_VERSION=${r#refs/tags/} ;;
    refs/heads/*) M_VERSION=${r#refs/heads/}+${M_COMMIT:0:7} ;;
    *) M_VERSION=$r+${M_COMMIT:0:7} ;;
  esac
}

# Fetches M_COMMIT of BASE_URL into the new repo $1 (SY-03 step 2); a
# server that refuses a commit no ref names gets a full fetch of the refs
fetch_commit() {
  local repo=$1
  local -a specs=('+refs/heads/*:refs/sbx/heads/*' '+refs/tags/*:refs/sbx/tags/*')
  fetch_git init -q --bare "$repo" 2>"$FETCH_WORK/git.err" || fetch_failed "$BASE_REF"
  if fetch_git -C "$repo" fetch -q --no-tags --depth 1 "$BASE_URL" "$M_COMMIT" \
    2>"$FETCH_WORK/git.err"; then
    return
  fi
  mv "$FETCH_WORK/git.err" "$FETCH_WORK/git.err.first"
  # a full ref outside heads and tags (such as refs/pull/<n>/head) is
  # fetched by its name too, so that its commit is found
  case $BASE_FULL_REF in
    '' | refs/heads/* | refs/tags/*) ;;
    *) specs+=("+$BASE_FULL_REF:refs/sbx/target") ;;
  esac
  if ! fetch_git -C "$repo" fetch -q --no-tags "$BASE_URL" "${specs[@]}" \
    2>"$FETCH_WORK/git.err" ||
    ! fetch_git -C "$repo" cat-file -e "$M_COMMIT^{commit}" 2>/dev/null; then
    # the error of the first try names the commit; report that one
    mv "$FETCH_WORK/git.err.first" "$FETCH_WORK/git.err"
    fetch_failed "$BASE_REF"
  fi
}

# Copies the files of commit M_COMMIT in repo $1 into FETCH_NEW (SY-03 step
# 3, LY-02): the regular files directly in sbx-base/, and the regular files
# of the tree images/; symlinks, submodules, and names that MANIFEST cannot
# hold (reserved or with a tab or newline) are skipped
copy_base_files() {
  local repo=$1 ent meta path mode type oid dest
  while IFS= read -r -d '' ent; do
    meta=${ent%%$'\t'*} path=${ent#*$'\t'}
    read -r mode type oid <<<"$meta"
    [[ $type == blob && $mode == 100* ]] || continue
    if [[ $path == sbx-base/* ]]; then
      dest=${path#sbx-base/}
      plain_name "$dest" || continue
    else
      dest=$path
      image_path "$dest" || continue
      mkdir -p -- "$FETCH_NEW/${dest%/*}" || die "cannot copy $path from $BASE_URL"
    fi
    fetch_git -C "$repo" cat-file blob "$oid" >"$FETCH_NEW/$dest" 2>/dev/null ||
      die "cannot copy $path from $BASE_URL"
    M_FILES[$dest]=$(sha256_of "$FETCH_NEW/$dest") || exit 1
  done < <(fetch_git -C "$repo" ls-tree -z "$M_COMMIT" -- sbx-base/
    fetch_git -C "$repo" ls-tree -r -z "$M_COMMIT" -- images/)
}

# Builds the new snapshot of BASE_URL at BASE_REF in FETCH_NEW, a temp
# folder in the root (SY-03 to SY-06): files, MANIFEST, and the modes of
# LY-06. Sets the M_* values of the new MANIFEST; sbx-base/ is not touched
fetch_base() {
  local f n=0
  command -v git >/dev/null || die "git not found"
  # the lock of update (CMD-33), if any, is released on exit too
  trap 'cleanup_fetch; on_exit' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  # init runs the fetch in a condition, where set -e is off
  if ! FETCH_WORK=$(mktemp -d "$PROJECT_DIR/.sbx-fetch.XXXXXX") ||
    ! FETCH_NEW=$(mktemp -d "$PROJECT_DIR/.sbx-base.new.XXXXXX"); then
    die "cannot create a temp folder in $PROJECT_DIR"
  fi
  resolve_base_ref
  fetch_commit "$FETCH_WORK/repo"
  M_FILES=() M_SOURCE=$BASE_URL M_REF=$BASE_REF
  copy_base_files "$FETCH_WORK/repo"
  M_NAMES=()
  if ((${#M_FILES[@]})); then
    mapfile -t M_NAMES < <(printf '%s\n' "${!M_FILES[@]}" | LC_ALL=C sort)
  fi
  for f in ${M_NAMES[@]+"${M_NAMES[@]}"}; do
    [[ $f == images/* ]] || n=$((n + 1))
  done
  # MF-05: a snapshot without base files would leave up nothing to run
  ((n)) || die "base snapshot check failed: no base files in $BASE_URL at $BASE_REF" "$(fetch_hint)"
  write_manifest "$FETCH_NEW" || die "cannot write the new MANIFEST"
  find "$FETCH_NEW" -type f -exec chmod 0444 {} +
  find "$FETCH_NEW" -type d -exec chmod 0555 {} +
}

# Writes the final MANIFEST (MF-01) of the M_* values into folder $1
write_manifest() {
  local f
  {
    printf '# sbxctr base manifest\nformat\t1\nversion\t%s\nsource\t%s\n' \
      "$M_VERSION" "$M_SOURCE"
    printf 'ref\t%s\ncommit\t%s\n' "$M_REF" "$M_COMMIT"
    for f in ${M_NAMES[@]+"${M_NAMES[@]}"}; do
      printf 'file\t%s\t%s\n' "${M_FILES[$f]}" "$f"
    done
  } >"$1/MANIFEST"
}

# Replaces sbx-base/ with FETCH_NEW by two renames in the root, then removes
# the old snapshot (SY-06); write access comes back only to remove it (LY-06)
swap_base() {
  local old=''
  if [ -e "$BASE_DIR" ] || [ -L "$BASE_DIR" ]; then
    old=$(mktemp -u "$PROJECT_DIR/.sbx-base.old.XXXXXX")
    mv -- "$BASE_DIR" "$old" || die "cannot move $BASE_DIR away"
  fi
  if ! mv -- "$FETCH_NEW" "$BASE_DIR"; then
    [ -z "$old" ] || mv -- "$old" "$BASE_DIR" || true
    die "cannot move the new snapshot to $BASE_DIR"
  fi
  FETCH_NEW=''
  if [ -n "$old" ]; then
    chmod -R u+w "$old" 2>/dev/null || true
    rm -rf -- "$old"
  fi
  cleanup_fetch
  trap - EXIT INT TERM
}

# --- mount entries ---

# Sets CANDIDATES to the top-level entries of mnt-home/ that can be auto-mounted
list_candidates() {
  local name
  CANDIDATES=()
  if [ ! -d "$MOUNTS_DIR" ]; then
    warn "mnt-home/ missing: $MOUNTS_DIR" 'create it and put your mount sources in it'
    return
  fi
  warn_hold
  while IFS= read -r -d '' name; do
    if [[ $name == *[\":\\]* || $name == *$'\n'* ]]; then
      warn "skipping mnt-home/${name@Q}: the name contains ':', '\"', '\\', or a newline" \
        'rename it to mount it'
    elif [ -L "$MOUNTS_DIR/$name" ]; then
      warn "skipping mnt-home/$name: symlink" \
        'replace the symlink with the real file or folder'
    else
      CANDIDATES+=("$name")
    fi
  done < <(find "$MOUNTS_DIR" -mindepth 1 -maxdepth 1 -printf '%f\0' | LC_ALL=C sort -z)
  warn_flush
}

# Sets BASH_REMATCH if line $1 is an entry. In an unquoted line, the target
# would take in trailing blanks and a comment, so they are cut off first
match_entry() {
  local line=$1
  if [[ $line != *\"* ]]; then
    line=${line%%+([[:space:]])#*}
    line=${line%%+([[:space:]])}
  fi
  [[ $line =~ $ENTRY_RE ]]
}

# Sets ENTRY_SRC, ENTRY_TGT, and ENTRY_MODE from the entry lines of mounts
# file $1, and LOOSE_TGT from the other lines; warns about the other lines,
# which compose still applies
parse_mounts_file() {
  local file=$1 line lineno=0
  ENTRY_SRC=() ENTRY_TGT=() ENTRY_MODE=() LOOSE_TGT=()
  warn_hold
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    if match_entry "$line"; then
      ENTRY_SRC+=("${BASH_REMATCH[1]}")
      ENTRY_TGT+=("${BASH_REMATCH[2]}")
      ENTRY_MODE+=("${BASH_REMATCH[3]#:}")
    elif [[ ! $line =~ $IGNORED_RE ]]; then
      if [[ $line =~ $LOOSE_TGT_RE ]]; then
        LOOSE_TGT+=("${BASH_REMATCH[1]}")
      fi
      check_warn "$file:$lineno" "line not checked: $line" \
        "write it as '- \"../mnt-home/<path>:/home/vscode/<path>\"', or check it by hand" \
        "$file:$lineno: line not checked: $line"
    fi
  done <"$file"
  warn_flush
}

entries_from_candidates() {
  ENTRY_SRC=("${CANDIDATES[@]}") ENTRY_TGT=("${CANDIDATES[@]}")
  ENTRY_MODE=() LOOSE_TGT=()
}

# Adds mount problem $1 with its fix $2 (O99)
mount_problem() { PROBLEMS+=("$(join_fix "$@")"); }

# Adds a problem and fails if $2 is not a plain relative path; $1 names it
check_relative() {
  local kind=$1 path=$2
  if [[ -z $path || $path == /* || /$path/ == */../* || $path == *\\* ]]; then
    mount_problem "invalid $kind '$path': must be relative, without '..' components or '\\'" \
      "correct the $kind path of this entry"
    return 1
  fi
}

# Short syntax would make the engine create a missing source as a folder;
# a symlink could point outside mnt-home/
check_source() {
  local src=$1 path=$MOUNTS_DIR part
  local -a parts
  IFS=/ read -ra parts <<<"$src"
  for part in "${parts[@]}"; do
    path+=/$part
    if [ -L "$path" ]; then
      mount_problem "source mnt-home/${path#"$MOUNTS_DIR"/} is a symlink" \
        'use the real file or folder'
      return
    fi
  done
  [ -e "$MOUNTS_DIR/$src" ] ||
    mount_problem "source missing: mnt-home/$src" 'create it, or remove the entry'
}

# Adds a problem for each duplicate or nested pair in $2...; $1 names them
check_unique() {
  local kind=$1 i j a b fix='remove one of them'
  shift
  local -a paths=("$@")
  for ((i = 0; i < ${#paths[@]}; i++)); do
    for ((j = i + 1; j < ${#paths[@]}; j++)); do
      a=${paths[i]} b=${paths[j]}
      if [[ $a == "$b" ]]; then
        mount_problem "duplicate $kind '$a'" "$fix"
      elif [[ $b == "$a"/* || $a == "$b"/* ]]; then
        mount_problem "nested ${kind}s '$a' and '$b'" "$fix"
      fi
    done
  done
}

# Sets PROBLEMS for the entries; loose targets count for overlaps only
validate_entries() {
  local i mode
  PROBLEMS=()
  for i in "${!ENTRY_SRC[@]}"; do
    check_relative target "${ENTRY_TGT[i]}" || true
    if check_relative source "${ENTRY_SRC[i]}"; then
      check_source "${ENTRY_SRC[i]}"
    fi
    mode=${ENTRY_MODE[i]:-}
    if [[ -n $mode && ! $mode =~ $MODE_RE ]]; then
      mount_problem "invalid mode ':$mode' of target '${ENTRY_TGT[i]}'" \
        'use ro, rw, z, or Z, comma-separated'
    fi
  done
  check_unique source "${ENTRY_SRC[@]}"
  check_unique target "${ENTRY_TGT[@]}" "${LOOSE_TGT[@]}"
}

# Prints PROBLEMS as errors with their hints and exits 1 if there is one
report_problems() {
  ((${#PROBLEMS[@]})) || return 0
  st_abort
  print_messages error "${PROBLEMS[@]}"
  exit 1
}

# Parses and validates mounts file $1; exits 1 on errors
check_mounts_file() {
  parse_mounts_file "$1"
  validate_entries
  report_problems
}

mount_line() { printf '%s- "../mnt-home/%s:/home/vscode/%s"' "$1" "$2" "$2"; }

# --- project checks, shared by up, start, and config validate (CM-09) ---

# Copies file $1 to $1.bak-<UTC time>, adding -<n> if that name exists;
# never overwrites a backup
backup_file() {
  local base n=1 bak
  base=$1.bak-$(date -u +%Y%m%dT%H%M%SZ)
  bak=$base
  while [[ -e $bak || -L $bak ]]; do
    bak=$base-$n
    n=$((n + 1))
  done
  cp -- "$1" "$bak"
  st_line ok "$bak" Saved "backup of $1"
}

# With the broker on, a mount of the user's gh settings would give the agent
# personal credentials that bypass the broker (CMD-20)
warn_broker_mounts() {
  local i t
  # Not broker_is_on: an invalid value is reported by the setting checks
  [ "$(setting enabled off broker)" = on ] || return 0
  for i in "${!ENTRY_TGT[@]}"; do
    t=${ENTRY_TGT[i]%%+(/)}
    case $t in
      .config | .config/gh | .config/gh/*)
        check_warn "$t" 'mount can expose personal gh credentials, which bypass the broker' \
          'remove this mount; gh in the agent gets its token from the broker' \
          "mount target $t can expose personal gh credentials, which bypass the broker" ;;
    esac
  done
}

# How a failed check reports: die (up, start) or report (config validate,
# which prints every problem as an error line and sets VRC); $2 is the hint
# (O99), else the step at the end of $1, as in die
# CHECK_SUBJ is the subject of the error status line (OUT-08) of a report
CHECK_MODE=die VRC=0 CHECK_SUBJ=settings
problem() {
  [ "$CHECK_MODE" = report ] || die "$1" "${2-}"
  split_fix "$(join_fix "$@")"
  st_line err "$CHECK_SUBJ" Error "$ERR_MSG" "$ERR_HINT"
  VRC=1
}

# OUT-08 O69: a warning of a check with hint $3; config validate (report)
# prints the status line '! <subject $1>  Warning  <text $2>', other commands
# warn on stderr with text $4 (default $2). It never changes the exit status
check_warn() {
  if [ "$CHECK_MODE" = report ]; then st_line warn "$1" Warning "$2" "$3"
  else warn "${4-$2}" "$3"
  fi
}

# WS-02: sets WORKING_DIR from [agent] working_dir, empty when unset, and
# WORK_REL to its host folder below the root
WORKING_DIR='' WORK_REL=''
check_working_dir() {
  WORKING_DIR=$(setting working_dir '' agent) WORK_REL=''
  [ -n "$WORKING_DIR" ] || return 0
  WORK_REL=mnt-workspaces/${WORKING_DIR#/workspaces/}
  if [[ ! $WORKING_DIR =~ ^/workspaces/[^/]+(/[^/]+)*$ ||
    /$WORKING_DIR/ == */./* || /$WORKING_DIR/ == */../* ]]; then
    problem "[agent] working_dir '$WORKING_DIR' is invalid" 'use /workspaces/<repo>[/<path>]'
    return 1
  fi
}

# WS-02: up, start, and validate need the host folder of a set working_dir
check_working_dir_host() {
  [ -z "$WORK_REL" ] || [ -d "$PROJECT_DIR/$WORK_REL" ] ||
    problem "$WORK_REL missing" "clone the repo there, or set [agent] working_dir in sbxctr.toml"
}

# ST-01: sets STALE_MODE from the key stale_shadow (refuse or warn)
stale_mode() {
  STALE_MODE=$(setting stale_shadow refuse)
  case $STALE_MODE in
    refuse | warn) ;;
    *) problem "stale_shadow '$STALE_MODE' is invalid; use refuse or warn" ;;
  esac
}

# WS-04, S13.2: relative_worktrees takes on or off; any other value is a
# problem (up: exit 1 before any compose call; validate: an error line)
relative_worktrees_mode() {
  local v
  v=$(setting relative_worktrees on)
  case $v in
    on | off) ;;
    *) problem "[project] relative_worktrees is '$v'; use \"on\" or \"off\"" ;;
  esac
}

# WS-08: git_author takes none, host, or app; any other value is a problem
# (up: exit 1 before any compose call; validate: an error line)
git_author_mode() {
  local v
  v=$(setting git_author none agent)
  case $v in
    none | host | app) ;;
    *) problem "[agent] git_author is '$v'; use \"none\", \"host\", or \"app\"" ;;
  esac
}

# WS-07: config validate reports a missing or invalid name with its fix
# (O99); a valid stand-in keeps the later checks free of follow-up errors
check_name_key() {
  local CHECK_SUBJ=sbxctr.toml
  read_name && return 0
  problem "$NAME_ERR" "$NAME_FIX"
  NAME=unnamed
  return 1
}

# Step 4 of CM-09: the keys of layout v2 and the working_dir folder
check_keys() {
  local p repo
  check_name_key || true
  # SY-01, SY-02, AD-75: values the next update would refuse; each key is
  # checked on its own, so validate reports both
  repo=$(setting base_repo "$DEFAULT_BASE_REPO")
  p=$(base_repo_problem "$repo")
  [ -n "$p" ] || p=$(base_writable_problem "$(base_url "$repo")")
  [ -z "$p" ] || problem "$p"
  p=$(base_ref_problem "$(setting base_ref "v$VERSION")")
  [ -z "$p" ] || problem "$p"
  ! check_working_dir || check_working_dir_host
  stale_mode
  relative_worktrees_mode
  git_author_mode
  # IM-03, IM-05: the image keys and IMAGES.lock
  resolve_images check
}

# Step 2 of CM-09: SHADOWS against .ancestor/ (validate only), SH-05, and
# untracked overrides (SH-06, also up)
check_shadow_files() {
  local n bad
  if [ "$CHECK_MODE" = report ]; then
    for bad in ${SH_BAD[@]+"${SH_BAD[@]}"}; do
      problem "sbx-local/SHADOWS:${bad%%: *}: not a record: ${bad#*: }" \
        "remove the line, then run '$RUN config validate' again"
    done
    for n in ${SH_NAMES[@]+"${SH_NAMES[@]}"}; do
      if [ ! -f "$LOCAL_DIR/.ancestor/$n" ]; then
        problem "SHADOWS lists $n, but sbx-local/.ancestor/$n is missing" \
          "run '$RUN shadow --ack $n'"
      elif [ "$(sha256_of "$LOCAL_DIR/.ancestor/$n")" != "$(shadow_hash "$n")" ]; then
        problem "sbx-local/.ancestor/$n does not match its SHADOWS hash" \
          "run '$RUN shadow --ack $n'"
      fi
      [ -f "$LOCAL_DIR/$n" ] ||
        st_line warn "sbx-local/$n" Missing 'listed in SHADOWS; the base file applies' \
          "run '$RUN shadow $n' to create it, or remove its line from sbx-local/SHADOWS"
    done
  fi
  while IFS= read -r n; do
    split_fix "$(untracked_text "$n")"
    problem "$ERR_MSG" "$ERR_HINT"
  done < <(untracked_overrides)
}

# Step 3 of CM-09 and ST-02: the stale shadows; $1 is refuse or warn
check_stale() {
  local mode=$1 n
  local -a stale=()
  while IFS= read -r n; do
    ! is_stale "$n" || stale+=("$n")
  done < <(live_shadows)
  ((${#stale[@]})) || return 0
  # CM-09, OUT-10: config validate reports a status line per stale shadow
  if [ "$CHECK_MODE" = report ]; then
    for n in "${stale[@]}"; do st_stale "$n"; done
    return 0
  fi
  if [ "$mode" = warn ]; then
    warn_hold
    for n in "${stale[@]}"; do warn "stale shadow: $n" "run '$RUN diff $n'"; done
    warn_flush
    return 0
  fi
  # ST-02: one error per stale shadow, each with its own steps
  PROBLEMS=()
  for n in "${stale[@]}"; do
    PROBLEMS+=("$(join_fix "stale shadow: $n (base changed since the shadow)" \
      "run '$RUN diff $n', merge into sbx-local/$n, then '$RUN shadow --ack $n'; or set [project] stale_shadow = \"warn\"")")
  done
  report_problems
}

# OUT-10 CM-05: the status line of stale shadow $1
st_stale() {
  st_line warn "$1" Stale 'base changed since the shadow' "run '$RUN diff $1'"
}

# WS-04: the repos mnt-workspaces/<repo> (not worktrees) with .git whose
# worktree.useRelativePaths is not true, one name per line; the two dot
# patterns add hidden folders such as .github, but not . and ..
repos_without_relpaths() {
  local d
  for d in "$WS_DIR"/*/ "$WS_DIR"/.[!.]*/ "$WS_DIR"/..?*/; do
    d=${d%/}
    { [ "${d##*/}" != worktrees ] && [ -e "$d/.git" ]; } || continue
    [ "$(git -C "$d" config --bool worktree.useRelativePaths 2>/dev/null)" = true ] ||
      echo "${d##*/}"
  done
}

# WS-04: config validate warns once per repo that up would set; nothing with
# relative_worktrees = "off" or an invalid value (reported by check_keys)
warn_relative_worktrees() {
  local r
  [ "$(setting relative_worktrees on)" = on ] || return 0
  while IFS= read -r r; do
    st_line warn "mnt-workspaces/$r/" Missing 'worktree.useRelativePaths is not true' \
      "run '$RUN up', which sets it"
  done < <(repos_without_relpaths)
}

# WS-04, AD-69: after the agent is up, sets relative worktrees inside it for
# each repo without them. The setting turns on a repo extension that host Git
# before 2.48 refuses, so then nothing is set. Only warns, never fails
set_relative_worktrees() {
  local v r
  local -a repos
  # only "on" sets it; up has already refused an invalid value
  [ "$(setting relative_worktrees on)" = on ] || return 0
  mapfile -t repos < <(repos_without_relpaths)
  ((${#repos[@]})) || return 0
  v=$(tool_version git)
  if [ -z "$v" ] || ! version_ge "$v" 2.48; then
    warn "host git ${v:-of unknown version} is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container" \
      'install Git 2.48 or later on the host'
    return 0
  fi
  # OUT-10 WS-04: a status line per repo, in columns set up front
  for r in "${repos[@]}"; do st_cols "mnt-workspaces/$r/"; done
  for r in "${repos[@]}"; do
    if docker-compose exec -T agent git -C "/workspaces/$r" \
      config worktree.useRelativePaths true </dev/null >/dev/null; then
      st_line ok "mnt-workspaces/$r/" Set worktree.useRelativePaths
    else
      warn "could not set worktree.useRelativePaths in mnt-workspaces/$r; worktrees will not resolve in the container" \
        "run 'git -C $WS_DIR/$r config worktree.useRelativePaths true'"
    fi
  done
}

# WS-08: what is mounted in the agent as its global Git config, or empty; set
# by check_invariants. GIT_ID holds the name and the email for the agent
GIT_MOUNT=''
declare -A GIT_ID=()

# WS-08: sets GIT_ID for git_author $1: host takes what git config --global
# answers on the host, app takes the keys; a missing value only warns
load_git_identity() {
  local k t fix
  warn_hold
  for k in name email; do
    if [ "$1" = host ]; then
      GIT_ID[$k]=$(git config --global "user.$k") || true
      t="git user.$k is not set in your global Git config; the agent gets none"
      fix="run 'git config --global user.$k \"<$k>\"', then '$RUN up' again"
    else
      GIT_ID[$k]=$(setting "git_app_$k" '' agent)
      t="git_author is app, but git_app_$k is not set; the agent gets no user.$k"
      fix="set git_app_$k in [agent], then run '$RUN up' again"
    fi
    [ -n "${GIT_ID[$k]}" ] || check_warn 'git identity' "$t" "$fix"
  done
  warn_flush
}

# WS-08: config validate warns about missing values of host and app, unless
# the user's own Git config is mounted; git_author_mode reports other values
warn_git_identity() {
  local v
  v=$(setting git_author none agent)
  [[ $v == @(host|app) && -z $GIT_MOUNT ]] || return 0
  load_git_identity "$v"
}

# WS-08, RV-10: removes user.$1 (name or email) from the agent's global Git
# config, so no old value stays; Git exits 5 when it was not set
unset_agent_identity() {
  local rc=0
  docker-compose exec -T agent git config --global --unset-all "user.$1" \
    </dev/null >/dev/null || rc=$?
  ((rc == 0 || rc == 5)) ||
    warn "could not remove user.$1 from the agent" "run '$RUN up' again"
}

# WS-08, AD-79: after the agent is up, sets its global Git identity for
# git_author host or app. A mounted Git config is the user's own file, so it
# stays as it is. Only warns, never fails
set_git_identity() {
  local mode k n=0 failed=0
  mode=$(setting git_author none agent)
  [ "$mode" != none ] || return 0
  if [ -n "$GIT_MOUNT" ]; then
    st_line skip 'git identity' Skipped \
      "$GIT_MOUNT is mounted; set user.name and user.email there"
    return 0
  fi
  load_git_identity "$mode"
  for k in name email; do
    if [ -z "${GIT_ID[$k]}" ]; then
      unset_agent_identity "$k"
    elif docker-compose exec -T agent git config --global "user.$k" \
      "${GIT_ID[$k]}" </dev/null >/dev/null; then
      n=$((n + 1))
    else
      failed=1
      warn "could not set user.$k in the agent" "run '$RUN up' again"
    fi
  done
  ((failed || !n)) || st_line ok 'git identity' Set "$mode"
}

# Step 5 of CM-09: the effective mounts file and mnt-home/
check_mounts() {
  local p
  if [ -f "$LOCAL_DIR/compose.mounts.yaml" ] || [ -f "$BASE_DIR/compose.mounts.yaml" ]; then
    resolve compose.mounts.yaml
    parse_mounts_file "$EFF_REL"
    validate_entries
    if [ "$CHECK_MODE" = report ]; then
      for p in ${PROBLEMS[@]+"${PROBLEMS[@]}"}; do problem "$p"; done
    else
      report_problems
    fi
    warn_broker_mounts
  else
    ENTRY_SRC=()
    problem "compose.mounts.yaml missing in sbx-base/ and sbx-local/; run '$RUN update --base'"
  fi
}

# IV-05: prints the merged Compose config as JSON; the error output goes to a
# file in the override folder, which config_error reads after a failure
compose_config() {
  docker-compose config --format json 2>"$OVERRIDE_DIR/config.err"
}

# IV-05: prints the error of a failed compose_config with the last line that
# Compose wrote; CONFIG_HINT is its hint
readonly CONFIG_HINT="sbx-base/ may be older than this sbxctr; run '$RUN update --base'"
config_error() {
  local e
  e=$(<"$OVERRIDE_DIR/config.err")
  e=${e##*$'\n'}
  echo "docker-compose config failed${e:+: $e}"
}

# IV-01, IV-02: runs docker-compose config with the effective files and sets
# INVARIANTS to the failed checks; fails when config fails (IV-05). With the
# broker off, or $1 = placeholders, the broker values are placeholders (IV-06);
# sets GIT_MOUNT from the same config (WS-08)
INVARIANTS=()
readonly INVARIANT_FIX='fix the compose files in sbx-local/'
check_invariants() {
  local json v src real base loc toml ucd ucf in
  INVARIANTS=() GIT_MOUNT=''
  command -v jq >/dev/null || die "jq not found" "$TOOL_FIX"
  json=$(
    if [ "$BROKER" != on ] || [ "${1-}" = placeholders ]; then broker_placeholders; fi
    export_broker_env
    compose_config
  ) || return 1
  v=$(jq -r '.services.agent.network_mode // ""' <<<"$json")
  [ "$v" = none ] || INVARIANTS+=("agent network_mode is '$v', not none")
  jq -e '(.services.agent.cap_drop // []) | index("ALL") != null' <<<"$json" >/dev/null ||
    INVARIANTS+=("agent cap_drop does not contain ALL")
  # AD-75: an added capability would undo cap_drop ALL, so cap_add stays empty
  v=$(jq -r '(.services.agent.cap_add // []) | join(", ")' <<<"$json")
  [ -z "$v" ] || INVARIANTS+=("agent cap_add adds $v")
  # WS-08: the first host file or folder mounted at the agent's home folder
  # itself, or at its Git config or below that; a volume or a tmpfs holds no
  # file of the user, so it does not count
  GIT_MOUNT=$(jq -r 'first(.services.agent.volumes[]?
    | select(.type == "bind" and
        (.target | sub("/+$"; "") | test("^/home/vscode(/\\.config|/(\\.gitconfig|\\.config/git)(/.*)?)?$")))
    | .source)' <<<"$json")
  base=$(realpath -m -- "$BASE_DIR")
  loc=$(realpath -m -- "$LOCAL_DIR")
  toml=$(realpath -m -- "$PROJECT_DIR/sbxctr.toml")
  # the user config holds the same keys as sbxctr.toml; it may not exist
  ucf=$(realpath -m -- "$(user_config_path)")
  ucd=$(realpath -m -- "$(dirname -- "$(user_config_path)")")
  while IFS= read -r src; do
    [ -n "$src" ] || continue
    real=$(realpath -m -- "$src")
    # a source inside a protected path, or one that contains it (.., /)
    in=${real%/}/
    if [[ $real == "$base" || $real == "$base"/* || $real == "$loc" ||
      $real == "$loc"/* || $real == "$toml" || $real == "$ucd" ||
      $real == "$ucd"/* || $real == "$ucf" || $base == "$in"* ||
      $loc == "$in"* || $toml == "$in"* || $ucd == "$in"* ||
      $ucf == "$in"* ]]; then
      INVARIANTS+=("agent mounts $src, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config")
    fi
  done < <(jq -r '.services.agent.volumes[]? | select(.type == "bind") | .source' <<<"$json")
}

# IV-03, IV-04: up refuses on a failed invariant, or warns with --unsafe
up_invariants() {
  local t
  check_invariants || die "$(config_error)" "$CONFIG_HINT"
  ((${#INVARIANTS[@]})) || return 0
  if opt_set --unsafe; then
    warn_hold
    for t in "${INVARIANTS[@]}"; do warn "invariant: $t" "$INVARIANT_FIX"; done
    warn '--unsafe: starting despite failed invariant checks' \
      "fix the listed checks, then run '$RUN up' without --unsafe"
    warn_flush
    return 0
  fi
  PROBLEMS=()
  for t in "${INVARIANTS[@]}"; do
    PROBLEMS+=("$(join_fix "invariant: $t" "$INVARIANT_FIX")")
  done
  # the hint never names --unsafe, which only the help does
  PROBLEMS+=("$(join_fix 'refusing to start' "$INVARIANT_FIX")")
  report_problems
}

# O99: prints how to go on with the edited base file $1: update alone would
# drop the edits. A file below images/ is never shadowed, and a copied image
# folder does not build, so the changes belong into an image of your own
edited_fix() {
  if [[ $1 != images/* ]]; then
    echo "to keep the edits, copy the file away, run '$RUN update --base', then '$RUN shadow $1', and reapply them"
  else
    echo "copy the file away, run '$RUN update --base', and put the changes into an image of your own (INSTRUCTIONS.md, \"Custom images\")"
  fi
}

# The project part of config validate, steps 1 to 6 of CM-09, in report mode
validate_project() {
  local f t
  CHECK_MODE=report VRC=0
  # step 1: MANIFEST against sbx-base/; each step names the subject of its
  # error lines (OUT-08)
  CHECK_SUBJ=sbx-base/
  if read_manifest "$BASE_DIR/MANIFEST" sbx-base/MANIFEST; then
    for f in ${M_NAMES[@]+"${M_NAMES[@]}"}; do
      if [ ! -f "$BASE_DIR/$f" ]; then
        problem "sbx-base/$f missing" "run '$RUN update --base'"
      elif [ "$(sha256_of "$BASE_DIR/$f")" != "${M_FILES[$f]}" ]; then
        problem "sbx-base/$f was edited (hash differs from MANIFEST)" "$(edited_fix "$f")"
      fi
    done
    list_base_files
    list_image_files
    for f in ${BASE_FILES[@]+"${BASE_FILES[@]}"} ${IMAGE_FILES[@]+"${IMAGE_FILES[@]}"}; do
      [ -n "${M_FILES[$f]+x}" ] || problem "sbx-base/$f is not in MANIFEST" \
        "move it away; '$RUN update' would remove it"
    done
    t=$(base_version_text)
    if [ -n "$t" ]; then
      split_fix "$t"
      st_line warn sbx-base/ Outdated "$ERR_MSG" "$ERR_HINT"
    fi
  else
    problem "$M_ERR" "$M_FIX"
  fi
  # steps 2 and 3: shadows
  CHECK_SUBJ=sbx-local/
  read_shadows
  check_shadow_files
  check_stale warn
  # steps 4 and 5: keys, mounts, and relative worktrees
  CHECK_SUBJ=settings
  check_keys
  CHECK_SUBJ=compose.mounts.yaml
  check_mounts
  # WS-04: validate only warns; up sets the value in the agent
  warn_relative_worktrees
  ((VRC)) ||
    st_line ok 'local files' OK "${#ENTRY_SRC[@]} mounts, ${#SH_NAMES[@]} shadows"
  # step 6: the start check, then the invariants
  CHECK_SUBJ=settings
  check_start_config || VRC=1
  CHECK_SUBJ=invariants
  BROKER=off
  [ "$(setting enabled off broker)" != on ] || BROKER=on
  if ! command -v docker-compose >/dev/null; then
    problem "docker-compose not found" "$TOOL_FIX"
  elif ! command -v jq >/dev/null; then
    problem "jq not found" "$TOOL_FIX"
  elif f=$(missing_compose_file); then
    problem "$f missing in sbx-base/ and sbx-local/; run '$RUN update --base'"
  else
    compose_env
    if check_invariants placeholders; then
      for t in ${INVARIANTS[@]+"${INVARIANTS[@]}"}; do
        problem "$t" "$INVARIANT_FIX"
      done
      warn_git_identity
    else
      problem "$(config_error)" "$CONFIG_HINT"
    fi
  fi
  CHECK_MODE=die CHECK_SUBJ=settings
  return "$VRC"
}

# Prints value $3 with label $2, which gets $1 columns; in the tty form both
# are cut to fit in W (OUT-12), but mark $4 after the value stays whole
show_line() {
  local label
  con_cut "$2" $(($1 - 1))
  label=$CUT
  con_cut "$3" $((CON_W[1] - $1 - ${#4}))
  printf '%-*s%s%s\n' "$1" "$label" "$CUT" "$4"
}

# CF-09: decide once, in the script's own shell, so $(...) cannot hide the tty
DIFF_COLOR=0
set_diff_color() {
  DIFF_COLOR=0
  if con_color 1; then DIFF_COLOR=1; fi
}

# CF-08, CF-09: diff -u old new with two labels; returns the diff status
run_diff() {
  local rc
  if ((!DIFF_COLOR)); then
    diff -u --label "$1" --label "$2" "$3" "$4"
    return
  fi
  diff -u --label "$1" --label "$2" "$3" "$4" |
    awk 'NR <= 2 { printf "\033[1m%s\033[0m\n", $0; next }
      /^@@/ { printf "\033[36m%s\033[0m\n", $0; next }
      /^-/ { printf "\033[31m%s\033[0m\n", $0; next }
      /^\+/ { printf "\033[32m%s\033[0m\n", $0; next }
      { print }' && rc=${PIPESTATUS[0]} || rc=${PIPESTATUS[0]}
  return "$rc"
}

is_covered() {
  local name=$1 src
  shift
  for src in "$@"; do
    [[ $name == "$src" || $src == "$name"/* || $name == "$src"/* ]] && return 0
  done
  return 1
}

# Sets RESULT from file $1; $2=update disables gone or removed sources
mount_remove_requested() {
  local src=$1 name
  ((MOUNT_REMOVE_ALL)) && return 0
  for name in "${!MOUNT_SELECTION[@]}"; do
    [[ ${MOUNT_SELECTION[$name]} == remove ]] || continue
    [[ $src == "$name" || $src == "$name"/* ]] && return 0
  done
  return 1
}

# Uses the candidate actions, or requires an explicit bulk choice when stdin
# is not a terminal; `keep` preserves the current mount state
select_mount_candidates() {
  local name answer
  MOUNT_SELECTION=() MOUNT_ADD_ALL=0 MOUNT_REMOVE_ALL=0
  if opt_set --add-all; then
    MOUNT_ADD_ALL=1
    return
  elif opt_set --remove-all; then
    MOUNT_REMOVE_ALL=1
    return
  elif ((ST_MUTE)); then
    MOUNT_ADD_ALL=1
    return
  fi
  ((${#CANDIDATES[@]})) || return 0
  [ -t 0 ] ||
    die 'mount selection needs a terminal' \
      "run '$RUN config mounts --add-all' or '$RUN config mounts --remove-all'"
  printf 'K keeps the current setting; r removes only the mount entry, not its source.\n' >&2
  for name in "${CANDIDATES[@]}"; do
    while :; do
      printf 'mnt-home/%s [a]dd/[K]eep/[r]emove? ' "$name" >&2
      IFS= read -r answer ||
        die 'mount selection cancelled' \
          "rerun '$RUN config mounts --add-all' or '$RUN config mounts --remove-all'"
      case ${answer,,} in
        a | add) MOUNT_SELECTION[$name]=add; break ;;
        '' | k | keep) MOUNT_SELECTION[$name]=keep; break ;;
        r | remove) MOUNT_SELECTION[$name]=remove; break ;;
        *) printf 'Choose a, K, or r.\n' >&2 ;;
      esac
    done
  done
}

# Sets RESULT from file $1; $2=update disables gone or removed sources
merge_mounts() {
  local file=$1 mode=$2 line src name anchor=-1 volumes=-1 indent='' ind rest rc
  local -a lines covered=()
  local -A commented=()
  RESULT=()
  mapfile -t lines <"$file"
  for line in "${lines[@]}"; do
    if match_entry "$line"; then
      src=${BASH_REMATCH[1]}
      ind=${line%%[![:space:]]*}
      [ -n "$indent" ] || indent=$ind
      if [ "$mode" = update ] &&
        { [ ! -e "$MOUNTS_DIR/$src" ] || mount_remove_requested "$src"; }; then
        line="$ind# ${line#"$ind"}"
        st_line ok "$src" Disabled
        commented[$src]=${#RESULT[@]}
      else
        covered+=("$src")
      fi
      anchor=${#RESULT[@]}
    elif [[ $line =~ $COMMENTED_RE ]] && ind=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]} &&
      match_entry "$ind$rest"; then
      src=${BASH_REMATCH[1]}
      [ -n "$indent" ] || indent=$ind
      [ -n "${commented[$src]+x}" ] || commented[$src]=${#RESULT[@]}
      anchor=${#RESULT[@]}
    elif [[ ! $line =~ $IGNORED_RE && $line =~ $LOOSE_SRC_RE ]]; then
      covered+=("${BASH_REMATCH[1]}")
    elif ((volumes < 0)) && [[ $line =~ $VOLUMES_RE ]]; then
      volumes=${#RESULT[@]}
      line="${BASH_REMATCH[1]}volumes:${BASH_REMATCH[3]:+ ${BASH_REMATCH[3]}}"
      VOL_INDENT="${BASH_REMATCH[1]}  "
    fi
    RESULT+=("$line")
  done
  ((volumes >= 0)) || die "cannot update: no volumes: list; use --force"
  [ -n "$indent" ] || indent=$VOL_INDENT
  ((anchor >= 0)) || anchor=$volumes

  for name in "${CANDIDATES[@]}"; do
    ((MOUNT_ADD_ALL)) || [[ ${MOUNT_SELECTION[$name]-} == add ]] || continue
    is_covered "$name" "${covered[@]}" && continue
    if [ -n "${commented[$name]+x}" ]; then
      enable_line "${commented[$name]}" "$name"
    else
      rc=0
      enable_nested "$name" || rc=$?
      case $rc in
        2) continue ;;
        1)
          RESULT=("${RESULT[@]:0:anchor+1}" "$(mount_line "$indent" "$name")" "${RESULT[@]:anchor+1}")
          anchor=$((anchor + 1))
          for src in "${!commented[@]}"; do
            ((commented[$src] < anchor)) || commented[$src]=$((commented[$src] + 1))
          done
          st_line ok "$name" Added ;;
      esac
    fi
    covered+=("$name")
  done
}

# Uncomments the commented entry line RESULT[$1] with source $2
enable_line() {
  [[ ${RESULT[$1]} =~ $COMMENTED_RE ]]
  RESULT[$1]=${BASH_REMATCH[1]}${BASH_REMATCH[2]}
  st_line ok "$2" Enabled
}

# Commented lines of merge_mounts may list only deeper paths of candidate $1,
# e.g. .config/gh; mounting all of .config would hide the image's files.
# Enables those whose source exists. Returns 1 without such lines, 2 if none
# of their sources exists
enable_nested() {
  local name=$1 src list='' n=0
  local -a subs=()
  for src in "${!commented[@]}"; do
    [[ $src == "$name"/* ]] && subs+=("$src")
  done
  ((${#subs[@]})) || return 1
  mapfile -t subs < <(printf '%s\n' "${subs[@]}" | LC_ALL=C sort)
  for src in "${subs[@]}"; do
    if [ -e "$MOUNTS_DIR/$src" ]; then
      enable_line "${commented[$src]}" "$src"
      n=$((n + 1))
    fi
    list+=${list:+, }$src
  done
  ((n == 0)) || return 0
  warn "skipping $name: the base file lists only deeper paths ($list)" \
    'create one of them in mnt-home/, or add a line by hand'
  return 2
}

# CF-74, V7-10: the diff of the effective mounts file $1 against the result
show_diff() {
  set_diff_color
  run_diff "a/$MOUNTS_YAML" "b/$MOUNTS_YAML" \
    "$1" <(printf '%s\n' "${RESULT[@]}") || [ $? -eq 1 ]
}

# CF-70 to CF-75, SH-07: writes sbx-local/compose.mounts.yaml, a shadow of
# the base file; without a record it is shadowed first (--diff writes nothing)
cf_mounts() {
  local force=0 update=0 diff=0 f=compose.mounts.yaml
  parse_opts 'config mounts' config "$@"
  excl '--update --force' '--add-all --remove-all'
  # the sources are known only after the merge, so tty lines wait (st_hold)
  st_hold
  ! opt_set --force || force=1
  ! opt_set --diff || diff=1
  # --diff writes nothing, so it prints no Added, Enabled, or Disabled lines
  ST_MUTE=$diff
  if opt_set --update || ((!force)); then update=1; fi
  load_config
  load_context
  read_shadows
  list_candidates
  select_mount_candidates
  if ((update)); then
    # SH-07: no record, or a record without its local file: shadow it (again),
    # so the record and the ancestor match the current base file
    if { [ -z "${SH_REC[$f]+x}" ] ||
      { [ ! -e "$LOCAL_DIR/$f" ] && [ ! -L "$LOCAL_DIR/$f" ]; }; } && ((!diff)); then
      require_base_file "$f"
      make_shadow "$f"
    fi
    resolve "$f"
    merge_mounts "$EFF_REL" update
  else
    require_base_file "$f"
    merge_mounts "sbx-base/$f" fresh
    resolve "$f"
  fi
  if ((diff)); then show_diff "$EFF_REL"; return; fi
  [ ! -e "$MOUNTS_YAML" ] || ((update)) || backup_file "$MOUNTS_YAML"
  # SH-07, AD-75: --force regenerates from the current base file, so it sets
  # the ancestor and the record to it; the result is never stale
  ((update)) || set_ancestor "$f"
  printf '%s\n' "${RESULT[@]}" >"$MOUNTS_YAML"
  check_mounts_file "$MOUNTS_YAML"
  local hint=''
  ((${#CANDIDATES[@]})) ||
    hint="create files or folders in mnt-home/, then rerun '$RUN config mounts'"
  st_line ok "$f" Written "${#ENTRY_SRC[@]} mounts" "$hint"
  st_end
}

cf_path() {
  parse_opts 'config path' config "$@"
  excl '--user --project'
  if opt_set --user; then
    con_cut "$(user_config_path)" "${CON_W[1]}"
    echo "$CUT"
  elif opt_set --project; then
    find_root
    con_cut "$PROJECT_DIR/sbxctr.toml" "${CON_W[1]}"
    echo "$CUT"
  else
    show_line 9 user: "$(user_config_path)" ''
    if find_root_quiet; then show_line 9 project: "$PROJECT_DIR/sbxctr.toml" ''
    else show_line 9 project: '(none)' ''
    fi
  fi
}

# Prints the value of key $2 from the map named $1: the first non-empty value
# in section order
file_value() {
  local -n map=$1
  local sec
  for sec in "${SECTIONS[@]}"; do
    if [ -n "${map[$sec.$2]:-}" ]; then echo "${map[$sec.$2]}"; return 0; fi
  done
  return 1
}

# PA-01: makes repeated slashes in the path of variable $1 one slash and
# removes slashes at the end (/ stays /), so no message shows //. Only the
# text changes: realpath would also resolve symlinks and ..
clean_slashes() {
  local -n _path=$1
  _path=${_path//+(\/)/\/}
  [ "$_path" = / ] || _path=${_path%/}
}

# Prints path $1 with a leading ~ as $HOME
expand_home() {
  if [[ $1 == '~' ]]; then echo "$HOME"
  elif [[ $1 == \~/* ]]; then echo "$HOME/${1#\~/}"
  else echo "$1"
  fi
}

# CM-08: one line per base file with the file that applies and its state,
# then the base version; reads only, so a broken snapshot shows less
show_base_files() {
  local f w=13 val mark
  local -a rows=()
  BASE_DIR=$PROJECT_DIR/sbx-base LOCAL_DIR=$PROJECT_DIR/sbx-local
  list_base_files
  read_shadows
  for f in ${BASE_FILES[@]+"${BASE_FILES[@]}"}; do
    val=sbx-local/$f
    if [ ! -f "$LOCAL_DIR/$f" ]; then val=sbx-base/$f mark=''
    elif [ -z "${SH_REC[$f]+x}" ]; then mark='   [override, untracked]'
    elif is_stale "$f"; then mark='   [shadow, stale]'
    else mark='   [shadow]'
    fi
    rows+=("$f:" "$val" "$mark")
    ((${#f} + 2 < w)) || w=$((${#f} + 2))
  done
  if [ -f "$BASE_DIR/MANIFEST" ] &&
    read_manifest "$BASE_DIR/MANIFEST" sbx-base/MANIFEST 2>/dev/null; then
    rows+=(base: "$M_VERSION ($M_SOURCE, ${M_COMMIT:0:7})" '')
  fi
  # OUT-12: a long file name leaves 40 columns for its value and mark
  if con_tty 1 && ((w > CON_W[1] - 40)); then w=$((CON_W[1] - 40)); fi
  for ((f = 0; f < ${#rows[@]}; f += 3)); do show_line "$w" "${rows[@]:f:3}"; done
}

cf_show() {
  local scope=both row key sec def help val origin w1=3 w2=5 w3=0 mark
  local -a rows=()
  parse_opts 'config show' config "$@"
  excl '--user --project'
  if opt_set --user; then scope=user; elif opt_set --project; then scope=project; fi
  CONF_LOADED=1
  case $scope in
    user) parse_config_file "$(user_config_path)" CONF ;;
    project) load_project_config ;;
    both) CONF_LOADED=0; load_config ;;
  esac
  if [ "$scope" != project ]; then
    mark=''
    [ -f "$(user_config_path)" ] || mark='   [missing]'
    show_line 13 user: "$(user_config_path)" "$mark"
  fi
  if [ "$scope" != user ]; then
    if find_root_quiet; then
      show_line 13 project: "$PROJECT_DIR/sbxctr.toml" ''
      show_base_files
    else
      show_line 13 project: '(none)' ''
    fi
  fi
  rows=("KEY"$'\x1f'"VALUE"$'\x1f'"SCOPE")
  # one row per key and section, named <section>.<key> (V7-21)
  for row in "${CONF_KEYS[@]}"; do
    IFS='|' read -r key _ sec def help <<<"$row"
    case $scope in
      user) val=${CONF[$sec.$key]:-}; [ -n "$val" ] || continue; origin=user ;;
      project) val=${PCONF[$sec.$key]:-}; [ -n "$val" ] || continue; origin=project ;;
      both)
        # The order of setting (S13.4)
        if val=$(env_value "$key" "$sec"); then origin='env'
        elif [ -n "${PCONF[$sec.$key]:-}" ]; then val=${PCONF[$sec.$key]} origin=project
        elif [ -n "${CONF[$sec.$key]:-}" ]; then val=${CONF[$sec.$key]} origin=user
        else val=$def origin=default
          [ "$val" != "$REQUIRED" ] || val=''
          [[ $PATH_KEYS != *" $key "* ]] || val=$(expand_home "$val")
        fi ;;
    esac
    [ -n "$val" ] || val='""'
    rows+=("$sec.$key"$'\x1f'"$val"$'\x1f'"$origin")
  done
  for row in "${rows[@]}"; do
    IFS=$'\x1f' read -r key val origin <<<"$row"
    ((${#key} + 2 <= w1)) || w1=$((${#key} + 2))
    ((${#val} + 2 <= w2)) || w2=$((${#val} + 2))
    ((${#origin} <= w3)) || w3=${#origin}
  done
  # OUT-12: VALUE shrinks until KEY and SCOPE fit
  if con_tty 1 && ((w1 + w2 + w3 > CON_W[1])); then w2=$((CON_W[1] - w1 - w3)); fi
  echo
  for row in "${rows[@]}"; do
    IFS=$'\x1f' read -r key val origin <<<"$row"
    con_cut "$val" $((w2 - 2))
    printf '%-*s%-*s%s\n' "$w1" "$key" "$w2" "$CUT" "$origin"
  done
}

# One block per key and section (V7-21), with the env name of S13.3
cf_keys() {
  local row key files sec def help first=1
  parse_opts 'config keys' config "$@"
  for row in "${CONF_KEYS[@]}"; do
    IFS='|' read -r key files sec def help <<<"$row"
    ((first)) || echo
    first=0
    [ -n "$def" ] || def='""'
    echo "$key"
    show_line 13 '  env:' "$(key_env "$key" "$sec")" ''
    show_line 13 '  files:' "${files//,/, }" ''
    show_line 13 '  section:' "$sec" ''
    show_line 13 '  default:' "$def" ''
    # OUT-12: the explanation wraps under itself
    if con_tty 1; then
      con_wrap "$help" $((CON_W[1] - 2)) 0
      help=${WRAP//$'\n'/$'\n  '}
    fi
    echo "  $help"
  done
}

# S13.5: prints the name that config gen --project writes: the current valid
# one, else the suggestion of WS-07, which can be empty
gen_name() {
  WARN_MODE=quiet parse_config_file "$PROJECT_DIR/sbxctr.toml" PCONF 2>/dev/null || true
  if read_name; then echo "$NAME"; else suggest_name "${PROJECT_DIR##*/}"; fi
}

cf_gen() {
  local target
  local -a tpl
  parse_opts 'config gen' config "$@"
  excl '--user --project' '--dry-run --diff' '--dry-run --force' '--diff --force'
  opt_set --user || opt_set --project || uerr "--user or --project required"
  if opt_set --user; then
    tpl=(user_template) target=$(user_config_path)
  else
    find_root
    tpl=(project_template "$(gen_name)")
    target=$PROJECT_DIR/sbxctr.toml
  fi
  if opt_set --dry-run; then
    "${tpl[@]}"
    return
  fi
  if opt_set --diff; then
    local cur=/dev/null
    [ ! -f "$target" ] || cur=$target
    # Capture the template once: no writer is left when cmp exits early.
    # $(...) drops the final newline, the here-string adds exactly one back
    local content
    content=$("${tpl[@]}")
    if cmp -s "$cur" - <<<"$content"; then
      echo "no differences"
    else
      set_diff_color
      run_diff "$target" "$target (template)" \
        "$cur" - <<<"$content" || [ $? -eq 1 ]
    fi
    return
  fi
  # the Saved and Written lines share one set of columns
  st_hold
  if [ -e "$target" ] || [ -L "$target" ]; then
    opt_set --force || die "$target exists; use --force to replace it (a backup is kept)"
    if [ -e "$target" ]; then backup_file "$target"; else rm -f -- "$target"; fi
  fi
  mkdir -p "$(dirname "$target")"
  "${tpl[@]}" >"$target"
  st_line ok "$target" Written
  st_end
}

# Reports every problem of the settings that up and start check (proxy, and
# with the broker on the broker) as an error and fails if there is one. A
# broker value that is neither on nor off is one such error; exit 2 in the
# subshell means broker off.
check_start_config() {
  local out rc=0 bad=0
  local -a parts=(proxy)
  out=$( { DIE_WHOLE=1; broker_is_on || exit 2; } 2>&1 ) || rc=$?
  case $rc in
    0) parts+=(broker preflight) ;;
    2) ;;
    *) split_fix "${out#"$PROG": }"
      st_line err settings Error "$ERR_MSG" "$ERR_HINT"
      bad=1 ;;
  esac
  check_settings status "${parts[@]}" || bad=1
  ((bad == 0)) || return 1
  [ "$rc" -ne 0 ] || st_line ok 'broker settings' OK
}

cf_validate() {
  local scope=both f rc=0 i map
  local -a files=() scopes=()
  parse_opts 'config validate' config "$@"
  excl '--user --project'
  # OUT-08: every check is a status line; the subjects of the error lines are
  # known only when they fail, so tty lines wait for st_flush (or die)
  st_hold
  # HN-02: an invalid value of hints is a warning, also when no hint prints
  CHECK_MODE=report hints_on || true
  if opt_set --user; then scope=user; elif opt_set --project; then scope=project; fi
  [ "$scope" = project ] || { files+=("$(user_config_path)"); scopes+=(user); }
  if [ "$scope" = project ]; then
    # Only for settings such as broker; its problems belong to the user scope
    CONF_LOADED=1
    WARN_MODE=quiet parse_config_file "$(user_config_path)" CONF 2>/dev/null
  fi
  if [ "$scope" = project ] || { [ "$scope" = both ] && find_root_quiet; }; then
    find_root
    files+=("$PROJECT_DIR/sbxctr.toml")
    scopes+=(project)
  fi
  for i in "${!files[@]}"; do
    f=${files[i]}
    if [ ! -f "$f" ]; then st_line skip "$f" Skipped 'not found'; continue; fi
    # The values stay loaded, so the checks below see settings such as broker
    if [ "${scopes[i]}" = user ]; then map=CONF CONF_LOADED=1; else map=PCONF PCONF_LOADED=1; fi
    CONF_REPORT=status parse_config_file "$f" "$map" "${scopes[i]}"
    if ((CONF_WARNS == 0)); then st_line ok "$f" OK; else rc=1; fi
  done
  # without the values of sbxctr.toml the checks would report wrong problems
  if [ "$scope" != user ] && [ -r "${PROJECT_DIR:-}/sbxctr.toml" ]; then
    # Already parsed above; load_context must not report the file again
    PCONF_LOADED=1
    load_context lax
    validate_project || rc=1
  fi
  st_end
  exit "$rc"
}

cf_main() {
  local verb=${1:-}
  CMD_NAME=config SEE=config
  if [ $# -eq 0 ] || [ "$verb" = -h ] || [ "$verb" = --help ]; then
    config_help
    return
  fi
  shift
  case $verb in
    path) cf_path "$@" ;;
    mounts) cf_mounts "$@" ;;
    show) cf_show "$@" ;;
    keys) cf_keys "$@" ;;
    gen) cf_gen "$@" ;;
    validate) cf_validate "$@" ;;
    *) uerr "unknown command '$verb'" ;;
  esac
}

# --- pm ---

# Sets DOCKER_HOST from the running Podman machine (macOS); untested on macOS
# (MAC-06)
machine_socket() {
  local state sock
  command -v podman >/dev/null || die "podman not found"
  state=$(podman machine inspect --format '{{.State}}' 2>/dev/null) || state=
  sock=$(podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}' 2>/dev/null) || sock=
  [[ $state == running && -n $sock ]] ||
    die "podman machine is not running; run: podman machine start"
  export DOCKER_HOST=unix://$sock
}

SKIP_SOCKET_START=0

# Exports the broker values that compose.broker.yaml interpolates
export_broker_env() {
  export SBXI_GH_APPS_CLIENT_ID=$BR_CLIENT_ID SBXI_GH_APPS_INSTALLATION_ID=$BR_INSTALL_ID \
    SBXI_GH_APPS_TOKEN_REPOS=$BR_REPOS SBXI_GH_APPS_TOKEN_PERMS_JSON=$BR_PERMS_JSON \
    SBXI_BROKER_REFRESH=$BR_REFRESH SBXI_BROKER_MAX_RUNTIME=$BR_MAX_RUNTIME \
    SBXI_BROKER_KEY_TIMEOUT=$BR_KEY_TIMEOUT SBXI_BROKER_REVOKE_GRACE=$BR_REVOKE_GRACE
}

# The base files of COMPOSE_FILE in the order of RS-04; $1 = on adds the
# broker file
compose_names() {
  echo compose.yaml compose.podman.yaml
  [ "$1" != on ] || echo compose.broker.yaml
  echo compose.mounts.yaml
}

# Prints the first file that compose_env needs and cannot resolve (RS-03)
missing_compose_file() {
  local f
  for f in $(compose_names "$BROKER") squid.conf; do
    [ -f "$LOCAL_DIR/$f" ] || [ -f "$BASE_DIR/$f" ] || { echo "$f"; return 0; }
  done
  return 1
}

# Exports what the compose files interpolate without an engine: the names,
# the effective files (RS-04, RS-05) with the generated override last
# (BI-03), and the images (IM-08)
compose_env() {
  local f list='' pair
  unset COMPOSE_PROJECT_NAME
  export SBXI_NAME=$NAME AGENT_UID=1000 AGENT_GID=1000
  for f in $(compose_names "$BROKER"); do
    resolve "$f"
    list+=${list:+:}$EFF
  done
  write_override "$BROKER"
  # an empty OVERRIDE: the lax commands run without it (override_failed)
  export COMPOSE_FILE=$list${OVERRIDE:+:$OVERRIDE}
  for pair in "${IMAGE_VARS[@]}"; do
    export "${pair#*:}=${SVC_IMAGE[${pair%%:*}]}"
  done
  resolve squid.conf
  export SBX_SQUID_CONF=$EFF
}

# Exports DOCKER_HOST with the socket of Podman, so that Compose talks to it
export_podman_host() {
  if [ "$OS" = Darwin ]; then
    machine_socket
  else
    [ -n "${XDG_RUNTIME_DIR:-}" ] || die "XDG_RUNTIME_DIR is not set"
    # broker-check only reports; it does not start the socket service
    ((SKIP_SOCKET_START)) || systemctl --user start podman.socket
    export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
  fi
}

export_compose_env() {
  compose_env
  # BI-03: the classic builder uses Podman's build API and local images
  export DOCKER_BUILDKIT=0
  [ "$BROKER" != on ] || export_broker_env
  export_podman_host
}

# --- images (IM) and local builds (BI) ---

# The image variables (IM-01) and their compose services, in lock order
readonly IMAGE_VARS=(agent:SBX_AGENT_IMAGE proxy:SBX_PROXY_IMAGE broker:SBX_BROKER_IMAGE)
readonly LOCK_FILE=sbx-local/IMAGES.lock
readonly PULL_POLICY_RE='^(always|never|missing|build|daily|weekly|every_([0-9]+(ns|us|ms|s|m|h|d|w))+)$'
readonly LOCK_RE=$'^(SBX_AGENT_IMAGE|SBX_PROXY_IMAGE|SBX_BROKER_IMAGE)\t([^[:space:]]+)\t([^[:space:]@]+@sha256:[0-9a-f]{64})$'

# The image variables as the caller of sbxctr set them (IM-04 step 1), read
# once at start, before any export; an empty value counts as unset
declare -A USER_IMAGES=()
for _v in "${IMAGE_VARS[@]}"; do
  _v=${_v#*:}
  [ -z "${!_v:-}" ] || USER_IMAGES[$_v]=${!_v}
done
unset _v

# Per service, set by resolve_images: the image (IM-04), its step (env,
# build, or published), the pull policy (IM-03), and the build context and
# Dockerfile of a build (BI-01)
declare -A SVC_IMAGE=() SVC_STEP=() SVC_PULL=() SVC_CTX=() SVC_DF=()
IMAGES_RESOLVED=0

# Prints the default of key $1 in section $2 from the key table
key_default() {
  local row name files sec def
  for row in "${CONF_KEYS[@]}"; do
    IFS='|' read -r name files sec def _ <<<"$row"
    [[ $name == "$1" && $sec == "$2" ]] || continue
    echo "$def"
    return 0
  done
  return 1
}

# Reads sbx-local/IMAGES.lock (IM-05) into LOCK_REF and LOCK_PIN (variable
# -> reference, pinned reference); $1 = check makes a malformed record a
# problem (AD-75), else it is skipped and only counted in LOCK_BAD
declare -A LOCK_REF=() LOCK_PIN=()
LOCK_BAD=0
read_lock() {
  local line n=0
  LOCK_REF=() LOCK_PIN=() LOCK_BAD=0
  [ -f "$LOCK_FILE" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    [[ $line =~ ^[[:space:]]*$ || $line == '#'* ]] && continue
    if [[ $line =~ $LOCK_RE ]]; then
      LOCK_REF[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
      LOCK_PIN[${BASH_REMATCH[1]}]=${BASH_REMATCH[3]}
    else
      LOCK_BAD=$((LOCK_BAD + 1))
      [ "${1-}" != check ] ||
        problem "$LOCK_FILE:$n: malformed record" "run '$RUN update --images'"
    fi
  done <"$LOCK_FILE"
}

# IM-03: the problem of image key $2 in section $1
bad_image_key() {
  problem "[$1] image '$2' is invalid; use an image name without whitespace"
}

# IL-01: sets REF to the reference that the lock holds for the default image
# $1: its repository with the version of base folder $2 (sbx-base/ or a
# fetched snapshot). Without a version X.Y.Z it fails and sets REF_ERR and
# its hint REF_FIX
REF='' REF_ERR='' REF_FIX=''
default_reference() {
  local ver='' f=images/$1/VERSION where
  REF='' REF_ERR='' REF_FIX=''
  { IFS= read -r ver <"$2/$f"; } 2>/dev/null || true
  # a CRLF file: CI drops the CR as well, so the tag has none
  ver=${ver%$'\r'}
  if [[ $ver =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    REF=$(image_repo "$(key_default image "$1")"):$ver
    return 0
  fi
  if [ "$2" = "$BASE_DIR" ]; then
    where=sbx-base/$f REF_FIX="run '$RUN update --base'"
  else
    where="$f of the fetched base"
    REF_FIX='correct it in the base repo, or change base_ref'
  fi
  if [ -f "$2/$f" ]; then REF_ERR="$where holds '$ver', not a version X.Y.Z"
  else REF_ERR="$where is missing"
  fi
  return 1
}

# BI-01: the problem of build folder $1 without a Dockerfile, a value of the
# key build in section $2
dockerfile_missing() {
  problem "$1/Dockerfile missing" "add it, or change build in [$2]"
}

# BI-02: prints the version in the local tag of an image that is built from
# folder $1: the first line of its VERSION, without that file "custom"
build_version() {
  local ver=''
  [ ! -f "$1/VERSION" ] || { IFS= read -r ver <"$1/VERSION" || true; }
  ver=${ver//[[:space:]]/}
  echo "${ver:-custom}"
}

# BI-01, BI-02: sets SVC_CTX, SVC_DF, and the local tag SVC_IMAGE of service
# $1 from build folder $2; fails when the Dockerfile is missing (a problem
# when $3 = 1). The context of a folder below sbx-base/images/ is sbx-base/
build_folder() {
  local img=$1 b=${2%%+(/)} abs
  [ -n "$b" ] || b=/
  if [[ $b == /* ]]; then abs=$b; else abs=$PROJECT_DIR/$b; fi
  if [ ! -f "$abs/Dockerfile" ]; then
    ((!$3)) || dockerfile_missing "$b" "$img"
    return 1
  fi
  SVC_CTX[$img]=$abs SVC_DF[$img]=$abs/Dockerfile
  if [[ $(realpath -m -- "$abs") == "$(realpath -m -- "$BASE_DIR")"/images/?* ]]; then
    SVC_CTX[$img]=$BASE_DIR
  fi
  SVC_IMAGE[$img]=localhost/sbx-$img:$NAME-$(build_version "$abs")
}

# IL-03: succeeds when pull policy $1 checks the registry again and again, so
# it asks for a moving tag; a digest never changes and would make it useless
moving_policy() {
  [[ $1 == @(always|daily|weekly|every_*) && $1 =~ $PULL_POLICY_RE ]]
}

# IM-03, IM-04: sets the SVC_* values of every service. $1 = check (up,
# validate): invalid keys and malformed records are problems, a lock that
# differs from the key or the base warns; build: keys only; prefetch: as
# build, but a missing Dockerfile below sbx-base/ is no problem; else an
# invalid key counts as unset and a malformed record is skipped
resolve_images() {
  local mode=${1-} keys=0 pair img var v b on=0 strict base abs ref lock warns
  [[ $mode != check && $mode != build && $mode != prefetch ]] || keys=1
  [ "$(setting enabled off broker)" != on ] || on=1
  read_lock "$mode"
  warn_hold
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*} var=${pair#*:}
    SVC_CTX[$img]='' SVC_DF[$img]=''
    v=$(setting pull_policy missing "$img")
    if [[ ! $v =~ $PULL_POLICY_RE ]]; then
      ((!keys)) || problem "[$img] pull_policy '$v' is invalid; use always, never, missing, build, daily, weekly, or every_<duration>"
      v=missing
    fi
    SVC_PULL[$img]=$v
    # step 1: the caller's variable ignores build and the lock
    if [ -n "${USER_IMAGES[$var]-}" ]; then
      SVC_IMAGE[$img]=${USER_IMAGES[$var]} SVC_STEP[$img]=env
      continue
    fi
    v=$(setting image '' "$img")
    if [[ $v == *[[:space:]]* ]]; then
      ((!keys)) || bad_image_key "$img" "$v"
      v=''
    fi
    b=$(setting build '' "$img")
    if [ -z "$b" ] && ((keys)) && { [ -n "${PCONF[$img.build]+x}" ] || [ -n "${CONF[$img.build]+x}" ]; }; then
      problem "[$img] build '' is invalid; use a folder that holds a Dockerfile"
    fi
    # step 2: a build; the Dockerfile of the broker counts only with it on
    strict=$keys
    [ "$img" != broker ] || ((on)) || strict=0
    # CM-05: before the fetch of update --rebuild, the new base may add a
    # Dockerfile in sbx-base/ or a folder below it; check_new_build_folders
    # checks the fetched one
    if [ "$mode" = prefetch ] && [ -n "$b" ]; then
      abs=$b base=$(realpath -m -- "$BASE_DIR")
      [[ $abs == /* ]] || abs=$PROJECT_DIR/$abs
      abs=$(realpath -m -- "$abs")
      [[ $abs != "$base" && $abs != "$base"/* ]] || strict=0
    fi
    if [ -n "$b" ] && build_folder "$img" "$b" "$strict"; then
      SVC_STEP[$img]=build
      [ -z "$v" ] || SVC_IMAGE[$img]=$v
      continue
    fi
    # step 3: the image key or the default, pinned by its lock record
    SVC_STEP[$img]=published
    ref=${v:-$(key_default image "$img")} lock=${LOCK_REF[$var]-} warns=0
    SVC_IMAGE[$img]=$ref
    [ -n "$lock" ] || continue
    if [ "$mode" = check ] && { ((on)) || [ "$img" != broker ]; }; then warns=1; fi
    if moving_policy "${SVC_PULL[$img]}"; then
      # IL-03: not locked; a record is left from before the key was set
      ((!warns)) || check_warn "$var" \
        "IMAGES.lock pins $lock, but pull_policy is ${SVC_PULL[$img]}; using $ref" \
        "run '$RUN update --images'"
    elif [ "$lock" = "$ref" ] && [ -n "$v" ]; then
      SVC_IMAGE[$img]=${LOCK_PIN[$var]}
    elif [ -z "$v" ] && [ "$(image_repo "$lock")" = "$(image_repo "$ref")" ]; then
      # UP-A2: the default image stays locked when the base has another
      # version, so an update of the base alone recreates no container
      SVC_IMAGE[$img]=${LOCK_PIN[$var]}
      ((warns)) || continue
      if ! default_reference "$img" "$BASE_DIR"; then
        check_warn "$var" "$REF_ERR" "$REF_FIX"
      elif [ "$lock" != "$REF" ]; then
        check_warn "$var" "IMAGES.lock pins $lock, not $REF of sbx-base/; using the locked image" \
          "run '$RUN update --images'"
      fi
    elif ((warns)); then
      check_warn "$var" "IMAGES.lock pins $lock, not $ref" "run '$RUN update --images'"
    fi
  done
  warn_flush
  IMAGES_RESOLVED=1
}

# BI-03: writes the Compose override of the services to OVERRIDE in a temp
# folder, removed at exit: image, pull_policy, and build of each service, and
# working_dir of the agent when set; the broker only when $1 = on. It is JSON
# (valid YAML) built with jq; $ is doubled, as Compose interpolates. A
# failure dies, or leaves OVERRIDE empty with OVERRIDE_LAX (override_failed)
OVERRIDE='' OVERRIDE_DIR='' OVERRIDE_LAX=0
write_override() {
  local pair img base_image svcs='{}'
  ((IMAGES_RESOLVED)) || resolve_images
  command -v jq >/dev/null || { override_failed "jq not found" "$TOOL_FIX"; return 0; }
  if [ -z "$OVERRIDE_DIR" ]; then
    OVERRIDE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sbxctr.XXXXXX") || {
      OVERRIDE_DIR=''
      override_failed "cannot create a temp folder for the compose override" \
        "check that you can write to ${TMPDIR:-/tmp}"
      return 0
    }
    lock_traps
  fi
  OVERRIDE=$OVERRIDE_DIR/compose.override.yaml
  base_image=$(setting base_image '' agent)
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*}
    [ "$img" != broker ] || [ "$1" = on ] || continue
    # O33: agent build args are the UID and GID of compose_env, BASE_IMAGE
    # only when set
    svcs=$(jq -n --argjson s "$svcs" --arg n "$img" \
      --arg image "${SVC_IMAGE[$img]}" --arg pull "${SVC_PULL[$img]}" \
      --arg step "${SVC_STEP[$img]}" --arg ctx "${SVC_CTX[$img]}" \
      --arg df "${SVC_DF[$img]}" --arg base "$base_image" --arg wd "$WORKING_DIR" '
      def esc: gsub("\\$"; "$$");
      def args: {AGENT_UID: "1000", AGENT_GID: "1000"} +
        if $base == "" then {} else {BASE_IMAGE: ($base | esc)} end;
      def build: {context: ($ctx | esc), dockerfile: ($df | esc)} +
        if $n == "agent" then {args: args} else {} end;
      $s + {($n): ({image: ($image | esc), pull_policy: ($pull | esc)} +
        if $step == "build" then {build: build} else {} end +
        if $n == "agent" and $wd != "" then {working_dir: ($wd | esc)} else {} end)}') ||
      { override_failed "cannot build the compose override" "run '$RUN doctor' to check jq"; return 0; }
  done
  jq -n --argjson s "$svcs" '{services: $s}' >"$OVERRIDE" ||
    { override_failed "cannot write $OVERRIDE" "check the free space of its folder"; return 0; }
}

# BI-03: an override that cannot be written dies, except with OVERRIDE_LAX
# (stop, down, ps): they must work on a broken setup, so that a running
# broker can be stopped; they warn and run Compose without the override. $2
# is the hint
override_failed() {
  ((OVERRIDE_LAX)) || die "$1" "$2"
  warn "$1; running without the image override" "$2"
  OVERRIDE=''
}

# Removes the override folder of write_override, if any
remove_override() {
  [ -z "$OVERRIDE_DIR" ] || rm -rf -- "$OVERRIDE_DIR"
  OVERRIDE_DIR='' OVERRIDE=''
}

# BI-04: sets BUILD_SVCS to the services with a build key, the broker only
# with it on; none is the usage error of build (DF9)
BUILD_SVCS=()
build_services() {
  local pair img
  BUILD_SVCS=()
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*}
    [ "$img" != broker ] || [ "$BROKER" = on ] || continue
    [ "${SVC_STEP[$img]}" != build ] || BUILD_SVCS+=("$img")
  done
  ((${#BUILD_SVCS[@]} == 0)) || return 0
  if [[ $CMD_NAME == pm\ * ]]; then CMD_NAME='pm build'; else CMD_NAME=build; fi
  # UP-A5: --build is often tried to get newer images, which update does
  uerr 'nothing to build; the images are published ones' \
    "run '$RUN update' to get newer images, or set build in [agent], [proxy], or [broker] of sbxctr.toml"
}

# Prints the image reference of compose service $1 in the merged config
compose_image() {
  local json
  command -v jq >/dev/null || die "jq not found" "$TOOL_FIX"
  json=$(compose_config) || die "$(config_error)" "$CONFIG_HINT"
  jq -r --arg s "$1" '.services[$s].image // ""' <<<"$json"
}

# UQ-11: the short form of the digest of pin $1: its first 7 hex digits
short_digest() {
  local d=${1##*@sha256:}
  echo "${d:0:7}"
}

# The repository of image reference $1: without its tag or digest
image_repo() {
  local ref=${1%%@*} last
  last=${ref##*/}
  [[ $last != *:* ]] || ref=${ref%:*}
  echo "$ref"
}

# --- image check and lock (IL, RD, LF) ---

# RD-01: the first Podman whose API looks up the digest of an image in its
# registry
readonly PODMAN_MIN=6.2

# Set by check_images, per image that can be locked: the reference (IL-01,
# IL-02), the pin <repo>@sha256:<hex>, and for a changed image the build
# dates (YYYY-MM-DD, or empty) of the locked and the new digest
declare -A IMG_REF=() IMG_PIN=() IMG_OLD_DATE=() IMG_NEW_DATE=()
# Per image: Skipped, Unlocked, Up to date, Rebuilt (the same reference with
# another digest), or Outdated (another reference); and why it is Skipped
declare -A IMG_STATE=() IMG_WHY=()
# The error of a failed lookup of the digests (UQ-08)
IMG_ERR=''

# Sets RUNTIME to the runtime key, podman or docker; another value dies
RUNTIME=''
read_runtime() {
  RUNTIME=$(setting runtime podman)
  [[ $RUNTIME == podman || $RUNTIME == docker ]] ||
    die "runtime is '$RUNTIME'; use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)"
}

# PV-04: prints the version of the Podman server, which on macOS runs in the
# Podman machine and answers the registry requests, else that of the client
podman_version() {
  local v
  v=$(podman version --format '{{.Server.Version}}' 2>/dev/null) || v=''
  if [[ $v =~ [0-9]+(\.[0-9]+)+ ]]; then echo "${BASH_REMATCH[0]}"
  else tool_version podman
  fi
}

# Text that the caller of check_images adds to the hint of an old Podman:
# another way that needs no lookup
CHECK_ALT=''

# Makes Compose ask the engine of the runtime key. A Podman that cannot look
# up digests dies here, as its own error is only "Not Found" (PV-02)
export_check_engine() {
  local v
  read_runtime
  [ "$RUNTIME" = podman ] || return 0
  command -v podman >/dev/null || die "podman not found" "$TOOL_FIX"
  v=$(podman_version)
  version_ge "$v" "$PODMAN_MIN" ||
    die "podman ${v:-of unknown version} cannot look up image digests; $PODMAN_MIN or later is needed" \
      "$(install_fix "podman $PODMAN_MIN or later")$CHECK_ALT"
  export_podman_host
}

# RD-01: prints "<image>TAB<repo>@<digest>" for each entry of IMG_REF, in the
# repository form of Compose, with one request to the engine and no download.
# A failure prints the last line of the error instead and returns 1. The body
# is a subshell, so its trap does not replace the traps of the command
image_digests() (
  local tmp img found err rc=0
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/sbxctr.XXXXXX") || {
    echo "cannot create a temp folder in ${TMPDIR:-/tmp}"
    exit 1
  }
  trap 'rm -rf -- "$tmp"' EXIT
  # the name of the caller's project does not matter here; $ is doubled, as
  # Compose interpolates
  unset COMPOSE_PROJECT_NAME
  for img in "${!IMG_REF[@]}"; do
    printf '%s\t%s\n' "$img" "${IMG_REF[$img]}"
  done | jq -Rn '{name: "sbxctr", services: ([inputs | split("\t")
    | {(.[0]): {image: (.[1] | gsub("\\$"; "$$"))}}] | add)}' >"$tmp/compose.yaml"
  COMPOSE_FILE=$tmp/compose.yaml docker-compose config \
    --resolve-image-digests --format json >"$tmp/out" 2>"$tmp/err" || rc=1
  if ((rc)); then
    err=$(<"$tmp/err")
    err=${err##*$'\n'}
    echo "${err:-docker-compose config failed}"
    exit 1
  fi
  for img in "${!IMG_REF[@]}"; do
    found=$(jq -r --arg s "$img" '.services[$s].image // ""' "$tmp/out") || found=''
    if [[ ! $found =~ @sha256:[0-9a-f]{64}$ ]]; then
      echo "docker-compose returned no digest for ${IMG_REF[$img]}"
      exit 1
    fi
    printf '%s\t%s%s\n' "$img" "$(image_repo "$found")" "${BASH_REMATCH[0]}"
  done
)

# RD-02: prints the build date YYYY-MM-DD of pin $1 from the first platform
# entry that has one; an attestation entry has the platform unknown. Prints
# nothing on a failure: an image without a date is no error
image_date() {
  local d
  d=$(podman manifest inspect "$1" 2>/dev/null | jq -r 'first(.manifests[]?
    | select(.platform.os != "unknown")
    | .annotations["org.opencontainers.image.created"] // empty)' 2>/dev/null) || return 0
  [[ ! $d =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2} ]] || echo "${BASH_REMATCH[0]}"
}

# IL-03: prints why the image $1 of variable $2 is not locked, or nothing
unlocked_reason() {
  local v pull
  v=$(setting image '' "$1") pull=$(setting pull_policy missing "$1")
  if [ -n "${USER_IMAGES[$2]-}" ]; then echo "set by $2"
  elif [ -n "$(setting build '' "$1")" ]; then echo 'built locally'
  elif [[ $v == localhost/* ]]; then echo 'local image'
  elif [[ $v == *@* ]]; then echo 'already has a digest'
  elif moving_policy "$pull"; then echo "pull_policy is $pull"
  fi
}

# RD-01, RD-02: compares IMAGES.lock with the registry for the images of base
# folder $1 (sbx-base/ or a fetched snapshot) and sets the IMG_* values, also
# of the broker while it is off (IL-04). Downloads and changes nothing. A
# failed lookup sets IMG_ERR and returns 1; a wrong setup dies
check_images() {
  local pair img var v out pin
  IMG_REF=() IMG_PIN=() IMG_OLD_DATE=() IMG_NEW_DATE=()
  IMG_STATE=() IMG_WHY=() IMG_ERR=''
  # the check repairs a malformed lock, so a bad record is no error here
  read_lock
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*} var=${pair#*:}
    v=$(unlocked_reason "$img" "$var")
    if [ -n "$v" ]; then
      IMG_STATE[$img]=Skipped IMG_WHY[$img]=$v
      continue
    fi
    v=$(setting image '' "$img")
    [[ $v != *[[:space:]]* ]] || bad_image_key "$img" "$v"
    if [ -z "$v" ]; then
      default_reference "$img" "$1" || die "$REF_ERR" "$REF_FIX"
      v=$REF
    fi
    IMG_REF[$img]=$v
  done
  ((${#IMG_REF[@]})) || return 0
  command -v docker-compose >/dev/null || die "docker-compose not found" "$TOOL_FIX"
  command -v jq >/dev/null || die "jq not found" "$TOOL_FIX"
  export_check_engine
  out=$(image_digests) || { IMG_ERR=$out; return 1; }
  while IFS=$'\t' read -r img pin; do IMG_PIN[$img]=$pin; done <<<"$out"
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*} var=${pair#*:}
    [ -n "${IMG_REF[$img]-}" ] || continue
    pin=${IMG_PIN[$img]} v=${LOCK_PIN[$var]-}
    if [ -z "$v" ]; then IMG_STATE[$img]=Unlocked
    elif [ "${LOCK_REF[$var]}" != "${IMG_REF[$img]}" ]; then IMG_STATE[$img]=Outdated
    elif [ "${v##*@}" != "${pin##*@}" ]; then IMG_STATE[$img]=Rebuilt
    else IMG_STATE[$img]='Up to date'; continue
    fi
    IMG_NEW_DATE[$img]=$(image_date "$pin")
    [ -z "$v" ] || IMG_OLD_DATE[$img]=$(image_date "$v")
  done
}

# Succeeds when the record of variable $1 stays although its image is Skipped:
# a variable of the environment holds for one command only (IL-03)
keeps_record() { [ -n "${USER_IMAGES[$1]-}" ] && [ -n "${LOCK_PIN[$1]-}" ]; }

# LF-01, LF-03: writes sbx-local/IMAGES.lock from the values of check_images,
# by a rename, so that no other command reads half a file. Another Skipped
# image than that of keeps_record gets no record. $1 is what the command has
# already done, for the error
write_lock() {
  local pair img var tmp=$LOCK_FILE.new text='# sbxctr image lock'
  local fix='check that you can write to sbx-local/'
  [ -z "${1-}" ] || fix+=", then run '$RUN update --images'"
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*} var=${pair#*:}
    if [ -n "${IMG_PIN[$img]-}" ]; then
      text+=$'\n'$var$'\t'${IMG_REF[$img]}$'\t'${IMG_PIN[$img]}
    elif keeps_record "$var"; then
      text+=$'\n'$var$'\t'${LOCK_REF[$var]}$'\t'${LOCK_PIN[$var]}
    fi
  done
  if ! printf '%s\n' "$text" >"$tmp" || ! mv -f -- "$tmp" "$LOCK_FILE"; then
    rm -f -- "$tmp" 2>/dev/null || true
    die "cannot write $LOCK_FILE${1:+; $1}" "$fix"
  fi
}

# --- broker settings (CFG-10, CFG-11, CFG-21) ---

BROKER=off
DEFAULT_GH_PERMS=contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read

broker_is_on() {
  local v
  v=$(setting enabled off broker)
  case $v in
    on) return 0 ;;
    off) return 1 ;;
    *) die "[broker] enabled is '$v'; use \"on\" or \"off\"" ;;
  esac
}

# Dies for a command that needs the broker while it is off
broker_off() {
  die 'the broker is off' 'set [broker] enabled = "on" in sbxctr.toml or config.toml'
}

# Prints the permissions JSON for the list $1 of name:level pairs
parse_perms() {
  local list=$1 item seen_perm=,
  local -a items
  if [[ $list == ,* || $list == *, || $list == *,,* ]]; then
    die "gh_apps_token_perms '$list' has an empty entry; use name:level pairs separated by ','"
  fi
  IFS=, read -ra items <<<"$list"
  for item in "${items[@]}"; do
    [[ $item =~ ^([a-z_]+):(read|write|admin)$ ]] ||
      die "gh_apps_token_perms entry '$item' is invalid; use name:level with level read, write, or admin"
    [[ $seen_perm != *",${BASH_REMATCH[1]},"* ]] ||
      die "gh_apps_token_perms lists '${BASH_REMATCH[1]}' twice" 'remove one of them'
    seen_perm+=${BASH_REMATCH[1]},
  done
  command -v jq >/dev/null || die "jq not found" "$TOOL_FIX"
  jq -nc '$ARGS.positional | map(split(":") | {(.[0]): .[1]}) | add' \
    --args "${items[@]}"
}

# Succeeds if $1 is a number from $2 to $3; the length test comes first so a
# long digit string cannot overflow the arithmetic
in_range() {
  local n=${1##+(0)}
  [[ $1 =~ ^[0-9]+$ ]] && ((${#n} <= 5)) && ((10#${n:-0} >= $2 && 10#${n:-0} <= $3))
}

# The setting problems found by load_proxy_settings, load_broker_settings,
# and broker_preflight
BR_PROBLEMS=()

# Records problem $1 with its hint $2, if $1 does not end with the step; $1 of
# br_try can hold both (join_fix)
br_problem() { BR_PROBLEMS+=("$(join_fix "$@")"); }

# Runs the command in a subshell, since it may die; on success its output goes
# to BR_OUT, on failure its message (without the program name) is a problem
br_try() {
  local out
  if out=$(DIE_WHOLE=1 "$@" 2>&1); then BR_OUT=$out; return 0; fi
  br_problem "${out#"$PROG": }"
  return 1
}

# Sets PROXY_TIMEOUT, the bound of the proxy health wait; records an invalid
# value in BR_PROBLEMS and goes on with the default
load_proxy_settings() {
  local v
  v=$(setting proxy_timeout 60 proxy)
  if in_range "$v" 10 600; then
    PROXY_TIMEOUT=$((10#$v))
  else
    br_problem "proxy_timeout '$v' is invalid; use a number of seconds from 10 to 600"
    PROXY_TIMEOUT=60
  fi
}

# Sets the BR_* variables from the settings; records every invalid value in
# BR_PROBLEMS and goes on with a default for it
load_broker_settings() {
  local v refresh_ok=1
  BR_CLIENT_ID=$(setting gh_apps_client_id '' broker)
  [ -n "$BR_CLIENT_ID" ] ||
    br_problem "gh_apps_client_id is not set" "set it in [broker] of $(user_config_path)"
  BR_INSTALL_ID=$(setting gh_apps_installation_id '' broker)
  [[ $BR_INSTALL_ID =~ ^[0-9]+$ ]] ||
    br_problem "gh_apps_installation_id '$BR_INSTALL_ID' is not a number" \
      "set it in [broker] of $(user_config_path)"
  BR_REPOS=$(setting gh_apps_token_repos '' broker)
  # CFG-10, AD-80: required, so a token never covers repos nobody chose
  if [ -z "$BR_REPOS" ]; then
    br_problem '[broker] gh_apps_token_repos is not set' \
      'list the repos the token may use, for example gh_apps_token_repos = "repo1,repo2" under [broker] in sbxctr.toml'
  elif ! [[ $BR_REPOS =~ ^[A-Za-z0-9._-]+(,[A-Za-z0-9._-]+)*$ && ,$BR_REPOS, != *,.,* &&
    ,$BR_REPOS, != *,..,* ]]; then
    br_problem "gh_apps_token_repos '$BR_REPOS' is invalid; use repo names separated by ','"
  fi
  BR_PERMS_JSON='{}'
  if br_try parse_perms "$(setting gh_apps_token_perms "$DEFAULT_GH_PERMS" broker)"; then
    BR_PERMS_JSON=$BR_OUT
  fi
  v=$(setting broker_refresh 2700 broker)
  if in_range "$v" 300 3300; then
    BR_REFRESH=$((10#$v))
  else
    br_problem "broker_refresh '$v' is invalid; use a number of seconds from 300 to 3300"
    BR_REFRESH=2700 refresh_ok=0
  fi
  if opt_set --max-runtime; then BR_MAX_RUNTIME=${OPTS[--max-runtime]}
  else BR_MAX_RUNTIME=$(setting broker_max_runtime 4h broker)
  fi
  [[ $BR_MAX_RUNTIME == 0 || ( $BR_MAX_RUNTIME =~ ^[0-9]+[smhd]?$ && ! $BR_MAX_RUNTIME =~ ^0+[smhd]?$ ) ]] ||
    br_problem "broker_max_runtime '$BR_MAX_RUNTIME' is invalid; use a nonzero number with optional s, m, h, or d, or 0 for no limit"
  if opt_set --revoke-grace; then v=${OPTS[--revoke-grace]}
  else v=$(setting broker_revoke_grace 600 broker)
  fi
  BR_REVOKE_GRACE=600
  # The upper bound depends on broker_refresh; skip it when that is invalid
  if ((refresh_ok)); then
    if in_range "$v" 60 $((3600 - BR_REFRESH - 60)); then
      BR_REVOKE_GRACE=$((10#$v))
    else
      br_problem "broker_revoke_grace '$v' is invalid; use whole seconds from 60 to $((3600 - BR_REFRESH - 60)) (3600 - broker_refresh - 60, with broker_refresh $BR_REFRESH)"
    fi
  fi
  v=$(setting broker_key_timeout 120 broker)
  if in_range "$v" 10 600; then
    BR_KEY_TIMEOUT=$((10#$v))
  else
    br_problem "broker_key_timeout '$v' is invalid; use a number of seconds from 10 to 600"
    BR_KEY_TIMEOUT=120
  fi
  BR_KEY_FILE=$(setting gh_apps_key_file "$HOME/.config/sbxctr/gh-app.pem.age" broker)
  BR_IDENTITY=$(setting age_identity '' broker)
}

# Sets placeholder BR_* values for commands that start no broker (stop, down,
# ps, build, proxy-restart), so compose.broker.yaml still interpolates
broker_placeholders() {
  BR_CLIENT_ID=- BR_INSTALL_ID=0 BR_REPOS=- BR_PERMS_JSON='{}' BR_REFRESH=2700
  BR_MAX_RUNTIME=4h BR_REVOKE_GRACE=600 BR_KEY_TIMEOUT=120
}

# Checks before up, start, and broker-restart (CFG-21, PRX-07); records every
# problem in BR_PROBLEMS; $1 = host skips squid.conf, which is a base file
broker_preflight() {
  local update="run '$RUN update --base'" hint
  hint=$update
  if [ "${1-}" = host ]; then
    : # update --rebuild checks it in pm up, after the swap
  elif [ -f "$LOCAL_DIR/squid.conf" ] || [ -f "$BASE_DIR/squid.conf" ]; then
    resolve squid.conf
    [[ $EFF_REL != sbx-local/* ]] ||
      hint="add the listener of the base file; see '$RUN diff squid.conf'"
    grep -Eq '^http_port 127\.0\.0\.1:3129 name=broker' "$EFF" ||
      br_problem "$EFF_REL has no broker listener (http_port 127.0.0.1:3129 name=broker)" "$hint"
  else
    br_problem "squid.conf missing in sbx-base/ and sbx-local/" "$update"
  fi
  if [ ! -f "$BR_KEY_FILE" ] || [ ! -r "$BR_KEY_FILE" ]; then
    br_problem "key file $BR_KEY_FILE is not a readable file" \
      'set gh_apps_key_file in [broker] (see docs/github-app-setup.md)'
  fi
  [ -z "$BR_IDENTITY" ] || { [ -f "$BR_IDENTITY" ] && [ -r "$BR_IDENTITY" ]; } ||
    br_problem "age identity $BR_IDENTITY is not a readable file" 'check age_identity in [broker]'
  command -v age >/dev/null ||
    br_problem 'age not found' 'install it to decrypt the GitHub App key'
  if [ -n "$BR_IDENTITY" ] && grep -q 'AGE-PLUGIN-YUBIKEY' "$BR_IDENTITY" 2>/dev/null; then
    command -v age-plugin-yubikey >/dev/null ||
      br_problem "age-plugin-yubikey not found; $BR_IDENTITY needs it to decrypt the GitHub App key" \
        'install age-plugin-yubikey'
  fi
}

# The one check of the settings, used by up, start, broker-restart,
# broker-check, and config validate: $1 is status for status lines (OUT-08),
# the other arguments name the parts (proxy, broker, preflight). Prints each
# problem with its hint and fails if there is one; sets the variables.
check_settings() {
  local label=$1 p
  shift
  BR_PROBLEMS=()
  for p; do
    case $p in
      proxy) load_proxy_settings ;;
      broker) load_broker_settings ;;
      preflight) broker_preflight ;;
      # update --rebuild before the swap: the preflight without squid.conf
      host) broker_preflight host ;;
    esac
  done
  if [ "$label" = status ]; then
    for p in ${BR_PROBLEMS[@]+"${BR_PROBLEMS[@]}"}; do
      split_fix "$p"
      st_line err settings Error "$ERR_MSG" "$ERR_HINT"
    done
  else
    print_messages error ${BR_PROBLEMS[@]+"${BR_PROBLEMS[@]}"}
  fi
  [ "${#BR_PROBLEMS[@]}" -eq 0 ]
}


# --- lifecycle lock (CMD-33) ---

# The lock is a directory with the owner PID in its file "pid"; a recovery
# claim is the sibling directory "<lock>.recover". Nothing is ever deleted
# recursively
LOCK_DIR=''

lock_hint() {
  echo "if no lifecycle command runs, remove $1 by hand and run the command again"
}

# Succeeds if process $1 runs; fails with 1 only when the process is
# confirmed missing, and with 2 when the answer is unclear (no valid PID, a
# permission error, a failing or contradicting probe). Missing means: kill -0
# reports "No such process" (ESRCH), and a working ps (it lists this shell)
# does not list the PID. Any other failure of either probe is not "dead"
pid_alive() {
  local pid=$1 err out self
  [[ $pid =~ ^[0-9]+$ ]] && ((10#$pid > 0)) || return 2
  pid=$((10#$pid))
  err=$(LC_ALL=C kill -0 "$pid" 2>&1) || {
    [[ $err == *"No such process"* ]] || return 2
    out=$(LC_ALL=C ps -p "$pid" -o pid= 2>/dev/null) || out=
    self=$(LC_ALL=C ps -p "$$" -o pid= 2>/dev/null) || self=
    [[ ${self//[[:space:]]/} == "$$" ]] || return 2
    [[ -z ${out//[[:space:]]/} ]] || return 2
    return 1
  }
  return 0
}

# Takes over the lock $1 of a dead owner. Returns when the caller should try
# mkdir again; dies when the lock is live or its state is unclear. The claim
# directory $1.recover lies outside the lock, so one command recovers at a
# time and the claim outlives the lock it removes
recover_lock() {
  local dir=$1 claim=$1.recover pid='' pid2 st=0 i e
  for ((i = 0; i < 3; i++)); do
    [ -d "$dir" ] || return 0
    pid=$(cat "$dir/pid" 2>/dev/null) || pid=
    [ -z "$pid" ] || break
    sleep 1
  done
  [ -d "$dir" ] || return 0
  [ -n "$pid" ] || die "lock $dir has no owner PID" "$(lock_hint "$dir")"
  pid_alive "$pid" || st=$?
  case $st in
    0) die "another lifecycle command is running (PID $pid)" \
      'wait until it ends, then run the command again' ;;
    2) die "cannot tell whether the owner of lock $dir (PID '$pid') still runs" "$(lock_hint "$dir")" ;;
  esac
  while IFS= read -r e; do
    [ "$e" = pid ] || die "lock $dir holds the unexpected entry '$e'" "$(lock_hint "$dir")"
  done < <(ls -A "$dir" 2>/dev/null)
  if ! mkdir "$claim" 2>/dev/null; then
    for ((i = 0; i < 20; i++)); do
      [ -d "$claim" ] || return 0
      sleep 1
    done
    die "recovery claim $claim is abandoned" \
      'if no lifecycle command runs, remove it by hand and run the command again'
  fi
  # the claim is ours: confirm that the owner is still the dead one
  pid2=$(cat "$dir/pid" 2>/dev/null) || pid2=
  st=0
  pid_alive "$pid2" || st=$?
  if [ "$pid2" = "$pid" ] && [ "$st" -eq 1 ]; then
    if ! { rm -f "$dir/pid" && rmdir "$dir"; }; then
      rmdir "$claim" 2>/dev/null || true
      die "cannot remove the stale lock $dir" "$(lock_hint "$dir")"
    fi
  fi
  rmdir "$claim" || die "cannot remove the recovery claim $claim"
}

# Removes the lock if this process owns it
release_lock() {
  local dir=$LOCK_DIR
  [ -n "$dir" ] || return 0
  LOCK_DIR=''
  [ "$(cat "$dir/pid" 2>/dev/null || true)" = "$$" ] || return 0
  rm -f "$dir/pid"
  rmdir "$dir" 2>/dev/null ||
    warn "cannot remove lock $dir" "$(lock_hint "$dir")"
}

# Removes the staging folders of keep (KP-11) and the compose override
# (BI-03), and releases the lock, at exit; a further signal must not stop it
on_exit() {
  trap '' INT TERM
  keep_clean || true
  remove_override
  release_lock
}

# EXIT runs on_exit (also after die); a signal ends the command
lock_traps() {
  trap on_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

acquire_lock() {
  local dir=$LOCAL_DIR/.lifecycle.lock i
  mkdir -p "$LOCAL_DIR"
  for ((i = 0; i < 5; i++)); do
    if mkdir "$dir" 2>/dev/null; then
      if ! echo "$$" >"$dir/pid"; then
        rmdir "$dir" 2>/dev/null || true
        die "cannot write $dir/pid"
      fi
      LOCK_DIR=$dir
      lock_traps
      return 0
    fi
    [ -d "$LOCAL_DIR" ] || die "$LOCAL_DIR missing"
    recover_lock "$dir"
  done
  die "cannot take the lock $dir" "$(lock_hint "$dir")"
}

# --- broker state and waits (CMD-31, CMD-32) ---

# Reads the state file, the socket, and broker-health in one exec: "<file
# state> <socket 0|1> <health 0|1>"; a missing state file counts as init
readonly BROKER_PROBE='s=$(cat /tmp/broker/state 2>/dev/null) || s=init; k=0; [ -S /run/broker/token.sock ] && k=1; h=1; broker-health >/dev/null 2>&1 && h=0; echo "$s $k $h"'

# Sets BSTATE to none, init, waiting, minting, serving, or stale. A failed
# probe of a running broker is tried three times, then dies with the log hint
BSTATE=''
broker_state() {
  local out s k h i id
  for ((i = 1; i <= 3; i++)); do
    if out=$(docker-compose exec -T broker sh -c "$BROKER_PROBE" </dev/null 2>/dev/null); then
      read -r s k h <<<"$out"
      case $s in
        init | waiting | minting) BSTATE=$s ;;
        serving)
          if [ "${k:-0}" != 1 ]; then BSTATE=minting
          elif [ "${h:-1}" = 0 ]; then BSTATE=serving
          else BSTATE=stale
          fi ;;
        *) die "the broker reports the unknown state '$s'; see 'podman logs $NAME.broker'" ;;
      esac
      return 0
    fi
    # an empty answer means no running container; a failing ps is an error
    if id=$(docker-compose ps -q broker </dev/null 2>/dev/null) && [ -z "$id" ]; then
      BSTATE=none
      return 0
    fi
    ((i == 3)) || sleep 1
  done
  die "cannot read the broker state; see 'podman logs $NAME.broker'; is podman.socket active (systemctl --user start podman.socket)?"
}

# Stops the broker and dies with the log hint
broker_wait_failed() {
  docker-compose stop broker || true
  die "$1; see 'podman logs $NAME.broker'"
}

# Polls (BSTATE is current) until the broker is in state $1, waiting or
# serving, for at most BR_KEY_TIMEOUT seconds; none means it died
wait_broker() {
  local want=$1 deadline
  deadline=$(($(date +%s) + BR_KEY_TIMEOUT))
  while :; do
    [ "$BSTATE" != "$want" ] || return 0
    [ "$BSTATE" != none ] || die "the broker is not running; see 'podman logs $NAME.broker'"
    if [ "$want" = waiting ]; then
      case $BSTATE in
        minting | serving | stale) die "the broker is $BSTATE and does not wait for a key; see 'podman logs $NAME.broker'" ;;
      esac
    fi
    (($(date +%s) < deadline)) ||
      broker_wait_failed "the broker did not reach $want within ${BR_KEY_TIMEOUT}s"
    sleep 1
    broker_state
  done
}

# Polls the health of the proxy before the broker or the agent is used, for
# at most PROXY_TIMEOUT seconds; Podman only (docker: open point, dev-faq)
wait_proxy() {
  local deadline
  command -v podman >/dev/null || die "podman not found"
  deadline=$(($(date +%s) + PROXY_TIMEOUT))
  until podman healthcheck run "$NAME.proxy" >/dev/null 2>&1; do
    (($(date +%s) < deadline)) ||
      die "the proxy is not healthy within ${PROXY_TIMEOUT}s; see 'podman logs $NAME.proxy', or raise proxy_timeout"
    sleep 1
  done
}

# Starts the proxy (up) and waits for its health; compose would wait on the
# health without a bound, so the wait is bounded here. UP_BUILD holds
# --build for up --build (BI-05), so a service builds before it starts
UP_BUILD=()
proxy_up() {
  docker-compose up -d ${UP_BUILD[@]+"${UP_BUILD[@]}"} proxy
  wait_proxy
}

# Starts the proxy (start) and waits for its health
proxy_start() {
  docker-compose start proxy
  wait_proxy
}

# Process IDs and the FIFO folder of the running key transfer
KEY_PIDS=()
KEY_DIR=''

# True while $1 is a running background job of this shell; jobs lists only
# children that bash has not reaped, so a reused PID never matches
key_pid_running() {
  local p
  for p in $(jobs -pr); do
    [ "$p" != "$1" ] || return 0
  done
  return 1
}

# Sends TERM to the two key-transfer processes (only these PIDs)
term_key_transfer() {
  local p
  for p in ${KEY_PIDS[@]+"${KEY_PIDS[@]}"}; do
    kill "$p" 2>/dev/null || true
  done
}

# Ends the key transfer: TERM, up to 2 s of grace, KILL for what still runs,
# then removes the FIFO and its empty folder; a failed removal warns and
# returns 1, and the caller decides (an interrupt still stops the broker, a
# normal end fails)
end_key_transfer() {
  local p i left rc=0
  term_key_transfer
  for ((i = 0; i < 10; i++)); do
    left=0
    for p in ${KEY_PIDS[@]+"${KEY_PIDS[@]}"}; do
      ! key_pid_running "$p" || left=1
    done
    ((left)) || break
    sleep 0.2
  done
  for p in ${KEY_PIDS[@]+"${KEY_PIDS[@]}"}; do
    ! key_pid_running "$p" || kill -KILL "$p" 2>/dev/null || true
  done
  for p in ${KEY_PIDS[@]+"${KEY_PIDS[@]}"}; do
    wait "$p" 2>/dev/null || true
  done
  KEY_PIDS=()
  if [ -n "$KEY_DIR" ]; then
    { rm -f -- "$KEY_DIR/key" && rmdir -- "$KEY_DIR"; } || {
      warn "cannot remove the key transfer folder $KEY_DIR" "run 'rm -r $KEY_DIR'"
      rc=1
    }
    KEY_DIR=''
  fi
  return "$rc"
}

# Stops the broker and ends the key transfer on INT or TERM during the key
# load, then ends the command with 130 or 143; the EXIT trap releases the
# lock. The broker stops before the grace period of the processes; a failed
# stop warns with the recovery hint
key_load_interrupted() {
  trap '' INT TERM
  term_key_transfer
  docker-compose stop broker >/dev/null ||
    warn "cannot stop the broker; it may still wait for a key" \
      "see 'podman logs $NAME.broker', then run '$RUN stop'"
  end_key_transfer || true
  exit "$1"
}

# Decrypts the key on the host and sends it through a FIFO into the broker
# (KEY-03); on failure stops the broker and dies with $1, so no agent runs
# without it. Both processes run in the background and the shell waits with
# `wait`, so a trap for INT or TERM runs at once; a foreground pipeline would
# defer it until age ends
load_broker_key() {
  local -a age=(age -d)
  local ok=1
  [ -z "$BR_IDENTITY" ] || age+=(-i "$BR_IDENTITY")
  KEY_DIR=$(mktemp -d) || die "cannot create a folder for the key transfer"
  mkfifo "$KEY_DIR/key" || { end_key_transfer || true; die "cannot create the key transfer FIFO"; }
  trap 'key_load_interrupted 130' INT
  trap 'key_load_interrupted 143' TERM
  # <&0 keeps the terminal for age; an async command would get /dev/null
  (trap - INT; exec "${age[@]}" "$BR_KEY_FILE" >"$KEY_DIR/key") <&0 &
  KEY_PIDS=($!)
  docker-compose exec -T broker broker-load-key <"$KEY_DIR/key" &
  KEY_PIDS+=($!)
  wait "${KEY_PIDS[0]}" || ok=0
  wait "${KEY_PIDS[1]}" || ok=0
  KEY_PIDS=()
  end_key_transfer || ok=0
  if ((!ok)); then
    docker-compose stop broker || true
    die "$1"
  fi
  lock_traps
}

# Loads the key into the broker and waits until it serves
load_key_and_serve() {
  load_broker_key "$1"
  broker_state
  wait_broker serving
}

# Acts on the broker state BSTATE (not none) as CMD-31 says; $1 is the
# key-load failure message
settle_broker() {
  case $BSTATE in
    init) wait_broker waiting; load_key_and_serve "$1" ;;
    waiting) load_key_and_serve "$1" ;;
    minting) wait_broker serving ;;
    serving) ;;
    stale)
      docker-compose up -d --force-recreate --no-deps broker
      broker_state
      wait_broker waiting
      load_key_and_serve "$1" ;;
  esac
}

# Warns when a new broker run has no time limit
warn_no_runtime_limit() {
  [ "$BR_MAX_RUNTIME" != 0 ] ||
    warn "broker_max_runtime is 0: the broker runs without a time limit until it is stopped" \
      'set broker_max_runtime in [broker] or --max-runtime to a duration, such as 4h'
}

# Warns that explicit run options cannot change a reused broker
warn_reused_broker() {
  local o hint=''
  for o in --max-runtime --revoke-grace; do
    ! opt_set "$o" || hint+=" $o=${OPTS[$o]}"
  done
  [ -z "$hint" ] ||
    warn "the running broker keeps its settings" \
      "to apply${hint}, run '$RUN broker-restart$hint'"
}

# Starts the broker, loads the key when needed, and waits for serving (up)
broker_up() {
  proxy_up
  # --no-deps keeps compose from waiting on the proxy health again
  docker-compose up -d ${UP_BUILD[@]+"${UP_BUILD[@]}"} --no-deps broker
  broker_state
  [ "$BSTATE" != none ] || die "the broker is not running; see 'podman logs $NAME.broker'"
  case $BSTATE in
    minting | serving) warn_reused_broker ;;
    *) warn_no_runtime_limit ;;
  esac
  settle_broker "key load failed; the agent was not started"
}

# Starts the proxy, then the broker, loads the key when needed, and waits for
# serving (start)
broker_start() {
  proxy_start
  broker_state
  case $BSTATE in
    none)
      if opt_set --max-runtime || opt_set --revoke-grace; then
        docker-compose up -d --force-recreate --no-deps broker
        warn_no_runtime_limit
      else
        docker-compose start broker
      fi
      broker_state
      [ "$BSTATE" != none ] || die "the broker is not running; see 'podman logs $NAME.broker'" ;;
    stale) ;;
    *) warn_reused_broker ;;
  esac
  settle_broker "key load failed; the agent was not started"
}

# Recreates only the broker, loads the key, and waits for serving
broker_restart() {
  docker-compose up -d --no-deps --force-recreate broker
  warn_no_runtime_limit
  broker_state
  wait_broker waiting
  load_key_and_serve "key load failed; the broker was stopped"
}

# Removes containers left by the old socket-owner and token-broker names.
# Compose treats them as orphans and does not remove them itself.
# TODO(v10): remove this function and its call in pm_exec.
remove_renamed_containers() {
  local old
  command -v podman >/dev/null || return 0
  for old in "$NAME.socket-owner" "$NAME.token-broker"; do
    podman container exists "$old" 2>/dev/null || continue
    if [ "$old" = "$NAME.token-broker" ]; then
      podman stop --time 60 "$old" >/dev/null 2>&1 || true
    else
      podman stop "$old" >/dev/null 2>&1 || true
    fi
    # not rm -f, which can kill the broker before it revokes its tokens
    podman rm "$old" >/dev/null 2>&1 ||
      die "cannot remove old container $old" \
        "run 'podman stop --time 60 $old' and 'podman rm $old', then run the command again"
  done
}

# Reports the broker state and runs the gh check in the agent; changes nothing
broker_check() {
  local rc=0 id
  broker_state
  echo "broker: $BSTATE"
  [ "$BSTATE" = serving ] || rc=1
  id=$(docker-compose ps -q agent </dev/null 2>/dev/null) || id=
  if [ -z "$id" ]; then
    echo "agent not running"
    exit 1
  fi
  docker-compose exec -T agent gh-token-client check "$BR_REPOS" || rc=1
  exit "$rc"
}

# Checks the effective squid.conf with squid in the proxy image, then
# recreates the proxy: restart would keep the mount source of the old file
# (a new or removed shadow)
proxy_restart() {
  local img
  command -v podman >/dev/null || die "podman not found"
  img=$(compose_image proxy)
  resolve squid.conf
  podman run --rm --user 13:13 --cap-drop=ALL --security-opt=no-new-privileges \
    --network=none --http-proxy=false \
    -v "$EFF":/c.conf:ro "$img" \
    squid -k parse -f /c.conf || die "$EFF_REL check failed; proxy not restarted"
  docker-compose up -d --no-deps --force-recreate proxy
}

# CM-07: runs the effective acceptance.sh (RS-02) with bash
run_acceptance() {
  local target
  SBXI_MOUNT_TARGETS=
  resolve compose.mounts.yaml
  WARN_MODE=quiet parse_mounts_file "$EFF_REL"
  for target in "${ENTRY_TGT[@]}"; do
    SBXI_MOUNT_TARGETS+=/home/vscode/$target$'\n'
  done
  # RS-07: SBX_WORKING_DIR is empty when [agent] working_dir is unset
  export SBXI_MOUNT_TARGETS COMPOSE=docker-compose SBX_WORKING_DIR=$WORKING_DIR
  [ "$BROKER" != on ] || export SBXI_BROKER=on
  resolve acceptance.sh
  # no exec: the tests use COMPOSE_FILE, whose override is removed at exit
  bash "$EFF"
}

check_agent_git() {
  local out
  if out=$(docker-compose exec -T agent git --version 2>/dev/null) &&
    [[ $out =~ ([0-9]+)\.([0-9]+) ]]; then
    if ((BASH_REMATCH[1] < 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] < 48))); then
      warn "Git in the agent is older than 2.48 ($out); relative worktrees fail there" \
        'use an agent image with Git 2.48 or later, or set relative_worktrees = "off" in [project]'
    fi
  else
    warn 'could not check Git in the agent' "run '$RUN exec git --version' to see why"
  fi
}

# Runs pm command $1 with its parsed options in OPTS (load_config and the
# project lookup come after option parsing, so -h never needs a project)
pm_exec() {
  local cmd=$1
  load_config
  load_context
  command -v docker-compose >/dev/null || die "docker-compose not found" "$TOOL_FIX"
  case $cmd in
    # these must work with a broken config: they ignore working_dir (WS-02)
    # and run without an override that cannot be written (BI-03)
    stop | down | ps) OVERRIDE_LAX=1 ;;
    *) check_working_dir ;;
  esac
  # the project is known: the lock comes before any preflight, also with the
  # broker off, so that such a command cannot race a broker-on one
  case $cmd in up | start | broker-restart | stop | down) acquire_lock ;; esac
  # CM-11: before any change; ps only lists the containers
  [ "$cmd" = ps ] || check_container_folder
  BROKER=off
  # checked before any Compose command; plain down ignores the setting
  if [ "$cmd" = down ] && opt_set --now; then
    local v
    v=$(setting down_now_timeout 3)
    in_range "$v" 1 3600 ||
      die "down_now_timeout '$v' is invalid; use whole seconds from 1 to 3600"
    DOWN_NOW_TIMEOUT=$((10#$v))
  fi
  case $cmd in
    stop | down)
      # a broker must stay stoppable (it revokes its token), so an invalid
      # value counts as on
      [ "$(setting enabled off broker)" = off ] || BROKER=on
      # a broker started earlier keeps its key in memory until stopped
      [ "$BROKER" = on ] || ! command -v podman >/dev/null ||
        ! podman container exists "$NAME.broker" 2>/dev/null ||
        BROKER=on ;;
    *) ! broker_is_on || BROKER=on ;;
  esac
  [[ $cmd != broker-@(restart|check) || $BROKER == on ]] || broker_off
  if [ "$BROKER" != on ]; then
    if opt_set --max-runtime || opt_set --revoke-grace; then
      warn "--max-runtime and --revoke-grace have no effect with the broker off" \
        'leave them out, or set enabled = "on" in [broker]'
    fi
  fi
  case $cmd in
    up)
      warn_base_version
      # the keys and files of layout v2, before the settings checks
      check_working_dir_host
      stale_mode
      relative_worktrees_mode
      git_author_mode
      resolve_images check
      read_shadows
      check_shadow_files
      check_mounts ;;
    start) check_working_dir_host ;;
    build) resolve_images build ;;
  esac
  if [ "$BROKER" = on ]; then
    case $cmd in
      up | start) check_settings '' proxy broker preflight || exit 1 ;;
      broker-restart) check_settings '' broker preflight || exit 1 ;;
      broker-check)
        check_settings '' broker || exit 1
        SKIP_SOCKET_START=1 ;;
      *) broker_placeholders ;;
    esac
  else
    case $cmd in up | start) check_settings '' proxy || exit 1 ;; esac
  fi
  # ST-02: after the settings checks, before any compose command
  [ "$cmd" != up ] || check_stale "$STALE_MODE"
  # BI-04, BI-05: build and up --build need a service with a build key
  if [ "$cmd" = build ] || { [ "$cmd" = up ] && opt_set --build; }; then
    build_services
    [ "$cmd" != up ] || UP_BUILD=(--build)
  fi
  export_compose_env
  if [ "$cmd" = build ]; then
    if opt_set --pull; then
      docker-compose build --pull "${BUILD_SVCS[@]}"
    else
      docker-compose build "${BUILD_SVCS[@]}"
    fi
    return
  fi
  [ "$cmd" != up ] || up_invariants
  # TODO(v10): remove with remove_renamed_containers.
  case $cmd in
    up | start | stop | down | broker-restart)
      remove_renamed_containers ;;
  esac
  case $cmd in
    up)
      if [ "$BROKER" = on ]; then broker_up; else proxy_up; fi
      docker-compose up -d ${UP_BUILD[@]+"${UP_BUILD[@]}"}
      check_agent_git
      set_relative_worktrees
      set_git_identity ;;
    # a locked image shows its whole digest, so the default table is too wide;
    # without "sha256:", 36 characters keep our image names and 7 of the digest
    ps) docker-compose ps -a --format \
      'table {{.Name}}\t{{printf "%.36s" (join (split .Image "sha256:") "")}}\t{{.Service}}\t{{.RunningFor}}\t{{.Status}}\t{{.Ports}}' ;;
    stop) docker-compose stop ;;
    start)
      if [ "$BROKER" = on ]; then
        broker_start
        docker-compose start
      else
        proxy_start
        docker-compose start
      fi ;;
    broker-restart) broker_restart ;;
    broker-check) broker_check ;;
    down)
      if opt_set --now; then
        [ "$BROKER" != on ] ||
          warn "down --now can stop the broker before it revokes its token" \
            "run '$RUN down' without --now to let the broker revoke it"
        docker-compose down -v --timeout "$DOWN_NOW_TIMEOUT"
      else
        docker-compose down -v
      fi ;;
    proxy-restart) proxy_restart ;;
    test) run_acceptance ;;
  esac
}

pm_main() {
  local cmd=${1:-}
  CMD_NAME=pm SEE=pm
  if [ $# -eq 0 ] || [ "$cmd" = -h ] || [ "$cmd" = --help ]; then
    pm_help
    return
  fi
  shift
  case $cmd in
    build | up | ps | stop | start | down | proxy-restart | broker-restart | broker-check | test)
      parse_opts "pm $cmd" pm "$@"
      pm_exec "$cmd" ;;
    *) uerr "unknown command '$cmd'" ;;
  esac
}

# --- config ---

# The config sections (S13.1): [user] only in the user file, the others in
# both files; the socket service has no section
readonly SECTIONS=(user project agent proxy broker)

# The default column of a key without a default that must be set
readonly REQUIRED='none, required'

# The key table (S13.2) in table order: name|files (user, project, or
# user,project)|section|default|explanation; a key of several sections has
# one row per section
CONF_KEYS=(
  "code_dir|user|user|~/code|folder that holds the project folders"
  "install_dir|user|user|~/.local/bin|folder that 'install' copies sbxctr.sh to"
  "aliases|user|user||extra command names for install and completion, comma-separated"
  "hints|user|user|on|print a hint line after each error and warning: on or off"
  "name|project|project|$REQUIRED|project name, used for the containers"
  "runtime|user,project|project|podman|container runtime for top-level commands: podman or docker"
  "base_repo|user,project|project|$DEFAULT_BASE_REPO|Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path"
  "base_ref|user,project|project|v$VERSION|branch, tag, or full commit hash of base_repo"
  "stale_shadow|user,project|project|refuse|up with a stale shadow: refuse or warn"
  "relative_worktrees|user,project|project|on|up sets worktree.useRelativePaths in mnt-workspaces/ repos: on or off"
  "down_now_timeout|user,project|project|3|seconds per container for down --now, 1 to 3600"
  "working_dir|project|agent||the agent's working directory, inside /workspaces (empty: the image default)"
  "git_author|user,project|agent|none|git identity in the agent: none, host (your global git identity), or app"
  "git_app_name|user,project|agent||git author name when git_author is app"
  "git_app_email|user,project|agent||git author email when git_author is app"
  "base_image|user,project|agent||base image for building the agent (empty: the Dockerfile default)"
  "image|user,project|agent|ghcr.io/bugrasan/sbx-agent:1|image name of the service (Compose image)"
  "image|user,project|proxy|ghcr.io/bugrasan/sbx-proxy:1|image name of the service (Compose image)"
  "build|user,project|agent||folder with a Dockerfile; set, the service is built (Compose build)"
  "build|user,project|proxy||folder with a Dockerfile; set, the service is built (Compose build)"
  "pull_policy|user,project|agent|missing|Compose pull policy: always, never, missing, build, daily, weekly, every_<d>"
  "pull_policy|user,project|proxy|missing|Compose pull policy: always, never, missing, build, daily, weekly, every_<d>"
  "proxy_timeout|user,project|proxy|60|seconds up and start wait for a healthy proxy, 10 to 600"
  "enabled|user,project|broker|off|GitHub token broker: on or off"
  "gh_apps_client_id|user,project|broker||client ID of the GitHub App"
  "gh_apps_installation_id|user,project|broker||installation ID of the GitHub App"
  "gh_apps_token_repos|project|broker||repos the broker token may use, separated by ','; required when the broker is on"
  "gh_apps_key_file|user,project|broker|~/.config/sbxctr/gh-app.pem.age|age-encrypted private key of the GitHub App"
  "age_identity|user,project|broker||age identity file for the key (empty: passphrase)"
  "image|user,project|broker|ghcr.io/bugrasan/sbx-broker:1|image name of the service (Compose image)"
  "build|user,project|broker||folder with a Dockerfile; set, the service is built (Compose build)"
  "pull_policy|user,project|broker|missing|Compose pull policy: always, never, missing, build, daily, weekly, every_<d>"
  "gh_apps_token_perms|user,project|broker|$DEFAULT_GH_PERMS|broker token permissions as name:level pairs"
  "broker_refresh|user,project|broker|2700|seconds before the broker mints a new token, 300 to 3300"
  "broker_max_runtime|user,project|broker|4h|longest broker run, a whole number with optional s, m, h, or d; 0 for no limit"
  "broker_revoke_grace|user,project|broker|600|seconds the broker keeps the old token valid after a refresh, 60 to 3600 − broker_refresh − 60"
  "broker_key_timeout|user,project|broker|120|seconds the broker waits for the key, 10 to 600"
)
# Keys whose env name carries the section (S13.3): in several sections, or
# a name that is not specific; image uses SBX_<SECTION>_IMAGE instead
readonly SECTION_ENV_KEYS=" build pull_policy enabled working_dir "
# Keys without an env name (S13.3): they belong to exactly one project
readonly NO_ENV_KEYS=" name gh_apps_token_repos "
# Keys whose value starts with ~ or ~/ for $HOME
readonly PATH_KEYS=" code_dir install_dir gh_apps_key_file age_identity "
# Keys whose relative value resolves against ~ (user file) or the project root
readonly REL_PATH_KEYS=" gh_apps_key_file age_identity "

# Values per file, keyed by <section>.<key>
# shellcheck disable=SC2034 # read through namerefs
declare -A CONF=() PCONF=()

is_section() {
  local s
  for s in "${SECTIONS[@]}"; do
    [ "$s" = "$1" ] && return 0
  done
  return 1
}

# Sets KEY_FILES and KEY_SECTIONS (both comma-separated; the sections of
# every row of the key, in table order) of key $1; fails for an unknown key
key_sections() {
  local row name files sec
  KEY_FILES='' KEY_SECTIONS=''
  for row in "${CONF_KEYS[@]}"; do
    IFS='|' read -r name files sec _ <<<"$row"
    [ "$name" = "$1" ] || continue
    KEY_FILES=$files KEY_SECTIONS+=${KEY_SECTIONS:+,}$sec
  done
  [ -n "$KEY_SECTIONS" ]
}

# Prints the env name of key $1 in section $2 (S13.3), or none
key_env() {
  if [[ $NO_ENV_KEYS == *" $1 "* ]]; then echo none
  elif [ "$1" = image ]; then echo "SBX_${2^^}_IMAGE"
  elif [[ $SECTION_ENV_KEYS == *" $1 "* ]]; then echo "SBXCTR_${2^^}_${1^^}"
  else echo "SBXCTR_${1^^}"
  fi
}

# Prints the env value of key $1 in section $2 and succeeds when it is set
# and not empty; an image variable counts as the caller set it (IM-04
# step 1), since sbxctr exports the image variables itself (IM-08). A leading
# ~ of a path key is $HOME, as in the config files
env_value() {
  local env v
  env=$(key_env "$1" "$2")
  [ "$env" != none ] || return 1
  if [ "$1" = image ]; then v=${USER_IMAGES[$env]-}; else v=${!env:-}; fi
  [ -n "$v" ] || return 1
  if [[ $PATH_KEYS == *" $1 "* ]]; then expand_home "$v"; else echo "$v"; fi
}

user_config_path() { echo "${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/config.toml"; }

# Sets VAL from the text after '=' in $1; sets REASON and its hint REASON_FIX
# and fails if the text is not in the TOML subset. A later version adds arrays
# here: parse '[' ... ']' into a list value, for the keys that need a list
# shellcheck disable=SC1003 # backslash in quotes is intended
parse_value() {
  local s=$1 c out='' i rest after='remove the text behind the closing quote, or start it with #'
  VAL='' REASON='' REASON_FIX='put the value in double quotes'
  s=${s##+([[:space:]])}
  case $s in
    '"""'* | "'''"*) REASON='multiline strings are not supported'
      REASON_FIX='write the value in one line, in double quotes'
      return 1 ;;
    '['*) REASON='arrays are not supported yet'
      REASON_FIX='write the items in one string, separated by commas'
      return 1 ;;
    '{'*) REASON='inline tables are not supported'
      REASON_FIX='write each key on its own line below a section header'
      return 1 ;;
    '"'*)
      for ((i = 1; i < ${#s}; i++)); do
        c=${s:i:1}
        if [ "$c" = '\' ]; then
          i=$((i + 1))
          case ${s:i:1} in
            '\') out+='\' ;;
            '"') out+='"' ;;
            t) out+=$'\t' ;;
            n) out+=$'\n' ;;
            r) out+=$'\r' ;;
            *) REASON='invalid escape in string'
              REASON_FIX='use \\ for a backslash, or put the value in single quotes'
              return 1 ;;
          esac
        elif [ "$c" = '"' ]; then
          rest=${s:i+1}
          if [[ $rest =~ ^[[:space:]]*(#.*)?$ ]]; then VAL=$out; return 0; fi
          REASON='unexpected text after the string' REASON_FIX=$after
          return 1
        else
          out+=$c
        fi
      done
      REASON='unterminated string' REASON_FIX='add the closing quote'
      return 1 ;;
    "'"*)
      rest=${s:1}
      if [[ $rest =~ ^([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
        VAL=${BASH_REMATCH[1]}
        return 0
      fi
      if [[ $rest == *\'* ]]; then REASON='unexpected text after the string' REASON_FIX=$after
      else REASON='unterminated string' REASON_FIX='add the closing quote'
      fi
      return 1 ;;
  esac
  s=${s%%#*}
  s=${s%%+([[:space:]])}
  if [[ $s =~ ^([+-]?[0-9]+|true|false)$ ]]; then VAL=$s; return 0; fi
  if [ -z "$s" ]; then
    REASON='missing value' REASON_FIX='add a value, or remove the line'
  else
    REASON='value must be quoted'
  fi
  return 1
}

# config validate sets CONF_REPORT=status to print the warnings of a config
# file as error status lines (OUT-08). CONF_WARNS is their number
CONF_REPORT=warning CONF_WARNS=0

# Collects warning $2 with hint $3 about place $1 (<file> or <file>:<line>)
# in warns of parse_config_file
conf_warn() { warns+=("$1"$'\x1f'"$2"$'\x1f'"$3"); }

# HN-08: fills entry $1 of warns with the one warning about the unknown $2
# (sections or keys), the places and names in array $3 as line, name, line,
# name, ...; $4 is what happens to several, $5 the hint for them
conf_unknown() {
  local at=$1 what=$2 more=$4 fix=$5 i list='' subj=$file
  local -n found=$3
  if ((${#found[@]} == 2)); then
    subj+=:${found[0]} list=${found[1]} what=${what%s}
    more=${more/their/its} fix=${fix/%s/}
  else
    for ((i = 0; i < ${#found[@]}; i += 2)); do
      list+="${list:+, }${found[i + 1]} (line ${found[i]})"
    done
  fi
  warns[at]=$subj$'\x1f'"unknown $what $list$more"$'\x1f'$fix
}

# S13.1: the user cannot read $file of parse_config_file. config validate
# reports it like the other problems of a file; a quiet read goes on without
# its values; any other command stops, as it would run with wrong settings
conf_unreadable() {
  local fix="make it readable for your user, for example 'chmod u+r $file'"
  if [ "$WARN_MODE" = quiet ]; then return 0; fi
  [ "$CONF_REPORT" = status ] || die "cannot read $file" "$fix"
  conf_warn "$file" 'cannot read the file' "$fix"
  conf_flush
}

# Prints the collected warns. They wait for the end of the file, as its key
# hints decides about their hints (HN-02) and their order about HN-07
conf_flush() {
  local w subj text hint
  CONF_WARNS=${#warns[@]}
  [ "$WARN_MODE" != quiet ] || return 0
  warn_hold
  for w in ${warns[@]+"${warns[@]}"}; do
    IFS=$'\x1f' read -r subj text hint <<<"$w"
    if [ "$CONF_REPORT" = status ]; then st_line err "$subj" Error "$text" "$hint"
    else warn "$subj: $text" "$hint"
    fi
  done
  warn_flush
}

# Parses file $1 (never sourced) into the associative array named $2;
# $3 is the file scope (user or project); default: project for PCONF
parse_config_file() {
  local file=$1 line n=0 key sec='' rest where
  local twice='remove one of them' ufile sec_at='' key_at=''
  # unknown sections and keys (line, name, ...); each kind is one warning at
  # the place of its first (HN-08)
  local -a warns=() bad_secs=() bad_keys=()
  local -A hdrs=()
  local -n out=$2
  local scope=${3:-user}
  [ -n "${3:-}" ] || [ "$2" != PCONF ] || scope=project
  CONF_WARNS=0
  [ -f "$file" ] || return 0
  if [ ! -r "$file" ]; then conf_unreadable; return; fi
  ufile=$(readlink -m "$(user_config_path)")
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line##+([[:space:]])}
    [[ $line =~ ^(#.*)?$ ]] && continue
    if [[ $line == '['* ]]; then
      if [[ $line =~ ^\[[[:space:]]*([a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)?)[[:space:]]*\][[:space:]]*(#.*)?$ ]] &&
        is_section "${BASH_REMATCH[1]}"; then
        sec=${BASH_REMATCH[1]}
        # S13.1: [user] holds settings of the tool, never of a project
        if [ "$scope" = project ] && [ "$sec" = user ]; then
          conf_warn "$file:$n" '[user] is allowed in the user file only' "move it to $ufile"
          sec=SKIP
          continue
        fi
        if [ -n "${hdrs[$sec]+x}" ]; then
          conf_warn "$file:$n" "section [$sec] appears twice" "$twice"
        fi
        hdrs[$sec]=1
      else
        if [ -z "$sec_at" ]; then sec_at=${#warns[@]}; warns+=(''); fi
        # the header without a comment behind it
        line=${line%%+([[:space:]])}
        [[ ! $line =~ ^\[[^]#]*\]+ ]] || line=${BASH_REMATCH[0]}
        bad_secs+=("$n" "$line")
        sec=SKIP
      fi
      continue
    fi
    if [[ ! $line =~ ^([^=]*[^=[:space:]])[[:space:]]*=(.*)$ ]]; then
      conf_warn "$file:$n" "expected 'key = value' or a section header" \
        'correct the line, or put a # in front to make it a comment'
      continue
    fi
    key=${BASH_REMATCH[1]} rest=${BASH_REMATCH[2]}
    [ "$sec" != SKIP ] || continue
    if [[ ! $key =~ ^[a-z][a-z0-9_]*$ ]]; then
      if [[ $key == *[.\"\']* ]]; then
        conf_warn "$file:$n" 'dotted or quoted keys are not supported' \
          'write the plain key below the header of its section'
      else
        conf_warn "$file:$n" "invalid key '$key'" \
          "see '$RUN config keys' for the valid keys, or remove the line"
      fi
      continue
    fi
    if [ -z "$sec" ]; then
      conf_warn "$file:$n" "key '$key' before the first section header" \
        "move it below the header of its section; see '$RUN config keys'"
      continue
    fi
    if ! key_sections "$key"; then
      if [ -z "$key_at" ]; then key_at=${#warns[@]}; warns+=(''); fi
      bad_keys+=("$n" "'$key'")
      continue
    fi
    if [ "$scope" = project ] && [[ ",$KEY_FILES," != *,project,* ]]; then
      conf_warn "$file:$n" "'$key' is a user setting" "put it in $ufile"
      continue
    fi
    if [ "$scope" = user ] && [[ ",$KEY_FILES," != *,user,* ]]; then
      conf_warn "$file:$n" "'$key' is a project setting" \
        'put it in the sbxctr.toml of the project'
      continue
    fi
    # S13.1: every key belongs to one section; image, build, and pull_policy
    # belong to the three service sections
    if [[ ",$KEY_SECTIONS," != *",$sec,"* ]]; then
      where="[${KEY_SECTIONS//,/], [}]"
      [[ $where != *,*,* ]] || where="${where%, *}, or ${where##*, }"
      conf_warn "$file:$n" "'$key' is not a key of [$sec]" "move it to $where"
      continue
    fi
    if [ -n "${out[$sec.$key]+x}" ]; then
      conf_warn "$file:$n" "duplicate key '$key' in [$sec]; the first value stays" "$twice"
      continue
    fi
    parse_value "$rest" || { conf_warn "$file:$n" "$REASON" "$REASON_FIX"; continue; }
    if [[ $PATH_KEYS == *" $key "* ]]; then
      if [[ $VAL == '~' ]]; then VAL=$HOME
      elif [[ $VAL == \~/* ]]; then VAL=$HOME/${VAL#\~/}
      fi
    fi
    # A relative key path resolves against ~ in the user file and against the
    # project root (the folder of the project file) in the project file
    if [[ $REL_PATH_KEYS == *" $key "* && -n $VAL && $VAL != /* ]]; then
      if [ "$scope" = project ]; then VAL=${file%/*}/$VAL
      else VAL=$HOME/$VAL
      fi
    fi
    out[$sec.$key]=$VAL
  done <"$file"
  [ -z "$sec_at" ] || conf_unknown "$sec_at" sections bad_secs '; skipping their keys' \
    "move the keys you need to a section listed by '$RUN config keys', then remove the unknown sections"
  [ -z "$key_at" ] || conf_unknown "$key_at" keys bad_keys '' \
    "see '$RUN config keys' for the valid keys, or remove the unknown keys"
  conf_flush
}

CONF_LOADED=0
load_config() {
  ((!CONF_LOADED)) || return 0
  CONF_LOADED=1
  parse_config_file "$(user_config_path)" CONF
  # Settings outside a project still honor a project file above the cwd
  if ((!PCONF_LOADED)) && find_root_quiet; then
    PCONF_LOADED=1
    parse_config_file "$PROJECT_DIR/sbxctr.toml" PCONF
  fi
}

# Prints the value of key $1 in section $3 (default: the key's one section);
# $2 is the default. Order (S13.4): env name (S13.3) > project file > user
# file, both in that one section (no fallback) > default; empty = unset
setting() {
  local key=$1 default=$2 sec=${3:-} file v
  if [ -z "$sec" ]; then
    key_sections "$key" || die "internal error: unknown key '$key'"
    sec=${KEY_SECTIONS%%,*}
  fi
  if env_value "$key" "$sec"; then return; fi
  for file in PCONF CONF; do
    local -n map=$file
    v=${map[$sec.$key]:-}
    if [ -n "$v" ]; then echo "$v"; return; fi
    unset -n map
  done
  echo "$default"
}

# Values that conf_body writes as active lines, keyed by <section>.<key>;
# each is a TOML string (toml_string), as init and the project name set them
declare -A GEN_VALUES=()

# Prints every section with its keys for file scope $1 (user or project); the
# key table is the source, and a key out of the scope is left out (S13.5). A
# key in GEN_VALUES is active; the others are "#key", without a blank, so
# they differ from the "# text" of an explanation (AD-84)
conf_body() {
  local sec row name files ksec def help
  for sec in "${SECTIONS[@]}"; do
    [ "$1" = user ] || [ "$sec" != user ] || continue
    printf '\n[%s]\n' "$sec"
    for row in "${CONF_KEYS[@]}"; do
      IFS='|' read -r name files ksec def help <<<"$row"
      [[ $ksec == "$sec" && ",$files," == *",$1,"* ]] || continue
      printf '# %s\n' "$help"
      if [ -n "${GEN_VALUES[$sec.$name]-}" ]; then
        printf '%s = %s\n' "$name" "${GEN_VALUES[$sec.$name]}"
        continue
      fi
      # S13.5: working_dir has no default, so its line shows the form; the
      # default of name is a text for config keys, not a value
      case $name in working_dir) def='/workspaces/<repo>' ;; name) def='' ;; esac
      printf '#%s = "%s"\n' "$name" "$def"
    done
  done
}

# Prints the user file: the user header and the body with every key
user_template() {
  echo "# sbxctr config file (user); parsed, never sourced; TOML subset (see INSTRUCTIONS.md)"
  echo "# Precedence: command-line option > environment variable SBXCTR_<KEY> > project sbxctr.toml > this file > default"
  conf_body user
}

# Prints the project file: the project header and the project-scope keys;
# $1 is the project name, empty for none
project_template() {
  echo "# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)"
  echo "# The folder that holds this file is the project root; the key name in [project] is the project name"
  echo "# Home mounts are configured separately in sbx-local/compose.mounts.yaml, not here"
  echo "# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default"
  [ -z "$1" ] || GEN_VALUES[project.name]=$(toml_string "$1")
  conf_body project
}

# --- init ---

ask() { printf '%s' "$2" >&2; read -r "$1" || true; }

# V7-14 O52: a failed clone or fetch (a slow step) ends with the error status
# line of object $1 and reason $2, then Git's last lines (text $4, from
# git_tail, O54) and hint $3 (HN-01, O68) on stderr; init goes on, exits 1
init_fail() {
  st_line err "$1" Error "$2"
  [ -z "${4-}" ] || printf '%s\n' "$4" >&2
  print_hint "$3"
  INIT_FAILED=1
}

# V7-14 O52: a failed step 1, 2, or 4 prints the error status line of object $1
# and reason $2, and its hint, then stops init: the later steps need it
init_stop() {
  st_line err "$1" Error "$2"
  cut_hint
  print_hint "check that you can write to $INIT_DIR, then run '$RUN init --here' in it"
  exit 1
}

# Runs command $2... of step 1, 2, or 4 for object $1; on a failure its stderr,
# after the last ': ' (such as "Permission denied"), is the reason of init_stop
init_try() {
  local obj=$1 err
  shift
  err=$("$@" 2>&1 >/dev/null) && return 0
  err=${err##*: }
  init_stop "$obj" "${err:-failed}"
}

# Prints $1 as one shell word, so a printed command can be pasted (AD-70)
sh_word() { printf '%q\n' "$1"; }

# Runs command $2... with stdout to file $1 (a file that init writes)
init_put() {
  local f=$1
  shift
  "$@" >"$f"
}

# O71: prints the last part of repo URL or path $1 after '/' or ':', without
# a trailing '/' and '.git', in its original case
repo_basename() {
  local s=${1%%+(/)}
  s=${s%.git}
  s=${s%%+(/)}
  s=${s##*/}
  echo "${s##*:}"
}

# The project of init (V7-14): its folder and name, the repo URL (empty: no
# --repo), the repo folder in mnt-workspaces/, and [agent] working_dir, set
# once that folder exists (O72); INIT_CLONE_FAILED=1 changes the next steps
INIT_DIR='' INIT_NAME='' INIT_REPO='' INIT_REPO_DIR='' INIT_WORKING_DIR=''
INIT_CLONE_FAILED=0

# O71: sets INIT_REPO_DIR from INIT_REPO; a name that cannot be a folder in
# mnt-workspaces/ is a usage error before any change
init_repo_dir() {
  INIT_REPO_DIR=$(repo_basename "$INIT_REPO")
  [[ $INIT_REPO_DIR =~ ^[A-Za-z0-9._][A-Za-z0-9._-]*$ &&
    ! $INIT_REPO_DIR =~ ^(\.|\.\.|worktrees)$ ]] ||
    uerr "--repo: '$INIT_REPO_DIR' cannot be a folder in mnt-workspaces/"
}

# RV-15: sets INIT_NAME to the name derived from INIT_REPO; none is a usage
# error
init_derive_name() {
  INIT_NAME=$(suggest_name "$INIT_REPO_DIR")
  [ -n "$INIT_NAME" ] ||
    uerr "no name can be derived from '$INIT_REPO'" 'give --name'
}

# WS-07: dies when INIT_NAME is not valid; $1 (--here or --dir) is the option
# that set INIT_DIR: the hint then has the rule of a name and a command with a
# name made from the rejected one
init_check_name() {
  local hint=$NAME_HINT n
  [[ ! $INIT_NAME =~ $NAME_RE ]] || return 0
  if [ -n "${1-}" ]; then
    n=$(suggest_name "$INIT_NAME")
    hint+="; choose a name: $RUN init $1"
    [ "$1" != --dir ] || hint+=" $(sh_word "$INIT_DIR")"
    hint+=" --name ${n:-<name>}"
  fi
  die "invalid project name '$INIT_NAME'" "$hint"
}

# V7-14: a new project folder must not exist; RV-16: one with mnt-workspaces/
# and no sbxctr.toml is left from an interrupted init, which --here continues
init_check_new_dir() {
  local d=$INIT_DIR
  [[ -e $d || -L $d ]] || return 0
  if [ -d "$d/mnt-workspaces" ] && [ ! -e "$d/sbxctr.toml" ]; then
    die "$d exists" "to continue, run 'cd $(sh_word "$d")' and '$RUN init --here' with your other options"
  fi
  die "$d exists" 'choose another name with --name, or another folder with --dir'
}

# --interactive asks for the name; an empty answer takes the derived one
init_ask_name() {
  local derived name=''
  derived=$(suggest_name "$INIT_REPO_DIR")
  if [ -t 0 ]; then
    read -e -r -i "$derived" -p "Sandbox name [$derived]: " name || true
  else
    ask name "Sandbox name [$derived]: "
  fi
  INIT_NAME=$name
  [ -n "$name" ] || init_derive_name
}

# V7-14: sets INIT_DIR and INIT_NAME for --here ($1 = 1), --dir, or
# <code_dir>/<name>, and dies when the name or the folder does not fit
init_target() {
  local code_dir parent
  if (($1)); then
    INIT_DIR=$(pwd -P)
    [[ ! -e $INIT_DIR/sbxctr.toml && ! -L $INIT_DIR/sbxctr.toml ]] ||
      die "$INIT_DIR/sbxctr.toml exists" 'use another folder; init never overwrites a project'
    INIT_NAME=${INIT_NAME:-${INIT_DIR##*/}}
    init_check_name --here
    return
  fi
  if [ -n "${OPTS[--dir]-}" ]; then
    # Bash keeps the ~ of --dir=~/x
    INIT_DIR=$(realpath -m -- "$(expand_home "${OPTS[--dir]}")")
    INIT_NAME=${INIT_NAME:-${INIT_DIR##*/}}
    init_check_name --dir
    parent=$(dirname "$INIT_DIR")
    [ -d "$parent" ] || die "$parent missing" 'create the parent folder first'
  else
    if opt_set --code-dir; then
      code_dir=$(realpath -m -- "$(expand_home "${OPTS[--code-dir]}")")
    else
      code_dir=$(setting code_dir "$HOME/code")
      clean_slashes code_dir
    fi
    [ -n "$INIT_NAME" ] || init_ask_name
    init_check_name
    # / is the only folder that ends with a slash
    INIT_DIR=${code_dir%/}/$INIT_NAME
  fi
  init_check_new_dir
}

# Dies when item $1 of the project folder exists and is not a folder (V7-14)
init_check_dir() {
  if [ ! -d "$INIT_DIR/$1" ] && { [ -e "$INIT_DIR/$1" ] || [ -L "$INIT_DIR/$1" ]; }; then
    die "$INIT_DIR/$1 exists and is not a folder"
  fi
}

# Sets INIT_BASE_REPO and INIT_BASE_REF (V7-14): option, then env, then the
# user file, then the default; INIT_WRITE_REPO and INIT_WRITE_REF are the
# values that init writes uncommented: an option, or a valid env value
# other than the default, so later commands use the same base
init_base_source() {
  local key opt def v
  for key in repo ref; do
    opt=--base-$key
    if [ "$key" = repo ]; then def=$DEFAULT_BASE_REPO; else def=v$VERSION; fi
    if [ -n "${OPTS[$opt]-}" ]; then
      v=${OPTS[$opt]}
      printf -v "INIT_WRITE_${key^^}" '%s' "$v"
    else
      v=$(setting "base_$key" "$def" project)
      printf -v "INIT_WRITE_${key^^}" '%s' ''
      if [ "$v" != "$def" ] && env_value "base_$key" project >/dev/null &&
        [ -z "$("base_${key}_problem" "$v")" ]; then
        printf -v "INIT_WRITE_${key^^}" '%s' "$v"
      fi
    fi
    printf -v "INIT_BASE_${key^^}" '%s' "$v"
  done
}

# Prints $1 as a TOML basic string, with the escapes parse_value reads
toml_string() {
  local v=$1
  v=${v//\\/\\\\}
  v=${v//\"/\\\"}
  v=${v//$'\t'/\\t}
  v=${v//$'\n'/\\n}
  v=${v//$'\r'/\\r}
  printf '"%s"\n' "$v"
}

# Prints the project file of init for project name $1 (V7-14 step 4) with the
# values of init as active lines (AD-84): base_repo, base_ref, and working_dir
# when they are set, and relative_worktrees = "off" when $2 is 1
# (--no-relative-worktrees, WS-04)
init_toml() {
  [ -z "$INIT_WRITE_REPO" ] || GEN_VALUES[project.base_repo]=$(toml_string "$INIT_WRITE_REPO")
  [ -z "$INIT_WRITE_REF" ] || GEN_VALUES[project.base_ref]=$(toml_string "$INIT_WRITE_REF")
  [ "${2:-0}" != 1 ] || GEN_VALUES[project.relative_worktrees]=$(toml_string off)
  [ -z "$INIT_WORKING_DIR" ] || GEN_VALUES[agent.working_dir]=$(toml_string "$INIT_WORKING_DIR")
  project_template "$1"
}

# The fetch of init sets INIT_FETCH_FAILED for the next steps (HN-03)
INIT_FETCH_FAILED=0

# Fetches sbx-base/ for init (SY-06), a slow step (OUT-03); a failure is an
# error status line, and init goes on (V7-14 step 5). An invalid value from
# env or the user file fails here, as the options were checked before any
# change. Other output of a good fetch goes to stderr
init_fetch() {
  local out err hint pre
  PROJECT_DIR=$INIT_DIR BASE_DIR=$INIT_DIR/sbx-base LOCAL_DIR=$INIT_DIR/sbx-local
  # HN-02: read here, as a subshell would warn again about an invalid value
  hints_on || true
  st_work sbx-base/ Fetching "$INIT_BASE_REPO at $INIT_BASE_REF"
  if out=$({
    FETCH_TAIL=1
    # the error is read below, line by line, so it must not wrap
    CON_FORM[2]='plain'
    check_base_source "$INIT_BASE_REPO" "$INIT_BASE_REF"
    fetch_base
    swap_base
    echo "$M_VERSION"
  } 2>&1); then
    # other output ends the working line first (OUT-03); the status line
    # then is a line of its own
    if [[ $out == *$'\n'* ]]; then
      st_close
      printf '%s\n' "${out%$'\n'*}" >&2
    fi
    st_line ok sbx-base/ Fetched "${out##*$'\n'}"
  else
    # the error of die is the last line with the program name, already split;
    # its hint lines follow it, Git's last lines (FETCH_TAIL) come before it.
    # Output that does not end so (no die) gives its last line as the error
    out=$'\n'$out hint=''
    err=${out##*$'\n'"$PROG: error: "} pre=${out%$'\n'"$PROG: error: "*}
    if [[ $err == *$'\n'* ]]; then hint=${err#*$'\n'} err=${err%%$'\n'*}; fi
    if [[ $out != *$'\n'"$PROG: error: "* || ( -n $hint && $hint != "hint: "* ) ]]; then
      err=${out##*$'\n'} hint='' pre=${out%$'\n'*}
    fi
    hint=${hint#hint: }
    init_fail sbx-base/ "$err" "${hint:-$(default_hint)}" "${pre#$'\n'}"
    INIT_FETCH_FAILED=1
  fi
}

# IN-A1: writes sbx-local/IMAGES.lock for the fetched sbx-base/, a slow step
# (OUT-03). Check and write run in one subshell, so a wrong setup, which dies
# there, is a failed step as well (IN-A2): the hint names its fix, if any,
# and the command to repeat. A lock that exists stays, as every item does
init_lock() {
  local out fix
  if [ -e "$INIT_DIR/$LOCK_FILE" ]; then st_line ok "$LOCK_FILE" Exists; return; fi
  st_work "$LOCK_FILE" Checking 'the registry for the images of sbx-base/'
  if out=$({
    DIE_WHOLE=1
    cd "$INIT_DIR" || die "cannot open $INIT_DIR"
    check_images "$BASE_DIR" || die "$IMG_ERR"
    write_lock
  } 2>&1); then
    if [ -n "$out" ]; then st_close; printf '%s\n' "$out" >&2; fi
    st_line ok "$LOCK_FILE" Created
    return
  fi
  # the message of die is the last line
  split_fix "${out##*$'\n'}"
  fix="run '$RUN update --images'"
  [ "$(pwd -P)" = "$INIT_DIR" ] || fix+=" in $INIT_DIR"
  [ -z "$ERR_HINT" ] || fix="$ERR_HINT, then $fix"
  [[ $out == *$'\n'* ]] || out=''
  init_fail "$LOCK_FILE" "${ERR_MSG#"$PROG: "}" "$fix" "${out%$'\n'*}"
}

# Step 3 of V7-14, a slow step: clones INIT_REPO unless its folder exists.
# Git's output is hidden; on a failure its last lines follow the error line
# (O54). AD-69: init sets no worktree.useRelativePaths
init_clone() {
  local ws=mnt-workspaces/$INIT_REPO_DIR out reason
  if [ -z "$INIT_REPO" ]; then
    st_line skip "$ws" Skipped 'no --repo'
    return
  fi
  if [ -d "$INIT_DIR/$ws" ]; then st_line ok "$ws/" Exists
  else
    st_work "$ws/" Cloning "$INIT_REPO"
    if ! out=$(git clone -- "$INIT_REPO" "$INIT_DIR/$ws" 2>&1); then
      # O68: the reason is Git's last line without its 'fatal: ' or 'error: '
      reason=$(sed '/^[[:space:]]*$/d' <<<"$out" | tail -n 1)
      reason=${reason#fatal: } reason=${reason#error: }
      INIT_CLONE_FAILED=1
      init_fail "$ws/" "${reason:-git clone failed}" \
        'check the repo and your access to it, then clone it as shown in the next steps' \
        "$(git_tail <<<"$out")"
      return
    fi
    st_line ok "$ws/" Cloned "$INIT_REPO"
  fi
  INIT_WORKING_DIR=/workspaces/$INIT_REPO_DIR
}

# Prints repo $1 for a command that runs in another folder: a relative local
# path as an absolute one, a URL (also <host>:<path>) as it is
portable_repo() {
  if [[ $1 == /* || $1 == *://* || $1 =~ ^[^/]+: ]]; then echo "$1"
  else realpath -ms -- "$1"
  fi
}

# V7-14 O70, OUT-06: the one block of next steps; each part only when needed.
# T3: commands have no prefix, so they can be pasted; text is a '# ' comment
init_next_steps() {
  local url='<repo-url>' dir='<repo>' title='# clone your repos into mnt-workspaces/, for example:'
  printf '\nNext steps:\n'
  [ "$(pwd -P)" = "$(realpath -m -- "$INIT_DIR")" ] || echo "  cd $(sh_word "$INIT_DIR")"
  # HN-03, HN-05: a failed fetch puts its next step first
  if ((INIT_FETCH_FAILED)); then
    echo '  # fix base_repo or base_ref in sbxctr.toml, then:'
    echo "  $RUN update"
  fi
  if ((INIT_CLONE_FAILED)); then
    url=$(sh_word "$(portable_repo "$INIT_REPO")") dir=$INIT_REPO_DIR
    title='# clone the repo into mnt-workspaces/:'
  fi
  if [ -z "$INIT_WORKING_DIR" ]; then
    printf '  %s\n' "$title" "git clone -- $url mnt-workspaces/$dir" \
      '# optional: set the working directory of the agent container in sbxctr.toml:' \
      '#   [agent]' "#   working_dir = \"/workspaces/$dir\""
  fi
  printf '  %s\n' \
    '# create the files/folders you want to share in mnt-home/, then:' \
    "$RUN config mounts" "$RUN up"
}

init_main() {
  local dir norel=0 inter=0 here=0 answer version p item clone
  parse_opts init init "$@"
  excl '--here --dir' '--here --code-dir' '--code-dir --dir'
  INIT_NAME=${OPTS[--name]-} INIT_REPO=${OPTS[--repo]-}
  ! opt_set --no-relative-worktrees || norel=1
  ! opt_set --interactive || inter=1
  ! opt_set --here || here=1
  # V7-14: the base options are checked as SY-01 and SY-02 before any change
  if opt_set --base-repo; then
    p=$(base_repo_problem "${OPTS[--base-repo]}" --base-repo)
    split_message "$p"
    [ -z "$p" ] || uerr "$ERR_MSG" "$ERR_HINT"
  fi
  if opt_set --base-ref; then
    p=$(base_ref_problem "${OPTS[--base-ref]}" --base-ref)
    split_message "$p"
    [ -z "$p" ] || uerr "$ERR_MSG" "$ERR_HINT"
  fi
  [ -n "$INIT_REPO" ] || ((inter || here)) || uerr "--repo required, not empty"
  [ -z "$INIT_REPO" ] || init_repo_dir
  if ((!inter && !here)) && [[ -z $INIT_NAME && -z ${OPTS[--dir]-} ]]; then
    init_derive_name
  fi
  # V7-14: a project file above the current folder is never read, so the
  # base of a new project never comes from another project
  PCONF_LOADED=1
  load_config
  init_base_source
  if ((inter && !here)) && [ -z "$INIT_REPO" ]; then
    ask INIT_REPO 'Repository (git URL or path): '
    [ -n "$INIT_REPO" ] || die "no repository given"
    init_repo_dir
  fi
  init_target "$here"
  dir=$INIT_DIR

  # Every check that can fail runs before the first line (V7-14)
  for item in mnt-home mnt-workspaces mnt-workspaces/worktrees sbx-local; do
    init_check_dir "$item"
  done
  [ ! -d "$dir/.hidden" ] || die "$dir/.hidden exists and is a folder"
  # the swap of the fetch would remove an sbx-base/ without MANIFEST
  if [[ -e $dir/sbx-base || -L $dir/sbx-base ]] && [ ! -f "$dir/sbx-base/MANIFEST" ]; then
    die "$dir/sbx-base exists without MANIFEST" "move it away first"
  fi
  # OUT-01: the objects and status words are known up front, so the tty
  # columns are set before the first status line
  st_cols mnt-home/ mnt-workspaces/worktrees/ sbx-local/SHADOWS .hidden sbxctr.toml "$LOCK_FILE" \
    "mnt-workspaces/${INIT_REPO_DIR:+$INIT_REPO_DIR/}" sbx-base/ git -- Created \
    Exists Skipped Cloning Cloned Fetching Fetched Checking Outdated Error
  # OUT-05: the label lines; --interactive adds what it will clone and fetch
  local -a labels=('Project folder' "$dir" 'Project name' "$INIT_NAME")
  if ((inter)); then
    clone='none (no --repo)'
    [ -z "$INIT_REPO" ] || clone="$INIT_REPO into mnt-workspaces/$INIT_REPO_DIR/"
    labels+=(Clone "$clone" Base "$INIT_BASE_REPO at $INIT_BASE_REF")
  fi
  st_labels "${labels[@]}"
  # AD-69: up sets relative worktrees in the agent, which needs a host Git
  # of 2.48 or later (WS-04); init only warns, with a status line
  version=$(git --version 2>/dev/null) || version=''
  if [[ $version =~ ([0-9]+)\.([0-9]+)[.0-9]* ]] &&
    ((BASH_REMATCH[1] < 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] < 48))); then
    st_line warn git Outdated "${BASH_REMATCH[0]} is older than 2.48; 'up' cannot set worktree.useRelativePaths" \
      'install Git 2.48 or later on the host'
  fi
  if ((inter)); then
    ask answer 'Proceed? [y/N] '
    case ${answer,,} in y | yes) ;; *) die aborted ;; esac
  fi

  # Steps 1 and 2 of V7-14: one status line per item; a failure stops init
  for item in mnt-home mnt-workspaces/worktrees; do
    if [ -d "$dir/$item" ]; then st_line ok "$item/" Exists
    else
      init_try "$item/" mkdir -p -- "$dir/$item"
      st_line ok "$item/" Created
    fi
  done
  if [ -e "$dir/sbx-local/SHADOWS" ]; then st_line ok sbx-local/SHADOWS Exists
  else
    init_try sbx-local/SHADOWS mkdir -p -- "$dir/sbx-local"
    init_try sbx-local/SHADOWS init_put "$dir/sbx-local/SHADOWS" echo '# sbxctr shadows'
    st_line ok sbx-local/SHADOWS Created
  fi
  if [ -e "$dir/.hidden" ]; then st_line ok .hidden Exists
  else
    init_try .hidden init_put "$dir/.hidden" printf 'mnt-home\nsbx-base\nsbx-keep\nsbx-local\n'
    st_line ok .hidden Created
  fi
  init_clone
  # Step 4 comes after the clone (O85): an interrupted clone leaves no
  # sbxctr.toml, so init --here can run again
  init_try sbxctr.toml init_put "$dir/sbxctr.toml" init_toml "$INIT_NAME" "$norel"
  st_line ok sbxctr.toml Created
  # Step 5: the fetch, or the version of the snapshot that is kept
  if [ -f "$dir/sbx-base/MANIFEST" ]; then
    read_manifest "$dir/sbx-base/MANIFEST" sbx-base/MANIFEST || true
    st_line ok sbx-base/ Exists "$M_VERSION"
  else
    init_fetch
    # IN-A3: only for a new base, as containers may exist for a kept one
    ((INIT_FETCH_FAILED)) || init_lock
  fi
  cut_hint
  init_next_steps
  exit "$INIT_FAILED"
}

# --- completion ---

NAMES=() ALIASES=() LIST_ITEMS=()
readonly ALIAS_RE='^[A-Za-z0-9_+][A-Za-z0-9._+-]*$'
readonly ALIAS_HINT="use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"

# Sets LIST_ITEMS from the comma list $1: items trimmed, empty ones dropped (OP-12)
split_list() {
  local item
  local -a parts
  LIST_ITEMS=()
  IFS=, read -r -a parts <<<"$1" || true
  for item in ${parts[@]+"${parts[@]}"}; do
    item=${item##+([[:blank:]])}
    item=${item%%+([[:blank:]])}
    [ -z "$item" ] || LIST_ITEMS+=("$item")
  done
}

# Sets ALIASES from the comma list $2 (IM-06): with strict=1 ($1) a bad item
# is a usage error, else it is skipped with a warning
alias_list() {
  local strict=$1 item
  ALIASES=()
  split_list "$2"
  warn_hold
  for item in ${LIST_ITEMS[@]+"${LIST_ITEMS[@]}"}; do
    if [[ ! $item =~ $ALIAS_RE ]]; then
      if ((strict)); then uerr "invalid alias '$item'" "$ALIAS_HINT"; fi
      warn "skipping alias '$item': the name is invalid" "$ALIAS_HINT"
    elif [[ $item == sbxctr.sh || $item == sbxctr ]]; then
      if ((strict)); then uerr "alias '$item' is reserved"; fi
      warn "skipping alias '$item': the name is reserved" \
        'remove it from the key aliases; it works without an alias'
    elif [[ " ${ALIASES[*]-} " == *" $item "* ]]; then
      if ((strict)); then uerr "--aliases lists '$item' twice"; fi
      warn "skipping alias '$item': listed twice" 'remove one of them from the key aliases'
    else
      ALIASES+=("$item")
    fi
  done
  warn_flush
}

# Usage-error phase of --aliases; the key and env are read later by
# aliases_from_setting, once config may be loaded
aliases_from_opt() {
  ! opt_set --aliases || alias_list 1 "${OPTS[--aliases]}"
}

aliases_from_setting() {
  opt_set --aliases || alias_list 0 "$(setting aliases '')"
}

# Sets NAMES, the names the completion code registers (CO-09)
set_names() {
  NAMES=(sbxctr.sh sbxctr ${ALIASES[@]+"${ALIASES[@]}"})
}

# Shell-neutral candidate logic shared by the bash and zsh code (CO-07):
# _sbxctr_pick gets the words after the command name, the last one being the
# word under the cursor; it sets _sbxctr_K (words, dirs, none) and
# _sbxctr_R (space-separated, unfiltered words)
emit_common() {
  cat <<'C'
_sbxctr_opt() {
  local f=$1 x
  shift
  [[ $_sbxctr_used == *" $f "* ]] && return 0
  for x; do [[ $_sbxctr_used == *" $x "* ]] && return 0; done
  _sbxctr_R+=" $f"
  return 0
}
_sbxctr_root() {
  local d=$PWD
  while :; do
    if [[ -f $d/sbxctr.toml ]]; then _sbxctr_D=$d; return 0; fi
    [[ -n $d && $d != / ]] || return 1
    d=${d%/*}
  done
}
_sbxctr_base_files() {
  local f
  _sbxctr_root || return 0
  if [[ -n ${ZSH_VERSION-} ]]; then setopt localoptions nullglob; fi
  for f in "$_sbxctr_D"/sbx-base/*; do
    [[ -f $f && ! -L $f ]] || continue
    f=${f##*/}
    [[ $f == MANIFEST ]] || _sbxctr_R+=" $f"
  done
  return 0
}
_sbxctr_shadowed() {
  local n rest
  _sbxctr_root || return 0
  [[ -f $_sbxctr_D/sbx-local/SHADOWS ]] || return 0
  while IFS=$'\t' read -r n rest; do
    [[ -z $n || $n == '#'* ]] || _sbxctr_R+=" $n"
  done <"$_sbxctr_D/sbx-local/SHADOWS"
  return 0
}
_sbxctr_pick() {
  local n=$# sub=${1-} prev= f= verb=
  _sbxctr_K=none _sbxctr_R= _sbxctr_used=" "
  prev=$sub
  if (( n == 1 )); then
    _sbxctr_K=words
    _sbxctr_R='init update shadow diff exec keep completion config cf pm podman install doctor help build up ps stop start down proxy-restart broker-restart broker-check test dk docker -h --help -v --version'
    return 0
  fi
  shift
  if (( n > 2 )); then verb=$1; fi
  while (( $# > 1 )); do
    case $1 in
      --*=*) _sbxctr_used+="${1%%=*} " ;;
      *) _sbxctr_used+="$1 " ;;
    esac
    prev=$1; shift
  done
  # OUT-04: the value of --console; only the commands that take it offer it
  if [[ $prev == --console ]]; then
    f=$sub
    case $sub in pm|podman|cf|config) f="group $verb" ;; esac
    case $f in
      help|dk|docker|exec|diff|'group '|'group -'*) ;;
      *) _sbxctr_K=words; _sbxctr_R='auto tty plain'; return 0 ;;
    esac
  fi
  case $sub in
    init)
      case $prev in
        --dir|--code-dir) _sbxctr_K=dirs; return 0 ;;
        --name|--repo|--base-repo|--base-ref) return 0 ;;
      esac
      _sbxctr_K=words
      _sbxctr_opt --here --dir --code-dir
      _sbxctr_opt --name
      _sbxctr_opt --dir --here --code-dir
      _sbxctr_opt --code-dir --here --dir
      for f in --repo --base-repo --base-ref --no-relative-worktrees --interactive --console --help; do
        _sbxctr_opt $f
      done ;;
    update)
      _sbxctr_K=words; _sbxctr_opt --base; _sbxctr_opt --images
      _sbxctr_opt --dry-run --yes -y; _sbxctr_opt --yes -y --dry-run
      _sbxctr_opt --console; _sbxctr_opt --help ;;
    shadow)
      _sbxctr_K=words; _sbxctr_opt --ack; _sbxctr_opt --console; _sbxctr_opt --help
      _sbxctr_base_files ;;
    diff) _sbxctr_K=words; _sbxctr_opt --help; _sbxctr_shadowed ;;
    exec)
      _sbxctr_K=words
      if [[ $prev == --service ]]; then _sbxctr_R='agent proxy broker'; return 0; fi
      _sbxctr_opt --service; _sbxctr_opt --help ;;
    keep)
      _sbxctr_K=words
      if [[ $prev == --service ]]; then _sbxctr_R='agent proxy broker'; return 0; fi
      _sbxctr_opt --service; _sbxctr_opt --force; _sbxctr_opt --console; _sbxctr_opt --help ;;
    completion)
      _sbxctr_K=words
      [[ $prev == --aliases ]] && { _sbxctr_K=none; return 0; }
      if [[ $_sbxctr_used != *" bash "* && $_sbxctr_used != *" zsh "* ]]; then
        _sbxctr_R='bash zsh'
        [[ $1 == -* ]] || return 0
      fi
      _sbxctr_opt --aliases
      _sbxctr_opt --write
      if [[ $_sbxctr_used == *" --write "* ]]; then _sbxctr_opt --force; _sbxctr_opt --console; fi
      _sbxctr_opt --help ;;
    install)
      [[ $prev == --install-dir ]] && { _sbxctr_K=dirs; return 0; }
      [[ $prev == --aliases ]] && return 0
      _sbxctr_K=words
      [[ $prev == --completion ]] && { _sbxctr_R='bash zsh'; return 0; }
      _sbxctr_opt --install-dir
      _sbxctr_opt --aliases
      _sbxctr_opt --completion --no-completion
      _sbxctr_opt --no-completion --completion
      _sbxctr_opt --force
      _sbxctr_opt --console
      _sbxctr_opt --help ;;
    up|start|broker-restart)
      case $prev in --max-runtime|--revoke-grace) return 0 ;; esac
      _sbxctr_K=words
      if [[ $sub == up ]]; then _sbxctr_opt --build; _sbxctr_opt --unsafe; fi
      _sbxctr_opt --max-runtime; _sbxctr_opt --revoke-grace; _sbxctr_opt --console; _sbxctr_opt --help ;;
    doctor) _sbxctr_K=words; _sbxctr_opt --console; _sbxctr_opt --help ;;
    down) _sbxctr_K=words; _sbxctr_opt --now; _sbxctr_opt --console; _sbxctr_opt --help ;;
    build) _sbxctr_K=words; _sbxctr_opt --pull; _sbxctr_opt --console; _sbxctr_opt --help ;;
    ps|stop|proxy-restart|broker-check|test)
      _sbxctr_K=words; _sbxctr_opt --console; _sbxctr_opt --help ;;
    pm|podman)
      _sbxctr_K=words
      case $verb in
        up|start|broker-restart)
          case $prev in --max-runtime|--revoke-grace) _sbxctr_K=none; return 0 ;; esac
          if [[ $verb == up ]]; then _sbxctr_opt --build; _sbxctr_opt --unsafe; fi
          _sbxctr_opt --max-runtime; _sbxctr_opt --revoke-grace; _sbxctr_opt --console; _sbxctr_opt --help ;;
        down) _sbxctr_opt --now; _sbxctr_opt --console; _sbxctr_opt --help ;;
        build) _sbxctr_opt --pull; _sbxctr_opt --console; _sbxctr_opt --help ;;
        ps|stop|proxy-restart|broker-check|test) _sbxctr_opt --console; _sbxctr_opt --help ;;
        *) if (( n == 2 )); then
             _sbxctr_R='build up ps stop start down proxy-restart broker-restart broker-check test --help'
           else _sbxctr_K=none; fi ;;
      esac ;;
    cf|config)
      _sbxctr_K=words
      case $verb in
        show|path|validate)
          _sbxctr_opt --user --project; _sbxctr_opt --project --user
          _sbxctr_opt --console
          _sbxctr_opt --help ;;
        gen)
          _sbxctr_opt --user --project; _sbxctr_opt --project --user
          _sbxctr_opt --dry-run --diff --force
          _sbxctr_opt --diff --dry-run --force
          _sbxctr_opt --force --dry-run --diff
          _sbxctr_opt --console
          _sbxctr_opt --help ;;
        keys) _sbxctr_opt --console; _sbxctr_opt --help ;;
        mounts)
          _sbxctr_opt --update --force; _sbxctr_opt --force --update
          _sbxctr_opt --add-all --remove-all; _sbxctr_opt --remove-all --add-all
          _sbxctr_opt --diff; _sbxctr_opt --console; _sbxctr_opt --help ;;
        *) if (( n == 2 )); then
             _sbxctr_R='show path gen keys validate mounts --help'
           else _sbxctr_K=none; fi ;;
      esac ;;
    help)
      _sbxctr_K=words
      if (( n == 2 )); then
        _sbxctr_R='init update shadow diff exec keep completion install doctor help dk docker config cf pm podman build up ps stop start down proxy-restart broker-restart broker-check test'
      elif (( n == 3 )); then
        case $prev in
          config|cf) _sbxctr_R='show path gen keys validate mounts' ;;
          pm|podman) _sbxctr_R='build up ps stop start down proxy-restart broker-restart broker-check test' ;;
        esac
      fi ;;
  esac
  return 0
}
C
}

emit_bash() {
  cat <<'B'
# bash completion for sbxctr.sh, generated by `sbxctr.sh completion bash`
# load with:  eval "$(sbxctr.sh completion bash)"
_sbxctr_line_words() {
  local line=${COMP_LINE:0:COMP_POINT} i w ws
  _sbxctr_words=()
  for (( i = 0; i <= COMP_CWORD; i++ )); do
    ws=${line%%[![:space:]]*}
    line=${line#"$ws"}
    if (( i == COMP_CWORD )); then w=$line; else w=${COMP_WORDS[i]-}; fi
    if (( ${#_sbxctr_words[@]} == 0 )) || [[ -n $ws ]]; then
      _sbxctr_words[${#_sbxctr_words[@]}]=$w
    else
      _sbxctr_words[${#_sbxctr_words[@]}-1]+=$w
    fi
    line=${line:${#w}}
  done
  return 0
}
B
  emit_common
  cat <<'B'
_sbxctr_candidates() {
  _sbxctr_kind=none
  _sbxctr_reply=()
  (( ${#_sbxctr_words[@]} >= 2 )) || return 0
  _sbxctr_pick "${_sbxctr_words[@]:1}"
  _sbxctr_kind=$_sbxctr_K
  IFS=' ' read -ra _sbxctr_reply <<<"$_sbxctr_R"
  return 0
}
_sbxctr() {
  local -a _sbxctr_words _sbxctr_reply
  local _sbxctr_kind cur IFS=$'\n'
  _sbxctr_line_words
  _sbxctr_candidates
  cur=${_sbxctr_words[${#_sbxctr_words[@]}-1]}
  COMPREPLY=()
  case $_sbxctr_kind in
    words) COMPREPLY=( $(compgen -W "${_sbxctr_reply[*]}" -- "$cur") ) ;;
    dirs)
      COMPREPLY=( $(compgen -d -- "$cur") )
      compopt -o filenames 2>/dev/null ;;
  esac
  return 0
}
B
  echo "complete -F _sbxctr ${NAMES[*]}"
}

emit_zsh_defs() {
  emit_common
  cat <<'Z'
_sbxctr_candidates() {
  REPLY=none
  reply=()
  (( CURRENT >= 2 )) || return 0
  _sbxctr_pick "${(@)words[2,CURRENT]}"
  REPLY=$_sbxctr_K
  reply=( ${=_sbxctr_R} )
  return 0
}
_sbxctr() {
  local REPLY
  local -a reply
  _sbxctr_candidates
  case $REPLY in
    words) compadd -a reply ;;
    dirs) _path_files -/ ;;
  esac
}
Z
}

emit_zsh_eval() {
  printf '%s\n' '# zsh completion for sbxctr.sh, generated by `sbxctr.sh completion zsh`' \
    '# load with:  eval "$(sbxctr.sh completion zsh)"  after compinit'
  emit_zsh_defs
  printf '%s\n' 'if (( $+functions[compdef] )); then' "  compdef _sbxctr ${NAMES[*]}" 'else' \
    "  print -u2 'sbxctr.sh: run compinit before eval \"\$(sbxctr.sh completion zsh)\"'" 'fi'
}

emit_zsh_file() {
  printf '%s\n' "#compdef ${NAMES[*]}" '# zsh completion for sbxctr.sh, generated by `sbxctr.sh completion zsh --write`'
  emit_zsh_defs
  printf '%s\n' '_sbxctr "$@"'
}

# --- install helper (IM-09), shared by install and completion --write ---

PLAN_KIND=() PLAN_PATH=() PLAN_ARG=() PLAN_TMP=''

# Adds a target: kind copy (arg is the source), link (arg is the link value),
# or bash/zsh (arg is the function that prints the completion file)
plan_add() {
  PLAN_KIND+=("$1")
  PLAN_PATH+=("$2")
  PLAN_ARG+=("$3")
}

# Dies for a tagged build; command $1 names the message (before config is read)
check_tagged() {
  [[ $VERSION =~ ^[0-9]+$ ]] ||
    die "$1: version $VERSION is a tagged build; use --force to continue"
}

# Adds the targets of the completion of shell $1 (CO-10); needs ALIASES
plan_completion() {
  local dir n
  set_names
  if [ "$1" = bash ]; then
    dir=${BASH_COMPLETION_USER_DIR:-}
    dir=${dir%%:*}
    [ -n "$dir" ] || dir=${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion
    dir+=/completions
    clean_slashes dir
    plan_add bash "$dir/sbxctr.sh" emit_bash
    for n in "${NAMES[@]:1}"; do plan_add link "$dir/$n" sbxctr.sh; done
  else
    dir=${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions
    clean_slashes dir
    plan_add zsh "$dir/_sbxctr" emit_zsh_file
  fi
}

# Checks every target, then writes them in order; $1 is 1 for --force
run_plan() {
  local force=$1 i t dir
  for t in "${PLAN_PATH[@]}"; do
    [ ! -d "$t" ] || die "$t is a folder" 'remove or rename the folder, then run the command again'
  done
  for i in "${!PLAN_PATH[@]}"; do
    t=${PLAN_PATH[i]}
    [ "${PLAN_KIND[i]}" = copy ] || continue
    [ -e "$t" ] || continue
    [ "$(readlink -f "$t")" != "${PLAN_ARG[i]}" ] ||
      die "$t and ${PLAN_ARG[i]} are the same file"
  done
  if ((!force)); then
    for t in "${PLAN_PATH[@]}"; do
      if [ -e "$t" ] || [ -L "$t" ]; then die "$t exists; use --force to replace it"; fi
    done
  fi
  trap '[ -z "$PLAN_TMP" ] || rm -f "$PLAN_TMP"' EXIT
  # OUT-01: the targets are known, so the columns are set up front
  st_cols "${PLAN_PATH[@]}" --
  for t in "${PLAN_KIND[@]}"; do
    case $t in copy) st_cols -- Installed ;; link) st_cols -- Linked ;; *) st_cols -- Written ;; esac
  done
  for i in "${!PLAN_PATH[@]}"; do
    t=${PLAN_PATH[i]} dir=${t%/*}
    # the folder part of a target in / is empty
    mkdir -p "${dir:-/}"
    PLAN_TMP=$(mktemp "$dir/.${t##*/}.XXXXXX")
    case ${PLAN_KIND[i]} in
      copy) cp "${PLAN_ARG[i]}" "$PLAN_TMP"; chmod 755 "$PLAN_TMP" ;;
      link) rm -f "$PLAN_TMP"; ln -s "${PLAN_ARG[i]}" "$PLAN_TMP" ;;
      *) "${PLAN_ARG[i]}" >"$PLAN_TMP"; chmod 644 "$PLAN_TMP" ;;
    esac
    mv -f "$PLAN_TMP" "$t"
    PLAN_TMP=''
    case ${PLAN_KIND[i]} in
      copy) st_line ok "$t" Installed ;;
      link) st_line ok "$t" Linked ;;
      *) st_line ok "$t" Written ;;
    esac
    # OUT-13: before the block below when this is the last status line
    ((i + 1 < ${#PLAN_PATH[@]})) || cut_hint
    if [ "${PLAN_KIND[i]}" = zsh ]; then
      # OUT-06: a blank line before a titled block
      printf '\nadd this line to ~/.zshrc before compinit:\n  fpath=(%q $fpath)\n' "$dir"
    fi
  done
  trap - EXIT
}

# --- doctor ---

# One doctor status line (OUT-08): object $2, details $4; with $1 = 0 the
# word is OK, else word $3 with the error glyph and hint $5; returns $1
doctor_check() {
  if (($1 == 0)); then st_line ok "$2" OK "${4-}"; else st_line err "$2" "$3" "${4-}" "$5"; fi
  return "$1"
}

# The hint for a missing or outdated tool $1 (a name, or a name and version);
# it names no command, as the package managers differ
install_fix() { echo "install $1 with the package manager of your system"; }

# True when version $1 is $2 or later, compared number by number
version_ge() {
  local -a a b
  local i x y
  IFS=. read -r -a a <<<"$1"
  IFS=. read -r -a b <<<"$2"
  for ((i = 0; i < ${#a[@]} || i < ${#b[@]}; i++)); do
    x=$((10#${a[i]:-0})) y=$((10#${b[i]:-0}))
    ((x == y)) || return $((x < y))
  done
  return 0
}

# Prints the first version number in the first 3 lines of `$1 --version`
# (shellcheck prints it on line 2)
tool_version() {
  local line='' re='[0-9]+(\.[0-9]+)*' i
  {
    for i in 1 2 3; do
      IFS= read -r line || break
      if [[ $line =~ $re ]]; then printf '%s\n' "${BASH_REMATCH[0]}"; break; fi
    done
  } < <("$1" --version 2>/dev/null) || true
}

# CM-10: git must exist; older than 2.48 only warns (Outdated), since only
# relative worktrees (worktree.useRelativePaths) need it
doctor_git() {
  local v
  command -v git >/dev/null 2>&1 || { doctor_check 1 git Missing '' "$(install_fix git)"; return; }
  v=$(tool_version git)
  if version_ge "$v" 2.48; then
    doctor_check 0 git '' "$v (2.48 or later for relative worktrees)"
  else
    st_line warn git Outdated "${v:-of unknown version} (relative worktrees need 2.48 or later)" \
      "$(install_fix 'git 2.48 or later')"
  fi
}

# Checks that tool $1 exists; with floor $2, also its version. With $3 =
# optional a missing tool is Skipped and the check never fails
doctor_tool() {
  local name=$1 floor=${2:-} v rc=0
  if ! command -v "$name" >/dev/null 2>&1; then
    if [ "${3-}" = optional ]; then
      st_line skip "$name" Skipped 'optional, not found'
      return 0
    fi
    doctor_check 1 "$name" Missing "${floor:+needs $floor or later}" \
      "$(install_fix "$name${floor:+ $floor or later}")"
    return
  fi
  if [ "$name" = podman ]; then v=$(podman_version); else v=$(tool_version "$name"); fi
  if [ -n "$floor" ]; then
    version_ge "$v" "$floor" || rc=1
    doctor_check "$rc" "$name" Outdated "${v:-of unknown version} (needs $floor or later)" \
      "$(install_fix "$name $floor or later")"
  else
    doctor_check 0 "$name" '' "${v:-of unknown version}"
  fi
}

# Checks that timeout is GNU coreutils 9, an optional check: another timeout
# warns; the tests need it, as uutils 0.10 timeout 0 does not forward TERM
# (docs/tech-debt.md, TD-10)
doctor_gnu_timeout() {
  local v=''
  if ! command -v timeout >/dev/null 2>&1; then
    st_line skip timeout Skipped 'optional, not found'
    return
  fi
  IFS= read -r v < <(timeout --version 2>/dev/null) || true
  if [[ $v == 'timeout (GNU coreutils) 9'* ]]; then
    st_line ok timeout OK "${v#timeout }"
  else
    st_line warn timeout Missing "not GNU coreutils 9${v:+ ($v)}" \
      "$(install_fix 'GNU coreutils 9')"
  fi
}

# Prints the encryption state of the swap (CMD-11); never fails. SBXCTR_ROOT
# is a test-only hook that moves /proc and /sys. The Darwin branch is untested
# on macOS (MAC-06)
swap_info() {
  local root=${SBXCTR_ROOT:-} dev res d uuid name sw='' r
  local -a results=()
  case $OS in
    Linux)
      [ -r "$root/proc/swaps" ] || { echo unknown; return 0; }
      {
        read -r _ || true
        while read -r dev _; do
          uuid=
          case $dev in
            /dev/zram*) res='zram (in memory)' ;;
            /dev/dm-* | /dev/mapper/*)
              if [[ $dev == /dev/dm-* ]]; then
                d=$root/sys/block/${dev#/dev/}
                [ -r "$d/dm/uuid" ] || d=
              else
                name=${dev#/dev/mapper/} d=
                for r in "$root"/sys/block/dm-*; do
                  if [ -r "$r/dm/name" ] && [ "$(<"$r/dm/name")" = "$name" ]; then d=$r; break; fi
                done
              fi
              [ -z "$d" ] || [ ! -r "$d/dm/uuid" ] || uuid=$(<"$d/dm/uuid")
              if [ -z "$d" ]; then res='encryption unknown'
              elif [[ $uuid == CRYPT-* ]]; then res=encrypted
              else res='encryption unknown' # e.g. LVM on a LUKS volume
              fi ;;
            *) res='encryption unknown' ;;
          esac
          results+=("$res")
        done
      } <"$root/proc/swaps"
      ((${#results[@]})) || { echo 'no swap'; return 0; }
      for res in "${results[@]}"; do
        [[ ", $sw, " == *", $res, "* ]] || sw+=${sw:+, }$res
      done
      echo "$sw" ;;
    Darwin)
      if sw=$(sysctl -n vm.swapusage 2>/dev/null); then
        if [[ $sw == *'(encrypted)'* ]]; then echo encrypted; else echo 'not encrypted'; fi
      else
        echo unknown
      fi ;;
    *) echo unknown ;;
  esac
}

# Checks the tools and settings of this host; starts nothing (CMD-10). The
# config decides only whether Podman is needed (PV-05); its problems belong
# to config validate, so it is read quietly
doctor_main() {
  local rc=0 have runtime
  parse_opts doctor doctor "$@"
  WARN_MODE=quiet load_config
  runtime=$(setting runtime podman)
  echo "$PROG version $VERSION"
  # one column layout for the status lines of all sections (OUT-01)
  st_hold
  st_text required
  have=${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}
  version_ge "$have" "$BASH_MIN" || rc=1
  doctor_check "$rc" bash Outdated "$have (needs $BASH_MIN or later)" \
    "$(install_fix "bash $BASH_MIN or later")" || true
  if [ "$runtime" = docker ]; then doctor_tool podman '' optional
  else doctor_tool podman "$PODMAN_MIN" || rc=1
  fi
  doctor_tool docker-compose || rc=1
  doctor_git || rc=1
  doctor_tool jq || rc=1
  doctor_tool age || rc=1
  doctor_tool sha256sum || rc=1
  if [ "$OS" = Darwin ]; then
    if realpath -m / >/dev/null 2>&1 && readlink -f / >/dev/null 2>&1 &&
      find / -maxdepth 0 -printf '' >/dev/null 2>&1; then
      doctor_check 0 'GNU tools' '' 'on PATH (realpath -m, readlink -f, find -printf)'
    else
      doctor_check 1 'GNU tools' Missing 'realpath -m, readlink -f, find -printf' \
        'install coreutils, findutils, and gnu-sed with Homebrew' || rc=1
    fi
    if [ "$runtime" = docker ]; then
      st_line skip 'podman machine' Skipped 'runtime is docker'
    elif command -v podman >/dev/null 2>&1 &&
      [ "$(podman machine inspect --format '{{.State}}' 2>/dev/null)" = running ]; then
      doctor_check 0 'podman machine' '' running
    else
      doctor_check 1 'podman machine' Error 'not running' "run 'podman machine start'" || rc=1
    fi
  else
    if command -v systemctl >/dev/null 2>&1; then doctor_check 0 systemctl
    else doctor_check 1 systemctl Missing '' 'use a host with systemd, which starts podman.socket' || rc=1; fi
    if [ -n "${XDG_RUNTIME_DIR:-}" ]; then doctor_check 0 XDG_RUNTIME_DIR
    else doctor_check 1 XDG_RUNTIME_DIR Missing 'not set' \
      'log in as this user, not with su or sudo' || rc=1; fi
  fi
  st_text optional
  doctor_tool age-plugin-yubikey '' optional
  doctor_tool shellcheck '' optional
  doctor_tool bats '' optional
  doctor_gnu_timeout
  st_text info
  st_text "swap: $(swap_info)"
  st_end
  return "$rc"
}

# --- runtime dispatch and install ---

# Forwards a top-level command to the group of the configured runtime
run_runtime() {
  local cmd=$1
  shift
  CMD_NAME=$cmd SEE=$cmd
  parse_opts "$cmd" "$cmd" "$@"
  load_config
  load_project_config
  read_runtime
  if [ "$RUNTIME" = docker ]; then dk_main; else pm_exec "$cmd"; fi
}

dk_main() {
  case ${1:-} in
    -h | --help) CMD_NAME=dk SEE=dk; print_cmd_help dk; return ;;
  esac
  # OUT-04: dk parses no options, so the forms are set here, before die
  con_tty 2 || true
  # IM-03: the message stays whole, as the e2e of spec-gh-test matches it;
  # the hint ends with "is not implemented", which that e2e also accepts
  die "dk (Docker) is not implemented yet; see INSTRUCTIONS.md" \
    "use '$RUN pm <command>' with podman; dk is not implemented"
}

install_main() {
  local dir force=0 src p abs sh item
  local -a path_dirs shells=()
  parse_opts install install "$@"
  excl '--completion --no-completion'
  ! opt_set --force || force=1
  if opt_set --completion; then
    split_list "${OPTS[--completion]}"
    ((${#LIST_ITEMS[@]})) || uerr "--completion needs a value"
    for item in "${LIST_ITEMS[@]}"; do
      [[ $item == bash || $item == zsh ]] ||
        uerr "unknown shell '$item'" 'use bash or zsh'
      [[ " ${shells[*]-} " != *" $item "* ]] || uerr "--completion lists '$item' twice"
      shells+=("$item")
    done
  fi
  aliases_from_opt
  ((force)) || check_tagged install
  load_config
  dir=${OPTS[--install-dir]-}
  [ -n "$dir" ] || dir=$(setting install_dir "$HOME/.local/bin")
  if [[ $dir == '~' ]]; then dir=$HOME
  elif [[ $dir == \~/* ]]; then dir=$HOME/${dir#\~/}
  fi
  clean_slashes dir
  aliases_from_setting
  if ! opt_set --completion && ! opt_set --no-completion; then
    # bash sets an unset SHELL itself; the environment shows the caller's value
    sh=$(printenv SHELL || true)
    case ${sh##*/} in
      bash | zsh) shells=("${sh##*/}") ;;
      *) warn "SHELL is '$sh', not bash or zsh; no completion installed" \
        "use '--completion bash' or '--completion zsh'" ;;
    esac
  fi
  src=$(readlink -f "${BASH_SOURCE[0]}")
  # / is the only folder that ends with a slash
  plan_add copy "${dir%/}/sbxctr.sh" "$src"
  plan_add link "${dir%/}/sbxctr" sbxctr.sh
  for item in ${ALIASES[@]+"${ALIASES[@]}"}; do plan_add link "${dir%/}/$item" sbxctr.sh; done
  for item in ${shells[@]+"${shells[@]}"}; do plan_completion "$item"; done
  run_plan "$force"
  abs=$(cd "$dir" && pwd -P)
  IFS=: read -ra path_dirs <<<"$PATH"
  for p in "${path_dirs[@]}"; do
    [[ ${p%/} == "${dir%/}" || ${p%/} == "$abs" ]] && return 0
  done
  # the quotes keep the line in one piece, to be copied
  warn "$dir is not on PATH" \
    "add this line to the startup file of your shell: 'export PATH=\"$dir:\$PATH\"'"
}

exec_main() {
  local svc=agent
  local -a flags=(-i)
  parse_opts exec exec "$@"
  ! opt_set --service || svc=${OPTS[--service]}
  [[ $svc == agent || $svc == proxy || $svc == broker ]] ||
    uerr "unknown service '$svc'" 'use agent, proxy, or broker'
  # The broker service is named broker in compose.broker.yaml
  [ "$svc" != broker ] || svc=broker
  load_project_config
  if [ "$svc" = broker ]; then
    load_config
    broker_is_on || broker_off
  fi
  project_name
  check_container_folder
  if [ -t 0 ] && [ -t 1 ]; then flags+=(-t); fi
  ((${#ARGS[@]})) || ARGS=(bash)
  exec podman exec "${flags[@]}" "$NAME.$svc" "${ARGS[@]}"
}

# --- keep (KP, AD-87) ---

readonly AGENT_HOME=/home/vscode
# The absolute path of sbx-keep/, set while keep holds the lock and may have a
# staging folder in it, and the absolute container paths to copy
KEEP_DIR='' KEEP_PATHS=()

# KP-11: removes every staging folder; the lock makes them ours or leftovers.
# A copied folder can lack the permissions that rm needs. chmod would follow
# a symlink given to it, so one is only removed. Never fails, only warns
keep_clean() {
  local d
  [ -n "$KEEP_DIR" ] || return 0
  for d in "$KEEP_DIR"/.partial.*; do
    [ -e "$d" ] || [ -L "$d" ] || continue
    [ -L "$d" ] || chmod -R u+rwx -- "$d" 2>/dev/null || true
    rm -rf -- "$d" 2>/dev/null || true
    if [ -e "$d" ] || [ -L "$d" ]; then
      warn "cannot remove $d" 'remove it by hand; the next keep also tries it'
    fi
  done
  return 0
}

# Drops double slashes, '.' components, and trailing slashes of the absolute
# path in variable $1
keep_normalize() {
  local -n _p=$1
  _p=$_p/
  _p=${_p//+(\/)/\/}
  while [[ $_p == */./* ]]; do _p=${_p//\/.\//\/}; done
  clean_slashes "$1"
}

# KP-04, KP-05: adds the container path that $2 stands for in service $1 to
# KEEP_PATHS; $3 = 1 (--force) allows folders that also hold image files
keep_path() {
  local p=$2 home=${HOME-}
  [[ $p != *[[:cntrl:]]* ]] ||
    die "path $(printf '%q' "$p") contains a control character" 'rename it in the container'
  [[ /$p/ != */../* ]] || uerr "path '$p' contains '..'" 'name an absolute path in the container'
  if [ "$1" != agent ]; then
    [[ $p == /* ]] || uerr "path '$p' is not absolute" \
      'name the full path in the container, for example /tmp/<file>'
    keep_normalize p
  else
    if [[ $p == '~' || $p == \~/* ]]; then p=$AGENT_HOME/${p#\~}
    elif [[ $p != /* ]]; then p=$AGENT_HOME/$p
    fi
    keep_normalize p
    # the shell expands ~ on the host, so $HOME stands for the agent's home
    [[ $home != /* ]] || keep_normalize home
    if [[ $home == /?* && $p/ != "$AGENT_HOME"/* && $p/ == "$home"/* ]]; then
      p=$AGENT_HOME${p#"$home"}
    fi
  fi
  case $p in
    / | /proc | /proc/* | /sys | /sys/* | /dev | /dev/*)
      die "cannot copy $p" 'name a deeper path, outside /proc, /sys, and /dev' ;;
  esac
  [[ $p != *'*'* ]] || die "podman cannot copy a path with '*': $p" 'name the folder above it'
  if [ "$1" = agent ] && (($3 == 0)) && keep_image_path "$p"; then
    die "$p also holds files of the image" 'name a deeper path, or use --force'
  fi
  KEEP_PATHS+=("$p")
}

# KP-05: succeeds if path $1 of the agent also holds files of the image
keep_image_path() {
  [[ $1 == /home || $1 == "$AGENT_HOME" || $1 == "$AGENT_HOME"/@(.config|.local|.local/bin|.cache) ]]
}

# KP-05: dies if two of KEEP_PATHS are equal or nested
keep_check_unique() {
  local i j a b
  for ((i = 0; i < ${#KEEP_PATHS[@]}; i++)); do
    for ((j = i + 1; j < ${#KEEP_PATHS[@]}; j++)); do
      a=${KEEP_PATHS[i]} b=${KEEP_PATHS[j]}
      [[ $a/ != "$b"/* && $b/ != "$a"/* ]] ||
        die "paths '$a' and '$b' overlap" 'name only the outer one'
    done
  done
}

# KP-07, KP-08: sets KEEP_RUNNING to the state of container $1 (true or
# false), and dies if it is missing or a mount overlaps one of KEEP_PATHS
KEEP_RUNNING=''
keep_check_container() {
  local out p m hits rc=0
  local -a info
  out=$(podman inspect --type container \
    --format '{{.State.Running}}{{range .Mounts}}{{"\n"}}{{.Destination}}{{end}}' "$1" 2>/dev/null) || {
    podman container exists "$1" || rc=$?
    ((rc != 1)) || die "container $1 does not exist" \
      "run '$RUN up'; files of a removed container are gone"
    die "cannot read the state of container $1" "check it with 'podman inspect $1'"
  }
  mapfile -t info <<<"$out"
  KEEP_RUNNING=${info[0]}
  for p in "${KEEP_PATHS[@]}"; do
    hits=''
    for m in "${info[@]:1}"; do
      clean_slashes m
      [[ $p/ != "$m"/* && $m/ != "$p"/* ]] || hits+=${hits:+, }$m
    done
    [ -z "$hits" ] || die "$p overlaps the mounts of $1: $hits" \
      'files of a mounted host folder are on the host already; name paths outside the mounts'
  done
}

# KP-10: /tmp of service $2 (container $1) is a tmpfs, except in the agent. A
# stop deletes its files, and podman cp then copies the /tmp of the image
keep_check_tmp() {
  local p
  [[ $2 != agent && $KEEP_RUNNING != true ]] || return 0
  for p in "${KEEP_PATHS[@]}"; do
    [[ $p/ != /tmp/* ]] || die "$1 is not running, so its files in /tmp are gone" \
      'start it, and copy the files while it runs'
  done
}

# KP-10: podman cp reads the container path as a glob pattern; prints path $1
# with a backslash before each special character
keep_escape() {
  local p=${1//\\/\\\\} c
  for c in '[' ']' '?'; do p=${p//"$c"/"\\$c"}; done
  printf '%s\n' "$p"
}

# KP-09: creates sbx-keep/ or checks it, only for you, and removes leftovers.
# A symlink there would lead the copies out of the project
keep_folder() {
  local dir=$PROJECT_DIR/sbx-keep
  [ ! -L "$dir" ] || die "$dir is a symlink" 'move it away'
  [ ! -e "$dir" ] || [ -d "$dir" ] || die "$dir is not a folder" 'move it away'
  [ -d "$dir" ] || mkdir -m 0700 -- "$dir" ||
    die "cannot create $dir" "check that you can write to $PROJECT_DIR"
  chmod 0700 -- "$dir" || die "cannot set the mode of $dir" 'check that it belongs to you'
  KEEP_DIR=$dir
  keep_clean
}

# KP-10: copies KEEP_PATHS of container $1 to a staging folder, then renames
# it to $2.<time> and sets KEEP_NAME to that name; on_exit cleans up. podman
# cp can exit 0 without a copy, so each copy is checked
KEEP_NAME=''
keep_copy() {
  local stage p base n=1
  stage=$(mktemp -d "$KEEP_DIR/.partial.XXXXXX") ||
    die "cannot create a folder in $KEEP_DIR" 'check the free space and that you can write there'
  for p in "${KEEP_PATHS[@]}"; do
    { mkdir -p -- "$stage${p%/*}" && podman cp "$1:$(keep_escape "$p")" "$stage$p" </dev/null &&
      [ ! -L "$stage$p" ] && { [ -f "$stage$p" ] || [ -d "$stage$p" ]; }; } ||
      die "cannot copy $p from $1" \
        'check the path, also the target of a symlink; files in /tmp of a stopped container are gone'
  done
  base=$2.$(date +%Y%m%d-%H%M%S)
  KEEP_NAME=$base
  while [ -e "$KEEP_DIR/$KEEP_NAME" ] || [ -L "$KEEP_DIR/$KEEP_NAME" ]; do
    KEEP_NAME=$base-$((n++))
  done
  mv -T -- "$stage" "$KEEP_DIR/$KEEP_NAME" ||
    die "cannot rename $stage" "check that you can write to $KEEP_DIR"
}

# KP-13: prints what keeps cp from writing mnt-home/$1, if anything: the
# target exists, or a folder above it is a symlink or no folder. The agent
# can plant a symlink there, and cp would write through it
keep_blocker() {
  local path=mnt-home rest=$1
  while [ -n "$rest" ]; do
    if [ -L "$path" ]; then echo "$path is a symlink"; return; fi
    if [ -e "$path" ] && [ ! -d "$path" ]; then echo "$path is not a folder"; return; fi
    path+=/${rest%%/*}
    if [[ $rest == */* ]]; then rest=${rest#*/}; else rest=''; fi
  done
  if [ -e "$path" ] || [ -L "$path" ]; then echo "$path exists"; fi
}

# KP-13, OUT-06: prints the steps that mount the copies below the agent's
# home; $1 is the folder that the user is in. A name with a character that a
# mount line cannot hold gets only a comment
keep_next_steps() {
  local p rel copy why parent made=$'\n' top=0
  local -a cmds=() skipped=() lines=()
  for p in "${KEEP_PATHS[@]}"; do
    if [[ $p != "$AGENT_HOME"/* ]] || keep_image_path "$p"; then continue; fi
    rel=${p#"$AGENT_HOME"/} copy=$(sh_word "sbx-keep/$KEEP_NAME$p")
    if [[ $rel == *[:\"\\$]* ]]; then
      skipped+=("# $copy: a mount line cannot hold ':', '\"', '\\', or '\$'")
      continue
    fi
    why=$(keep_blocker "$rel")
    if [ -n "$why" ]; then
      cmds+=("# $why; move it away first, then copy $copy to mnt-home/$rel")
    else
      parent=mnt-home/$rel parent=${parent%/*}
      if [ ! -d "$parent" ] && [[ $made != *$'\n'"$parent"$'\n'* ]]; then
        cmds+=("mkdir -p $(sh_word "$parent")")
        made+=$parent$'\n'
      fi
      cmds+=("cp -a $copy $(sh_word "mnt-home/$rel")")
    fi
    if [[ $rel == */* ]]; then lines+=("$(mount_line '#   ' "$rel")"); else top=1; fi
  done
  ((${#cmds[@]} + ${#skipped[@]})) || return 0
  printf '\nNext steps:\n'
  ((!${#skipped[@]})) || printf '  %s\n' "${skipped[@]}"
  ((${#cmds[@]})) || return 0
  [ "$1" = "$PROJECT_DIR" ] || echo "  cd $(sh_word "$PROJECT_DIR")"
  printf '  %s\n' '# to mount the copies, copy them to mnt-home/:' "${cmds[@]}"
  if ((${#lines[@]})); then
    [ -e "$MOUNTS_YAML" ] || echo "  $RUN shadow compose.mounts.yaml"
    printf '  %s\n' "# add these lines to $MOUNTS_YAML:" "${lines[@]}"
  fi
  ((!top)) || echo "  $RUN config mounts"
  echo "  $RUN up"
}

# KP: copies files of a container to a new folder in sbx-keep/. It never
# changes a container, mnt-home/, or the mounts file (KP-14)
keep_main() {
  local svc=agent force=0 p ctr cwd hint
  local -a show=()
  parse_opts keep keep "$@"
  # KP-01: before any project lookup
  if ((${#ARGS[@]} == 0)); then print_cmd_help keep; return; fi
  ! opt_set --service || svc=${OPTS[--service]}
  [[ $svc == agent || $svc == proxy || $svc == broker ]] ||
    uerr "unknown service '$svc'" 'use agent, proxy, or broker'
  ! opt_set --force || force=1
  for p in "${ARGS[@]}"; do keep_path "$svc" "$p" "$force"; done
  keep_check_unique
  cwd=$(pwd -P)
  project_paths
  load_config
  read_runtime
  [ "$RUNTIME" != docker ] || dk_main
  [ "$svc" != broker ] || broker_is_on || broker_off
  project_name
  ctr=$NAME.$svc
  # KP-06: no up or down runs during the copy
  acquire_lock
  check_container_folder
  keep_check_container "$ctr"
  keep_check_tmp "$ctr" "$svc"
  keep_folder
  keep_copy "$ctr" "$svc"

  # KP-12: the paths below the agent's home are shown relative to it
  for p in "${KEEP_PATHS[@]}"; do
    [ "$svc" != agent ] || p=${p#"$AGENT_HOME"/}
    show+=("$p")
  done
  st_cols "${show[@]}" -- Copied
  for p in "${!show[@]}"; do
    st_line ok "${show[p]}" Copied "sbx-keep/$KEEP_NAME${KEEP_PATHS[p]}"
  done
  st_end
  if [ "$KEEP_RUNNING" = true ]; then
    # stopping deletes the tmpfs /tmp, the only writable folder of the others
    hint='do not stop the container for a copy of /tmp; stopping deletes its files'
    [ "$svc" != agent ] || hint="for a consistent copy, run '$RUN stop', then the same command again"
    warn "$ctr is running; files that changed during the copy can be inconsistent" "$hint"
  fi
  [ "$svc" != broker ] || warn 'the copy can hold a live GitHub token' \
    'delete it when you no longer need it'
  [ "$svc" != agent ] || keep_next_steps "$cwd"
}

# CM-05: before pm down of update --rebuild, sbx-base/ or a build folder below
# it must hold a Dockerfile in the fetched snapshot FETCH_NEW, so that a missing
# one fails with no change; resolve_images build checks again after the swap
check_new_build_folders() {
  local pair img b abs base on=0
  [ "$(setting enabled off broker)" != on ] || on=1
  base=$(realpath -m -- "$BASE_DIR")
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*}
    # as resolve_images: the caller's variable ignores build, and the
    # Dockerfile of the broker counts only with it on
    [ -z "${USER_IMAGES[${pair#*:}]-}" ] || continue
    [ "$img" != broker ] || ((on)) || continue
    b=$(setting build '' "$img")
    b=${b%%+(/)}
    [ -n "$b" ] || continue
    if [[ $b == /* ]]; then abs=$b; else abs=$PROJECT_DIR/$b; fi
    abs=$(realpath -m -- "$abs")
    # sbx-base/ itself: its Dockerfile is a top-level file of the snapshot
    if [ "$abs" = "$base" ]; then
      [ -f "$FETCH_NEW/Dockerfile" ] || dockerfile_missing "$b" "$img"
      continue
    fi
    [[ $abs == "$base"/* ]] || continue
    [ -f "$FETCH_NEW/${abs#"$base"/}/Dockerfile" ] || dockerfile_missing "$b" "$img"
  done
}

# UP-10: the warning of update --rebuild
rebuild_warning() {
  warn 'rebuilding removes the containers and volumes; uncommitted work in them can be lost' \
    "to keep the containers, run '$RUN update' without --rebuild"
}

# The scope of update as options for a hint: empty, --base, or --images, and
# --rebuild if given (with a leading blank each)
update_opts() {
  ((images)) || printf ' --base'
  ((base)) || printf ' --images'
  ((!rebuild)) || printf ' --rebuild'
}

# CM-05: the checks of up, before any change of update --rebuild; only the
# rebuild acts on containers and needs the name (WS-07). Uses the locals of
# update_main, as all update_* functions do
update_rebuild_checks() {
  project_name
  check_container_folder
  check_working_dir
  check_working_dir_host
  BROKER=off
  ! broker_is_on || BROKER=on
  # IM-03: the keys. A build folder below sbx-base/ is checked after the
  # fetch, if there is one (prefetch)
  if ((base)); then resolve_images prefetch; else resolve_images build; fi
  # IM-05: a malformed lock stops pm up, unless this run repairs it
  ((images)) || read_lock check
  stale_mode
  relative_worktrees_mode
  # the settings checks of pm up; the squid.conf listener of the broker
  # depends on the new base, so only the host part of the preflight
  if [ "$BROKER" = on ]; then
    check_settings '' proxy broker host || exit 1
  else
    check_settings '' proxy || exit 1
  fi
  # BI-03: pm up needs jq and a temp folder for the override, while pm
  # down runs without them (OVERRIDE_LAX); write it once, strict
  write_override "$BROKER"
  remove_override
}

# Reads the installed sbx-base/ to compare with; a missing or unreadable one
# counts as none. UQ-06, CM-05: warns about edited, missing, or extra files,
# which the swap drops; a shadow made now would record the edited file as
# its ancestor
update_old_base() {
  local f h
  { [ -f "$BASE_DIR/MANIFEST" ] &&
    read_manifest "$BASE_DIR/MANIFEST" sbx-base/MANIFEST; } || return 0
  have_old=1 old_version=$M_VERSION
  old_id=$M_VERSION$'\t'$M_SOURCE$'\t'$M_REF$'\t'$M_COMMIT
  for f in ${M_NAMES[@]+"${M_NAMES[@]}"}; do old_files[$f]=${M_FILES[$f]}; done
  warn_hold
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ -z "${old_files[$f]+x}" ]; then
      warn "sbx-base/$f is not in MANIFEST; update removes it" \
        "to keep such files, copy them away before the update; '$RUN update --dry-run' lists them"
    elif [ ! -f "$BASE_DIR/$f" ]; then
      warn "sbx-base/$f is missing; update restores it" \
        "to change a base file, run '$RUN shadow <file>' instead of removing it"
    # a file that cannot be read counts as edited: the warning only
    elif ! h=$( { sha256sum <"$BASE_DIR/$f"; } 2>/dev/null) ||
      [ "${h%% *}" != "${old_files[$f]}" ]; then
      warn "sbx-base/$f was edited; update replaces it" "$(edited_fix "$f")"
    else
      continue
    fi
    edited+=("$f")
  done < <({
    printf '%s\n' ${M_NAMES[@]+"${M_NAMES[@]}"}
    find "$BASE_DIR" -type f ! -path "$BASE_DIR/MANIFEST" -printf '%P\n' 2>/dev/null
  } | LC_ALL=C sort -u)
  warn_flush
}

# CM-05: compares the fetched snapshot with the old one. Sets same, and
# changed: the added, removed, and changed base files in name order ("<f>"
# and its details, tab-separated); a changed file below images/ is not
# listed, but the base is not up to date
update_compare() {
  local f
  # MANIFEST records the source and the ref too, so a new base_ref with the
  # same commit is a change
  [ "$old_id" = "$M_VERSION"$'\t'"$M_SOURCE"$'\t'"$M_REF"$'\t'"$M_COMMIT" ] || same=0
  for f in ${M_NAMES[@]+"${M_NAMES[@]}"}; do
    if [ -z "${old_files[$f]+x}" ]; then
      same=0
      [[ $f == images/* ]] || changed+=("$f"$'\tadded')
    elif [ "${old_files[$f]}" != "${M_FILES[$f]}" ]; then
      same=0
      [[ $f == images/* ]] || changed+=("$f"$'\t')
    fi
  done
  for f in "${!old_files[@]}"; do
    [ -z "${M_FILES[$f]+x}" ] || continue
    same=0
    [[ $f == images/* ]] || changed+=("$f"$'\tremoved')
  done
  if ((${#changed[@]})); then
    mapfile -t changed < <(printf '%s\n' "${changed[@]}" | LC_ALL=C sort)
  fi
}

# ST-03: sets stale to the shadows that are stale against base folder $1.
# ST-02: pm up would refuse them after pm down has removed the containers, so
# rebuild=2 updates without a rebuild
update_stale() {
  local f
  read_shadows
  while IFS= read -r f; do
    ! is_stale "$f" "$1/$f" || stale+=("$f")
  done < <(live_shadows)
  if ((rebuild && ${#stale[@]})) && [ "$STALE_MODE" = refuse ]; then rebuild=2; fi
}

# OUT-10 CM-05: the report of the base: its state, then a Changed line per
# changed base file and a Stale line per stale shadow. Sets new_base when
# sbx-base/ is to be replaced, also to restore an edited file. The hint of
# the ! lines is the question below the report
update_report_base() {
  local f
  new_base=1
  if ((!have_old)); then
    if [ -f "$BASE_DIR/MANIFEST" ]; then
      st_line warn sbx-base/ Unreadable "-> $M_VERSION" ''
    else
      st_line warn sbx-base/ Missing "-> $M_VERSION" ''
    fi
  elif ((!same)); then
    if [ "$old_version" = "$M_VERSION" ]; then
      st_line warn sbx-base/ Outdated "$M_VERSION with another commit, base_repo, or base_ref" ''
    else
      st_line warn sbx-base/ Outdated "$old_version -> $M_VERSION" ''
    fi
    for f in ${changed[@]+"${changed[@]}"}; do
      st_line warn "${f%%$'\t'*}" Changed "${f#*$'\t'}" ''
    done
  elif ((${#edited[@]})); then
    st_line warn sbx-base/ Edited "$M_VERSION" ''
  else
    new_base=0
    st_line ok sbx-base/ 'Up to date' "$M_VERSION"
  fi
  for f in ${stale[@]+"${stale[@]}"}; do st_stale "$f"; done
}

# UQ-09: a line per default image that has no lock, or whose lock has another
# version than the fetched base; update --base leaves it so
update_report_behind() {
  local pair img ref word text
  read_lock
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*} ref=${LOCK_REF[${pair#*:}]-}
    { [ -z "$(setting image '' "$img")" ] &&
      [ -z "$(unlocked_reason "$img" "${pair#*:}")" ]; } || continue
    { default_reference "$img" "$FETCH_NEW" && [ "$ref" != "$REF" ]; } || continue
    word=Outdated
    if [ -z "$ref" ]; then
      word='Not locked' text="the base has ${REF##*:}"
    elif [ "$(image_repo "$ref")" = "$(image_repo "$REF")" ]; then
      text="locked at ${ref##*:}, the base has ${REF##*:}"
    else
      # versions of different images say nothing without their names
      text="locked at $ref, the base has $REF"
    fi
    st_line warn "$img" "$word" "$text" "run '$RUN update --images'"
  done
}

# UQ-11, IL-02: prints image $1 with reference $2, pin $3, and build date $4:
# "<version> (<date or digest>)" for the default image, else, as the base has
# no version for it, "<digest> (<date>)"
image_label() {
  local repo
  repo=$(image_repo "$(key_default image "$1")")
  if [ -z "$(setting image '' "$1")" ] && [ "$(image_repo "$2")" = "$repo" ]; then
    echo "${2#"$repo":} (${4:-$(short_digest "$3")})"
  else
    echo "$(short_digest "$3")${4:+ ($4)}"
  fi
}

# IL-04: succeeds when image $1 has a container: the broker is locked also
# while it is off, but not running
image_runs() { [ "$1" != broker ] || [ "$(setting enabled off broker)" = on ]; }

# UQ-08: checks the images against the snapshot $1 and prints a line per
# image. Sets new_lock when IMAGES.lock is to be written, and recreate to the
# services with another image; a failed lookup dies before any change
update_report_images() {
  local pair img var old new fix
  st_work images Checking 'the registry for new versions and rebuilds'
  if ((base)); then
    CHECK_ALT=", or run '$RUN update --base', which checks no images"
    fix="to update only sbx-base/, run '$RUN update --base', which needs no registry"
  else
    fix="check the network and the login of the registry, then run '$RUN update --images' again"
  fi
  check_images "$1" || die "cannot check the images: $IMG_ERR; nothing was changed" "$fix"
  for pair in "${IMAGE_VARS[@]}"; do
    img=${pair%%:*} var=${pair#*:}
    if [ "${IMG_STATE[$img]}" = Skipped ]; then
      # a record that is no longer used would make up warn (UP-A3)
      if keeps_record "$var" || [ -z "${LOCK_REF[$var]-}" ]; then
        st_line skip "$img" Skipped "${IMG_WHY[$img]}"
      else
        new_lock=1
        st_line warn "$img" Skipped "${IMG_WHY[$img]}; its lock is removed" ''
        # another image name recreates the service (UQ-05)
        ! image_runs "$img" || recreate+=("$img")
      fi
      continue
    fi
    new=$(image_label "$img" "${IMG_REF[$img]}" "${IMG_PIN[$img]}" "${IMG_NEW_DATE[$img]-}")
    if [ "${IMG_STATE[$img]}" = 'Up to date' ]; then
      # the version is enough, as the digest is the locked one
      st_line ok "$img" 'Up to date' "${new%% (*}"
      continue
    fi
    new_lock=1
    ! image_runs "$img" || recreate+=("$img")
    if [ "${IMG_STATE[$img]}" = Unlocked ]; then
      st_line warn "$img" 'Not locked' "$new" ''
      continue
    fi
    old=$(image_label "$img" "${LOCK_REF[$var]}" "${LOCK_PIN[$var]}" "${IMG_OLD_DATE[$img]-}")
    if [ "$old" = "$new" ]; then
      # two builds of one day differ only in their digests
      old=$(image_label "$img" "${LOCK_REF[$var]}" "${LOCK_PIN[$var]}")
      new=$(image_label "$img" "${IMG_REF[$img]}" "${IMG_PIN[$img]}")
    fi
    st_line warn "$img" "${IMG_STATE[$img]}" "$old -> $new" ''
  done
  ((LOCK_BAD)) || return 0
  new_lock=1
  st_line warn IMAGES.lock Malformed 'its unusable lines are dropped' ''
}

# UQ-05, BI-02: succeeds when the agent is built from a folder of sbx-base/
# and the fetched base gives its image another tag, which the next up builds.
# With the same tag, up keeps the image that exists
update_agent_tag() {
  local b base
  ((new_base)) && [ -z "${USER_IMAGES[SBX_AGENT_IMAGE]-}" ] &&
    [ -z "$(setting image '' agent)" ] || return 1
  b=$(setting build '' agent)
  [ -n "$b" ] || return 1
  [[ $b == /* ]] || b=$PROJECT_DIR/$b
  b=$(realpath -m -- "$b") base=$(realpath -m -- "$BASE_DIR")
  [[ $b == "$base" || $b == "$base"/* ]] || return 1
  b=${b#"$base"}
  [ "$(build_version "$BASE_DIR$b")" != "$(build_version "$FETCH_NEW$b")" ]
}

# UQ-05: the text below the report: the services that the next up recreates,
# and the loss of files in the agent when it can be one of them. A shadowed
# compose file hides the one of the base, so its change has no effect
update_effect() {
  local f agent=0 list
  local -a text=()
  if ((${#recreate[@]})); then
    printf -v list '%s, ' "${recreate[@]}"
    text+=("The next '$RUN up' downloads missing images and recreates: ${list%, }")
    [ "${recreate[0]}" != agent ] || agent=1
  fi
  for f in ${changed[@]+"${changed[@]%%$'\t'*}"} ${edited[@]+"${edited[@]}"}; do
    [[ $f == compose.@(yaml|podman.yaml|mounts.yaml) ]] || continue
    [ -f "$LOCAL_DIR/$f" ] || agent=1
  done
  ! update_agent_tag || agent=1
  ((!agent)) ||
    text+=("With the next '$RUN up', the agent may be recreated; its files outside the mounts are lost")
  ((${#text[@]})) || return 0
  echo
  for f in "${text[@]}"; do
    WRAP=$ST_DRY$f
    ! con_tty 1 || con_wrap "$WRAP" "${CON_W[1]}" 0
    printf '%s\n' "$WRAP"
  done
}

# LF-03: applies the report: the base first, then the lock, with a status
# line for each, so that a failure of the second shows what was done
update_apply() {
  local note=''
  if ((new_base)); then
    swap_base
    # swap_base drops the traps, but this command still holds the lock
    lock_traps
    if ((!have_old)); then st_line ok sbx-base/ Fetched "$M_VERSION"
    elif [ "$old_version" = "$M_VERSION" ]; then st_line ok sbx-base/ Updated "$M_VERSION"
    else st_line ok sbx-base/ Updated "$old_version -> $M_VERSION"
    fi
    note='sbx-base/ is updated'
  else
    cleanup_fetch
  fi
  ((new_lock)) || return 0
  write_lock "$note"
  st_line ok IMAGES.lock Written
}

# UP-09 with the steps of CM-05 after pm down and the changes: build of the
# services with a build key, pull of the others, up; the images of the
# installed base and lock (UQ-10)
update_rebuild() {
  local f img
  local -a pull=(socket) build=()
  load_manifest
  BROKER=off
  ! broker_is_on || BROKER=on
  resolve_images build
  for f in "${IMAGE_VARS[@]}"; do
    img=${f%%:*}
    [ "$img" != broker ] || [ "$BROKER" = on ] || continue
    # a localhost/ image the caller set exists only here
    [[ ${SVC_STEP[$img]} != env || ${SVC_IMAGE[$img]} != localhost/* ]] || continue
    if [ "${SVC_STEP[$img]}" = build ]; then build+=("$img"); else pull+=("$img"); fi
  done
  broker_placeholders
  export_compose_env
  ((${#build[@]} == 0)) || docker-compose build "${build[@]}" || exit 1
  docker-compose pull "${pull[@]}" || exit 1
  # no exec: the override of this run is removed at exit
  "$self" pm up ${con[@]+"${con[@]}"}
}

# CM-05, UQ: checks sbx-base/ and IMAGES.lock, reports all changes, asks
# once, and applies them. Nothing in the project changes before the answer;
# the traps remove the temp folders and the project lock on every exit
update_main() {
  local self dry=0 rebuild=0 base=1 images=1 answer='' f
  local have_old=0 old_version='' old_id='' same=1 new_base=0 new_lock=0
  local -A old_files=()
  local -a edited=() changed=() stale=() recreate=() con=()
  parse_opts update update "$@"
  # OUT-04: the pm commands of --rebuild read the env themselves
  ! opt_set --console || con=(--console "${OPTS[--console]}")
  excl '--rebuild --dry-run' '--yes --dry-run'
  # UQ-04: both are the same as neither
  if opt_set --base && ! opt_set --images; then images=0; fi
  if opt_set --images && ! opt_set --base; then base=0; fi
  ! opt_set --dry-run || dry=1
  # OUT-10 CM-05: every line of a dry run starts with the prefix
  ((!dry)) || ST_DRY='DRY-RUN MODE - '
  ! opt_set --rebuild || rebuild=1
  self=$(realpath -- "$0")
  load_config
  project_paths
  ((!base)) || load_base_source
  ((!rebuild)) || update_rebuild_checks
  # CMD-33, UQ-07: no lifecycle command may run until the changes are done;
  # --dry-run writes nothing
  ((dry)) || acquire_lock
  # OUT-01: known up front, as the lines of the base come before the check
  ((!images)) || st_cols images agent proxy broker IMAGES.lock -- Checking \
    'Not locked' 'Up to date'
  st_hold
  if ((base)); then
    update_old_base
    # OUT-03: the fetch is a slow step; the report prints its status line
    st_work sbx-base/ Fetching "$BASE_URL at $BASE_REF"
    fetch_base
    update_compare
    update_stale "$FETCH_NEW"
    # CM-05: build folders below sbx-base/ against the new snapshot, before
    # any change
    ((rebuild != 1)) || check_new_build_folders
    update_report_base
  elif ((rebuild)); then
    # the installed base stays, and pm up checks the shadows against it
    update_stale "$BASE_DIR"
    for f in ${stale[@]+"${stale[@]}"}; do st_stale "$f"; done
  fi
  if ((!images)); then update_report_behind
  elif ((base)); then update_report_images "$FETCH_NEW"
  else update_report_images "$BASE_DIR"
  fi
  st_end
  if ((new_base || new_lock)); then
    # the warning of --rebuild says more than the effect of a later up
    ((rebuild == 1)) || update_effect
    ((!dry)) || return 0
    if ! opt_set --yes && [ ! -t 0 ]; then
      # UQ-03
      die "no terminal for the question; nothing was changed" \
        "run '$RUN update$(update_opts) --yes' to apply the changes"
    fi
    ((rebuild != 1)) || rebuild_warning
    if ! opt_set --yes; then
      ask answer 'Apply? [y/N] '
      # UQ-01: also an empty answer and the end of input
      case ${answer,,} in y | yes) ;; *) return 0 ;; esac
    fi
  elif ((rebuild == 1)); then
    rebuild_warning
  fi
  ((!dry)) || return 0
  if ((rebuild == 1)); then
    # CM-05: down with the old compose files, so that a service the new
    # base removes or renames goes too; pm down takes the lock itself
    release_lock
    "$self" pm down ${con[@]+"${con[@]}"} || exit 1
    acquire_lock
    trap 'cleanup_fetch; on_exit' EXIT
  fi
  update_apply
  # pm up of --rebuild takes the lock itself
  release_lock
  # the messages of ST-02, against the base as it is now
  ((rebuild != 2)) || check_stale refuse
  ((!rebuild)) || update_rebuild
}

completion_main() {
  local shell write=0 force=0
  parse_opts completion completion "$@"
  if ((${#ARGS[@]} > 1)); then uerr "unexpected argument '${ARGS[1]}'"; fi
  ((${#ARGS[@]})) || uerr 'shell required' 'use bash or zsh'
  shell=${ARGS[0]}
  [[ $shell == bash || $shell == zsh ]] ||
    uerr "unknown shell '$shell'" 'use bash or zsh'
  ! opt_set --write || write=1
  ! opt_set --force || force=1
  ((write || !force)) || uerr "--force needs --write"
  # OUT-04: only the install form prints status lines
  ((write)) || ! opt_set --console || uerr "--console needs --write"
  console_mode
  aliases_from_opt
  ((!write || force)) || check_tagged completion
  load_config
  aliases_from_setting
  if ((write)); then
    plan_completion "$shell"
    run_plan "$force"
    return
  fi
  set_names
  if [ "$shell" = bash ]; then emit_bash; else emit_zsh_eval; fi
}

# On macOS, the Homebrew GNU tools come first on PATH (MAC-02): the script
# uses realpath -m, readlink -f, and find -printf; untested on macOS (MAC-06)
use_gnu_tools() {
  local prefix tool dir bp=''
  local -a prefixes=()
  if command -v brew >/dev/null 2>&1; then
    bp=$(brew --prefix 2>/dev/null) || bp=
    [ -z "$bp" ] || prefixes+=("$bp")
  fi
  ((${#prefixes[@]})) || prefixes=(/opt/homebrew /usr/local)
  for prefix in "${prefixes[@]}"; do
    for tool in coreutils findutils gnu-sed; do
      dir=$prefix/opt/$tool/libexec/gnubin
      [ ! -d "$dir" ] || PATH=$dir:$PATH
    done
  done
}

main() {
  local group=${1:-}
  CMD_NAME='' SEE=''
  OS=$(uname 2>/dev/null) || OS=unknown
  [ "$OS" != Darwin ] || use_gnu_tools
  if [ $# -eq 0 ]; then short_help; return; fi
  shift
  case $group in
    -h | --help | -v | --version)
      [ $# -eq 0 ] || uerr "unexpected argument '$1'"
      case $group in
        -h | --help) short_help ;;
        *) echo "$PROG version $VERSION" ;;
      esac ;;
    help) help_main "$@" ;;
    init) init_main "$@" ;;
    pm | podman) pm_main "$@" ;;
    dk | docker) dk_main "$@" ;;
    cf | config) cf_main "$@" ;;
    doctor) doctor_main "$@" ;;
    build | up | ps | stop | start | down | proxy-restart | broker-restart | broker-check | test) run_runtime "$group" "$@" ;;
    install) install_main "$@" ;;
    exec) exec_main "$@" ;;
    keep) keep_main "$@" ;;
    update) update_main "$@" ;;
    shadow) shadow_main "$@" ;;
    diff) diff_main "$@" ;;
    completion) completion_main "$@" ;;
    *) uerr "unknown command '$group'" ;;
  esac
}

main "$@"
# OUT-13: for the commands without an own end of their table
cut_hint
