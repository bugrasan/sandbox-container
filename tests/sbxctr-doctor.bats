#!/usr/bin/env bats
# Tests of `sbxctr.sh doctor` (spec CMD-10, CMD-11, and CM-10 of layout v2):
# output lines and exit codes with stubbed tools and files; doctor needs no
# project and starts nothing
# shellcheck disable=SC2030,SC2031,SC2016,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  cd "$TMP" || return 1
  # a root folder for /proc/swaps and /sys/block (test hook SBXCTR_ROOT)
  export SBXCTR_ROOT=$TMP/root
  mkdir -p "$SBXCTR_ROOT/proc"
  swaps
  stub_tool git 'git version 2.53.0'
  stub_tool jq 'jq-1.7.1'
  stub_tool shellcheck 'ShellCheck - shell script analysis tool'
  stub_tool bats 'Bats 1.11.0'
  # the host may ship uutils; the GNU timeout check must not depend on it
  stub_tool timeout 'timeout (GNU coreutils) 9.7'
}

teardown() {
  teardown_fixture
}

# Stub $1 that prints $2 for --version and logs any other call
stub_tool() {
  printf '#!/usr/bin/env bash\nif [ "${1-}" = --version ]; then echo %q; exit 0; fi\necho "%s $*" >>"$STUB_LOG"\n' "$2" "$1" >"$TMP/stubs/$1"
  chmod +x "$TMP/stubs/$1"
}

# Writes /proc/swaps of the fake root: the header and one line per argument
swaps() {
  { printf 'Filename\t\t\t\tType\t\tSize\t\tUsed\t\tPriority\n'
    local f
    for f in "$@"; do printf '%s\tpartition\t1024\t0\t-2\n' "$f"; done
  } >"$SBXCTR_ROOT/proc/swaps"
}

# Fake device-mapper entry $1 (dm-0) with name $2 and uuid $3
dm_entry() {
  mkdir -p "$SBXCTR_ROOT/sys/block/$1/dm"
  printf '%s\n' "$2" >"$SBXCTR_ROOT/sys/block/$1/dm/name"
  printf '%s\n' "$3" >"$SBXCTR_ROOT/sys/block/$1/dm/uuid"
}

@test "doctor: all tools present exits 0 with OK status lines and the label" {
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == *"version 8"* ]]
  # OUT-10 CM-10: <tool> OK <version>
  local l
  for l in 'bash OK [0-9]+\.[0-9]+' 'git OK 2\.53\.0' 'podman OK 6\.2\.1'; do
    grep -Eq "^$l( |\$)" <<<"$output" || { echo "no line $l: $output" >&2; return 1; }
  done
  [[ "$output" != *failed* ]]
  lacks_line_re '^(ok|failed|warn) '
  lacks_line_re ' (Missing|Error)( |$)'
}

@test "doctor: needs no project folder and starts nothing" {
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  no_change
  log_lacks systemctl
  log_lacks "podman machine start"
}

@test "doctor: a missing required tool fails with exit 1" {
  local t
  for t in podman git; do
    stub_tool "$t" "$t 1.0"
    (hide_command "$t"; run "$SCRIPT" doctor; echo "$status" >"$TMP/rc"; printf '%s\n' "$output" >"$TMP/out")
    [ "$(cat "$TMP/rc")" -eq 1 ] || { echo "$t" >&2; return 1; }
    grep -Eq "^$t Missing( |\$)" "$TMP/out" || { echo "$t: $(cat "$TMP/out")" >&2; return 1; }
  done
}

