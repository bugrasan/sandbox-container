#!/usr/bin/env bash
# sbxctr.sh – sandbox control: set up a project folder (init), run the sandbox
# with rootless Podman (pm), manage local files (cf), and print completion
# Messages and generated code contain literal $(...) and backticks on purpose
# shellcheck disable=SC2016

# Refuse to be sourced: `. sbxctr.sh` would leak options and `exit` into the
# calling shell; plain POSIX syntax keeps this block parseable by bash and zsh
# shellcheck disable=SC2317
if [ -n "${ZSH_VERSION-}" ]; then
  printf '%s\n' 'sbxctr.sh: run this file as a command with bash; do not source it' \
    'load zsh completion with:  eval "$(sbxctr.sh zsh)"' >&2
  return 2 2>/dev/null || exit 2
elif (return 0 2>/dev/null); then
  printf '%s\n' 'sbxctr.sh: run this file as a command with bash; do not source it' \
    'load bash completion with:  eval "$(sbxctr.sh sh)"' >&2
  return 2
fi
# Namerefs and other features of later bash versions need 4.3; macOS ships 3.2.
# This check runs before any later syntax is parsed (MAC-01)
readonly BASH_MIN=4.3
if ((BASH_VERSINFO[0] < ${BASH_MIN%.*} ||
  (BASH_VERSINFO[0] == ${BASH_MIN%.*} && BASH_VERSINFO[1] < ${BASH_MIN#*.}))); then
  printf '%s\n' "sbxctr.sh: bash $BASH_MIN or later is needed; this is bash $BASH_VERSION" \
    'install a newer bash with Homebrew: brew install bash' >&2
  exit 2
fi
set -euo pipefail
shopt -s extglob

# VERSION stays numeric: the install check compares it; the label is for people
readonly VERSION=5
readonly VERSION_LABEL=5-broker
readonly PROG=sbxctr.sh
readonly CMD=${0##*/}
# How a user runs this script in hints: the project copy needs './'
RUN=$CMD
[ "$CMD" != sbxctr.sh ] || RUN=./sbxctr.sh
readonly DEFAULT_SANDBOX_URL=https://github.com/bugrasan/sandbox-container
readonly NAME_RE='^[a-z][a-z0-9-]{0,39}$'
readonly MOUNTS_YAML=local/compose.mounts.yaml
readonly LOCAL_FILES=(squid.conf compose.mounts.yaml)
readonly TVERSION_RE='^# sbxctr-template: ([0-9]+)$'
readonly ENTRY_RE='^[[:space:]]*-[[:space:]]+"?\.\./mounts/([^":]+):/home/vscode/([^":]+)(:[a-zA-Z,]+)?"?[[:space:]]*(#.*)?$'
readonly COMMENTED_RE='^([[:space:]]*)#[[:space:]]*(-[[:space:]]+.*)$'
readonly MODE_RE='^(ro|rw|z|Z)(,(ro|rw|z|Z))*$'
readonly LOOSE_SRC_RE="\.\./mounts/([^\"':,[:space:]]+)"
readonly LOOSE_TGT_RE="/home/vscode/([^\"':,[:space:]]+)"
readonly IGNORED_RE='^[[:space:]]*((#.*)?|(services|agent|volumes):[[:space:]]*(\[\])?[[:space:]]*(#.*)?)$'
readonly VOLUMES_RE='^([[:space:]]*)volumes:[[:space:]]*(\[\])?[[:space:]]*(#.*)?$'

CANDIDATES=() ENTRY_SRC=() ENTRY_TGT=() ENTRY_MODE=() LOOSE_TGT=()
PROBLEMS=() RESULT=()
INIT_FAILED=0

usage() {
  cat <<USAGE
Usage: $PROG <group> <command> [options]   version $VERSION_LABEL
  init [--name <name> | --dir <path>] --repo <url> [--code-dir <path>] [--sandbox-url <url>] [--no-relative-worktrees]
       without --name and --dir, the name comes from the repo URL
  init --interactive [same options]
       --code-dir <path>    overrides SBXCTR_CODE_DIR; excludes --dir
       --sandbox-url <url>  default: $DEFAULT_SANDBOX_URL; also SBXCTR_SANDBOX_URL in env or config
  pm (podman) build | up [--build] | ps | stop | start | down | proxy-restart | broker-restart | test   (docker-compose)
       with SBXCTR_GH_BROKER=on, up and start ask for the GitHub App key; broker-restart restarts the token broker
  dk (docker) ...   not implemented
  build | up [--build] | ps | stop | start | down | proxy-restart | broker-restart | test
       run the command of the runtime group; SBXCTR_RUNTIME=podman|docker, default podman
  mark [<dir>] [--force]
       write the .sbxctr project root marker and config into <dir> (default: current folder; needs <dir>/sandbox/)
       commands that need a project use the first folder with .sbxctr at or above the current folder
  install [--install-dir <dir>] [--force]
       copy this script to <dir>/sbxctr; default: SBXCTR_INSTALL_DIR or ~/.local/bin
  user-config (uc) gen [--force] | keys   (config file ~/.config/sbxctr/sbxctr.conf)
  cf (config) check | show | local [--force] [--diff] | mounts [--force | --update] [--diff]
  doctor
       check the tools and settings on this host; starts nothing; exit 1 if a required check fails
  sh | zsh | sh-file [--force] | zsh-file [--force]
  -h, --help | -v, --version
USAGE
}

usage_error() {
  [ $# -eq 0 ] || echo "$PROG: $*" >&2
  usage >&2
  exit 2
}
die() { echo "$PROG: $*" >&2; exit 1; }
warn() { echo "$PROG: warning: $*" >&2; }

is_reserved() {
  case $1 in
    sandbox | worktrees | mounts | sandbox-local) return 0 ;;
  esac
  return 1
}

reject_reserved() {
  ! is_reserved "$1" || die "'$1' is reserved"
}

# Prints the number in the 'readonly VERSION=<n>' line of file $1 (never sourced)
script_version() {
  sed -n '/^readonly VERSION=[0-9][0-9]*$/{s/^readonly VERSION=//p;q;}' "$1"
}

# Sets PROJECT_DIR to the first folder at or above $PWD that holds a file .sbxctr
find_root() {
  local dir
  dir=$(pwd -P)
  until [ -f "$dir/.sbxctr" ]; do
    [ "$dir" != / ] ||
      die "no project root found: no .sbxctr in $(pwd -P) or above; run '$RUN mark' in the project folder, or create a project with 'init'"
    dir=$(dirname "$dir")
  done
  PROJECT_DIR=$dir
}

PCONF_LOADED=0
# Finds the project root and loads its .sbxctr settings once
load_project_config() {
  find_root
  ((!PCONF_LOADED)) || return 0
  PCONF_LOADED=1
  parse_config_file "$PROJECT_DIR/.sbxctr" PCONF project
}

load_context() {
  local base theirs
  load_project_config
  base=${PROJECT_DIR##*/}
  NAME=${base#_}
  [[ $NAME =~ $NAME_RE ]] ||
    die "invalid project name '$NAME' from $PROJECT_DIR: use lowercase letters, digits, and '-'; start with a letter; max 40"
  reject_reserved "$NAME"
  SBX_DIR=$PROJECT_DIR/sandbox
  [ -d "$SBX_DIR" ] || die "$SBX_DIR missing; the project root has a .sbxctr but no sandbox/ folder"
  [ -f "$SBX_DIR/sbxctr.sh" ] || die "$SBX_DIR/sbxctr.sh missing"
  theirs=$(script_version "$SBX_DIR/sbxctr.sh")
  if [[ $theirs =~ ^[0-9]+$ ]] && ((VERSION < theirs)); then
    warn "installed sbxctr.sh version $VERSION is older than the project copy version $theirs in $SBX_DIR/sbxctr.sh; run '$SBX_DIR/sbxctr.sh install --force'"
  fi
  [ -d "$SBX_DIR/local" ] || die "$SBX_DIR/local/ missing; it is part of the repo: git -C $SBX_DIR checkout -- local"
  MOUNTS_DIR=$PROJECT_DIR/mounts
  cd "$SBX_DIR"
}

# --- mount entries ---

# Sets CANDIDATES to the top-level entries of mounts/ that can be auto-mounted
list_candidates() {
  local name
  CANDIDATES=()
  if [ ! -d "$MOUNTS_DIR" ]; then
    warn "mounts/ missing: $MOUNTS_DIR"
    return
  fi
  while IFS= read -r -d '' name; do
    if [[ $name == *[\":\\]* || $name == *$'\n'* ]]; then
      warn "skipping mounts/${name@Q}: the name contains ':', '\"', '\\', or a newline"
    elif [ -L "$MOUNTS_DIR/$name" ]; then
      warn "skipping mounts/$name: symlink"
    else
      CANDIDATES+=("$name")
    fi
  done < <(find "$MOUNTS_DIR" -mindepth 1 -maxdepth 1 -printf '%f\0' | LC_ALL=C sort -z)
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
      warn "$file:$lineno: line not checked: $line"
    fi
  done <"$file"
}

entries_from_candidates() {
  ENTRY_SRC=("${CANDIDATES[@]}") ENTRY_TGT=("${CANDIDATES[@]}")
  ENTRY_MODE=() LOOSE_TGT=()
}

# Adds a problem and fails if $2 is not a plain relative path; $1 names it
check_relative() {
  local kind=$1 path=$2
  if [[ -z $path || $path == /* || /$path/ == */../* || $path == *\\* ]]; then
    PROBLEMS+=("invalid $kind '$path': must be relative, without '..' components or '\\'")
    return 1
  fi
}

# Short syntax would make the engine create a missing source as a folder;
# a symlink could point outside mounts/
check_source() {
  local src=$1 path=$MOUNTS_DIR part
  local -a parts
  IFS=/ read -ra parts <<<"$src"
  for part in "${parts[@]}"; do
    path+=/$part
    if [ -L "$path" ]; then
      PROBLEMS+=("source mounts/${path#"$MOUNTS_DIR"/} is a symlink")
      return
    fi
  done
  [ -e "$MOUNTS_DIR/$src" ] || PROBLEMS+=("source missing: mounts/$src")
}

# Adds a problem for each duplicate or nested pair in $2...; $1 names them
check_unique() {
  local kind=$1 i j a b
  shift
  local -a paths=("$@")
  for ((i = 0; i < ${#paths[@]}; i++)); do
    for ((j = i + 1; j < ${#paths[@]}; j++)); do
      a=${paths[i]} b=${paths[j]}
      if [[ $a == "$b" ]]; then
        PROBLEMS+=("duplicate $kind '$a'")
      elif [[ $b == "$a"/* || $a == "$b"/* ]]; then
        PROBLEMS+=("nested ${kind}s '$a' and '$b'")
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
      PROBLEMS+=("invalid mode ':$mode' of target '${ENTRY_TGT[i]}': use ro, rw, z, or Z, comma-separated")
    fi
  done
  check_unique source "${ENTRY_SRC[@]}"
  check_unique target "${ENTRY_TGT[@]}" "${LOOSE_TGT[@]}"
}

# Prints PROBLEMS with level $1 (error or warning); exits 1 on errors
report_problems() {
  local level=$1 msg
  for msg in "${PROBLEMS[@]}"; do
    echo "$PROG: $level: $msg" >&2
  done
  if [ "$level" = error ] && [ ${#PROBLEMS[@]} -gt 0 ]; then
    exit 1
  fi
}

# Parses and validates mounts file $1; exits 1 on errors
check_mounts_file() {
  parse_mounts_file "$1"
  validate_entries
  report_problems error
}

mount_line() { printf '%s- "../mounts/%s:/home/vscode/%s"' "$1" "$2" "$2"; }

# --- local files ---

file_version() {
  local first=''
  [ -f "$1" ] || return 0
  IFS= read -r first <"$1" || true
  [[ $first =~ $TVERSION_RE ]] && echo "${BASH_REMATCH[1]}"
  return 0
}

is_outdated() {
  local lv tv
  lv=$(file_version "local/$1")
  tv=$(file_version "templates/$1")
  [ -z "$lv" ] || ((lv < ${tv:-0}))
}

warn_outdated_one() {
  warn "local/$1 is older than templates/$1; see '$RUN cf local --diff'"
}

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
  echo "saved $bak"
}

require_local_files() {
  local f
  for f in "${LOCAL_FILES[@]}"; do
    [ -f "local/$f" ] || die "local/$f missing; create it with '$RUN cf local'"
  done
}

# With the broker on, a mount of the user's gh settings would give the agent
# personal credentials that bypass the broker (CMD-20)
warn_broker_mounts() {
  local i t
  broker_is_on || return 0
  for i in "${!ENTRY_TGT[@]}"; do
    t=${ENTRY_TGT[i]%%+(/)}
    case $t in
      .config | .config/gh | .config/gh/*)
        warn "mount target $t can expose personal gh credentials, which bypass the broker" ;;
    esac
  done
}

cf_check_logic() {
  local f
  require_local_files
  for f in "${LOCAL_FILES[@]}"; do
    if is_outdated "$f"; then warn_outdated_one "$f"; fi
  done
  check_mounts_file "$MOUNTS_YAML"
  warn_broker_mounts
  echo "$PROG: local files OK (${#ENTRY_SRC[@]} mounts)"
}

show_line() { printf '%-13s%s\n' "$1" "$2"; }
show_folder() {
  local mark=''
  [ -d "$2" ] || mark='   [missing]'
  show_line "$1" "$2 -> $3$mark"
}
local_mark() {
  if [ ! -f "local/$1" ]; then echo '   [missing]'
  elif is_outdated "$1"; then echo '   [outdated]'
  fi
}

cf_show() {
  local i
  show_line name: "$NAME"
  show_line project: "$PROJECT_DIR"
  show_folder repo: "$PROJECT_DIR/$NAME" "/workspaces/$NAME"
  show_folder worktrees: "$PROJECT_DIR/worktrees" /workspaces/worktrees
  show_line squid.conf: "local/squid.conf$(local_mark squid.conf)"
  show_line "mounts file:" "$MOUNTS_YAML$(local_mark compose.mounts.yaml)"
  ENTRY_SRC=() ENTRY_TGT=()
  [ ! -f "$MOUNTS_YAML" ] || parse_mounts_file "$MOUNTS_YAML"
  echo "mounts:"
  for i in "${!ENTRY_SRC[@]}"; do
    echo "  ../mounts/${ENTRY_SRC[i]} -> /home/vscode/${ENTRY_TGT[i]}"
  done
  validate_entries
  report_problems warning
}

cf_local() {
  local force=0 diff=0 arg f
  for arg in "$@"; do
    case $arg in
      --force) force=1 ;;
      --diff) diff=1 ;;
      *) usage_error "cf local: unknown option '$arg'" ;;
    esac
  done
  load_context
  for f in "${LOCAL_FILES[@]}"; do
    if ((diff)); then
      local cur=/dev/null
      [ ! -f "local/$f" ] || cur=local/$f
      diff -u --label "a/templates/$f" --label "b/local/$f" "templates/$f" "$cur" || [ $? -eq 1 ]
    elif ((force)); then
      [ ! -e "local/$f" ] || backup_file "local/$f"
      cp "templates/$f" "local/$f"
      echo "wrote local/$f"
    elif [ -e "local/$f" ]; then
      echo "kept local/$f"
      if is_outdated "$f"; then warn_outdated_one "$f"; fi
    else
      cp "templates/$f" "local/$f"
      echo "created local/$f"
    fi
  done
}

is_covered() {
  local name=$1 src
  shift
  for src in "$@"; do
    [[ $name == "$src" || $src == "$name"/* || $name == "$src"/* ]] && return 0
  done
  return 1
}

# Sets RESULT from file $1; $2=update disables gone sources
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
      if [ "$mode" = update ] && [ ! -e "$MOUNTS_DIR/$src" ]; then
        line="$ind# ${line#"$ind"}"
        echo "disabled: $src" >&2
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

  list_candidates
  for name in "${CANDIDATES[@]}"; do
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
          echo "added: $name" >&2 ;;
      esac
    fi
    covered+=("$name")
  done
}

# Uncomments the commented entry line RESULT[$1] with source $2
enable_line() {
  [[ ${RESULT[$1]} =~ $COMMENTED_RE ]]
  RESULT[$1]=${BASH_REMATCH[1]}${BASH_REMATCH[2]}
  echo "enabled: $2" >&2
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
  warn "skipping $name: the template lists only deeper paths ($list); create one of them in mounts/ or add a line by hand"
  return 2
}

show_diff() {
  local current=/dev/null
  [ ! -f "$MOUNTS_YAML" ] || current=$MOUNTS_YAML
  diff -u --label "a/$MOUNTS_YAML" --label "b/$MOUNTS_YAML" \
    "$current" <(printf '%s\n' "${RESULT[@]}") || [ $? -eq 1 ]
}

cf_mounts() {
  local force=0 update=0 diff=0 arg
  for arg in "$@"; do
    case $arg in
      --force) force=1 ;;
      --update) update=1 ;;
      --diff) diff=1 ;;
      *) usage_error "cf mounts: unknown option '$arg'" ;;
    esac
  done
  ((!(force && update))) || usage_error "cf mounts: --force and --update exclude each other"
  load_context
  if ((update)); then
    [ -f "$MOUNTS_YAML" ] || die "$MOUNTS_YAML missing; create it with '$RUN cf local'"
    merge_mounts "$MOUNTS_YAML" update
  else
    if ((!force && !diff)) && [ -e "$MOUNTS_YAML" ]; then
      die "$MOUNTS_YAML exists; use --update to merge or --force to overwrite"
    fi
    merge_mounts templates/compose.mounts.yaml fresh
  fi
  if ((diff)); then show_diff; return; fi
  if ((force)) && [ -e "$MOUNTS_YAML" ]; then backup_file "$MOUNTS_YAML"; fi
  printf '%s\n' "${RESULT[@]}" >"$MOUNTS_YAML"
  check_mounts_file "$MOUNTS_YAML"
  echo "$PROG: wrote $MOUNTS_YAML (${#ENTRY_SRC[@]} mounts)"
}

cf_main() {
  local cmd=${1:-}
  [ $# -eq 0 ] || shift
  case $cmd in
    -h | --help) usage ;;
    check | show)
      [ $# -eq 0 ] || usage_error "cf $cmd: unexpected argument '$1'"
      load_config
      load_context
      if [ "$cmd" = check ]; then cf_check_logic; else cf_show; fi
      ;;
    local) load_config; cf_local "$@" ;;
    mounts) load_config; cf_mounts "$@" ;;
    '') usage_error ;;
    *) usage_error "unknown cf command '$cmd'" ;;
  esac
}

# --- pm ---

require_project_dirs() {
  [ -d "$PROJECT_DIR/$NAME" ] || die "$PROJECT_DIR/$NAME missing; clone the repo"
  [ -d "$PROJECT_DIR/worktrees" ] || die "$PROJECT_DIR/worktrees missing; mkdir it"
}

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

export_compose_env() {
  local files
  unset COMPOSE_PROJECT_NAME
  export SBXCTR_NAME=$NAME AGENT_UID=1000 AGENT_GID=1000
  files=$SBX_DIR/cfg-01-compose.yaml:$SBX_DIR/cfg-01-compose-podman.yaml
  if [ "$BROKER" = on ]; then
    files+=:$SBX_DIR/cfg-02-broker.yaml
    export SBXCTR_GH_CLIENT_ID=$BR_CLIENT_ID SBXCTR_GH_INSTALLATION_ID=$BR_INSTALL_ID \
      SBXCTR_GH_REPOS=$BR_REPOS SBXCTR_GH_PERMS_JSON=$BR_PERMS_JSON \
      SBXCTR_GH_REFRESH=$BR_REFRESH SBXCTR_GH_MAX_RUNTIME=$BR_MAX_RUNTIME \
      SBXCTR_GH_KEY_TIMEOUT=$BR_KEY_TIMEOUT SBXCTR_GIT_NAME=$BR_GIT_NAME \
      SBXCTR_GIT_EMAIL=$BR_GIT_EMAIL
  fi
  export COMPOSE_FILE=$files:$SBX_DIR/$MOUNTS_YAML
  if [ "$OS" = Darwin ]; then
    machine_socket
  else
    [ -n "${XDG_RUNTIME_DIR:-}" ] || die "XDG_RUNTIME_DIR is not set"
    systemctl --user start podman.socket
    export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
  fi
}

# --- broker settings (CFG-10 to CFG-12, CFG-21) ---

BROKER=off
DEFAULT_GH_PERMS=contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read

broker_is_on() {
  local v
  v=$(setting SBXCTR_GH_BROKER off)
  case $v in
    on) return 0 ;;
    off) return 1 ;;
    *) die "SBXCTR_GH_BROKER is '$v'; use on or off" ;;
  esac
}

# Prints the repo name of origin: the part after the last '/' or ':', without
# a trailing '/' and '.git'
default_broker_repo() {
  local url
  url=$(git -C "$PROJECT_DIR/$NAME" remote get-url origin 2>/dev/null) || url=
  url=${url%%+(/)}
  url=${url%.git}
  url=${url%%+(/)}
  url=${url##*/}
  url=${url##*:}
  [ -n "$url" ] ||
    die "cannot read the repo name from the origin of $PROJECT_DIR/$NAME; set SBXCTR_GH_REPOS"
  echo "$url"
}

# Sets BR_PERMS_JSON from the list $1 of name:level pairs
parse_perms() {
  local list=$1 item seen=,
  local -a items
  if [[ $list == ,* || $list == *, || $list == *,,* ]]; then
    die "SBXCTR_GH_PERMS '$list' has an empty entry; use name:level pairs separated by ','"
  fi
  IFS=, read -ra items <<<"$list"
  for item in "${items[@]}"; do
    [[ $item =~ ^([a-z_]+):(read|write|admin)$ ]] ||
      die "SBXCTR_GH_PERMS entry '$item' is invalid; use name:level with level read, write, or admin"
    [[ $seen != *",${BASH_REMATCH[1]},"* ]] ||
      die "SBXCTR_GH_PERMS lists '${BASH_REMATCH[1]}' twice"
    seen+=${BASH_REMATCH[1]},
  done
  command -v jq >/dev/null || die "jq not found"
  BR_PERMS_JSON=$(jq -nc '$ARGS.positional | map(split(":") | {(.[0]): .[1]}) | add' \
    --args "${items[@]}")
}

# Succeeds if $1 is a number from $2 to $3; the length test comes first so a
# long digit string cannot overflow the arithmetic
in_range() {
  local n=${1##+(0)}
  [[ $1 =~ ^[0-9]+$ ]] && ((${#n} <= 5)) && ((10#${n:-0} >= $2 && 10#${n:-0} <= $3))
}

# Sets the BR_* variables from the settings; dies on the first invalid value
load_broker_settings() {
  local v
  BR_CLIENT_ID=$(setting SBXCTR_GH_CLIENT_ID '')
  [ -n "$BR_CLIENT_ID" ] ||
    die "SBXCTR_GH_CLIENT_ID is not set; set it in $(user_config_path)"
  BR_INSTALL_ID=$(setting SBXCTR_GH_INSTALLATION_ID '')
  [[ $BR_INSTALL_ID =~ ^[0-9]+$ ]] ||
    die "SBXCTR_GH_INSTALLATION_ID '$BR_INSTALL_ID' is not a number; set it in $(user_config_path)"
  BR_REPOS=$(setting SBXCTR_GH_REPOS '')
  [ -n "$BR_REPOS" ] || BR_REPOS=$(default_broker_repo)
  [[ $BR_REPOS =~ ^[A-Za-z0-9._-]+(,[A-Za-z0-9._-]+)*$ && ,$BR_REPOS, != *,.,* &&
    ,$BR_REPOS, != *,..,* ]] ||
    die "SBXCTR_GH_REPOS '$BR_REPOS' is invalid; use repo names separated by ','"
  parse_perms "$(setting SBXCTR_GH_PERMS "$DEFAULT_GH_PERMS")"
  v=$(setting SBXCTR_GH_REFRESH 2700)
  if ! in_range "$v" 300 3300; then
    die "SBXCTR_GH_REFRESH '$v' is invalid; use a number of seconds from 300 to 3300"
  fi
  BR_REFRESH=$((10#$v))
  BR_MAX_RUNTIME=$(setting SBXCTR_GH_MAX_RUNTIME 4h)
  [[ $BR_MAX_RUNTIME =~ ^[0-9]+[smhd]?$ && ! $BR_MAX_RUNTIME =~ ^0+[smhd]?$ ]] ||
    die "SBXCTR_GH_MAX_RUNTIME '$BR_MAX_RUNTIME' is invalid; use a number with s, m, h, or d, not 0"
  v=$(setting SBXCTR_GH_KEY_TIMEOUT 120)
  if ! in_range "$v" 10 600; then
    die "SBXCTR_GH_KEY_TIMEOUT '$v' is invalid; use a number of seconds from 10 to 600"
  fi
  BR_KEY_TIMEOUT=$((10#$v))
  BR_KEY_FILE=$(setting SBXCTR_GH_KEY_FILE "$HOME/.config/sbxctr/gh-app.pem.age")
  BR_IDENTITY=$(setting SBXCTR_GH_AGE_IDENTITY '')
  v=$(setting SBXCTR_GIT_AUTHOR host)
  case $v in
    host)
      BR_GIT_NAME=$(git -C "$PROJECT_DIR/$NAME" config user.name || true)
      [ -n "$BR_GIT_NAME" ] ||
        die "git user.name is not set in $PROJECT_DIR/$NAME; set it, or use SBXCTR_GIT_AUTHOR=app"
      BR_GIT_EMAIL=$(git -C "$PROJECT_DIR/$NAME" config user.email || true)
      [ -n "$BR_GIT_EMAIL" ] ||
        die "git user.email is not set in $PROJECT_DIR/$NAME; set it, or use SBXCTR_GIT_AUTHOR=app" ;;
    app)
      BR_GIT_NAME=$(setting SBXCTR_GIT_APP_NAME '')
      [ -n "$BR_GIT_NAME" ] || die "SBXCTR_GIT_APP_NAME is not set; SBXCTR_GIT_AUTHOR=app needs it"
      BR_GIT_EMAIL=$(setting SBXCTR_GIT_APP_EMAIL '')
      [ -n "$BR_GIT_EMAIL" ] || die "SBXCTR_GIT_APP_EMAIL is not set; SBXCTR_GIT_AUTHOR=app needs it" ;;
    *) die "SBXCTR_GIT_AUTHOR is '$v'; use host or app" ;;
  esac
}

# Sets placeholder BR_* values for commands that start no broker (stop, down,
# ps, build, proxy-restart), so cfg-02-broker.yaml still interpolates
broker_placeholders() {
  BR_CLIENT_ID=- BR_INSTALL_ID=0 BR_REPOS=- BR_PERMS_JSON='{}' BR_REFRESH=2700
  BR_MAX_RUNTIME=4h BR_KEY_TIMEOUT=120 BR_GIT_NAME=- BR_GIT_EMAIL=-
}

# Checks before up, start, and broker-restart (CFG-21, PRX-07)
broker_preflight() {
  grep -Eq '^http_port 127\.0\.0\.1:3129 name=broker' local/squid.conf ||
    die "local/squid.conf has no broker listener (http_port 127.0.0.1:3129 name=broker); update it: see '$RUN cf local --diff'"
  if [ ! -f "$BR_KEY_FILE" ] || [ ! -r "$BR_KEY_FILE" ]; then
    die "key file $BR_KEY_FILE is not a readable file; set SBXCTR_GH_KEY_FILE (see docs/github-app-setup.md)"
  fi
  [ -z "$BR_IDENTITY" ] || { [ -f "$BR_IDENTITY" ] && [ -r "$BR_IDENTITY" ]; } ||
    die "age identity $BR_IDENTITY is not a readable file; check SBXCTR_GH_AGE_IDENTITY"
  command -v age >/dev/null || die "age not found; install it to decrypt the GitHub App key"
  if [ -n "$BR_IDENTITY" ] && grep -q 'AGE-PLUGIN-YUBIKEY' "$BR_IDENTITY"; then
    command -v age-plugin-yubikey >/dev/null ||
      die "age-plugin-yubikey not found; $BR_IDENTITY needs it to decrypt the GitHub App key"
  fi
}

# Decrypts the key on the host and pipes it into the broker (KEY-03); on
# failure stops the broker and dies with $1, so no agent runs without it
load_broker_key() {
  local -a age=(age -d)
  [ -z "$BR_IDENTITY" ] || age+=(-i "$BR_IDENTITY")
  if ! "${age[@]}" "$BR_KEY_FILE" | docker-compose exec -T token-broker broker-load-key; then
    docker-compose stop token-broker || true
    die "$1"
  fi
}

proxy_restart() {
  command -v podman >/dev/null || die "podman not found"
  podman run --rm --user 13:13 --cap-drop=ALL --security-opt=no-new-privileges \
    --network=none --http-proxy=false \
    -v "$SBX_DIR/local/squid.conf":/c.conf:ro "${SQUID_IMAGE:-localhost/squid:1}" \
    squid -k parse -f /c.conf || die "local/squid.conf check failed; proxy not restarted"
  exec docker-compose restart egress-proxy
}

run_acceptance() {
  local target
  SBXCTR_MOUNT_TARGETS=
  parse_mounts_file "$MOUNTS_YAML" 2>/dev/null
  for target in "${ENTRY_TGT[@]}"; do
    SBXCTR_MOUNT_TARGETS+=/home/vscode/$target$'\n'
  done
  export SBXCTR_MOUNT_TARGETS COMPOSE=docker-compose
  [ "$BROKER" != on ] || export SBXCTR_GH_BROKER=on
  exec "$SBX_DIR/tests/acceptance.sh"
}

check_agent_git() {
  local out
  if out=$(docker-compose exec -T agent git --version 2>/dev/null) &&
    [[ $out =~ ([0-9]+)\.([0-9]+) ]]; then
    if ((BASH_REMATCH[1] < 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] < 48))); then
      warn "Git in the agent is older than 2.48 ($out); relative worktrees fail there"
    fi
  else
    warn "could not check Git in the agent"
  fi
}

pm_main() {
  local cmd=${1:-}
  [ $# -eq 0 ] || shift
  case $cmd in
    -h | --help) usage; return ;;
    build | ps | stop | start | down | proxy-restart | broker-restart | test)
      [ $# -eq 0 ] || usage_error "pm $cmd: unexpected argument '$1'" ;;
    up) [[ $# -eq 0 || ($# -eq 1 && $1 == --build) ]] || usage_error "pm up: bad argument" ;;
    '') usage_error ;;
    *) usage_error "unknown pm command '$cmd'" ;;
  esac
  load_config
  load_context
  command -v docker-compose >/dev/null || die "docker-compose not found"
  require_local_files
  BROKER=off
  case $cmd in
    stop | down)
      # a broker must stay stoppable (it revokes its token), so an invalid
      # value counts as on
      [ "$(setting SBXCTR_GH_BROKER off)" = off ] || BROKER=on ;;
    *) ! broker_is_on || BROKER=on ;;
  esac
  [[ $cmd != broker-restart || $BROKER == on ]] ||
    die "broker-restart needs SBXCTR_GH_BROKER=on"
  if [ "$cmd" = up ]; then
    cf_check_logic
    require_project_dirs
  fi
  if [ "$BROKER" = on ]; then
    case $cmd in
      up | start | broker-restart)
        load_broker_settings
        broker_preflight ;;
      *) broker_placeholders ;;
    esac
  fi
  export_compose_env
  case $cmd in
    build) exec docker-compose build ;;
    up)
      if [ "$BROKER" = on ]; then
        docker-compose up -d "$@" token-broker
        load_broker_key "key load failed; the agent was not started"
      fi
      docker-compose up -d "$@"
      check_agent_git ;;
    ps) exec docker-compose ps -a ;;
    stop) exec docker-compose stop ;;
    start)
      if [ "$BROKER" = on ]; then
        docker-compose start egress-proxy token-broker
        load_broker_key "key load failed; the agent was not started"
        docker-compose start
      else
        exec docker-compose start
      fi ;;
    broker-restart)
      docker-compose up -d --no-deps --force-recreate token-broker
      load_broker_key "key load failed; the broker was stopped" ;;
    down) exec docker-compose down -v ;;
    proxy-restart) proxy_restart ;;
    test) run_acceptance ;;
  esac
}

# --- config ---

# Config keys: name|default shown to users|explanation
CONF_KEYS=(
  "SBXCTR_CODE_DIR|~/code|folder that holds the project folders"
  "SBXCTR_SANDBOX_URL|$DEFAULT_SANDBOX_URL|sandbox repository that init clones"
  "SBXCTR_COMPLETE_NAMES||extra command names for shell completion, separated by spaces"
  "SBXCTR_RUNTIME|podman|container runtime for top-level commands: podman or docker"
  "SBXCTR_INSTALL_DIR|~/.local/bin|folder that 'install' copies sbxctr to"
  "SBXCTR_GH_BROKER|off|GitHub token broker: on or off"
  "SBXCTR_GH_REPOS||repos the broker token may use, separated by ','; default: the repo name of origin"
  "SBXCTR_GH_PERMS|$DEFAULT_GH_PERMS|broker token permissions as name:level pairs"
  "SBXCTR_GH_REFRESH|2700|seconds before the broker mints a new token, 300 to 3300"
  "SBXCTR_GH_MAX_RUNTIME|4h|longest broker run: a number with s, m, h, or d"
  "SBXCTR_GIT_AUTHOR|host|git author in the agent: host (your git identity) or app"
  "SBXCTR_GH_CLIENT_ID||client ID of the GitHub App"
  "SBXCTR_GH_INSTALLATION_ID||installation ID of the GitHub App"
  "SBXCTR_GH_KEY_FILE|~/.config/sbxctr/gh-app.pem.age|age-encrypted private key of the GitHub App"
  "SBXCTR_GH_AGE_IDENTITY||age identity file for the key (empty: passphrase)"
  "SBXCTR_GH_KEY_TIMEOUT|120|seconds the broker waits for the key, 10 to 600"
  "SBXCTR_GIT_APP_NAME||git author name when SBXCTR_GIT_AUTHOR=app"
  "SBXCTR_GIT_APP_EMAIL||git author email when SBXCTR_GIT_AUTHOR=app"
)

# Keys that .sbxctr may set; all other keys belong in the user config file
PROJECT_KEYS=(
  SBXCTR_RUNTIME SBXCTR_GH_BROKER SBXCTR_GH_REPOS SBXCTR_GH_PERMS
  SBXCTR_GH_REFRESH SBXCTR_GH_MAX_RUNTIME SBXCTR_GIT_AUTHOR
)

declare -A CONF=() PCONF=()
is_conf_key() {
  local row
  for row in "${CONF_KEYS[@]}"; do
    [ "${row%%|*}" = "$1" ] && return 0
  done
  return 1
}

is_project_key() {
  local key
  for key in "${PROJECT_KEYS[@]}"; do
    [ "$key" = "$1" ] && return 0
  done
  return 1
}

user_config_path() { echo "${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/sbxctr.conf"; }

# Parses file $1 (never sourced) into the associative array named $2; scope
# $3 (user or project) selects the allowed keys
parse_config_file() {
  local file=$1 scope=$3 line n=0 key val
  local -n out=$2
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    [[ $line =~ ^[[:space:]]*(#.*)?$ ]] && continue
    if [[ ! $line =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]]; then
      warn "$file:$n: malformed line"
      continue
    fi
    key=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
    is_conf_key "$key" || { warn "$file:$n: unknown key '$key'"; continue; }
    if [[ $scope == project ]] && ! is_project_key "$key"; then
      warn "$file:$n: '$key' is a user setting; put it in $(user_config_path)"
      continue
    fi
    val=${val##+([[:space:]])}
    val=${val%%+([[:space:]])}
    if [[ ${#val} -ge 2 && ( ($val == \"*\" ) || ($val == \'*\') ) ]]; then
      val=${val:1:${#val}-2}
    fi
    if [[ $val == '~' ]]; then val=$HOME
    elif [[ $val == \~/* ]]; then val=$HOME/${val#\~/}
    fi
    # shellcheck disable=SC2004
    out[$key]=$val
  done <"$file"
}

CONF_LOADED=0
load_config() {
  ((!CONF_LOADED)) || return 0
  CONF_LOADED=1
  parse_config_file "$(user_config_path)" CONF user
}

# Environment > .sbxctr > user config file > default; empty values count as unset
setting() {
  local key=$1 default=$2
  if [ -n "${!key:-}" ]; then echo "${!key}"
  elif [ -n "${PCONF[$key]:-}" ]; then echo "${PCONF[$key]}"
  elif [ -n "${CONF[$key]:-}" ]; then echo "${CONF[$key]}"
  else echo "$default"
  fi
}

# Prints the .sbxctr text; the explanation of each key comes from CONF_KEYS
marker_template() {
  local key row def help
  echo "# sbxctr project root marker and project config; parsed, never sourced"
  echo "# The folder that holds this file is the project root; its name without a leading '_' is the project name"
  echo "# Precedence: command-line option > environment variable > this file > user config file > default"
  for key in "${PROJECT_KEYS[@]}"; do
    for row in "${CONF_KEYS[@]}"; do
      [ "${row%%|*}" = "$key" ] || continue
      IFS='|' read -r _ def help <<<"$row"
      printf '\n# %s\n# %s=%s\n' "$help" "$key" "$def"
    done
  done
}

# --- user-config ---

uc_gen() {
  local file force=0 row key def help
  file=$(user_config_path)
  while (($#)); do
    case $1 in
      --force) force=1 ;;
      *) usage_error "uc gen: unknown option '$1'" ;;
    esac
    shift
  done
  if [[ -e $file || -L $file ]]; then
    ((force)) || die "$file exists; use --force to replace it (a backup is kept)"
    if [ -e "$file" ]; then backup_file "$file"; else rm -f -- "$file"; fi
  fi
  mkdir -p -- "$(dirname "$file")"
  {
    echo "# $PROG config file; every line is optional"
    echo "# The file is parsed, not sourced: no shell syntax, one KEY=value per line"
    echo "# Precedence: command-line option > environment variable > this file > default"
    for row in "${CONF_KEYS[@]}"; do
      IFS='|' read -r key def help <<<"$row"
      printf '\n# %s\n# %s=%s\n' "$help" "$key" "$def"
    done
  } >"$file"
  echo "$PROG: wrote $file"
}

uc_main() {
  local cmd=${1:-} row
  [ $# -eq 0 ] || shift
  case $cmd in
    -h | --help) usage ;;
    gen) uc_gen "$@" ;;
    keys)
      [ $# -eq 0 ] || usage_error "uc keys: unexpected argument '$1'"
      for row in "${CONF_KEYS[@]}"; do echo "${row%%|*}"; done ;;
    '') usage_error "uc: command required" ;;
    *) usage_error "uc: unknown command '$cmd'" ;;
  esac
}

# --- init ---

ask() { printf '%s' "$2" >&2; read -r "$1" || true; }

red_error() {
  if [ -t 2 ] && [ -z "${NO_COLOR+set}" ]; then
    printf '\e[31m%s\e[0m\n' "$*" >&2
  else
    printf '%s\n' "$*" >&2
  fi
  INIT_FAILED=1
}

# Prints a name derived from repo URL or path $1; prints nothing if none fits
derive_name() {
  local s=$1 n
  s=${s%%+(/)}
  s=${s%.git}
  s=${s%%+(/)}
  s=${s##*/}
  s=${s##*:}
  n=${s,,}
  n=${n//[^a-z0-9-]/-}
  n=${n//+(-)/-}
  n=${n##+([^a-z])}
  n=${n%%+(-)}
  n=${n:0:40}
  n=${n%%+(-)}
  [[ $n =~ $NAME_RE ]] || return 0
  ! is_reserved "$n" || return 0
  echo "$n"
}

check_name() {
  [[ $1 =~ $NAME_RE ]] ||
    die "invalid name '$1': use lowercase letters, digits, and '-'; start with a letter; max 40"
  reject_reserved "$1"
}

init_main() {
  local name='' dir='' repo='' sburl='' cdir='' norel=0 inter=0 seen=' ' opt answer version
  while (($#)); do
    opt=$1
    case $opt in
      -h | --help) usage; return ;;
      --name | --dir | --repo | --sandbox-url | --code-dir)
        (($# >= 2)) || usage_error "init: $opt needs a value"
        [[ $opt != --code-dir || -n $2 ]] || usage_error "init: --code-dir needs a value"
        [[ $seen != *" $opt "* ]] || usage_error "init: $opt given twice"
        case $opt in
          --name) name=$2 ;; --dir) dir=$2 ;; --repo) repo=$2 ;; --sandbox-url) sburl=$2 ;;
          --code-dir) cdir=$2 ;;
        esac
        shift ;;
      --no-relative-worktrees | --interactive)
        [[ $seen != *" $opt "* ]] || usage_error "init: $opt given twice"
        [ "$opt" = --interactive ] && inter=1 || norel=1 ;;
      *) usage_error "init: unknown option '$opt'" ;;
    esac
    seen+="$opt "
    shift
  done
  [[ $seen != *" --name "* || $seen != *" --dir "* ]] || usage_error "init: --name and --dir exclude each other"
  [[ $seen != *" --code-dir "* || $seen != *" --dir "* ]] || usage_error "init: --code-dir and --dir exclude each other"
  if ((!inter)); then
    [ -n "$repo" ] || usage_error "init: --repo required, not empty"
    if [[ -z $name && -z $dir ]]; then
      name=$(derive_name "$repo")
      [ -n "$name" ] || usage_error "init: no name can be derived from '$repo'; give --name"
    fi
  fi
  load_config
  local code_dir sandbox_url
  if [ -n "$cdir" ]; then code_dir=$(realpath -m -- "$cdir")
  else code_dir=$(setting SBXCTR_CODE_DIR "$HOME/code")
  fi
  sandbox_url=${sburl:-$(setting SBXCTR_SANDBOX_URL "$DEFAULT_SANDBOX_URL")}
  [ -n "$repo" ] || ask repo 'Repository (git URL or path): '
  [ -n "$repo" ] || die "no repository given"
  if [ -n "$dir" ]; then
    dir=$(realpath -m -- "$dir")
    local base=${dir##*/}
    name=${base#_}
    check_name "$name"
    [ -d "$(dirname "$dir")" ] || die "$(dirname "$dir") missing; create it first"
  else
    if [ -z "$name" ]; then
      local derived
      derived=$(derive_name "$repo")
      if [ -t 0 ]; then
        read -e -r -i "$derived" -p "Sandbox name [$derived]: " name || true
      else
        ask name "Sandbox name [$derived]: "
        name=${name:-$derived}
      fi
    fi
    check_name "$name"
    dir=$code_dir/_$name
  fi
  [[ ! -e $dir && ! -L $dir ]] || die "$dir exists; choose another name or remove it"

  echo "Project folder: $dir"
  echo "  git clone -- $repo $dir/$name"
  echo "  git clone -- $sandbox_url $dir/sandbox"
  echo "  creates mounts/, worktrees/, .hidden, .sbxctr, local/ files, sandbox-local"
  ((norel)) && echo "relative worktrees: skipped" || echo "relative worktrees: git -C $dir/$name config worktree.useRelativePaths true"
  version=$(git --version)
  echo "Git on this machine: $version"
  if [[ $version =~ ([0-9]+)\.([0-9]+) ]] && ((BASH_REMATCH[1] < 2 || (BASH_REMATCH[1] == 2 && BASH_REMATCH[2] < 48))); then
    echo "warning: worktrees will use absolute paths; Git inside the container fails on them"
  fi
  if ((inter)); then
    ask answer 'Proceed? [y/N] '
    case ${answer,,} in y | yes) ;; *) die aborted ;; esac
  fi
  [ -n "${base-}" ] || mkdir -p "$code_dir"
  mkdir -p "$dir/mounts" "$dir/worktrees"
  printf 'mounts\n' >"$dir/.hidden"
  marker_template >"$dir/.sbxctr"
  git clone -- "$repo" "$dir/$name" ||
    red_error "error: cloning $repo failed; clone it manually: git clone -- $repo $dir/$name"
  if ((!norel)) && [ -d "$dir/$name" ]; then
    git -C "$dir/$name" config worktree.useRelativePaths true ||
      red_error "error: run: git -C $dir/$name config worktree.useRelativePaths true"
  fi
  git clone -- "$sandbox_url" "$dir/sandbox" ||
    red_error "error: cloning $sandbox_url failed; clone it manually: git clone -- $sandbox_url $dir/sandbox"
  if [ -d "$dir/sandbox/local" ] && [ -d "$dir/sandbox/templates" ]; then
    local f
    for f in "${LOCAL_FILES[@]}"; do
      [ -e "$dir/sandbox/local/$f" ] || cp "$dir/sandbox/templates/$f" "$dir/sandbox/local/$f"
    done
    ln -s sandbox/local/ "$dir/sandbox-local"
  else
    red_error "error: $dir/sandbox has no local/ or templates/; then run: cd $dir/sandbox && ./sbxctr.sh cf local; cd $dir && ln -s sandbox/local/ sandbox-local"
  fi
  cat <<NEXT
Next steps:
  cd $dir/sandbox
  edit local/squid.conf and local/compose.mounts.yaml (also as sandbox-local/)
  ./sbxctr.sh pm up --build
NEXT
  exit "$INIT_FAILED"
}

# --- mark ---

mark_main() {
  local dir='' force=0 name answer
  while (($#)); do
    case $1 in
      -h | --help) usage; return ;;
      --force) force=1 ;;
      --)
        shift
        (($# <= 1)) || usage_error "mark: only one folder allowed"
        [ $# -eq 0 ] || [ -z "$dir" ] || usage_error "mark: only one folder allowed"
        [ $# -eq 0 ] || dir=$1
        break ;;
      -*) usage_error "mark: unknown option '$1'" ;;
      *)
        [ -z "$dir" ] || usage_error "mark: only one folder allowed"
        dir=$1 ;;
    esac
    shift
  done
  dir=$(realpath -m -- "${dir:-.}")
  [ -d "$dir" ] || die "$dir is not a folder"
  name=${dir##*/}
  name=${name#_}
  check_name "$name"
  [ -d "$dir/sandbox" ] || die "$dir/sandbox missing; clone the sandbox repo there first"
  [[ ! -e $dir/.sbxctr && ! -L $dir/.sbxctr ]] || die "$dir/.sbxctr exists; it is never overwritten"
  echo "root: $dir"
  echo "name: $name"
  if ((!force)); then
    [ -t 0 ] || die "stdin is not a terminal; use --force"
    ask answer "Create $dir/.sbxctr? [y/N] "
    case ${answer,,} in y | yes) ;; *) die aborted ;; esac
  fi
  marker_template >"$dir/.sbxctr"
  echo "$PROG: wrote $dir/.sbxctr"
}

# --- completion ---

NAMES=()
complete_names() {
  local n
  local -a extra
  load_config
  read -r -d '' -a extra <<<"$(setting SBXCTR_COMPLETE_NAMES '')" || true
  NAMES=(sbxctr.sh sbxctr)
  for n in "${extra[@]}"; do
    if [[ ! $n =~ ^[A-Za-z0-9_+][A-Za-z0-9._+-]*$ ]]; then
      warn "skipping completion name '$n': use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"
      continue
    fi
    [[ " ${NAMES[*]} " == *" $n "* ]] || NAMES+=("$n")
  done
}

emit_bash() {
  cat <<'B'
# bash completion for sbxctr.sh, generated by `sbxctr.sh sh`
# load with:  eval "$(sbxctr.sh sh)"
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
_sbxctr_candidates() {
  local n=${#_sbxctr_words[@]} f used IFS=" "
  _sbxctr_kind=none
  _sbxctr_reply=()
  (( n >= 2 )) || return 0
  local sub=${_sbxctr_words[1]} prev=${_sbxctr_words[n-2]}
  used=" ${_sbxctr_words[*]:2:n-3} "
  if (( n == 2 )); then
    _sbxctr_kind=words
    _sbxctr_reply=(init pm podman dk docker cf config uc user-config install mark build up ps stop start down proxy-restart test broker-restart doctor sh zsh sh-file zsh-file -h --help -v --version)
    return 0
  fi
  case $sub in
    init)
      case $prev in
        --dir|--code-dir) _sbxctr_kind=dirs; return 0 ;;
        --name|--repo|--sandbox-url) return 0 ;;
      esac
      _sbxctr_kind=words
      for f in --name --dir --code-dir --repo --sandbox-url --no-relative-worktrees --interactive --help; do
        [[ $used == *" $f "* ]] && continue
        [[ $f == --name && $used == *" --dir "* ]] && continue
        [[ $f == --dir && ( $used == *" --name "* || $used == *" --code-dir "* ) ]] && continue
        [[ $f == --code-dir && $used == *" --dir "* ]] && continue
        _sbxctr_reply[${#_sbxctr_reply[@]}]=$f
      done ;;
    pm|podman)
      if (( n == 3 )); then _sbxctr_kind=words; _sbxctr_reply=(build up ps stop start down proxy-restart test broker-restart)
      elif (( n == 4 )) && [[ ${_sbxctr_words[2]} == up ]]; then _sbxctr_kind=words; _sbxctr_reply=(--build); fi ;;
    up) (( n == 3 )) && { _sbxctr_kind=words; _sbxctr_reply=(--build); } ;;
    uc|user-config)
      if (( n == 3 )); then _sbxctr_kind=words; _sbxctr_reply=(gen keys)
      elif (( n == 4 )) && [[ ${_sbxctr_words[2]} == gen ]]; then _sbxctr_kind=words; _sbxctr_reply=(--force); fi ;;
    install)
      [[ $prev == --install-dir ]] && { _sbxctr_kind=dirs; return 0; }
      _sbxctr_kind=words
      for f in --install-dir --force; do
        [[ $used == *" $f "* ]] || _sbxctr_reply[${#_sbxctr_reply[@]}]=$f
      done ;;
    cf|config)
      if (( n == 3 )); then _sbxctr_kind=words; _sbxctr_reply=(check show local mounts); return 0; fi
      used=" ${_sbxctr_words[*]:3:n-4} "
      case ${_sbxctr_words[2]} in
        local) _sbxctr_kind=words
          for f in --force --diff; do [[ $used == *" $f "* ]] || _sbxctr_reply[${#_sbxctr_reply[@]}]=$f; done ;;
        mounts) _sbxctr_kind=words
          for f in --force --update --diff; do
            [[ $used == *" $f "* ]] && continue
            [[ $f == --force && $used == *" --update "* ]] && continue
            [[ $f == --update && $used == *" --force "* ]] && continue
            _sbxctr_reply[${#_sbxctr_reply[@]}]=$f
          done ;;
      esac ;;
    mark) _sbxctr_kind=dirs
      [[ $used == *" --force "* ]] || _sbxctr_reply=(--force) ;;
    sh-file|zsh-file) (( n == 3 )) && { _sbxctr_kind=words; _sbxctr_reply=(--force); } ;;
  esac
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
      (( ${#_sbxctr_reply[@]} )) && COMPREPLY+=( $(compgen -W "${_sbxctr_reply[*]}" -- "$cur") )
      compopt -o filenames 2>/dev/null ;;
  esac
  return 0
}
B
  echo "complete -F _sbxctr ${NAMES[*]}"
}

emit_zsh_defs() {
  cat <<'Z'
_sbxctr_candidates() {
  local n=$CURRENT f
  local -a used
  REPLY=none
  reply=()
  (( n >= 2 )) || return 0
  local sub=${words[2]} prev=${words[n-1]}
  used=( ${words[3,n-1]} )
  if (( n == 2 )); then
    REPLY=words
    reply=( init pm podman dk docker cf config uc user-config install mark build up ps stop start down proxy-restart test broker-restart doctor sh zsh sh-file zsh-file -h --help -v --version )
    return 0
  fi
  case $sub in
    init)
      case $prev in
        --dir|--code-dir) REPLY=dirs; return 0 ;;
        --name|--repo|--sandbox-url) return 0 ;;
      esac
      REPLY=words
      for f in --name --dir --code-dir --repo --sandbox-url --no-relative-worktrees --interactive --help; do
        (( ${used[(Ie)$f]} )) && continue
        [[ $f == --name ]] && (( ${used[(Ie)--dir]} )) && continue
        [[ $f == --dir ]] && { (( ${used[(Ie)--name]} )) || (( ${used[(Ie)--code-dir]} )) } && continue
        [[ $f == --code-dir ]] && (( ${used[(Ie)--dir]} )) && continue
        reply+=( $f )
      done ;;
    pm|podman)
      if (( n == 3 )); then REPLY=words; reply=( build up ps stop start down proxy-restart test broker-restart )
      elif (( n == 4 )) && [[ ${words[3]} == up ]]; then REPLY=words; reply=( --build ); fi ;;
    up) (( n == 3 )) && { REPLY=words; reply=( --build ); } ;;
    uc|user-config)
      if (( n == 3 )); then REPLY=words; reply=( gen keys )
      elif (( n == 4 )) && [[ ${words[3]} == gen ]]; then REPLY=words; reply=( --force ); fi ;;
    install)
      [[ $prev == --install-dir ]] && { REPLY=dirs; return 0; }
      REPLY=words
      for f in --install-dir --force; do
        (( ${used[(Ie)$f]} )) || reply+=( $f )
      done ;;
    cf|config)
      if (( n == 3 )); then REPLY=words; reply=( check show local mounts ); return 0; fi
      used=( ${words[4,n-1]} )
      case ${words[3]} in
        local) REPLY=words
          for f in --force --diff; do (( ${used[(Ie)$f]} )) || reply+=( $f ); done ;;
        mounts) REPLY=words
          for f in --force --update --diff; do
            (( ${used[(Ie)$f]} )) && continue
            [[ $f == --force ]] && (( ${used[(Ie)--update]} )) && continue
            [[ $f == --update ]] && (( ${used[(Ie)--force]} )) && continue
            reply+=( $f )
          done ;;
      esac ;;
    mark) REPLY=dirs
      (( ${used[(Ie)--force]} )) || reply=( --force ) ;;
    sh-file|zsh-file) (( n == 3 )) && { REPLY=words; reply=( --force ); } ;;
  esac
  return 0
}
_sbxctr() {
  local REPLY
  local -a reply
  _sbxctr_candidates
  case $REPLY in
    words) compadd -a reply ;;
    dirs) _path_files -/; (( $#reply )) && compadd -a reply ;;
  esac
}
Z
}

