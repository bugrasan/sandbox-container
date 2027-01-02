#!/usr/bin/env bats
# Tests of sbxctr.sh v8 `completion` (spec-cli CO-02, CO-05, CO-06,
# CO-08 to CO-12, with OP-12 and IM-06 for --aliases, and V7-15), the
# completed words of the command set, and the sourcing guard (PR-01,
# PR-05); bash 5.2 and zsh 5.9, no bash-completion package needed
#
# Interface of the generated code that these tests rely on (as in pm.sh):
#
# bash (`sbxctr.sh completion bash`):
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
# zsh (`sbxctr.sh completion zsh`, and the file of `completion zsh --write`):
#   _sbxctr             completion function; adds words with
#                       `compadd -a reply`, directories with `_path_files -/`
#   _sbxctr_candidates  reads words and CURRENT (words[1] is the command
#                       name, words[CURRENT] the word being completed); sets
#                       REPLY to the kind (words, dirs, or none) and the
#                       array reply to the unfiltered words
#   the eval output ends with `compdef _sbxctr <names>` when compdef exists,
#   else prints a compinit hint to stderr; the written file starts with
#   `#compdef <names>` and ends with `_sbxctr "$@"`
#
# Neither may run an external command: the helpers below clear PATH (bash)
# or path (zsh) before completing. Typed as a path, ./sbxctr.sh and
# /x/sbxctr.sh find the compspec of sbxctr.sh: bash looks up the full path,
# then the part after the last slash; zsh's _normal uses ${words[1]:t}
# shellcheck disable=SC2030,SC2031,SC2016,SC2154,SC2012

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  # Pins the copy to a plain version, so the tests do not depend on the
  # repository version
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=5/' "$SCRIPT"
  BASH_COMP=$TMP/comp.bash
  ZSH_COMP=$TMP/comp.zsh
  # CO-07 word 1 with V7-15 (dk and docker stay offered)
  WORD1="init update shadow diff exec keep completion config cf pm podman install doctor help build up ps stop start down proxy-restart broker-restart broker-check test dk docker -h --help -v --version"
  PM_WORDS="build up ps stop start down proxy-restart broker-restart broker-check test"
  # V7-15: the config verbs have no policy
  CONFIG_WORDS="show path gen keys validate mounts"
}

teardown() {
  teardown_fixture
}

# Writes the bash and zsh completion code of the fixture script
gen_completion() {
  "$SCRIPT" completion bash >"$BASH_COMP"
  "$SCRIPT" completion zsh >"$ZSH_COMP"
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

# Writes the project file (the fixture marker) from the lines given
write_project_conf() {
  printf '%s\n' "$@" >"$PROJFILE"
}

# Prints the help text of `completion` (H-08, H-09, H-10) for PROG sbxctr.sh
completion_help() {
  printf '%s\n' \
    'Usage: sbxctr.sh completion bash|zsh [--aliases <list>] [--write [--force]]' '' \
    'Print the shell completion script, or install it with --write.' '' \
    'Options:'
  printf '  %-26s%s\n' \
    '--aliases <list>' 'extra command names, comma-separated (key aliases)' \
    '--write' 'install into the user completion folder' \
    '--force' 'allow tagged builds and replace existing targets' \
    '--console <form>' 'output form: auto, tty, or plain' \
    '-h, --help' 'show this help'
  printf '\n%s\n' 'Exit codes: 0 ok, 1 error, 2 usage'
}

# Makes the script a tagged build, which install and completion --write refuse
# without --force
tag_version() {
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=8-my_tag/' "$SCRIPT"
}

# Prints the bash completion folder of the fixture (XDG_DATA_HOME set)
bash_dir() {
  echo "$XDG_DATA_HOME/bash-completion/completions"
}

# Prints the list of names of $SCRIPT completion bash with the given aliases
# options, from the last line of the code
bash_names() {
  "$SCRIPT" completion bash "$@" 2>/dev/null | tail -n 1
}

# --- generated code (CO-02, CO-09) ---

@test "CO-02 completion bash output passes bash -n and sources silently" {
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "$output" == *'eval "$(sbxctr.sh completion bash)"'* ]]
  gen_completion
  bash -n "$BASH_COMP"
  run bash --norc --noprofile -c 'source "$1"' _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "CO-02 completion bash code works in a shell with set -u" {
  gen_completion
  run bash --norc --noprofile -c 'set -u; source "$1"; COMP_WORDS=(sbxctr.sh update ""); COMP_CWORD=2; COMP_LINE="sbxctr.sh update "; COMP_POINT=${#COMP_LINE}; _sbxctr; printf "%s\n" "${COMPREPLY[@]}"' _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  output_has_line --dry-run
}

@test "CO-09 completion bash binds _sbxctr to sbxctr.sh and sbxctr" {
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p sbxctr.sh sbxctr' \
    _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  output_has_line "complete -F _sbxctr sbxctr.sh"
  output_has_line "complete -F _sbxctr sbxctr"
}

@test "CO-09 completion zsh output passes zsh -n and registers with compdef" {
  run --separate-stderr "$SCRIPT" completion zsh
  [ "$status" -eq 0 ]
  [[ "$output" == *'eval "$(sbxctr.sh completion zsh)"'* ]]
  gen_completion
  zsh -n "$ZSH_COMP"
  run zsh -f -c 'compdef() { print -r -- "compdef $*" }; source "$1"' \
    _ "$ZSH_COMP"
  [ "$status" -eq 0 ]
  [ "$output" = "compdef _sbxctr sbxctr.sh sbxctr" ]
}

@test "CO-02 completion zsh output without compinit prints the hint" {
  gen_completion
  run --separate-stderr zsh -f -c 'source "$1"' _ "$ZSH_COMP"
  [[ "$stderr" == *compinit* ]]
  [ -z "$output" ]
}

@test "CO-09 completion zsh output works after a real compinit" {
  gen_completion
  run zsh -f -c 'autoload -Uz compinit && compinit -u -D
    source "$1"
    print -r -- "$_comps[sbxctr.sh] $_comps[sbxctr]"' _ "$ZSH_COMP"
  [ "$status" -eq 0 ]
  [ "$output" = "_sbxctr _sbxctr" ]
}