@test "PV-01 doctor: a Podman older than 6.2 is Outdated, an error with exit 1" {
  STUB_PODMAN_SERVER=5.7.0 run --separate-stderr "$SCRIPT" doctor
  [ "$status" -eq 1 ]
  output_has_status 'podman Outdated 5.7.0 (needs 6.2 or later)' \
    'install podman 6.2 or later with the package manager of your system'
  STUB_PODMAN_SERVER=6.1.0 run --separate-stderr "$SCRIPT" doctor --console tty
  [ "$status" -eq 1 ]
  grep -Eq '^ ✘ podman +Outdated +6\.1\.0 ' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
  STUB_PODMAN_SERVER=6.2.0 run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "PV-04 doctor: the version of the Podman server counts, else that of the client" {
  export STUB_UNAME=Darwin
  STUB_PODMAN_CLIENT=6.3.0 STUB_PODMAN_SERVER=5.7.0 run "$SCRIPT" doctor
  [ "$status" -eq 1 ]
  grep -Eq '^podman Outdated 5\.7\.0 ' <<<"$output" || { echo "$output" >&2; return 1; }
  STUB_PODMAN_CLIENT=6.3.0 STUB_PODMAN_SERVER='' run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -Eq '^podman OK 6\.3\.0 ' <<<"$output"
}

@test "PV-05 doctor: with the runtime docker Podman is optional and has no minimum" {
  export STUB_PODMAN_SERVER=5.7.0
  mkdir -p "$TMP/proj"
  printf '[project]\nname = "demo"\nruntime = "docker"\nbogus = "x"\n' >"$TMP/proj/sbxctr.toml"
  cd "$TMP/proj"
  run --separate-stderr "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status 'podman OK 5.7.0'
  # config validate reports the problems of the config
  [ -z "$stderr" ] || { echo "$stderr" >&2; return 1; }
  STUB_UNAME=Darwin STUB_MACHINE_STATE=stopped run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status 'podman machine Skipped runtime is docker'
  hide_command podman
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  output_has_status 'podman Skipped optional, not found'
}

@test "S4 doctor: a config file that is not valid TOML is an error, as its runtime is unknown" {
  mkdir -p "$TMP/proj"
  printf '[project]\nname = "demo"\nruntime = docker\n' >"$TMP/proj/sbxctr.toml"
  cd "$TMP/proj"
  run --separate-stderr "$SCRIPT" doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"/proj/sbxctr.toml:3 Error invalid TOML: "* ]]
}

@test "CM-10 AD-67 doctor: curl and tar are no longer required" {
  local t
  for t in curl tar; do
    (hide_command "$t"; run "$SCRIPT" doctor; echo "$status" >"$TMP/rc"; printf '%s\n' "$output" >"$TMP/out")
    [ "$(cat "$TMP/rc")" -eq 0 ] || { echo "$t: $(cat "$TMP/out")" >&2; return 1; }
    ! grep -Eq "^$t (Missing|Error)" "$TMP/out" || { echo "$t: $(cat "$TMP/out")" >&2; return 1; }
  done
}

@test "CM-10 doctor: git older than 2.48 warns, 2.48 passes" {
  stub_tool git 'git version 2.47.3'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  # OUT-08: a warning, so the exit status stays 0
  grep -Eq '^git Outdated 2\.47\.3( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  [[ "$output" != *failed* ]]
  lacks_line_re '^git (OK|Error)'
  stub_tool git 'git version 2.48.0'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  grep -Eq '^git OK 2\.48\.0( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  stub_tool git 'git version 2.100.1'
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
}

@test "doctor: OUT-10 a missing optional tool is Skipped and never changes the exit code" {
  local t
  for t in shellcheck bats; do
    rm -f "$TMP/stubs/$t"
    hide_command "$t"
  done
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  for t in shellcheck bats; do
    output_has_line "$t Skipped optional, not found" || { echo "$t: $output" >&2; return 1; }
  done
}

@test "doctor: timeout must be GNU coreutils 9, an optional check" {
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  grep -Eq '^timeout OK .*9\.7$' <<<"$output" || { echo "$output" >&2; return 1; }
  local v
  for v in 'timeout (uutils coreutils) 0.10.0' 'timeout (GNU coreutils) 8.32' \
    'timeout (GNU coreutils) 10.1'; do
    stub_tool timeout "$v"
    run "$SCRIPT" doctor
    [ "$status" -eq 0 ]
    # an optional check: a status line with a warning word and the version
    grep -Eq "^timeout [A-Z][a-z]+( [a-z]+)* .*not GNU coreutils 9 \($(ere "$v")\)\$" <<<"$output" ||
      { echo "$v: $output" >&2; return 1; }
    lacks_line_re '^timeout (OK|Error) ' || return 1
  done
  rm "$TMP/stubs/timeout"
  hide_command timeout
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  output_has_line "timeout Skipped optional, not found"
}