emit_zsh_eval() {
  printf '%s\n' '# zsh completion for sbxctr.sh, generated by `sbxctr.sh zsh`' \
    '# load with:  eval "$(sbxctr.sh zsh)"  after compinit'
  emit_zsh_defs
  printf '%s\n' 'if (( $+functions[compdef] )); then' "  compdef _sbxctr ${NAMES[*]}" 'else' \
    "  print -u2 'sbxctr.sh: run compinit before eval \"\$(sbxctr.sh zsh)\"'" 'fi'
}

emit_zsh_file() {
  printf '%s\n' "#compdef ${NAMES[*]}" '# zsh completion for sbxctr.sh, generated by `sbxctr.sh zsh-file`'
  emit_zsh_defs
  printf '%s\n' '_sbxctr "$@"'
}

write_completion() {
  local shell=$1 force=0 target dir tmp n link
  shift
  while (($#)); do
    case $1 in --force) force=1 ;; *) usage_error "$shell-file: unknown option '$1'" ;; esac
    shift
  done
  complete_names
  if [ "$shell" = sh ]; then
    dir=${BASH_COMPLETION_USER_DIR:-}
    dir=${dir%%:*}
    [ -n "$dir" ] || dir=${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion
    target=$dir/completions/sbxctr.sh
  else
    target=${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions/_sbxctr
  fi
  if [ -e "$target" ] && ((!force)); then die "$target exists; use --force to overwrite"; fi
  dir=${target%/*}
  if [ "$shell" = sh ]; then
    for n in "${NAMES[@]}"; do
      link=$dir/$n
      [[ $n != sbxctr.sh && ! -L $link && -e $link ]] || continue
      [ ! -d "$link" ] || die "$link is a folder; remove it first"
      ((force)) || die "$link exists and is not a symlink; use --force to replace it"
    done
  fi
  mkdir -p "$dir"
  tmp=$dir/.${target##*/}.$$
  if [ "$shell" = sh ]; then emit_bash >"$tmp"; else emit_zsh_file >"$tmp"; fi
  mv -f "$tmp" "$target"
  echo "$PROG: wrote $target"
  if [ "$shell" = sh ]; then
    for n in "${NAMES[@]}"; do
      [ "$n" = sbxctr.sh ] && continue
      ln -sfn sbxctr.sh "$dir/$n"
      echo "$PROG: linked $dir/$n"
    done
  else
    printf 'add this line to ~/.zshrc before compinit:\n  fpath=(%q $fpath)\n' "$dir"
  fi
}

# --- doctor ---

# One doctor line: ok when $1 is 0, else failed, then text $2; color only on a
# terminal without NO_COLOR; returns $1
doctor_check() {
  local word=ok color=32
  (($1 == 0)) || { word=failed color=31; }
  if [[ -t 1 && -z ${NO_COLOR-} ]]; then
    printf '\e[%sm%-6s\e[0m %s\n' "$color" "$word" "$2"
  else
    printf '%-6s %s\n' "$word" "$2"
  fi
  return "$1"
}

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

# Checks that tool $1 exists; with floor $2, also its version
doctor_tool() {
  local name=$1 floor=${2:-} v rc=0
  if ! command -v "$name" >/dev/null 2>&1; then
    doctor_check 1 "$name not found${floor:+ (needs $floor or later)}"
    return
  fi
  v=$(tool_version "$name")
  if [ -n "$floor" ]; then
    version_ge "$v" "$floor" || rc=1
    doctor_check "$rc" "$name ${v:-of unknown version} (needs $floor or later)"
  else
    doctor_check 0 "$name ${v:-of unknown version}"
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

# Checks the tools and settings of this host; starts nothing (CMD-10)
doctor_main() {
  local rc=0 have
  case ${1:-} in
    -h | --help) usage; return ;;
    '') ;;
    *) usage_error "doctor: unexpected argument '$1'" ;;
  esac
  echo "$PROG version $VERSION_LABEL"
  echo required
  have=${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}
  version_ge "$have" "$BASH_MIN" || rc=1
  doctor_check "$rc" "bash $have (needs $BASH_MIN or later)" || true
  doctor_tool podman || rc=1
  doctor_tool docker-compose || rc=1
  doctor_tool git 2.48 || rc=1
  doctor_tool jq || rc=1
  doctor_tool age || rc=1
  if [ "$OS" = Darwin ]; then
    if realpath -m / >/dev/null 2>&1 && readlink -f / >/dev/null 2>&1 &&
      find / -maxdepth 0 -printf '' >/dev/null 2>&1; then
      doctor_check 0 'GNU tools on PATH (realpath -m, readlink -f, find -printf)'
    else
      doctor_check 1 'GNU tools on PATH (realpath -m, readlink -f, find -printf); install coreutils, findutils, and gnu-sed with Homebrew' || rc=1
    fi
    if command -v podman >/dev/null 2>&1 &&
      [ "$(podman machine inspect --format '{{.State}}' 2>/dev/null)" = running ]; then
      doctor_check 0 'podman machine running'
    else
      doctor_check 1 'podman machine not running; run: podman machine start' || rc=1
    fi
  else
    if command -v systemctl >/dev/null 2>&1; then doctor_check 0 'systemctl found'
    else doctor_check 1 'systemctl not found' || rc=1; fi
    if [ -n "${XDG_RUNTIME_DIR:-}" ]; then doctor_check 0 'XDG_RUNTIME_DIR set'
    else doctor_check 1 'XDG_RUNTIME_DIR not set' || rc=1; fi
  fi
  echo optional
  doctor_tool age-plugin-yubikey || true
  doctor_tool shellcheck || true
  doctor_tool bats || true
  echo info
  printf '%-6s %s\n' info "swap: $(swap_info)"
  return "$rc"
}