@test "CO-02 completion needs no project and writes nothing" {
  cd "$TMP"
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$output" == *"complete -F _sbxctr"* ]]
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "CO-02 generated code names no removed command and no --rebuild" {
  local w
  gen_completion
  for w in "$BASH_COMP" "$ZSH_COMP"; do
    run grep -nE 'sh-file|zsh-file|user-config|[ (]uc[ )]|[ (]mark[ )]|rebuild|sbxctr\.sh (sh|zsh)\b' "$w"
    [ "$status" -eq 1 ] || { echo "$output" >&2; return 1; }
  done
}

@test "OP-09 removed names sh, zsh, sh-file, zsh-file, uc, mark are unknown" {
  local w
  for w in sh zsh sh-file zsh-file uc user-config mark; do
    run --separate-stderr "$SCRIPT" "$w"
    assert_usage_error "unknown command '$w'" ""
  done
}

# --- completion syntax and errors (CO-05, CO-06, ER-01) ---

@test "CO-06 no shell word is a usage error" {
  run --separate-stderr "$SCRIPT" completion
  assert_usage_error 'completion: shell required' completion '' 'use bash or zsh'
  run --separate-stderr "$SCRIPT" completion --write
  assert_usage_error 'completion: shell required' completion '' 'use bash or zsh'
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "CO-06 an unknown shell is a usage error" {
  run --separate-stderr "$SCRIPT" completion fish
  assert_usage_error "completion: unknown shell 'fish'" completion '' 'use bash or zsh'
  run --separate-stderr "$SCRIPT" completion sh
  assert_usage_error "completion: unknown shell 'sh'" completion '' 'use bash or zsh'
}

@test "CO-06 a second operand is a usage error" {
  run --separate-stderr "$SCRIPT" completion bash zsh
  assert_usage_error "completion: unexpected argument 'zsh'" completion
  run --separate-stderr "$SCRIPT" completion bash --write extra
  assert_usage_error "completion: unexpected argument 'extra'" completion
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "CO-05 --force needs --write" {
  run --separate-stderr "$SCRIPT" completion bash --force
  assert_usage_error "completion: --force needs --write" completion
  run --separate-stderr "$SCRIPT" completion --force zsh
  assert_usage_error "completion: --force needs --write" completion
}

@test "OP-02 OP-04 unknown, short, and abbreviated options are rejected" {
  local o
  for o in --bogus -x -v --wri --forc; do
    run --separate-stderr "$SCRIPT" completion bash $o
    assert_usage_error "completion: unknown option '$o'" completion
  done
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "OP-08 a repeated option is a usage error" {
  run --separate-stderr "$SCRIPT" completion bash --write --write
  assert_usage_error "completion: --write given twice" completion
  run --separate-stderr "$SCRIPT" completion bash --write --force --force
  assert_usage_error "completion: --force given twice" completion
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "OP-05 options and the shell word may mix" {
  run "$SCRIPT" completion --write bash
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh" ]
}

# --- --aliases (CO-08, CO-09, OP-12, IM-06) ---

@test "OP-12 --aliases takes one comma-separated value, with = or a space" {
  local want="complete -F _sbxctr sbxctr.sh sbxctr sc sbx"
  [ "$(bash_names --aliases=sc,sbx)" = "$want" ]
  [ "$(bash_names --aliases sc,sbx)" = "$want" ]
  run "$SCRIPT" completion --aliases=sc,sbx zsh
  [ "$status" -eq 0 ]
  output_has_line "  compdef _sbxctr sbxctr.sh sbxctr sc sbx"
}

@test "OP-12 --aliases trims spaces and tabs and ignores empty items" {
  local want="complete -F _sbxctr sbxctr.sh sbxctr sc sbx"
  [ "$(bash_names "--aliases= sc ,, "$'\t'"sbx,")" = "$want" ]
  [ "$(bash_names --aliases=sc,)" = "complete -F _sbxctr sbxctr.sh sbxctr sc" ]
}

@test "OP-12 an empty --aliases is an empty list" {
  [ "$(bash_names --aliases=)" = "complete -F _sbxctr sbxctr.sh sbxctr" ]
  [ "$(bash_names --aliases ,)" = "complete -F _sbxctr sbxctr.sh sbxctr" ]
}

@test "OP-12 --aliases without a value is a usage error" {
  run --separate-stderr "$SCRIPT" completion bash --aliases
  assert_usage_error "completion: --aliases needs a value" completion
}

@test "OP-12 --aliases twice is a usage error, also as two lists" {
  run --separate-stderr "$SCRIPT" completion bash --aliases a --aliases b
  assert_usage_error "completion: --aliases given twice" completion
  run --separate-stderr "$SCRIPT" completion bash --aliases=a --aliases=
  assert_usage_error "completion: --aliases given twice" completion
}

@test "OP-12 an item listed twice in --aliases is a usage error" {
  run --separate-stderr "$SCRIPT" completion bash --aliases sc,sbx,sc
  assert_usage_error "completion: --aliases lists 'sc' twice" completion
}

@test "IM-06 a bad item in --aliases is a usage error and writes nothing" {
  local item bad='use letters, digits, '"'.', '_', '+', and '-'"'; no leading '"'.' or '-'"
  for item in bad/name 'a b' .hidden -x 'a$b' '*'; do
    run --separate-stderr "$SCRIPT" completion bash --write --aliases "ok,$item"
    assert_usage_error "completion: invalid alias '$item'" completion '' "$bad"
  done
  run --separate-stderr "$SCRIPT" completion bash --aliases sbxctr
  assert_usage_error "completion: alias 'sbxctr' is reserved" completion
  run --separate-stderr "$SCRIPT" completion zsh --aliases sx,sbxctr.sh
  assert_usage_error "completion: alias 'sbxctr.sh' is reserved" completion
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "IM-06 valid alias characters: letters, digits, '.', '_', '+', '-'" {
  [ "$(bash_names --aliases=A1,_x,+y,a.b,c_d,e+f,g-h)" = \
    "complete -F _sbxctr sbxctr.sh sbxctr A1 _x +y a.b c_d e+f g-h" ]
}

@test "CO-09 aliases are registered in list order, not sorted" {
  [ "$(bash_names --aliases=zz,aa,mm)" = \
    "complete -F _sbxctr sbxctr.sh sbxctr zz aa mm" ]
}

@test "CO-08 --aliases changes only the registered names of the printed code" {
  local s
  for s in bash zsh; do
    "$SCRIPT" completion $s >"$TMP/plain"
    "$SCRIPT" completion $s --aliases=sc,sbx >"$TMP/aliased"
    ! cmp -s "$TMP/plain" "$TMP/aliased"
    sed 's/ sc sbx$//' "$TMP/aliased" | diff -u "$TMP/plain" -
  done
}

@test "CO-08 --aliases binds each alias in bash and zsh" {
  "$SCRIPT" completion bash --aliases=sx,sbx >"$BASH_COMP"
  "$SCRIPT" completion zsh --aliases=sx,sbx >"$ZSH_COMP"
  run bash --norc --noprofile -c 'source "$1"; complete -p sx sbx' _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  output_has_line "complete -F _sbxctr sx"
  output_has_line "complete -F _sbxctr sbx"
  # shellcheck disable=SC2086
  CMD=sbx check_line "cf " $CONFIG_WORDS --help
  run zsh -f -c 'compdef() { print -r -- "compdef $*" }; source "$1"' \
    _ "$ZSH_COMP"
  [ "$output" = "compdef _sbxctr sbxctr.sh sbxctr sx sbx" ]
}

@test "CO-09 --aliases beats the env and the key; the key is not read" {
  export SBXCTR_ALIASES=fromenv
  write_conf '[user]' 'aliases = "fromconf,bad/name"'
  run --separate-stderr "$SCRIPT" completion bash --aliases=opt
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr opt" ]
  run --separate-stderr "$SCRIPT" completion bash --aliases=
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr" ]
}

# --- help (OP-06, H-01, H-08 to H-10, H-13, H-14 for completion) ---

@test "H-08 completion help is verbatim on stdout" {
  local want
  want=$(completion_help)
  run --separate-stderr "$SCRIPT" completion -h
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$output" = "$want" ]
  run "$SCRIPT" completion --help
  [ "$output" = "$want" ]
  run "$SCRIPT" help completion
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
}

@test "OP-06 -h wins over other options and errors and touches no file" {
  local want f=$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh
  want=$(completion_help)
  mkdir -p "${f%/*}"
  echo old >"$f"
  run --separate-stderr "$SCRIPT" completion bash --write --force -h
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  run --separate-stderr "$SCRIPT" completion --bogus fish extra -h
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
  [ -z "$stderr" ]
  [ "$(cat "$f")" = old ]
  run "$SCRIPT" completion --force --help
  [ "$status" -eq 0 ]
  [ "$output" = "$want" ]
}

@test "H-03 completion help lines stay within 80 columns" {
  run "$SCRIPT" completion -h
  ! grep -qE '^.{81,}$' <<<"$output"
}

# --- candidates (bash and zsh return the same words) (CO-07) ---

@test "CO-07 word 1" {
  gen_completion
  # shellcheck disable=SC2086
  check_line "" $WORD1
}

@test "CO-07 V7-15 word 1 with a prefix" {
  gen_completion
  check_line "--v" --version
  check_line "-" -h --help -v --version
  check_line "st" stop start
  check_line "p" pm podman ps proxy-restart
  check_line "c" completion config cf
  check_line "u" update up
  check_line "d" diff doctor down dk docker
  check_line "e" exec
  check_line "i" init install
  check_line "h" help
  check_line "x"
  check_line "sh" shadow
  check_line "zsh"
  check_line "uc"
  check_line "mark"
}

@test "CO-07 every offered first word is a command that accepts -h" {
  local w
  for w in $WORD1; do
    [[ $w == -* ]] && continue
    run "$SCRIPT" "$w" -h
    [ "$status" -eq 0 ] || { echo "$w -h: status $status: $output" >&2; return 1; }
  done
}

@test "CO-07 every offered config and pm word is a command that accepts -h" {
  local w
  for w in $CONFIG_WORDS; do
    run "$SCRIPT" config "$w" -h
    [ "$status" -eq 0 ] || { echo "config $w -h: $status: $output" >&2; return 1; }
  done
  for w in $PM_WORDS; do
    run "$SCRIPT" pm "$w" -h
    [ "$status" -eq 0 ] || { echo "pm $w -h: $status: $output" >&2; return 1; }
  done
}

@test "CO-07 V7-15 init options" {
  gen_completion
  check_line "init " --here --name --dir --code-dir --repo --base-repo --base-ref \
    --no-relative-worktrees --interactive --console --help
}

@test "CO-07 V7-15 init --here hides --dir and --code-dir, not --name" {
  gen_completion
  check_line "init --here " --name --repo --base-repo --base-ref --no-relative-worktrees \
    --interactive --console --help
  check_line "init --repo r --here " --name --base-repo --base-ref --no-relative-worktrees \
    --interactive --console --help
}

@test "CO-07 V7-15 init --dir and --code-dir hide the other folder options; --name hides none" {
  gen_completion
  check_line "init --name x " --here --dir --code-dir --repo --base-repo --base-ref \
    --no-relative-worktrees --interactive --console --help
  check_line "init --code-dir d " --name --repo --base-repo --base-ref \
    --no-relative-worktrees --interactive --console --help
  check_line "init --dir d " --name --repo --base-repo --base-ref --no-relative-worktrees \
    --interactive --console --help
  check_line "init --dir d --repo r " --name --base-repo --base-ref --no-relative-worktrees \
    --interactive --console --help
}

@test "CO-07 V7-15 init hides used flags" {
  gen_completion
  check_line "init --interactive --no-relative-worktrees " --here --name \
    --dir --code-dir --repo --base-repo --base-ref --console --help
  check_line "init --base-ref v8 " --here --name --dir --code-dir \
    --repo --base-repo --no-relative-worktrees --interactive --console --help
}

@test "CO-07 V7-15 init offers nothing after --name, --repo, --base-repo, --base-ref" {
  gen_completion
  check_line "init --name "
  check_line "init --repo "
  check_line "init --name x --base-repo "
  check_line "init --name x --base-ref "
  check_line "init --here --repo "
}

@test "OUT-04 CO-07 init offers --console once, then auto tty plain" {
  gen_completion
  check_line "init --console " auto tty plain
  check_line "init --console p" plain
  check_line "init --console tty " --here --name --dir --code-dir --repo --base-repo \
    --base-ref --no-relative-worktrees --interactive --help
}

@test "CO-07 init --code-dir completes directories" {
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

@test "CO-07 init --dir completes directories" {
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

@test "CO-07 OUT-04 UQ-04 update offers its options, never --rebuild; --yes and --dry-run hide each other" {
  gen_completion
  check_line "update " --base --images --dry-run --yes --console --help
  check_line "update --dry-run " --base --images --console --help
  check_line "update --yes " --base --images --console --help
  check_line "update -y " --base --images --console --help
  check_line "update --base " --images --dry-run --yes --console --help
  check_line "update --images " --base --dry-run --yes --console --help
  check_line "update --" --base --images --dry-run --yes --console --help
  check_line "update --re"
  check_line "update -" --base --images --dry-run --yes --console --help
  check_line "update --console " auto tty plain
  check_line "update --console plain " --base --images --dry-run --yes --help
}

@test "OUT-04 CO-07 doctor offers --console and --help" {
  gen_completion
  check_line "doctor " --console --help
  check_line "doctor --console " auto tty plain
  check_line "doctor --console auto " --help
}

@test "OUT-04 CO-07 the pm and config commands offer --console, then auto tty plain" {
  gen_completion
  local c
  for c in up "pm build" "podman ps" stop start "pm down" proxy-restart \
    broker-restart broker-check "pm test" "config show" "cf path" "cf keys"; do
    check_line "$c --con" --console
    check_line "$c --console " auto tty plain
  done
}

@test "OUT-04 CO-07 exec and a group alone do not offer --console" {
  gen_completion
  check_line "exec " --service --help
  check_line "exec --console " --service --help
  check_line "pm --console "
}

@test "CO-07 exec offers --service and --help; --service takes agent|proxy|broker" {
  gen_completion
  check_line "exec " --service --help
  check_line "exec --s" --service
  check_line "exec --service " agent proxy broker
  check_line "exec --service b" broker
  check_line "exec --service a" agent
  check_line "exec --service p" proxy
}

@test "KP-01 CO-07 keep offers its options; --service takes agent|proxy|broker" {
  gen_completion
  check_line "k" keep
  check_line "keep " --service --force --console --help
  check_line "keep --service " agent proxy broker
  check_line "keep --service b" broker
  check_line "keep --console " auto tty plain
  check_line "keep --service proxy --force " --console --help
  check_line "pm k"
}

@test "CO-12 completion offers bash zsh, then --aliases, --write, and --help" {
  gen_completion
  check_line "completion " bash zsh
  check_line "completion b" bash
  check_line "completion z" zsh
  check_line "completion bash " --aliases --write --help
  check_line "completion zsh " --aliases --write --help
  check_line "completion bash -" --aliases --write --help
  check_line "completion bash --a" --aliases
}

@test "CO-12 completion offers --force only after --write" {
  gen_completion
  # OUT-04: the install form (--write) takes --console
  check_line "completion bash --write " --aliases --force --console --help
  check_line "completion zsh --write --f" --force
  check_line "completion --write zsh " --aliases --force --console --help
  check_line "completion bash --write --console " auto tty plain
  check_line "completion bash --force " --aliases --write --help
  check_line "completion bash --f"
}

@test "CO-12 completion offers nothing after --aliases, then the rest once" {
  gen_completion
  check_line "completion bash --aliases "
  check_line "completion --aliases s"
  check_line "completion bash --aliases sc " --write --help
  check_line "completion bash --aliases sc --write " --force --console --help
  check_line "completion bash --write --aliases sc " --force --console --help
}

@test "CO-07 V7-15 pm and podman commands and up --build" {
  gen_completion
  local g
  for g in pm podman; do
    # shellcheck disable=SC2086
    check_line "$g " $PM_WORDS --help
    check_line "$g up " --build --unsafe --max-runtime --revoke-grace --console --help
    check_line "$g up --build " --unsafe --max-runtime --revoke-grace --console --help
    check_line "$g ps " --console --help
    check_line "$g p" ps proxy-restart
    check_line "$g broker-c" broker-check
    check_line "$g broker-check " --console --help
  done
}

@test "CO-07 the run options of up, start, and broker-restart (CMD-32)" {
  gen_completion
  local g c
  # pm and podman share one completion branch; the test above covers podman
  for g in "" "pm "; do
    check_line "${g}up " --build --unsafe --max-runtime --revoke-grace --console --help
    check_line "${g}up --max-runtime 2h " --build --unsafe --revoke-grace --console --help
    check_line "${g}up --build --revoke-grace 600 " --unsafe --max-runtime --console --help
    check_line "${g}up --max-runtime=2h --revoke-grace=600 --unsafe " --build --console --help
    for c in start broker-restart; do
      check_line "${g}$c " --max-runtime --revoke-grace --console --help
      check_line "${g}$c --max-runtime 2h " --revoke-grace --console --help
      check_line "${g}$c --revoke-grace=600 " --max-runtime --console --help
      check_line "${g}$c --max" --max-runtime
      check_line "${g}$c --rev" --revoke-grace
    done
  done
}

@test "CO-07 down offers --now once, on pm, podman, and top level" {
  gen_completion
  local g
  for g in "" "pm " "podman "; do
    check_line "${g}down " --now --console --help
    check_line "${g}down --now " --console --help
    check_line "${g}down --n" --now
  done
}

@test "CO-07 the run options complete no values and stay off other commands" {
  gen_completion
  local c
  check_line "up --max-runtime "
  check_line "start --revoke-grace "
  check_line "broker-restart --max-runtime "
  check_line "pm up --revoke-grace "
  for c in ps stop proxy-restart broker-check test; do
    check_line "$c " --console --help
    check_line "pm $c " --console --help
  done
  check_line "build --pull " --console --help
  check_line "pm build --pull " --console --help
}

@test "V7-21 build and pm build offer --pull and --help" {
  gen_completion
  local g
  for g in "" "pm " "podman "; do
    check_line "${g}build " --pull --console --help
    check_line "${g}build --pull " --console --help
  done
}

@test "CO-07 V7-15 top-level up offers --build and --unsafe, other commands --help" {
  gen_completion
  check_line "up " --build --unsafe --max-runtime --revoke-grace --console --help
  check_line "up --build " --unsafe --max-runtime --revoke-grace --console --help
  check_line "up --unsafe " --build --max-runtime --revoke-grace --console --help
  check_line "start " --max-runtime --revoke-grace --console --help
  check_line "broker-restart " --max-runtime --revoke-grace --console --help
  check_line "broker-check " --console --help
  check_line "ps " --console --help
  check_line "test " --console --help
}

@test "CO-07 V7-15 cf and config offer the same verbs" {
  gen_completion
  local g
  for g in config cf; do
    # shellcheck disable=SC2086
    check_line "$g " $CONFIG_WORDS --help
    check_line "$g keys " --console --help
  done
  check_line "config m" mounts
  check_line "cf p" path
  check_line "cf s" show
  check_line "cf -" --help
}

@test "CO-07 config show, path, validate: --user and --project hide each other" {
  gen_completion
  local v
  for v in show path; do
    check_line "config $v " --user --project --console --help
    check_line "config $v --user " --console --help
    check_line "cf $v --project " --console --help
  done
  check_line "config validate " --user --project --console --help
  check_line "config validate --user " --console --help
  check_line "cf validate --project " --console --help
  check_line "config validate --console " auto tty plain
}

@test "CO-07 config gen: scope flags and mode flags" {
  gen_completion
  check_line "config gen " --user --project --dry-run --diff --force --console --help
  check_line "config gen --user " --dry-run --diff --force --console --help
  check_line "config gen --project " --dry-run --diff --force --console --help
  check_line "config gen --dry-run " --user --project --console --help
  check_line "config gen --diff " --user --project --console --help
  check_line "config gen --force " --user --project --console --help
  check_line "config gen --user --force " --console --help
  check_line "cf gen --project --diff " --console --help
  check_line "config gen --console " auto tty plain
}

@test "V7-15 config policy offers nothing" {
  gen_completion
  check_line "config policy "
  check_line "cf policy --"
}

@test "CO-07 config mounts: update/force and add-all/remove-all hide their opposites" {
  gen_completion
  check_line "config mounts " --update --force --add-all --remove-all --diff --console --help
  check_line "config mounts --update " --add-all --remove-all --diff --console --help
  check_line "config mounts --force " --add-all --remove-all --diff --console --help
  check_line "config mounts --add-all " --update --force --diff --console --help
  check_line "config mounts --remove-all " --update --force --diff --console --help
  check_line "config mounts --diff " --update --force --add-all --remove-all --console --help
  check_line "cf mounts --update --diff " --add-all --remove-all --console --help
  check_line "config mounts --console " auto tty plain
}

@test "CO-12 install offers its options once; --completion and --no-completion hide each other" {
  gen_completion
  check_line "install " --install-dir --aliases --completion --no-completion \
    --force --console --help
  check_line "install --force " --install-dir --aliases --completion \
    --no-completion --console --help
  check_line "install --install-dir d " --aliases --completion \
    --no-completion --force --console --help
  check_line "install --force --install-dir d --aliases sc " --completion \
    --no-completion --console --help
  check_line "install --completion bash " --install-dir --aliases --force --console --help
  check_line "install --no-completion " --install-dir --aliases --force --console --help
  check_line "install --console " auto tty plain
  check_line "install --comp" --completion
  check_line "install --no" --no-completion
}

@test "CO-12 install offers bash zsh after --completion and nothing after --aliases" {
  gen_completion
  check_line "install --completion " bash zsh
  check_line "install --completion z" zsh
  check_line "install --aliases "
  check_line "install --aliases s"
}

@test "CO-07 install --install-dir completes directories" {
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

@test "CO-07 V7-08 help offers group and command topics" {
  gen_completion
  check_line "help " init update shadow diff exec keep completion install \
    doctor help dk docker config cf pm podman $PM_WORDS
  check_line "help c" completion config cf
  check_line "help config " $CONFIG_WORDS
  check_line "help cf " $CONFIG_WORDS
  check_line "help pm " $PM_WORDS
  check_line "help podman " $PM_WORDS
  check_line "help init "
  check_line "help shadow "
}

@test "CO-07 every offered help topic is a valid topic" {
  local w
  for w in init update shadow diff exec keep completion install help dk \
    docker config cf pm podman $PM_WORDS; do
    run "$SCRIPT" help "$w"
    [ "$status" -eq 0 ] || { echo "help $w: $status: $output" >&2; return 1; }
  done
  for w in $CONFIG_WORDS; do
    run "$SCRIPT" help config "$w"
    [ "$status" -eq 0 ] || { echo "help config $w: $status" >&2; return 1; }
  done
}

@test "CO-07 the command typed as a path completes the same" {
  gen_completion
  # shellcheck disable=SC2086
  CMD=./sbxctr.sh check_line "cf " $CONFIG_WORDS --help
  CMD=$SCRIPT check_line "pm up " --build --unsafe --max-runtime --revoke-grace --console --help
  # shellcheck disable=SC2086
  CMD=sbxctr check_line "" $WORD1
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

@test "CO-07 zsh completes the command typed as a path" {
  zsh -f -c 'zmodload zsh/zpty' || skip "zsh/zpty not available"
  command -v timeout >/dev/null || skip "timeout not installed"
  gen_completion
  run zsh_interactive './sbxctr.sh cf '
  [ "$output" = "$(printf '%s\n' $CONFIG_WORDS --help | LC_ALL=C sort)" ]
  run zsh_interactive "$SBX/sbxctr.sh pm up "
  [ "$output" = $'--build\n--console\n--help\n--max-runtime\n--revoke-grace\n--unsafe' ]
  run zsh_interactive 'sbxctr cf mounts --force '
  [ "$output" = $'--console\n--diff\n--help' ]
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

@test "CO-07 bash completes the command typed as a path" {
  command -v python3 >/dev/null || skip "python3 not installed"
  gen_completion
  run bash_interactive './sbxctr.sh cf '
  local w
  for w in $CONFIG_WORDS --help; do [[ $output == *"$w"* ]]; done
  run bash_interactive "$SBX/sbxctr.sh pm up --b"
  [[ $output == *"pm up --build"* ]]
}

# --- completion bash --write (CO-10, CO-11) ---

@test "OUT-01 OUT-10 completion bash --write --console tty: done glyphs and aligned columns" {
  local dir=$XDG_DATA_HOME/bash-completion/completions
  run --separate-stderr "$SCRIPT" completion bash --write --console tty
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  grep -Eq "^ ✔ $(cell_ere "$dir/sbxctr.sh") +Written *\$" <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
  grep -Eq "^ ✔ $(cell_ere "$dir/sbxctr") +Linked *\$" <<<"$(tty_lines)"
  assert_tty_columns
}

@test "OUT-04 completion --write: an invalid --console is a usage error and writes nothing" {
  run --separate-stderr "$SCRIPT" completion bash --write --console x
  assert_usage_error "completion: --console 'x' is invalid" completion '' 'use auto, tty, or plain'
  [ ! -e "$XDG_DATA_HOME/bash-completion" ]
}

@test "OUT-07 completion --write status lines carry no program prefix" {
  run --separate-stderr "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  no_prog_prefix
}

@test "CO-10 bash --write: writes to XDG_DATA_HOME and links sbxctr" {
  local dir=$XDG_DATA_HOME/bash-completion/completions
  run "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  output_has_line "$dir/sbxctr.sh Written"
  output_has_line "$dir/sbxctr Linked"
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

@test "V7-18 bash --write: the repository version 9-dev writes only with --force" {
  local dir=$XDG_DATA_HOME/bash-completion/completions
  repo_version
  run --separate-stderr "$SCRIPT" completion bash --write
  [ "$status" -eq 1 ]
  [[ $stderr == *"completion: version 9-dev is a tagged build"* ]]
  [ ! -e "$dir/sbxctr.sh" ]
  run "$SCRIPT" completion bash --write --force
  [ "$status" -eq 0 ]
  output_has_line "$dir/sbxctr.sh Written"
  [ -f "$dir/sbxctr.sh" ]
}

@test "CO-10 bash --write: the file equals the printed script" {
  local dir=$XDG_DATA_HOME/bash-completion/completions
  "$SCRIPT" completion bash >"$BASH_COMP"
  run "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  cmp "$BASH_COMP" "$dir/sbxctr.sh"
}

@test "CO-10 bash --write: uses the first folder of BASH_COMPLETION_USER_DIR" {
  export BASH_COMPLETION_USER_DIR=$TMP/bc1:$TMP/bc2
  run "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  [ -f "$TMP/bc1/completions/sbxctr.sh" ]
  [ ! -e "$TMP/bc2" ]
  [ ! -e "$XDG_DATA_HOME/bash-completion" ]
}

@test "CO-10 bash --write: an empty BASH_COMPLETION_USER_DIR counts as unset" {
  export BASH_COMPLETION_USER_DIR=
  run "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  [ -f "$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh" ]
}

@test "CO-10 bash --write: without XDG_DATA_HOME uses ~/.local/share" {
  unset XDG_DATA_HOME
  run "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  [ -f "$HOME/.local/share/bash-completion/completions/sbxctr.sh" ]
}

@test "CO-11 bash --write: an existing file without --force exits 1" {
  local f=$XDG_DATA_HOME/bash-completion/completions/sbxctr.sh
  mkdir -p "${f%/*}"
  echo old >"$f"
  run --separate-stderr "$SCRIPT" completion bash --write
  assert_error_hint "$f exists" "use --force to replace it"
  [ "$(cat "$f")" = old ]
  [ ! -e "${f%/*}/sbxctr" ]
  run "$SCRIPT" completion bash --write --force
  [ "$status" -eq 0 ]
  bash -n "$f"
  grep -q 'complete -F _sbxctr' "$f"
  [ "$(ls -A "${f%/*}" | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh' ]
}

@test "CO-10 bash --write: links sbxctr and each alias in list order" {
  local dir
  dir=$(bash_dir)
  run "$SCRIPT" completion bash --write --aliases=sx,sbx
  [ "$status" -eq 0 ]
  [ "$output" = "$dir/sbxctr.sh Written
$dir/sbxctr Linked
$dir/sx Linked
$dir/sbx Linked" ]
  [ "$(ls -A "$dir" | LC_ALL=C sort)" = $'sbx\nsbxctr\nsbxctr.sh\nsx' ]
  [ "$(readlink "$dir/sx")" = sbxctr.sh ]
  [ "$(readlink "$dir/sbx")" = sbxctr.sh ]
  [ "$(readlink "$dir/sbxctr")" = sbxctr.sh ]
  [ "$(tail -n 1 "$dir/sbxctr.sh")" = \
    "complete -F _sbxctr sbxctr.sh sbxctr sx sbx" ]
}

@test "CO-10 bash --write: the aliases come from SBXCTR_ALIASES and the user file" {
  local dir
  dir=$(bash_dir)
  write_conf '[user]' 'aliases = "fromconf"'
  run "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  [ -L "$dir/fromconf" ]
  rm -r "$dir"
  SBXCTR_ALIASES=fromenv run "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  [ -L "$dir/fromenv" ]
  [ ! -e "$dir/fromconf" ]
}

@test "CO-11 bash --write: a regular file at a link path exits 1 without --force" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir"
  echo mine >"$dir/sbxctr"
  run --separate-stderr "$SCRIPT" completion bash --write
  assert_error_hint "$dir/sbxctr exists" "use --force to replace it"
  [ ! -L "$dir/sbxctr" ]
  [ "$(cat "$dir/sbxctr")" = mine ]
  [ ! -e "$dir/sbxctr.sh" ]
  run "$SCRIPT" completion bash --write --force
  [ "$status" -eq 0 ]
  [ -L "$dir/sbxctr" ]
  [ "$(readlink -f "$dir/sbxctr")" = "$dir/sbxctr.sh" ]
}

@test "CO-11 bash --write: a dangling symlink counts as existing" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir"
  ln -s nowhere "$dir/sx"
  run --separate-stderr "$SCRIPT" completion bash --write --aliases=sx
  assert_error_hint "$dir/sx exists" "use --force to replace it"
  [ "$(readlink "$dir/sx")" = nowhere ]
  [ ! -e "$dir/sbxctr.sh" ] && [ ! -L "$dir/sbxctr" ]
  run "$SCRIPT" completion bash --write --aliases=sx --force
  [ "$status" -eq 0 ]
  [ "$(readlink "$dir/sx")" = sbxctr.sh ]
}

@test "CO-11 bash --write: a symlink that already has the wanted value needs --force" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir"
  ln -s sbxctr.sh "$dir/sbxctr"
  run --separate-stderr "$SCRIPT" completion bash --write
  assert_error_hint "$dir/sbxctr exists" "use --force to replace it"
  [ ! -e "$dir/sbxctr.sh" ]
  run "$SCRIPT" completion bash --write --force
  [ "$status" -eq 0 ]
  [ -f "$dir/sbxctr.sh" ]
}

@test "CO-11 bash --write: --force replaces the file and every link without a backup" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir"
  echo old >"$dir/sbxctr.sh"
  echo old >"$dir/sbxctr"
  ln -s nowhere "$dir/sx"
  run "$SCRIPT" completion bash --write --aliases=sx --force
  [ "$status" -eq 0 ]
  [ "$(ls -A "$dir" | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh\nsx' ]
  [ ! -L "$dir/sbxctr.sh" ]
  [ "$(readlink "$dir/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$dir/sx")" = sbxctr.sh ]
  grep -q 'complete -F _sbxctr' "$dir/sbxctr.sh"
}

@test "CO-11 bash --write: a folder at a link path exits 1 even with --force" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir/sbxctr"
  run --separate-stderr "$SCRIPT" completion bash --write --force
  assert_error_hint "$dir/sbxctr is a folder" "$FOLDER_FIX"
  [ ! -e "$dir/sbxctr.sh" ]
}

@test "CO-11 bash --write: a folder at the file path, or a link to a folder, is refused" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir/sbxctr.sh"
  run --separate-stderr "$SCRIPT" completion bash --write --force
  assert_error_hint "$dir/sbxctr.sh is a folder" "$FOLDER_FIX"
  [ -z "$(ls -A "$dir/sbxctr.sh")" ]
  [ ! -e "$dir/sbxctr" ]
  rmdir "$dir/sbxctr.sh"
  mkdir "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$dir/sx"
  run --separate-stderr "$SCRIPT" completion bash --write --aliases=sx --force
  assert_error_hint "$dir/sx is a folder" "$FOLDER_FIX"
  [ ! -e "$dir/sbxctr.sh" ]
  [ -z "$(ls -A "$TMP/elsewhere")" ]
}

@test "CO-11 bash --write: a failed guard on a later link writes nothing" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir/sbx"
  run --separate-stderr "$SCRIPT" completion bash --write --aliases=sx,sbx
  assert_error_hint "$dir/sbx is a folder" "$FOLDER_FIX"
  [ "$(ls -A "$dir")" = sbx ]
}

@test "CO-11 bash --write: no temp entry is left behind" {
  local dir
  dir=$(bash_dir)
  run "$SCRIPT" completion bash --write --aliases=sx
  [ "$status" -eq 0 ]
  run "$SCRIPT" completion bash --write --aliases=sx --force
  [ "$status" -eq 0 ]
  [ -z "$(find "$dir" -mindepth 1 -name '.*')" ]
}

@test "CO-11 --write refuses a tagged build without --force and writes nothing" {
  local s
  tag_version
  for s in bash zsh; do
    run --separate-stderr "$SCRIPT" completion $s --write
    assert_error_hint "completion: version 8-my_tag is a tagged build" \
      "use --force to continue"
  done
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "CO-11 a tagged build still prints the code without --write" {
  tag_version
  run "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$output" == *"complete -F _sbxctr"* ]]
}

@test "CO-11 the tagged-build guard comes before the existing-target guard" {
  local dir
  dir=$(bash_dir)
  mkdir -p "$dir"
  echo old >"$dir/sbxctr.sh"
  tag_version
  run --separate-stderr "$SCRIPT" completion bash --write
  assert_error_hint "completion: version 8-my_tag is a tagged build" \
    "use --force to continue"
  [ "$(cat "$dir/sbxctr.sh")" = old ]
}

@test "CO-10 bash --write prints no PATH warning and no fpath hint" {
  run --separate-stderr "$SCRIPT" completion bash --write
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [[ "$output" != *fpath* && "$output" != *"on PATH"* ]]
}

# --- completion zsh --write (CO-10, CO-11) ---

@test "CO-10 zsh --write: writes _sbxctr with #compdef and prints the fpath hint" {
  local dir=$XDG_DATA_HOME/zsh/site-functions
  run "$SCRIPT" completion zsh --write
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "$dir/_sbxctr Written" ]
  # OUT-06: a blank line before the titled block
  [ -z "$(sed -n 2p <<<"$output")" ]
  [ "$(sed -n 3p <<<"$output")" = \
    "add this line to ~/.zshrc before compinit:" ]
  [ "$(sed -n 4p <<<"$output")" = "  fpath=($dir \$fpath)" ]
  [ "$(head -n 1 "$dir/_sbxctr")" = "#compdef sbxctr.sh sbxctr" ]
  [ "$(tail -n 1 "$dir/_sbxctr")" = '_sbxctr "$@"' ]
  [ "$(ls -A "$dir")" = _sbxctr ]
  zsh -n "$dir/_sbxctr"
}

@test "CO-10 zsh --write: compinit finds it through fpath" {
  local dir=$XDG_DATA_HOME/zsh/site-functions
  run "$SCRIPT" completion zsh --write
  [ "$status" -eq 0 ]
  run zsh -f -c 'fpath=("$1" $fpath); autoload -Uz compinit && compinit -u -D
    print -r -- "$_comps[sbxctr.sh] $_comps[sbxctr]"' _ "$dir"
  [ "$status" -eq 0 ]
  [ "$output" = "_sbxctr _sbxctr" ]
}

@test "CO-10 zsh --write: the file completes when run as the autoloaded function" {
  local f=$XDG_DATA_HOME/zsh/site-functions/_sbxctr
  run "$SCRIPT" completion zsh --write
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
  [ "$(LC_ALL=C sort <<<"$output")" = \
    "$(printf '%s\n' $CONFIG_WORDS --help | LC_ALL=C sort)" ]
}

@test "CO-11 zsh --write: an existing file without --force exits 1" {
  local f=$XDG_DATA_HOME/zsh/site-functions/_sbxctr
  mkdir -p "${f%/*}"
  echo old >"$f"
  run --separate-stderr "$SCRIPT" completion zsh --write
  assert_error_hint "$f exists" "use --force to replace it"
  [ "$(cat "$f")" = old ]
  run "$SCRIPT" completion zsh --write --force
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$f")" = "#compdef sbxctr.sh sbxctr" ]
  [ "$(ls -A "${f%/*}")" = _sbxctr ]
}

@test "CO-11 zsh --write: a dangling symlink counts as existing; a folder is refused" {
  local f=$XDG_DATA_HOME/zsh/site-functions/_sbxctr
  mkdir -p "${f%/*}"
  ln -s nowhere "$f"
  run --separate-stderr "$SCRIPT" completion zsh --write
  assert_error_hint "$f exists" "use --force to replace it"
  [ "$(readlink "$f")" = nowhere ]
  run "$SCRIPT" completion zsh --write --force
  [ "$status" -eq 0 ]
  [ ! -L "$f" ] && [ -f "$f" ]
  rm "$f"
  mkdir "$f"
  run --separate-stderr "$SCRIPT" completion zsh --write --force
  assert_error_hint "$f is a folder" "$FOLDER_FIX"
  [ -z "$(ls -A "$f")" ]
}

@test "CO-10 zsh --write: --aliases go into #compdef; no links are made" {
  local dir=$XDG_DATA_HOME/zsh/site-functions
  run "$SCRIPT" completion zsh --write --aliases=sx,sbx
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$dir/_sbxctr")" = "#compdef sbxctr.sh sbxctr sx sbx" ]
  [ "$(ls -A "$dir")" = _sbxctr ]
  [ "$(grep -c linked <<<"$output")" -eq 0 ]
}

@test "CO-10 zsh --write: without XDG_DATA_HOME uses ~/.local/share" {
  unset XDG_DATA_HOME
  run "$SCRIPT" completion zsh --write
  [ "$status" -eq 0 ]
  [ -f "$HOME/.local/share/zsh/site-functions/_sbxctr" ]
}

# --- completion --write --force on a tagged build (ISSUE-13) ---

@test "ISSUE-13 CO-11 bash --write --force: a tagged build writes the file and links, then replaces them" {
  local dir
  dir=$(bash_dir)
  tag_version
  # A tagged build still prints the code without --write and writes nothing
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  output_has_line "complete -F _sbxctr sbxctr.sh sbxctr"
  [ ! -e "$XDG_DATA_HOME" ]
  run --separate-stderr "$SCRIPT" completion bash --write --aliases=sx --force
  [ "$status" -eq 0 ]
  output_has_line "$dir/sbxctr.sh Written"
  output_has_line "$dir/sbxctr Linked"
  output_has_line "$dir/sx Linked"
  [ "$(ls -A "$dir" | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh\nsx' ]
  [ "$(readlink "$dir/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$dir/sx")" = sbxctr.sh ]
  [ "$(tail -n 1 "$dir/sbxctr.sh")" = "complete -F _sbxctr sbxctr.sh sbxctr sx" ]
  bash -n "$dir/sbxctr.sh"
  echo old >"$dir/sbxctr.sh"
  rm "$dir/sbxctr" "$dir/sx"
  echo old >"$dir/sbxctr"
  ln -s nowhere "$dir/sx"
  run --separate-stderr "$SCRIPT" completion bash --write --aliases=sx --force
  [ "$status" -eq 0 ]
  [ "$(ls -A "$dir" | LC_ALL=C sort)" = $'sbxctr\nsbxctr.sh\nsx' ]
  [ "$(readlink "$dir/sbxctr")" = sbxctr.sh ]
  [ "$(readlink "$dir/sx")" = sbxctr.sh ]
  [ "$(tail -n 1 "$dir/sbxctr.sh")" = "complete -F _sbxctr sbxctr.sh sbxctr sx" ]
}

@test "ISSUE-13 CO-11 zsh --write --force: a tagged build writes the file, then replaces it" {
  local dir=$XDG_DATA_HOME/zsh/site-functions quoted_dir
  tag_version
  # A tagged build still prints the code without --write and writes nothing
  run --separate-stderr "$SCRIPT" completion zsh
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  output_has_line "  compdef _sbxctr sbxctr.sh sbxctr"
  [ ! -e "$XDG_DATA_HOME" ]
  run --separate-stderr "$SCRIPT" completion zsh --write --aliases=sx --force
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p <<<"$output")" = "$dir/_sbxctr Written" ]
  # The hint prints the folder with printf %q, which escapes spaces
  printf -v quoted_dir %q "$dir"
  output_has_line "  fpath=($quoted_dir \$fpath)"
  [ "$(head -n 1 "$dir/_sbxctr")" = "#compdef sbxctr.sh sbxctr sx" ]
  zsh -n "$dir/_sbxctr"
  echo old >"$dir/_sbxctr"
  run --separate-stderr "$SCRIPT" completion zsh --write --aliases=sx --force
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "$dir/_sbxctr")" = "#compdef sbxctr.sh sbxctr sx" ]
  [ "$(ls -A "$dir")" = _sbxctr ]
}

@test "ISSUE-13 CO-11 --write on a tagged build without --force fails before the config is read and writes nothing" {
  local s
  tag_version
  write_conf '[user]' 'bogus = "1"'
  for s in bash zsh; do
    run --separate-stderr "$SCRIPT" completion $s --write --aliases=sx
    assert_error_hint "completion: version 8-my_tag is a tagged build" \
      "use --force to continue"
    [ -z "$output" ]
  done
  [ ! -e "$XDG_DATA_HOME" ]
}

@test "ISSUE-13 CO-05 CO-11 --write --force on a tagged build keeps the usage errors and the target guards" {
  local dir f=$XDG_DATA_HOME/zsh/site-functions/_sbxctr
  dir=$(bash_dir)
  tag_version
  run --separate-stderr "$SCRIPT" completion bash --force
  assert_usage_error "completion: --force needs --write" completion
  run --separate-stderr "$SCRIPT" completion zsh --aliases=sx --force
  assert_usage_error "completion: --force needs --write" completion
  run --separate-stderr "$SCRIPT" completion bash --write --force --bogus
  assert_usage_error "completion: unknown option '--bogus'" completion
  run --separate-stderr "$SCRIPT" completion bash --write --aliases=sbxctr --force
  assert_usage_error "completion: alias 'sbxctr' is reserved" completion
  run --separate-stderr "$SCRIPT" completion zsh --write --aliases=a/b --force
  assert_usage_error "completion: invalid alias 'a/b'" completion '' \
    "use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"
  [ ! -e "$XDG_DATA_HOME" ]
  mkdir -p "$dir/sx" "$f"
  run --separate-stderr "$SCRIPT" completion bash --write --aliases=sx --force
  assert_error_hint "$dir/sx is a folder" "$FOLDER_FIX"
  [ "$(ls -A "$dir")" = sx ]
  run --separate-stderr "$SCRIPT" completion zsh --write --force
  assert_error_hint "$f is a folder" "$FOLDER_FIX"
  [ -z "$(ls -A "$f")" ]
  # Without the folders, the same command lines write
  rmdir "$dir/sx" "$f"
  run "$SCRIPT" completion bash --write --aliases=sx --force
  [ "$status" -eq 0 ]
  [ -L "$dir/sx" ]
}

# --- aliases key and env (CO-09, IM-06) ---

@test "CO-09 SBXCTR_ALIASES binds valid aliases" {
  export SBXCTR_ALIASES="sx,sbx"
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p sx sbx' _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  output_has_line "complete -F _sbxctr sx"
  output_has_line "complete -F _sbxctr sbx"
  # shellcheck disable=SC2086
  CMD=sx check_line "cf " $CONFIG_WORDS --help
  run zsh -f -c 'compdef() { print -r -- "compdef $*" }; source "$1"' \
    _ "$ZSH_COMP"
  [ "$output" = "compdef _sbxctr sbxctr.sh sbxctr sx sbx" ]
}

@test "IM-06 an invalid alias in the env warns and is skipped" {
  export SBXCTR_ALIASES='bad/name,ok.1,$(x)'
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  local why="use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'"
  warned "skipping alias 'bad/name': the name is invalid" "$why"
  warned "skipping alias '\$(x)': the name is invalid" "$why"
  # HN-07: warnings in a row with the same hint share it
  [ "$(grep -c '^hint: ' <<<"$stderr")" -eq 1 ]
  [[ "$output" != *"bad/name"* && "$output" != *'$(x)'* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr ok.1" ]
}

@test "IM-06 glob characters are not expanded; ., .., and -p are skipped" {
  mkdir "$TMP/cwd"
  touch "$TMP/cwd/afile" "$TMP/cwd/bfile"
  cd "$TMP/cwd"
  export SBXCTR_ALIASES='*,.,..,-p,ok'
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  local n
  for n in '*' . .. -p; do
    [[ "$stderr" == *"warning: skipping alias '$n': the name is invalid"* ]]
  done
  [[ "$stderr" != *afile* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr ok" ]
}

@test "IM-06 reserved and duplicate aliases in the env warn and are skipped" {
  export SBXCTR_ALIASES="sx,sbxctr,sx,sbxctr.sh,sy"
  run --separate-stderr "$SCRIPT" completion zsh --write
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"warning: skipping alias 'sbxctr': the name is reserved"* ]]
  [[ "$stderr" == *"warning: skipping alias 'sbxctr.sh': the name is reserved"* ]]
  [[ "$stderr" == *"warning: skipping alias 'sx': listed twice"* ]]
  [ "$(head -n 1 "$XDG_DATA_HOME/zsh/site-functions/_sbxctr")" = \
    "#compdef sbxctr.sh sbxctr sx sy" ]
}

@test "IM-06 a bad alias in the key warns and the other items are used" {
  write_conf '[user]' 'aliases = "bad/name,sx,sbxctr,sx"'
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"skipping alias 'bad/name'"* ]]
  [[ "$stderr" == *"skipping alias 'sbxctr': the name is reserved"* ]]
  [[ "$stderr" == *"skipping alias 'sx': listed twice"* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr sx" ]
}

@test "CO-09 config.toml sets aliases; the environment wins" {
  write_conf '[user]' 'aliases = "fromconf, other"'
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p fromconf other' \
    _ "$BASH_COMP"
  [ "$status" -eq 0 ]
  output_has_line "complete -F _sbxctr fromconf"
  output_has_line "complete -F _sbxctr other"
  export SBXCTR_ALIASES=fromenv
  gen_completion
  run bash --norc --noprofile -c 'source "$1"; complete -p fromenv fromconf' \
    _ "$BASH_COMP"
  [ "$status" -ne 0 ]
  output_has_line "complete -F _sbxctr fromenv"
  [[ "$output" != *"complete -F _sbxctr fromconf"* ]]
}

@test "S3 complete_names is an unknown key and SBXCTR_COMPLETE_NAMES is not read" {
  write_conf '[user]' 'complete_names = "oldname"'
  export SBXCTR_COMPLETE_NAMES="envold"
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"warning: $CONF:2: unknown key"*complete_names* ]]
  [[ "$output" != *oldname* && "$output" != *envold* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr" ]
}

@test "S3 the old user file sbxctr.conf is not read" {
  mkdir -p "${CONF%/*}"
  printf '[user]\naliases = "oldname"\n' >"${CONF%/*}/sbxctr.conf"
  run "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$output" != *oldname* ]]
}

@test "S13.1 a [general] section is unknown; its keys warn and are ignored" {
  write_project_conf '[general]' 'aliases = "projname"'
  cd "$WS/demo"
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"warning: "*"sbxctr.toml:1:"* ]]
  [[ "$output" != *projname* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr" ]
}

@test "S3 aliases is a user key: in the project file it warns and is skipped" {
  write_conf '[user]' 'aliases = "userone"'
  write_project_conf '[project]' 'aliases = "projone"'
  cd "$WS/demo"
  run --separate-stderr "$SCRIPT" completion bash
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"sbxctr.toml:2: 'aliases' is a user setting"$'\n'"hint: put it in $(readlink -f "$CONF")"* ]]
  [ "$(tail -n 1 <<<"$output")" = "complete -F _sbxctr sbxctr.sh sbxctr userone" ]
  [[ "$output" != *projone* ]]
}

# --- sourcing guard (PR-01, PR-05) ---

@test "PR-05 sourcing in bash prints the eval hint and returns 2" {
  run bash --norc --noprofile -c '. "$1" -v; echo "returned $?"' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: error: run this file as a command with bash; do not source it"
  output_has_line 'hint: load bash completion with: eval "$(sbxctr completion bash)"'
  output_has_line "returned 2"
  [[ "$output" != *"5-toml"* ]]
}

@test "PR-05 a refused source prints two lines and leaves nothing in the shell" {
  local sh list
  for sh in bash zsh; do
    case $sh in
      bash) list='compgen -v; declare -F; shopt; set -o' ;;
      zsh) list='print -rl -- ${(ko)parameters} ${(ko)functions}; setopt' ;;
    esac
    # stdout is the difference of the names before and after
    run --separate-stderr "$sh" -f -c "l() { $list; }; a='' b='' r=0
      a=\$(l); . \"\$1\" -v || r=\$?; b=\$(l)
      [ \"\$r\" = 2 ] && [ \"\$a\" = \"\$b\" ] || { echo \"\$r\"; diff <(echo \"\$a\") <(echo \"\$b\"); }" _ "$SCRIPT"
    [ -z "$output" ] || { echo "$sh: $output" >&2; return 1; }
    [ "$stderr" = "sbxctr.sh: error: run this file as a command with bash; do not source it
hint: load $sh completion with: eval \"\$(sbxctr completion $sh)\"" ] ||
      { echo "$sh: $stderr" >&2; return 1; }
  done
}

@test "PR-05 sourcing in zsh prints the eval hint and returns 2" {
  run zsh -f -c '. "$1" -v; print -r -- "returned $?"' _ "$SCRIPT"
  [ "$status" -eq 0 ]
  output_has_line "sbxctr.sh: error: run this file as a command with bash; do not source it"
  output_has_line 'hint: load zsh completion with: eval "$(sbxctr completion zsh)"'
  output_has_line "returned 2"
  [[ "$output" != *"5-toml"* ]]
}