@test "doctor: shellcheck prints its version on the second line" {
  printf '#!/usr/bin/env bash\nif [ "${1-}" = --version ]; then printf "ShellCheck - tool\\nversion: 0.9.0\\n"; fi\n' >"$TMP/stubs/shellcheck"
  run "$SCRIPT" doctor
  grep -Eq '^shellcheck OK 0\.9\.0( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "doctor: Linux needs systemctl and XDG_RUNTIME_DIR" {
  run "$SCRIPT" doctor
  grep -Eq '^systemctl OK( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -Eq '^XDG_RUNTIME_DIR OK( |$)' <<<"$output"
  unset XDG_RUNTIME_DIR
  run "$SCRIPT" doctor
  [ "$status" -eq 1 ]
  grep -Eq '^XDG_RUNTIME_DIR (Missing|Error)( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  rm "$TMP/stubs/systemctl"
  hide_command systemctl
  run "$SCRIPT" doctor
  [ "$status" -eq 1 ]
  grep -Eq '^systemctl (Missing|Error)( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "doctor: on Darwin the Podman machine must be running and GNU tools work" {
  export STUB_UNAME=Darwin
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  grep -Eq '^podman machine OK( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
  [[ "$output" != *systemctl* ]]
  grep -Fq "podman machine inspect --format {{.State}}" "$STUB_LOG"
  STUB_MACHINE_STATE=stopped run "$SCRIPT" doctor
  [ "$status" -eq 1 ]
  grep -Eq '^podman machine (Missing|Error)( |$)' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "doctor: on Darwin failing GNU tools fail the GNU check" {
  export STUB_UNAME=Darwin
  # use_gnu_tools puts the gnubin folders of `brew --prefix` first on PATH, so
  # a runner's real Homebrew folders would hide a stub in $TMP/stubs
  local prefix=$TMP/brewprefix
  mkdir -p "$prefix/opt/coreutils/libexec/gnubin"
  printf '#!/usr/bin/env bash\necho "brew $*" >>"$STUB_LOG"\necho %q\n' "$prefix" >"$TMP/stubs/brew"
  local t want=0
  for t in realpath find; do
    printf '#!/usr/bin/env bash\nexit 1\n' >"$prefix/opt/coreutils/libexec/gnubin/$t"
    chmod +x "$prefix/opt/coreutils/libexec/gnubin/$t"
  done
  chmod +x "$TMP/stubs/brew"
  run "$SCRIPT" doctor
  # only the command test needs them; the Bash script itself does as well
  ! is_script || want=1
  [ "$status" -eq "$want" ]
  grep -Eq '^.*GNU.* (Missing|Error)( |$)|^[^ ].* (Missing|Error) .*GNU' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -Fxq 'brew --prefix' "$STUB_LOG"
}

@test "doctor: colors only on a terminal without NO_COLOR" {
  run "$SCRIPT" doctor
  [[ "$output" != *$'\e'* ]]
  unset NO_COLOR
  run "$SCRIPT" doctor
  [[ "$output" != *$'\e'* ]]
  run run_in_tty "'$SCRIPT' doctor"
  [[ "$output" == *$'\e[32m'* ]]
  [[ $output =~ $'\e'\[32m\ ?✔ ]] || { echo "$output" >&2; return 1; }
  run run_in_tty "NO_COLOR=1 '$SCRIPT' doctor"
  [[ "$output" != *$'\e'* ]]
}

@test "doctor: rejects arguments with exit 2 and -h prints usage" {
  run "$SCRIPT" doctor extra
  [ "$status" -eq 2 ]
  run "$SCRIPT" doctor -h
  [ "$status" -eq 0 ]
  [[ "$output" == "Usage: sbxctr.sh doctor"* ]]
}

# --- status lines (OUT-01, OUT-04, OUT-08) ---

@test "OUT-01 OUT-08 doctor: plain status lines without glyphs when captured" {
  run --separate-stderr "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  no_escape "$output"
  lacks_line_re '^ ?(✔|✘|!|-) '
  no_prog_prefix
}

@test "OUT-01 OUT-08 doctor --console tty: glyphs per status and aligned columns" {
  stub_tool git 'git version 2.47.3'
  rm -f "$TMP/stubs/bats"
  hide_command bats
  run --separate-stderr "$SCRIPT" doctor --console tty
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local t
  t=$(tty_lines)
  grep -Eq '^ ✔ podman +OK +6\.2\.1( |$)' <<<"$t" || { echo "$t" >&2; return 1; }
  grep -Eq '^ ! git +Outdated +2\.47\.3( |$)' <<<"$t"
  grep -Eq '^ - bats +Skipped +optional, not found$' <<<"$t"
  assert_tty_columns
  no_color_codes
}

@test "OUT-08 doctor: a missing required tool is an error line with the error glyph and exit 1" {
  (hide_command git; run --separate-stderr "$SCRIPT" doctor --console tty
    echo "$status" >"$TMP/rc"; printf '%s\n' "$output" >"$TMP/out"; printf '%s\n' "$stderr" >"$TMP/err")
  [ "$(cat "$TMP/rc")" -eq 1 ]
  grep -Eq '^ ✘ git +Missing( |$)' "$TMP/out" || { cat "$TMP/out" >&2; return 1; }
  # OUT-08: the hint starts in the details column, on stdout
  ! grep -q '^hint: ' "$TMP/err"
  local row hint
  row=$(grep -A1 '^ ✘ git ' "$TMP/out") hint=${row#*$'\n'}
  [ "${hint##* hint: }" = 'install git with the package manager of your system' ]
  # a line with details, such as bash OK 5.2, shows the column
  row=$(grep '^ ✔ bash ' "$TMP/out") row=${row%%[0-9]*}
  hint=${hint%%hint:*}
  [ "${#hint}" -eq "${#row}" ] || { cat "$TMP/out" >&2; return 1; }
}

@test "OUT-08 doctor: warnings and skipped tools alone keep exit 0, and only the warning has a hint" {
  stub_tool git 'git version 2.47.3'
  rm -f "$TMP/stubs/shellcheck"
  hide_command shellcheck
  run --separate-stderr "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  output_has_status 'git Outdated 2.47.3 (relative worktrees need 2.48 or later)' \
    'install git 2.48 or later with the package manager of your system'
  [ "$(grep -c '^hint: ' <<<"$output")" -eq 1 ]
  lacks_line_re ' (Missing|Error)( |$)'
}

@test "OUT-04 doctor takes --console; an invalid value is a usage error" {
  run --separate-stderr "$SCRIPT" doctor --console plain
  [ "$status" -eq 0 ]
  grep -Eq '^podman OK 6\.2\.1( |$)' <<<"$output"
  run --separate-stderr "$SCRIPT" doctor --console loud
  assert_usage_error "doctor: --console 'loud' is invalid" doctor '' 'use auto, tty, or plain'
}

@test "OUT-04 doctor with SBXCTR_CONSOLE=tty prints glyphs" {
  export SBXCTR_CONSOLE=tty
  run --separate-stderr "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  grep -Eq '^ ✔ podman +OK +6\.2\.1( |$)' <<<"$(tty_lines)" || { echo "$output" >&2; return 1; }
}

# --- swap info (CMD-11) ---

@test "doctor swap: no entries, zram, and unknown devices" {
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: no swap"* ]]
  swaps /dev/zram0
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: zram (in memory)"* ]]
  swaps /dev/sda2
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: encryption unknown"* ]]
  swaps /swapfile
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: encryption unknown"* ]]
}

@test "doctor swap: device-mapper swap is encrypted with a CRYPT- uuid" {
  dm_entry dm-1 cryptswap CRYPT-LUKS2-abc-cryptswap
  swaps /dev/dm-1
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: encrypted"* ]]
  swaps /dev/mapper/cryptswap
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: encrypted"* ]]
}

@test "doctor swap: device-mapper swap without CRYPT- is encryption unknown" {
  dm_entry dm-2 vg-swap LVM-abc
  swaps /dev/dm-2
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: encryption unknown"* ]]
  swaps /dev/mapper/vg-swap
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: encryption unknown"* ]]
}

@test "doctor swap: mixed swaps list each state once, in order of first use" {
  dm_entry dm-1 cryptswap CRYPT-LUKS2-abc-cryptswap
  swaps /dev/zram0 /dev/dm-1 /dev/zram1 /dev/dm-1
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: zram (in memory), encrypted" ]]
}

@test "doctor swap: never fails, even when /proc/swaps is unreadable" {
  rm "$SBXCTR_ROOT/proc/swaps"
  run "$SCRIPT" doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"swap: unknown"* ]]
}

@test "doctor swap: macOS reads sysctl vm.swapusage" {
  export STUB_UNAME=Darwin
  printf '#!/usr/bin/env bash\necho "sysctl $*" >>"$STUB_LOG"\necho "vm.swapusage: total = 1.00G (encrypted)"\n' >"$TMP/stubs/sysctl"
  chmod +x "$TMP/stubs/sysctl"
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: encrypted"* ]]
  grep -Fxq 'sysctl -n vm.swapusage' "$STUB_LOG"
  printf '#!/usr/bin/env bash\necho "total = 1.00G used = 0.00M free = 1.00G"\n' >"$TMP/stubs/sysctl"
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: not encrypted"* ]]
}

@test "doctor swap: another system prints unknown" {
  export STUB_UNAME=FreeBSD
  run "$SCRIPT" doctor
  [[ "$output" == *"swap: unknown"* ]]
}
