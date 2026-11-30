#!/usr/bin/env bats
# Tests of sbxctr.sh v5-toml completion (spec v2 section 8) and the sourcing
# guard (section 7); bash 5.2 and zsh 5.9, no bash-completion package needed
#
# Interface of the generated code that these tests rely on (as in pm.sh):
#
# bash (`sbxctr.sh sh`, the sh-file):
#   _sbxctr             completion function, bound with
#                       `complete -F _sbxctr sbxctr.sh sbxctr <extra names>`;
#                       reads COMP_WORDS, COMP_CWORD, COMP_LINE, and
#                       COMP_POINT; sets COMPREPLY filtered by the current
#                       word; returns 0; `compopt` errors outside a real
#                       completion are silenced (2>/dev/null)
#   _sbxctr_candidates  shared candidate logic: reads the array _sbxctr_words
#                       (words from the command name up to the cursor; the
#                       last element is the word being completed); sets
#                       _sbxctr_kind (words, dirs, or none) and the array
#                       _sbxctr_reply (unfiltered words)
#
# zsh (`sbxctr.sh zsh`, the zsh-file `_sbxctr`):
#   _sbxctr             completion function; adds words with
#                       `compadd -a reply`, directories with `_path_files -/`
#   _sbxctr_candidates  reads words and CURRENT (words[1] is the command
#                       name, words[CURRENT] the word being completed); sets
#                       REPLY to the kind (words, dirs, or none) and the
#                       array reply to the unfiltered words
#   `sbxctr.sh zsh` ends with `compdef _sbxctr <names>` when compdef exists,
#   else prints a compinit hint to stderr; the zsh-file starts with
#   `#compdef <names>` and ends with `_sbxctr "$@"`
#
# Neither may run an external command: the helpers below clear PATH (bash)
# or path (zsh) before completing. Typed as a path, ./sbxctr.sh and
# /x/sbxctr.sh find the compspec of sbxctr.sh: bash looks up the full path,
# then the part after the last slash; zsh's _normal uses ${words[1]:t}
# shellcheck disable=SC2030,SC2031,SC2016,SC2154,SC2012

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup() {
  setup_fixture
  BASH_COMP=$TMP/comp.bash
  ZSH_COMP=$TMP/comp.zsh
}

# Writes the bash and zsh completion code of the fixture script
gen_completion() {
  "$SCRIPT" sh >"$BASH_COMP"
  "$SCRIPT" zsh >"$ZSH_COMP"
}