# --- runtime dispatch and install ---

# Forwards a top-level command to the group of the configured runtime
run_runtime() {
  local runtime
  load_config
  load_project_config
  runtime=$(setting SBXCTR_RUNTIME podman)
  case $runtime in
    podman) pm_main "$@" ;;
    docker) dk_main ;;
    *) die "SBXCTR_RUNTIME is '$runtime'; use podman or docker" ;;
  esac
}

dk_main() { die "dk (Docker) is not implemented yet; see INSTRUCTIONS.md"; }

install_main() {
  local dir='' force=0 src target tmp abs p
  local -a path_dirs
  while (($#)); do
    case $1 in
      --install-dir)
        [ -n "${2:-}" ] || usage_error "install: --install-dir needs a folder"
        dir=$2
        shift
        ;;
      --force) force=1 ;;
      *) usage_error "install: unknown option '$1'" ;;
    esac
    shift
  done
  load_config
  [ -n "$dir" ] || dir=$(setting SBXCTR_INSTALL_DIR "$HOME/.local/bin")
  if [[ $dir == '~' ]]; then dir=$HOME
  elif [[ $dir == \~/* ]]; then dir=$HOME/${dir#\~/}
  fi
  src=$(readlink -f "${BASH_SOURCE[0]}")
  target=$dir/sbxctr
  [ ! -d "$target" ] || die "$target is a folder; remove it first"
  [ ! -e "$target" ] || [ "$src" != "$(readlink -f "$target")" ] ||
    die "$target and $src are the same file"
  if [ -e "$target" ] || [ -L "$target" ]; then
    ((force)) || die "$target exists; use --force to replace it"
  fi
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/.sbxctr.XXXXXX")
  trap 'rm -f "$tmp"' EXIT
  cp "$src" "$tmp"
  chmod 755 "$tmp"
  mv -f "$tmp" "$target"
  trap - EXIT
  echo "$PROG: installed $target"
  abs=$(cd "$dir" && pwd -P)
  IFS=: read -ra path_dirs <<<"$PATH"
  for p in "${path_dirs[@]}"; do
    [[ ${p%/} == "${dir%/}" || ${p%/} == "$abs" ]] && return 0
  done
  warn "$dir is not on PATH"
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
  [ $# -eq 0 ] || shift
  OS=$(uname 2>/dev/null) || OS=unknown
  [ "$OS" != Darwin ] || use_gnu_tools
  case $group in
    -h | --help) [ $# -eq 0 ] || usage_error; usage ;;
    -v | --version) [ $# -eq 0 ] || usage_error; echo "$PROG version $VERSION_LABEL" ;;
    init) init_main "$@" ;;
    pm | podman) pm_main "$@" ;;
    dk | docker) dk_main ;;
    cf | config) cf_main "$@" ;;
    doctor) doctor_main "$@" ;;
    build | up | ps | stop | start | down | proxy-restart | broker-restart | test) run_runtime "$group" "$@" ;;
    install) install_main "$@" ;;
    mark) mark_main "$@" ;;
    user-config | uc) uc_main "$@" ;;
    sh | zsh)
      [ $# -eq 0 ] || usage_error "$group: unexpected argument '$1'"
      complete_names
      if [ "$group" = sh ]; then emit_bash; else emit_zsh_eval; fi ;;
    sh-file) write_completion sh "$@" ;;
    zsh-file) write_completion zsh "$@" ;;
    '') usage_error ;;
    *) usage_error "unknown group '$group'" ;;
  esac
}

main "$@"