# Prints the sorted COMPREPLY of _sbxctr for the words $@ (the command name
# first, the word being completed last); stderr is merged, so errors show
# up as unexpected words; run from $COMP_CWD (default $TMP)
bash_complete() {
  (cd "${COMP_CWD:-$TMP}" && bash --norc --noprofile -c '
    source "$1" || exit 99
    shift
    COMP_WORDS=("$@")
    COMP_CWORD=$(($# - 1))
    COMP_LINE="$*"
    COMP_POINT=${#COMP_LINE}
    PATH=/nonexistent
    _sbxctr || echo "_sbxctr returned $?"
    ((${#COMPREPLY[@]} == 0)) || printf "%s\n" "${COMPREPLY[@]}"
  ' _ "$BASH_COMP" "$@" 2>&1) | LC_ALL=C sort
}

# Prints "kind=<REPLY>" and then the sorted words of reply that start with
# the current word, from _sbxctr_candidates for the words $@
zsh_complete() {
  local out
  out=$(zsh -f -c '
    compdef() { : }
    source "$1" || exit 99
    shift
    words=("$@")
    CURRENT=$#
    path=()
    _sbxctr_candidates || print -r -- "_sbxctr_candidates returned $?"
    print -r -- "kind=$REPLY"
    print -rl -- ${(M)reply:#${(b)words[CURRENT]}*}
  ' _ "$ZSH_COMP" "$@" 2>&1)
  head -n 1 <<<"$out"
  tail -n +2 <<<"$out" | grep -v '^$' | LC_ALL=C sort
}

# Checks both shells for one command line. $1: the line after the command
# name, split at spaces; a trailing space adds an empty word to complete.
# Rest: the expected words in any order (none = nothing offered)
check_line() {
  local line=$1 cmd=${CMD:-sbxctr.sh} expected got kind
  shift
  local -a words
  read -ra words <<<"$line"
  if [[ -z $line || $line == *' ' ]]; then words+=(""); fi
  expected=$( (($# == 0)) || printf '%s\n' "$@" | LC_ALL=C sort)
  got=$(bash_complete "$cmd" "${words[@]}")
  if [ "$got" != "$expected" ]; then
    printf 'bash, line %q:\n--- expected\n%s\n--- got\n%s\n' \
      "$cmd $line" "$expected" "$got" >&2
    return 1
  fi
  got=$(zsh_complete "$cmd" "${words[@]}")
  kind=$(head -n 1 <<<"$got")
  got=$(tail -n +2 <<<"$got")
  if [ "$got" != "$expected" ] ||
    { (($#)) && [ "$kind" != kind=words ]; } ||
    { ((!$#)) && [ "$kind" != kind=none ] && [ "$kind" != kind=words ]; }; then
    printf 'zsh, line %q:\n--- expected\n%s\n--- got (%s)\n%s\n' \
      "$cmd $line" "$expected" "$kind" "$got" >&2
    return 1
  fi
}

# --- generated code ---

@test "completion: sh output passes bash -n and sources without output" {
  run "$SCRIPT" sh
  [ "$status" -eq 0 ]
  [[ "$output" == *'eval "$(sbxctr.sh sh)"'* ]]
  gen_completion
  bash -n "$BASH_COMP"
  run bash --norc --noprofile -c 'source "$1"' _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "completion: sh binds _sbxctr to sbxctr.sh and sbxctr" {
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p sbxctr.sh sbxctr' \
    _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  output_has_line "complete -F _sbxctr sbxctr.sh"
  output_has_line "complete -F _sbxctr sbxctr"
}

@test "completion: zsh output passes zsh -n and registers with compdef" {
  gen_completion
  zsh -n "$ZSH_COMP"
  [[ "$(cat "$ZSH_COMP")" == *'eval "$(sbxctr.sh zsh)"'* ]]
  run zsh -f -c 'compdef() { print -r -- "compdef $*" }; source "$1"' \
    _ "$ZSH_COMP"
  [ "$status" -eq 0 ]
  [ "$output" = "compdef _sbxctr sbxctr.sh sbxctr" ]
}

@test "completion: zsh output without compinit prints the hint" {
  gen_completion
  run --separate-stderr zsh -f -c 'source "$1"' _ "$ZSH_COMP"
  [[ "$stderr" == *compinit* ]]
  [ -z "$output" ]
}

@test "completion: zsh output works after a real compinit" {
  gen_completion
  run zsh -f -c 'autoload -Uz compinit && compinit -u -D
    source "$1"
    print -r -- "$_comps[sbxctr.sh] $_comps[sbxctr]"' _ "$ZSH_COMP"
  [ "$status" -eq 0 ]
  [ "$output" = "_sbxctr _sbxctr" ]
}

@test "completion: sh and zsh reject extra arguments with exit 2" {
  run "$SCRIPT" sh extra
  [ "$status" -eq 2 ]
  [[ "$output" == *sh* && "$output" != *"complete -F"* ]]
  run "$SCRIPT" zsh extra
  [ "$status" -eq 2 ]
  [[ "$output" == *zsh* && "$output" != *compdef* ]]
}

# --- candidates (bash and zsh return the same words) ---

@test "completion: word 1" {
  gen_completion
  check_line "" init pm podman dk docker cf config uc user-config install mark build up ps stop start down proxy-restart test sh zsh sh-file zsh-file -h --help -v --version
}

@test "completion: word 1 with a prefix" {
  gen_completion
  check_line "--v" --version
  check_line "sh" sh sh-file
  check_line "st" stop start
  check_line "p" pm podman ps proxy-restart
  check_line "x"
}

@test "completion: init options" {
  gen_completion
  check_line "init " --name --dir --code-dir --repo --sandbox-url \
    --no-relative-worktrees --interactive --help
}

@test "completion: init --name x hides --name and --dir" {
  gen_completion
  check_line "init --name x " --code-dir --repo --sandbox-url --no-relative-worktrees \
    --interactive --help
}

@test "completion: init --code-dir d hides --code-dir and --dir" {
  gen_completion
  check_line "init --code-dir d " --name --repo --sandbox-url \
    --no-relative-worktrees --interactive --help
  check_line "init --dir d " --repo --sandbox-url --no-relative-worktrees \
    --interactive --help
}

@test "completion: init --dir d hides --dir and --name" {
  gen_completion
  check_line "init --dir d --repo r " --sandbox-url --no-relative-worktrees \
    --interactive --help
}

@test "completion: init hides used flags" {
  gen_completion
  check_line "init --interactive --no-relative-worktrees " --name --dir \
    --code-dir --repo --sandbox-url --help
}

@test "completion: init offers nothing after --name, --repo, --sandbox-url" {
  gen_completion
  check_line "init --name "
  check_line "init --repo "
  check_line "init --name x --sandbox-url "
}

@test "completion: init --code-dir completes directories" {
  gen_completion
  mkdir -p "$TMP/cwd/alpha" "$TMP/cwd/beta"
  touch "$TMP/cwd/file"
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh init --code-dir ""
  [ "$output" = $'alpha\nbeta' ]
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh init --name x --code-dir a
  [ "$output" = alpha ]
  run zsh_complete sbxctr.sh init --code-dir ""
  [ "$output" = kind=dirs ]
}

@test "completion: init --dir completes directories" {
  gen_completion
  mkdir -p "$TMP/cwd/alpha" "$TMP/cwd/beta"
  touch "$TMP/cwd/file"
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh init --dir ""
  [ "$output" = $'alpha\nbeta' ]
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh init --name x --dir a
  [ "$output" = alpha ]
  run zsh_complete sbxctr.sh init --dir ""
  [ "$output" = kind=dirs ]
}

@test "completion: pm and podman commands and up --build" {
  gen_completion
  local g
  for g in pm podman; do
    check_line "$g " build up ps stop start down proxy-restart test
    check_line "$g up " --build
    check_line "$g up --build "
    check_line "$g ps "
    check_line "$g p" ps proxy-restart
  done
}

@test "completion: top-level up offers --build, other commands nothing" {
  gen_completion
  check_line "up " --build
  check_line "up --build "
  check_line "build "
  check_line "ps "
  check_line "test "
}

@test "completion: cf and config are the same" {
  gen_completion
  check_line "config " check show local mounts
  check_line "config local " --force --diff
  check_line "config mounts --force " --diff
}

@test "completion: uc and user-config commands and gen --force" {
  gen_completion
  local g
  for g in uc user-config; do
    check_line "$g " gen keys
    check_line "$g gen " --force
    check_line "$g gen --force "
    check_line "$g keys "
  done
}

@test "completion: install offers --install-dir and --force once" {
  gen_completion
  check_line "install " --install-dir --force
  check_line "install --force " --install-dir
  check_line "install --install-dir d " --force
  check_line "install --force --install-dir d "
}

@test "completion: mark offers folders and --force once" {
  gen_completion
  mkdir -p "$TMP/cwd/alpha" "$TMP/cwd/beta"
  touch "$TMP/cwd/file"
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh mark ""
  [ "$output" = $'--force\nalpha\nbeta' ]
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh mark a
  [ "$output" = alpha ]
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh mark --force ""
  [ "$output" = $'alpha\nbeta' ]
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh mark --f
  [ "$output" = --force ]
  run zsh_complete sbxctr.sh mark ""
  [ "$output" = $'kind=dirs\n--force' ]
  run zsh_complete sbxctr.sh mark alpha ""
  [ "$output" = $'kind=dirs\n--force' ]
  run zsh_complete sbxctr.sh mark --force ""
  [ "$output" = kind=dirs ]
  run zsh_complete sbxctr.sh mark --f
  [ "$output" = $'kind=dirs\n--force' ]
}

@test "completion: install --install-dir completes directories" {
  gen_completion
  mkdir -p "$TMP/cwd/alpha" "$TMP/cwd/beta"
  touch "$TMP/cwd/file"
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh install --install-dir ""
  [ "$output" = $'alpha\nbeta' ]
  COMP_CWD=$TMP/cwd run bash_complete sbxctr.sh install --force --install-dir b
  [ "$output" = beta ]
  run zsh_complete sbxctr.sh install --install-dir ""
  [ "$output" = kind=dirs ]
}

@test "completion: cf commands" {
  gen_completion
  check_line "cf " check show local mounts
  check_line "cf mo" mounts
}

@test "completion: cf local and cf mounts options" {
  gen_completion
  check_line "cf local " --force --diff
  check_line "cf mounts " --force --update --diff
  check_line "cf mounts --force " --diff
  check_line "cf mounts --update " --diff
  check_line "cf mounts --diff " --force --update
  check_line "cf mounts --update --diff "
}

@test "completion: sh-file and zsh-file offer --force" {
  gen_completion
  check_line "sh-file " --force
  check_line "zsh-file " --force
}

@test "completion: dk, docker, sh, and zsh offer nothing" {
  gen_completion
  check_line "dk "
  check_line "docker "
  check_line "sh "
  check_line "zsh "
}

@test "completion: the command typed as a path completes the same" {
  gen_completion
  CMD=./sbxctr.sh check_line "cf " check show local mounts
  CMD=$SBX/sbxctr.sh check_line "pm up " --build
  CMD=sbxctr check_line "" init pm podman dk docker cf config uc user-config install mark build up ps stop start down proxy-restart test sh zsh sh-file zsh-file -h --help -v --version
}

# Types $1 and a Tab into an interactive zsh (zsh/zpty) with compinit and
# the generated code loaded; prints the sorted words zsh would add
zsh_interactive() {
  cat >"$TMP/drive.zsh" <<'EOF'
zmodload zsh/zpty
zpty z zsh -f -i
zpty -w z "PS1='> '; autoload -Uz compinit; compinit -u -D; source ${(q)1}"
zpty -w z 'compadd() { local -a h; builtin compadd -O h "$@"; print -r -- "HITS: $h." >&2; builtin compadd "$@" }'
zpty -w -n z "$2"$'\t'
zpty -r z out $'*HITS:*.\r'
zpty -d z
print -rl -- ${=${${out##*HITS: }%%.$'\r'*}}
EOF
  timeout 20 zsh -f "$TMP/drive.zsh" "$ZSH_COMP" "$1" | LC_ALL=C sort
}

@test "completion: zsh completes the command typed as a path" {
  zsh -f -c 'zmodload zsh/zpty' || skip "zsh/zpty not available"
  command -v timeout >/dev/null || skip "timeout not installed"
  gen_completion
  run zsh_interactive './sbxctr.sh cf '
  [ "$output" = $'check\nlocal\nmounts\nshow' ]
  run zsh_interactive "$SBX/sbxctr.sh pm up "
  [ "$output" = --build ]
  run zsh_interactive 'sbxctr cf mounts --force '
  [ "$output" = --diff ]
}

# Types $1 and two Tabs into an interactive bash (python3 pty) with the
# generated code loaded; prints the output after the typed line
bash_interactive() {
  timeout 20 python3 - "$BASH_COMP" "$1" <<'EOF'
import os, pty, select, sys, time
comp, line = sys.argv[1], sys.argv[2].encode()
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", "--norc", "--noprofile", "-i"])
def read(t):
    out, end = b"", time.time() + t
    while time.time() < end:
        if select.select([fd], [], [], 0.1)[0]:
            try:
                out += os.read(fd, 4096)
            except OSError:
                break
    return out.decode(errors="replace")
read(0.5)
os.write(fd, b"source '" + comp.encode() + b"'; PS1='> '\n")
read(0.5)
os.write(fd, line + b"\t\t")
print(read(1.5).replace("\r", ""))
os.write(fd, b"\x15exit\n")
EOF
}

@test "completion: bash completes the command typed as a path" {
  command -v python3 >/dev/null || skip "python3 not installed"
  gen_completion
  run bash_interactive './sbxctr.sh cf '
  [[ $output == *check*local*mounts*show* ]]
  run bash_interactive "$SBX/sbxctr.sh pm up --b"
  [[ $output == *"pm up --build"* ]]
}

# --- sh-file and zsh-file ---

@test "sh-file: writes to XDG_DATA_HOME and links sbxctr" {
  local dir=$XDG_DATA_HOME/bash-completion/completions
  run "$SCRIPT" sh-file
  [ "$status" -eq 0 ]
  [[ "$output" == *"$dir/sbxctr.sh"* ]]
  [ -f "$dir/sbxctr.sh" ]
  [ ! -L "$dir/sbxctr.sh" ]
  [ -L "$dir/sbxctr" ]
  [ "$(readlink -f "$dir/sbxctr")" = "$dir/sbxctr.sh" ]
  [ "$(ls -A "$dir" | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh' ]
  bash -n "$dir/sbxctr.sh"
  run bash --norc --noprofile -c 'source "$1"; complete -p sbxctr.sh' \
    _ "$dir/sbxctr.sh"
  [ "$output" = "complete -F _sbxctr sbxctr.sh" ]
}

@test "sh-file: uses the first folder of BASH_COMPLETION_USER_DIR" {
  export BASH_COMPLETION_USER_DIR=$TMP/bc1:$TMP/bc2
  run "$SCRIPT" sh-file
  [ "$status" -eq 0 ]
  [ -f "$TMP/bc1/completions/sbxctr.sh" ]
  [ ! -e "$TMP/bc2" ]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ]
}

@test "sh-file: without XDG_DATA_HOME uses ~/.local/share" {
  unset XDG_DATA_HOME
  run "$SCRIPT" sh-file
  [ "$status" -eq 0 ]
  [ -f "$HOME/.local/share/bash-completion/completions/sbxctr.sh" ]
}

@test "sh-file: an existing file without --force exits 1" {
  local f=$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh
  mkdir -p "${f%/*}"
  echo old >"$f"
  run "$SCRIPT" sh-file
  [ "$status" -eq 1 ]
  [[ "$output" == *--force* ]]
  [ "$(cat "$f")" = old ]
  run "$SCRIPT" sh-file --force
  [ "$status" -eq 0 ]
  bash -n "$f"
  grep -q 'complete -F _sbxctr' "$f"
  [ "$(ls -A "${f%/*}" | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh' ]
}

@test "sh-file: links each extra name" {
  export SBXCTR_COMPLETE_NAMES="sx sbx"
  local dir=$XDG_DATA_HOME/bash-completion/completions
  run "$SCRIPT" sh-file
  [ "$status" -eq 0 ]
  [ "$(ls -A "$dir" | LC_ALL=C sort)" = $'sbx\nsbxctr\nsbxctr.sh\nsx' ]
  [ "$(readlink -f "$dir/sx")" = "$dir/sbxctr.sh" ]
  [ "$(readlink -f "$dir/sbx")" = "$dir/sbxctr.sh" ]
}

@test "sh-file: a regular file at a link path exits 1 without --force" {
  local dir=$XDG_DATA_HOME/bash-completion/completions
  mkdir -p "$dir"
  echo mine >"$dir/sbxctr"
  run "$SCRIPT" sh-file
  [ "$status" -eq 1 ]
  [[ "$output" == *"$dir/sbxctr exists and is not a symlink"*--force* ]]
  [ ! -L "$dir/sbxctr" ]
  [ "$(cat "$dir/sbxctr")" = mine ]
  [ ! -e "$dir/sbxctr.sh" ]
  run "$SCRIPT" sh-file --force
  [ "$status" -eq 0 ]
  [ -L "$dir/sbxctr" ]
  [ "$(readlink -f "$dir/sbxctr")" = "$dir/sbxctr.sh" ]
}

@test "sh-file: an unknown option exits 2 and writes nothing" {
  run "$SCRIPT" sh-file --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *sh-file* ]]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ]
}

@test "zsh-file: writes _sbxctr with #compdef and prints the fpath hint" {
  local dir=$XDG_DATA_HOME/zsh/site-functions
  run "$SCRIPT" zsh-file
  [ "$status" -eq 0 ]
  [[ "$output" == *"fpath=("*"$dir"* ]]
  [ "$(head -n 1 "$dir/_sbxctr")" = "#compdef sbxctr.sh sbxctr" ]
  [ "$(ls -A "$dir")" = _sbxctr ]
  zsh -n "$dir/_sbxctr"
}

@test "zsh-file: compinit finds it through fpath" {
  local dir=$XDG_DATA_HOME/zsh/site-functions
  run "$SCRIPT" zsh-file
  [ "$status" -eq 0 ]
  run zsh -f -c 'fpath=("$1" $fpath); autoload -Uz compinit && compinit -u -D
    print -r -- "$_comps[sbxctr.sh] $_comps[sbxctr]"' _ "$dir"
  [ "$status" -eq 0 ]
  [ "$output" = "_sbxctr _sbxctr" ]
}

@test "zsh-file: the file completes when run as the autoloaded function" {
  local f=$XDG_DATA_HOME/zsh/site-functions/_sbxctr
  run "$SCRIPT" zsh-file
  [ "$status" -eq 0 ]
  run zsh -f -c '
    compadd() {
      while (( $# )); do
        case $1 in
          -a) shift; print -rl -- ${(P)1} ;;
          --) shift; print -rl -- "$@"; break ;;
          -*) ;;
          *) print -r -- "$1" ;;
        esac
        shift
      done
    }
    words=(sbxctr.sh cf "")
    CURRENT=3
    path=()
    source "$1"' _ "$f"
  [ "$status" -eq 0 ]
  [ "$(LC_ALL=C sort <<<"$output")" = $'check\nlocal\nmounts\nshow' ]
}

@test "zsh-file: an existing file without --force exits 1" {
  local f=$XDG_DATA_HOME/zsh/site-functions/_sbxctr
  mkdir -p "${f%/*}"
  echo old >"$f"
  run "$SCRIPT" zsh-file
  [ "$status" -eq 1 ]
  [[ "$output" == *--force* ]]
  [ "$(cat "$f")" = old ]
  run "$SCRIPT" zsh-file --force
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$f")" = "#compdef sbxctr.sh sbxctr" ]
  [ "$(ls -A "${f%/*}")" = _sbxctr ]
}

# --- extra names ---

@test "names: SBXCTR_COMPLETE_NAMES binds a valid extra name" {
  export SBXCTR_COMPLETE_NAMES="sx"
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p sx' _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  [ "$output" = "complete -F _sbxctr sx" ]
  CMD=sx check_line "cf " check show local mounts
  run zsh -f -c 'compdef() { print -r -- "compdef $*" }; source "$1"' \
    _ "$ZSH_COMP"
  [ "$output" = "compdef _sbxctr sbxctr.sh sbxctr sx" ]
}

@test "names: an invalid extra name warns and is skipped" {
  export SBXCTR_COMPLETE_NAMES='bad/name ok.1 $(x)'
  run --separate-stderr "$SCRIPT" sh
  [ "$status" -eq 0 ]
  [[ "$stderr" == *warning*"bad/name"* ]]
  [[ "$stderr" == *warning*'$(x)'* ]]
  [[ "$output" != *"bad/name"* && "$output" != *'$(x)'* ]]
  printf '%s\n' "$output" >"$BASH_COMP"
  run bash --norc --noprofile -c 'source "$1"; complete -p ok.1' _ "$BASH_COMP"
  [ "$output" = "complete -F _sbxctr ok.1" ]
}

@test "names: glob characters are not expanded; ., .., and -p are skipped" {
  mkdir "$TMP/cwd"
  touch "$TMP/cwd/afile" "$TMP/cwd/bfile"
  cd "$TMP/cwd"
  export SBXCTR_COMPLETE_NAMES='* . .. -p ok'
  run --separate-stderr "$SCRIPT" sh
  [ "$status" -eq 0 ]
  local n
  for n in '*' . .. -p; do
    [[ "$stderr" == *"warning: skipping completion name '$n'"* ]]
  done
  [[ "$stderr" != *afile* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr ok" ]
}

@test "names: duplicates are removed" {
  export SBXCTR_COMPLETE_NAMES="sx sbxctr sx sbxctr.sh"
  run "$SCRIPT" zsh-file
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$XDG_DATA_HOME/zsh/site-functions/_sbxctr")" = \
    "#compdef sbxctr.sh sbxctr sx" ]
}

@test "names: the config file sets extra names; the environment wins" {
  write_conf '[general]' 'complete_names = "fromconf"'
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p fromconf' \
    _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  [ "$output" = "complete -F _sbxctr fromconf" ]
  export SBXCTR_COMPLETE_NAMES=fromenv
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p fromenv fromconf' \
    _ "$BASH_COMP"
  [ "$status" -ne 0 ]
  output_has_line "complete -F _sbxctr fromenv"
  [[ "$output" != *"complete -F _sbxctr fromconf"* ]]
}

# Writes the project file (the fixture marker) from the lines given
write_project_conf() {
  printf '%s\n' "$@" >"$DEMO/sbxctr.conf"
}

@test "names: complete_names in [project] warns and is ignored" {
  write_project_conf '[project]' 'complete_names = "projname"'
  cd "$DEMO/demo"
  run --separate-stderr "$SCRIPT" sh
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.conf:2:"* ]]
  [[ "$stderr" == *warning* ]]
  [[ "$output" != *projname* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr" ]
}

@test "names: complete_names in the project [general] overrides the user file" {
  write_conf '[general]' 'complete_names = "userone"'
  write_project_conf '[general]' 'complete_names = "projone"'
  cd "$DEMO/demo"
  run "$SCRIPT" sh
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 <<<"$output")" = \
    "complete -F _sbxctr sbxctr.sh sbxctr projone" ]
  [[ "$output" != *userone* ]]
}

# --- sourcing guard ---

@test "guard: sourcing in bash prints the eval hint and returns 2" {
  run bash --norc --noprofile -c '. "$1" -v; echo "returned $?"' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *'eval "$(sbxctr.sh sh)"'* ]]
  output_has_line "returned 2"
  [[ "$output" != *"5-toml"* ]]
}

@test "guard: sourcing in zsh prints the eval hint and returns 2" {
  run zsh -f -c '. "$1" -v; print -r -- "returned $?"' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *'eval "$(sbxctr.sh zsh)"'* ]]
  output_has_line "returned 2"
  [[ "$output" != *"5-toml"* ]]
}
