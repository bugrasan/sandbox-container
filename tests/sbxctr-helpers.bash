# Fixture and assertion helpers for the sbxctr*.bats files (plain bats, no
# bats-assert); $output, $stderr, and $status are set by bats `run`
# Layout v2 (docs/spec-layout-v2.md, version 8); there is no v6 fixture
# shellcheck shell=bash disable=SC2034,SC2154

# RUN of spec-cli PR-02 for PROG sbxctr.sh: the hint text the user runs
RUN_HINT=sbxctr.sh
# The program under test: the Rust binary built for these tests, or another
# one, such as SBXCTR_BIN=$PWD/sbxctr.sh for the Bash script it was ported from
SBXCTR_BIN=${SBXCTR_BIN:-$BATS_TEST_DIRNAME/../target/bats/sbxctr}

# Succeeds when the program under test is the Bash script
is_script() { [ "$(head -c 2 "$SBXCTR_BIN")" = '#!' ]; }

# Skips a test of something that only the Bash script has, such as getopt
script_only() { is_script || skip "only the Bash script: $1"; }

# The hint about a folder at the path of a file to install (IM-09, CO-11)
FOLDER_FIX='remove or rename the folder, then run the command again'

# Builds the per-file template $BATS_FILE_TMPDIR/fixture once (AD-52; call
# it from setup_file; no test may change it): checkout/ (this repo as one
# commit; commit holds its sha), base.git (the base repo, see
# build_template), project/ (copied by setup_fixture), repos/project.git
# (for init --repo), and stubs/ (see write_stubs)
fixture_template() {
  local tpl=$BATS_FILE_TMPDIR/fixture wip=$BATS_FILE_TMPDIR/fixture.wip
  [ -x "$SBXCTR_BIN" ] || {
    echo "no $SBXCTR_BIN; run: cargo build --profile bats --features test-hooks" >&2
    return 1
  }
  mkdir -p "$wip/stubs" "$wip/repos"
  write_stubs "$wip/stubs"
  # HOME and XDG_CONFIG_HOME hide the user's git config, as in the tests
  HOME=$BATS_FILE_TMPDIR XDG_CONFIG_HOME=$BATS_FILE_TMPDIR/xdg \
    build_template "$wip" "$tpl"
  mv "$wip" "$tpl"
}

# The git and file part of fixture_template, in folder $1; $2 is the final
# template folder. base.git is a bare clone of the checkout commit with the
# annotated tag v8 (the default base_ref of the pinned VERSION, SY-01) and the branch
# dev, both at that commit; it is base_repo in SY-02 form 3 (absolute path)
build_template() {
  local wip=$1 tpl=$2 sha p demo
  local -a who=(-c user.name=t -c user.email=t@t)
  rsync -a --exclude=/.git --exclude=/target "$BATS_TEST_DIRNAME/../" "$wip/checkout/"
  # a base file that no command uses, as an example to shadow and to change
  printf '# base file %s\n' 1 2 3 4 5 6 7 8 9 >"$wip/checkout/sbx-base/other.conf"
  git init -q -b main "$wip/checkout"
  git -C "$wip/checkout" add -A
  GIT_AUTHOR_DATE='2026-01-01T00:00:00Z' GIT_COMMITTER_DATE='2026-01-01T00:00:00Z' \
    git -C "$wip/checkout" "${who[@]}" commit -q -m fixture
  sha=$(git -C "$wip/checkout" rev-parse HEAD)
  echo "$sha" >"$wip/commit"
  make_repo "$wip/repos/project.git"
  git clone -q --bare "$wip/checkout" "$wip/base.git"
  git -C "$wip/base.git" "${who[@]}" tag -a -m v8 v8 "$sha"
  git -C "$wip/base.git" branch dev "$sha"

  # The LY-01 project; base modes (LY-06) are set per test in setup_fixture
  p=$wip/project
  mkdir -p "$p/mnt-home" "$p/mnt-workspaces/worktrees" "$p/sbx-local"
  printf '# test marker\n' | with_name demo >"$p/sbxctr.toml"
  printf 'mnt-home\nsbx-base\nsbx-local\n' >"$p/.hidden"
  printf '# sbxctr shadows\n' >"$p/sbx-local/SHADOWS"
  copy_base "$wip/checkout" "$p/sbx-base"
  write_manifest "$p/sbx-base" v8 "$tpl/base.git" v8 "$sha"
  demo=$p/mnt-workspaces/demo
  make_workspace_repo "$demo" https://github.com/acme/widgets.git \
    'Test User' test@example.com
}

# Copies what a fetch takes from the repo folder $1 into the new folder $2
# (SY-03 step 3, LY-02): the regular files directly in sbx-base/, and images/
copy_base() {
  mkdir -p "$2"
  find "$1/sbx-base" -maxdepth 1 -type f -exec cp {} "$2/" \;
  cp -a "$1/images" "$2/images"
}

# Git repo $1 with origin $2, identity $3 <$4>, relative worktrees on, and
# one commit, as a repo in mnt-workspaces/ looks after a first up (WS-04)
make_workspace_repo() {
  git init -q -b main "$1"
  git -C "$1" remote add origin "$2"
  git -C "$1" config user.name "$3"
  git -C "$1" config user.email "$4"
  git -C "$1" config worktree.useRelativePaths true
  echo "${1##*/}" >"$1/README"
  git -C "$1" add README
  git -C "$1" commit -q -m init
}

# Copies the template project to $TMP/_demo (LY-01) and starts the test
# there, with the stubs first on PATH and HOME and XDG_* in the test's temp
# dir; exports SCRIPT (SBXCTR_BIN as sbxctr.sh in $TMP/bin), DEMO, BASE
# (sbx-base), LOCAL (sbx-local), WS (mnt-workspaces), and SBXCTR_BASE_REPO
# (the template's base.git; private_base_repo makes a writable copy)
setup_fixture() {
  FIXTURE=$BATS_FILE_TMPDIR/fixture
  [ -d "$FIXTURE" ] || {
    echo "setup_fixture: setup_file must call fixture_template" >&2
    return 1
  }
  REAL_GIT=$(command -v git)
  TMP=$(readlink -f "$BATS_TEST_TMPDIR")
  export HOME=$TMP/home NO_COLOR=1
  export XDG_CONFIG_HOME=$HOME/.config XDG_DATA_HOME=$HOME/.local/share
  # Block network clones: test URLs must fail fast, never prompt for credentials
  export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
  CONF=$XDG_CONFIG_HOME/sbxctr/config.toml
  mkdir -p "$HOME"
  # install detects the completion shell from SHELL (IM-07); a neutral value
  # keeps tests from writing completion files unless they ask for it
  export SHELL=/bin/sh
  # OUT-04: auto takes the plain form on a dumb terminal
  export TERM=xterm
  # nothing of the caller's environment may reach a test
  local v
  for v in $(compgen -e | grep -E '^(SBX|STUB_|COMPOSE_|AGENT_|DOCKER_)' |
    grep -vx SBXCTR_BIN); do
    unset "$v"
  done
  unset BASH_COMPLETION_USER_DIR

  FIX_COMMIT=$(<"$FIXTURE/commit")
  BASE_REPO=$FIXTURE/base.git
  export SBXCTR_BASE_REPO=$BASE_REPO
  # most tests look at the proxy of one project; those of sbxctr-shared.bats
  # unset this for the default, the shared proxy (AD-103)
  export SBXCTR_PROXY_MODE=dedicated
  mkdir -p "$TMP/bin"
  cp "$SBXCTR_BIN" "$TMP/bin/sbxctr.sh"
  SCRIPT=$TMP/bin/sbxctr.sh
  # The base snapshot of the fixture is release v8, so the program is too: the
  # tests do not depend on the repository version, which can be a dev build
  set_version 8
  DEMO=$TMP/_demo
  BASE=$DEMO/sbx-base
  LOCAL=$DEMO/sbx-local
  WS=$DEMO/mnt-workspaces
  PROJFILE=$DEMO/sbxctr.toml
  cp -a "$FIXTURE/project" "$DEMO"
  base_lock
  export SCRIPT DEMO BASE LOCAL WS

  # short, as macOS allows only 104 bytes for the path of a socket
  export STUB_LOG=$TMP/stub.log XDG_RUNTIME_DIR=$BATS_RUN_TMPDIR/$BATS_SUITE_TEST_NUMBER.r
  : >"$STUB_LOG"
  mkdir -p "$XDG_RUNTIME_DIR" "$TMP/stubs"
  cp -a "$FIXTURE/stubs/." "$TMP/stubs/"
  export PATH="$TMP/stubs:$PATH"
  cd "$DEMO" || return 1
}

# For teardown: sbx-base/ is read-only (LY-06); without write permission a
# non-root bats run could not remove the temp dir
teardown_fixture() {
  [ -z "${TMP-}" ] || chmod -R u+w "$TMP" 2>/dev/null || true
}

# --- base snapshot, shadows, and keys ---

# Writes <dir>/MANIFEST (MF-01) for folder $1: version $2, source $3, ref
# $4, and commit $5; one file record per regular file below the folder
# (base files and images/...), sorted by path in the C locale
# shellcheck disable=SC2094 # find skips MANIFEST, the file it writes
write_manifest() {
  local dir=$1 f
  {
    printf '# sbxctr base manifest\nformat\t1\nversion\t%s\nsource\t%s\n' "$2" "$3"
    printf 'ref\t%s\ncommit\t%s\n' "$4" "$5"
    while IFS= read -r f; do
      printf 'file\t%s\t%s\n' "$(sha_of "$dir/$f")" "$f"
    done < <(find "$dir" -type f ! -path "$dir/MANIFEST" -printf '%P\n' |
      LC_ALL=C sort)
  } >"$dir/MANIFEST"
}

# The lowercase hex sha256 of file $1
sha_of() {
  local s
  s=$(sha256sum <"$1")
  echo "${s%% *}"
}

# The value of the first record $1 of the MANIFEST in folder $2 (default
# sbx-base/)
manifest_value() {
  awk -F '\t' -v r="$1" '$1 == r { print $2; exit }' "${2:-$BASE}/MANIFEST"
}

# The paths of the file records of the MANIFEST in folder $1 (default
# sbx-base/), one per line
manifest_files() {
  awk -F '\t' '$1 == "file" { print $3 }' "${1:-$BASE}/MANIFEST"
}

# Makes sbx-base/ writable, for tests that edit the base on purpose
base_unlock() {
  chmod u+w "$BASE"
  find "$BASE" -type f -exec chmod u+w {} +
}

# Modes of LY-06: files 0444, the folder 0555
base_lock() {
  find "$BASE" -type f -exec chmod 0444 {} +
  chmod 0555 "$BASE"
}

# Appends line $2 to the base file $1, so its hash no longer matches
edit_base() {
  base_unlock
  printf '%s\n' "$2" >>"$BASE/$1"
  base_lock
}

# Removes the base file $1 (as if it were gone upstream; MANIFEST unchanged)
remove_base() {
  base_unlock
  rm -f "$BASE/$1"
  base_lock
}

# Rewrites sbx-base/MANIFEST for the current files; the arguments are those
# of write_manifest after the folder (version, source, ref, commit); missing
# ones keep the current values
# shellcheck disable=SC2120 # the .bats files pass arguments
rewrite_manifest() {
  local ver=${1:-$(manifest_value version)} src=${2:-$(manifest_value source)}
  local ref=${3:-$(manifest_value ref)} commit=${4:-$(manifest_value commit)}
  base_unlock
  write_manifest "$BASE" "$ver" "$src" "$ref" "$commit"
  base_lock
}

# Does what SH-02 specifies for base file $1, without the script: copies it
# to sbx-local/ (0644) and sbx-local/.ancestor/, and writes the SHADOWS
# record (source and commit from MANIFEST)
make_shadow() {
  local f=$1 src commit tab=$'\t'
  mkdir -p "$LOCAL/.ancestor"
  cp "$BASE/$f" "$LOCAL/$f"
  cp "$BASE/$f" "$LOCAL/.ancestor/$f"
  chmod 0644 "$LOCAL/$f" "$LOCAL/.ancestor/$f"
  src=$(manifest_value source)
  commit=$(manifest_value commit)
  {
    grep -v -e '^#' -e '^$' -e "^$f$tab" "$LOCAL/SHADOWS" || true
    printf '%s\t%s\t%s\t%s\n' "$f" "$src" "$commit" \
      "$(sha_of "$LOCAL/.ancestor/$f")"
  } | LC_ALL=C sort >"$TMP/shadows.new"
  { printf '# sbxctr shadows\n'; cat "$TMP/shadows.new"; } >"$LOCAL/SHADOWS"
  rm -f "$TMP/shadows.new"
}

# The SHADOWS records, without comments and empty lines
shadow_records() {
  grep -v -e '^#' -e '^$' "$LOCAL/SHADOWS" || true
}

# Sets key $3 to the string $4 in section [$2] of TOML file $1: replaces the
# key in that section, or adds the section at the end
set_key_in() {
  local file=$1 sec="[$2]" key=$3 line
  line="$3 = \"$4\""
  [ -f "$file" ] || { mkdir -p "${file%/*}"; : >"$file"; }
  awk -v sec="$sec" -v key="$key" -v line="$line" '
    $0 == sec { print; print line; done = 1; insec = 1; next }
    /^\[/ { insec = 0 }
    insec && index($0, key " =") == 1 { next }
    { print }
    END { if (!done) { print sec; print line } }' "$file" >"$file.new"
  mv "$file.new" "$file"
}

# Copies the TOML text on stdin with the line name = "$1" (WS-07) at the end
# of its last [project] section, or of a new one at the end of the file, so
# the lines before it keep their numbers; text that sets a name is unchanged
with_name() {
  awk -v line="name = \"$1\"" '
    /^\[/ { insec = ($0 ~ /^\[ *project *\]/) }
    insec { at = NR }
    insec && /^name *=/ { set = 1 }
    { l[NR] = $0 }
    END {
      if (!at && !set) { l[++NR] = "[project]"; at = NR }
      for (i = 1; i <= NR; i++) { print l[i]; if (i == at && !set) print line }
    }'
}

# set_key <section> <key> <value>: in the project file sbxctr.toml
set_key() {
  set_key_in "$PROJFILE" "$@"
}

# set_user_key <section> <key> <value>: in the user file config.toml
set_user_key() {
  set_key_in "$CONF" "$@"
}

# Appends line $2 to the base file $1 and rewrites MANIFEST to match, as if
# an update had changed the file (source, version, and commit stay)
change_base() {
  edit_base "$1" "$2"
  rewrite_manifest ''
}

# --- the base repo (SY-02 form 3: a local bare repo) ---

# Switches base_repo to a writable copy of the template's base.git in
# $TMP/base.git; BASE_REPO and SBXCTR_BASE_REPO follow
private_base_repo() {
  [ "$BASE_REPO" != "$TMP/base.git" ] || return 0
  cp -a "$FIXTURE/base.git" "$TMP/base.git"
  BASE_REPO=$TMP/base.git
  export SBXCTR_BASE_REPO=$BASE_REPO
}

# base_change <branch> <shell code>: runs the code in a work tree of the
# private base repo at the head of <branch> (a new branch starts at main),
# commits the result, and pushes it; NEW_SHA is the new commit
base_change() {
  local b=$1 w=$TMP/base-work
  private_base_repo
  [ -d "$w" ] || git clone -q "$BASE_REPO" "$w"
  git -C "$w" fetch -q origin
  if git -C "$w" rev-parse -q --verify "origin/$b" >/dev/null; then
    git -C "$w" checkout -q -B "$b" "origin/$b"
  else
    git -C "$w" checkout -q -B "$b" origin/main
  fi
  (cd "$w" && eval "$2")
  git -C "$w" add -A
  git -C "$w" -c user.name=t -c user.email=t@t commit -q -m "change on $b"
  git -C "$w" push -q origin "HEAD:refs/heads/$b"
  NEW_SHA=$(git -C "$w" rev-parse HEAD)
}

# base_tag <tag> [<commit>]: adds the lightweight tag <tag> at <commit>
# (default NEW_SHA) to the private base repo
base_tag() {
  private_base_repo
  git -C "$BASE_REPO" tag "$1" "${2:-$NEW_SHA}"
}

# Tag v9 of the base repo: main plus a line '# v9' in sbx-base/other.conf,
# selected with env SBXCTR_BASE_REF=v9 (the default ref is v8); NEW_SHA is
# its commit
release_v9_base() {
  base_change main 'printf "# v9\n" >>sbx-base/other.conf'
  base_tag v9
  export SBXCTR_BASE_REF=v9
}

# A 40-hex fake commit sha derived from $1
fake_sha() {
  local s
  s=$(printf '%s' "$1" | sha1sum)
  echo "${s%% *}"
}

# Gives the program version $1; $2 is its file when it is not $SCRIPT. The
# binary for these tests reads the version from the environment (feature
# test-hooks); the Bash script holds it
set_version() {
  export SBXCTR_TEST_VERSION=$1
  ! is_script || sed -i "s/^readonly VERSION=.*\$/readonly VERSION=$1/" "${2:-$SCRIPT}"
}

# Gives $SCRIPT the version of the repository back, which setup pins, and sets
# REPO_VERSION to it
repo_version() {
  if is_script; then
    REPO_VERSION=$(sed -n 's/^readonly VERSION=//p' "$SBXCTR_BIN")
    set_version "$REPO_VERSION"
  else
    REPO_VERSION=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$BATS_TEST_DIRNAME/../Cargo.toml")
  fi
  unset SBXCTR_TEST_VERSION
}

# True when $REPO_VERSION is that of a release, not a tagged one such as
# 10.0.0-dev; the Bash script has whole numbers
repo_is_release() {
  [[ $REPO_VERSION =~ ^[0-9]+(\.[0-9]+\.[0-9]+)?$ ]]
}

# --- running the script ---

# Runs the script with stdout in $output and stderr in $stderr
sbx() {
  run --separate-stderr "$SCRIPT" "$@"
}

# The entries of folder $1 (also hidden ones), sorted, on one line
entries() {
  (cd "$1" && find . -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort | tr '\n' ' ')
}

# Escapes the ERE special characters of $1
re_escape() {
  sed 's/[][\.*^$+?(){}|/]/\\&/g' <<<"$1"
}

# --- status lines (OUT-01 to OUT-10 of docs/spec-cli.md) ---

# Escapes the ERE special characters of $1; unlike re_escape it keeps '/',
# which GNU grep 3.8 and later warn about when escaped
# shellcheck disable=SC2001 # a bracket class, not a plain substitution
ere() {
  sed 's/[][\.*^$+?(){}|]/\\&/g' <<<"$1"
}

# Fails unless stdout has the plain status line $1 (OUT-01), with the hint $2
# if given; no line shows an elapsed time (OUT-03, O77)
output_has_status() {
  grep -Fxq -- "$1" <<<"$output" || {
    printf 'stdout lacks the status line: %s\nstdout:\n%s\n' "$1" "$output" >&2
    return 1
  }
  (($# < 2)) || next_hint "$1" "$2" "$output"
}

# Fails unless the first hint line after line $1 of text $3 is "hint: $2";
# lines between them share this hint (HN-07)
next_hint() {
  local got
  got=$(L=$1 awk 'p && /^hint: / { print; exit } $0 == ENVIRON["L"] { p = 1 }' <<<"$3")
  [ "$got" = "hint: $2" ] || {
    printf 'after "%s"\nwant: hint: %s\ngot:  %s\ntext:\n%s\n' "$1" "$2" "$got" "$3" >&2
    return 1
  }
}

# Fails unless stderr has the warning $1 and its hint is $2 (HN-01, HN-07)
warned() {
  stderr_has_line "sbxctr.sh: warning: $1" &&
    next_hint "sbxctr.sh: warning: $1" "$2" "$stderr"
}

# Fails unless stdout has the status lines $@ (as output_has_status reads
# them) in this order
assert_status_order() {
  local l last=0 n
  for l in "$@"; do
    n=$(grep -Fxn -- "$l" <<<"$output" | head -n 1 | cut -d: -f1)
    [[ -n $n && $n -gt $last ]] || {
      printf 'status line missing or out of order: %s\nstdout:\n%s\n' "$l" "$output" >&2
      return 1
    }
    last=$n
  done
}

# Fails unless stdout has an error status line (OUT-01, OUT-08, OUT-10)
# "<subject> Error <details>" for the problem text $1 of the rule: <details>,
# "<subject> <details>", "<subject>: <details>", or "<subject>:<details>"
# must be $1, so the rule may put any leading part of the text (such as a
# file, or a file and its line number) into the subject column. With $2, the
# hint of the line must be $2 (OUT-08)
output_has_error() {
  error_match "$1" '' "${2-}"
}

# Like output_has_error, but the text only has to start with $1
output_has_error_start() {
  error_match "$1" '*' "${2-}"
}

# The matcher of output_has_error: text $1, then '' (whole) or '*' (start),
# and hint $3, if any
error_match() {
  local l s d w=$1 tail=$2 found=0
  while IFS= read -r l; do
    [[ $l =~ ^(.+)\ Error\ (.+)$ ]] || continue
    s=${BASH_REMATCH[1]} d=${BASH_REMATCH[2]}
    if [ -z "$tail" ]; then
      [[ $d == "$w" || "$s $d" == "$w" || "$s: $d" == "$w" || "$s:$d" == "$w" ]] && found=1
    else
      [[ $d == "$w"* || "$s $d" == "$w"* || "$s: $d" == "$w"* || "$s:$d" == "$w"* ]] &&
        found=1
    fi
    ((found)) || continue
    [ -z "$3" ] || next_hint "$l" "$3" "$output"
    return
  done <<<"$output"
  printf 'stdout lacks the Error status line for: %s\nstdout:\n%s\n' "$w" "$output" >&2
  return 1
}

# Fails if a line of $2 (default stdout) matches the ERE $1; a bare
# "! grep" does not fail a bats test unless it is the last command
lacks_line_re() {
  local text=${2-$output}
  if grep -Eq -- "$1" <<<"$text"; then
    printf 'unexpected line matching %s:\n%s\n' "$1" "$(grep -E -- "$1" <<<"$text")" >&2
    return 1
  fi
}

# The number of error status lines on stdout (plain form: " Error ")
error_count() {
  grep -c -- ' Error ' <<<"$output" || true
}

# Fails if a stdout line carries the program prefix (OUT-07)
no_prog_prefix() {
  if grep -q '^sbxctr\.sh: ' <<<"$output"; then
    printf 'status line with the program prefix\nstdout:\n%s\n' "$output" >&2
    return 1
  fi
}

# Fails if $1 holds an escape code
no_escape() {
  [[ $1 != *$'\e'* ]] || {
    printf 'unexpected escape code in: %q\n' "$1" >&2
    return 1
  }
}

# Fails if stdout holds an SGR (color) escape code; the line erase \e[2K of
# the tty form (OUT-03) is not a color
no_color_codes() {
  local re=$'\e''\[[0-9;]*m'
  [[ ! $output =~ $re ]] || {
    printf 'unexpected color code in: %q\n' "$output" >&2
    return 1
  }
}

# Prints an ERE for path $1 in a table cell: whole, or cut at its start
# (OUT-12) with at least its last 25 characters. The temp folders of macOS are
# so long that paths below them do not fit in 120 columns
cell_ere() {
  local tail=$1
  ((${#1} <= 25)) || tail=${1: -25}
  printf '(%s|\.\.\.[^ ]*%s)' "$(ere "$1")" "$(ere "$tail")"
}

# Prints stdout of the tty form (OUT-01, OUT-03) as the terminal shows it:
# per line only the part after the last \r (a working line that a status
# line erased), and without a trailing \r of a pseudo terminal. macOS script
# writes "^D" and two backspaces before the first line (see run_tty_clean)
tty_lines() {
  local l
  while IFS= read -r l; do
    l=${l//'^D'$'\b\b'/}
    l=${l%$'\r'}
    l=${l##*$'\r'}
    l=${l#$'\e[2K'}
    printf '%s\n' "$l"
  done <<<"$output"
}

# Fails unless the tty status lines of stdout (" <glyph> <object>  <Status>
# ...") line up (OUT-01): every status word starts in the column after the
# widest object plus two spaces, and every details text in the column after
# the widest status word plus two spaces; status words and details are
# separated by two or more spaces, words inside them by one
assert_tty_columns() {
  local l rest obj tail st det n=0 wobj=0 col='' dcol=''
  local -a objs=() cols=() dcols=()
  while IFS= read -r l; do
    [[ $l =~ ^\ (✔|✘|!|-)\ (.+)$ ]] || continue
    rest=${BASH_REMATCH[2]}
    [[ $rest =~ ^([^ ]+( [^ ]+)*)(\ \ +)([^ ].*)$ ]] || {
      echo "no status column: '$l'" >&2
      return 1
    }
    obj=${BASH_REMATCH[1]}
    objs+=("$obj")
    cols+=($((${#obj} + ${#BASH_REMATCH[3]})))
    tail=${BASH_REMATCH[4]}
    ((${#obj} <= wobj)) || wobj=${#obj}
    if [[ $tail =~ ^([^ ]+( [^ ]+)*)(\ \ +)([^ ].*)$ ]]; then
      st=${BASH_REMATCH[1]}
      dcols+=($((${#st} + ${#BASH_REMATCH[3]})))
    fi
    n=$((n + 1))
  done < <(tty_lines)
  ((n > 0)) || { echo "no tty status line: $output" >&2; return 1; }
  for col in "${cols[@]}"; do
    ((col == wobj + 2)) || {
      printf 'status column %s, want %s (widest object + 2)\n%s\n' "$col" \
        $((wobj + 2)) "$(tty_lines)" >&2
      return 1
    }
  done
  for dcol in ${dcols[@]+"${dcols[@]}"}; do
    ((dcol == dcols[0])) || {
      printf 'details columns differ: %s\n%s\n' "${dcols[*]}" "$(tty_lines)" >&2
      return 1
    }
  done
}

# --- stubs ---

# The podman stub keeps the containers of a test in $STUB_LOG.ctr/c/<name>/ with
# the files args (the arguments of podman create, one per line), running, and one
# label.<name> per label; they last across the commands of a test. Each call is
# logged as "podman <arguments>" in $STUB_LOG. What a test can change:
#   STUB_PROXY_HEALTH   words consumed one per health check of the proxy
#                       (starting, unhealthy, healthy); the last one repeats;
#                       default healthy
#   STUB_NO_IMAGE       words: images that are not on this machine until a pull or
#                       build; "*" for all
#   STUB_LOCAL_SALT     as STUB_DIGEST_SALT, for the digest that an image on this
#                       machine has until a pull
#   STUB_IMAGE_SALT     changes the ID of every image, as a rebuild does
#   STUB_PULLED         "<image>" words that podman events shows as pulled in time
#   STUB_FAIL           words of subcommands that fail, for example "start"; the
#                       word "create:agent" fails only for that container, and
#                       "network:agent" for the creation of that network
#   STUB_PS_DIRS        the project folders in the labels of the containers, one
#                       per line, in place of the real ones (CM-11)
#   STUB_WALLS          a jq filter over the output of podman inspect
#   STUB_NET            the same for podman network inspect
#   STUB_RUNTIME        the runtime of each new container, whatever was asked for
#   STUB_NO_RUNTIME     words: runtimes that podman does not find
#   STUB_LIBKRUN        empty: krun was built without libkrun
#   STUB_KRUN_VERSION   its version, default 1.32
#   STUB_PROBE_RC       124: a proxy in a microVM does not answer
#   STUB_PID            the process of a running container; $SBXCTR_ROOT/proc/<pid>
#                       proves its runtime
#   STUB_EXEC_OUT, STUB_EXEC_RC  output (default: a current Git) and status of
#                       podman exec
#   STUB_PARSE_RC       status of `squid -k parse`
#   STUB_HOLD           words of hold points (create, start, stop); the stub
#                       touches $TMP/held and waits for $TMP/release
#   STUB_PODMAN_CLIENT, STUB_PODMAN_SERVER  versions, default 6.2.1; an empty
#                       server does not answer
#   STUB_CREATED        words "<digest>=<time>" for podman manifest inspect; other
#                       images have no build date
#   STUB_MACHINE_STATE, STUB_MACHINE_SOCK  podman machine inspect
# `systemctl --user start podman.socket` starts a small server at the socket of
# Podman (RD-01). Its digest of <ref> is sha256:<sha256 of <ref>$STUB_DIGEST_SALT>
# (see stub_digest); $STUB_RESOLVE_ERR is its error instead. uname prints
# $STUB_UNAME (default Linux). sleep and `date +%s` share a fake clock
# ($STUB_LOG.sleep lists the sleeps), so loops must not use $SECONDS
write_stubs() {
  local real_sleep real_date
  real_sleep=$(command -v sleep)
  real_date=$(command -v date)
  cat >"$1/_stublib.bash" <<STUB
# shellcheck shell=bash
REAL_SLEEP=$real_sleep
REAL_DATE=$real_date
STUB
  cat >>"$1/_stublib.bash" <<'STUB'
ctr=$STUB_LOG.ctr
mkdir -p "$ctr/c"

# Blocks while the hold point $1 is named in STUB_HOLD; the signal that
# interrupts a test's command kills this loop
stub_hold() {
  local i
  [[ " ${STUB_HOLD-} " == *" $1 "* ]] || return 0
  # bash forgets a Ctrl-C that comes while a sleep ends by itself
  trap 'trap - INT; kill -INT $$' INT
  echo "$1 $$" >"${STUB_LOG%/*}/held"
  for ((i = 0; i < 600; i++)); do
    [ ! -e "${STUB_LOG%/*}/release" ] || return 0
    "$REAL_SLEEP" 0.05
  done
  echo "stub: hold $1 was never released" >&2
  exit 99
}

# Prints the next word of STUB_PROXY_HEALTH
proxy_health_next() {
  local -a w
  local n=0
  read -ra w <<<"${STUB_PROXY_HEALTH:-healthy}"
  [ ! -f "$ctr/proxy.n" ] || n=$(<"$ctr/proxy.n")
  echo $((n + 1)) >"$ctr/proxy.n"
  ((n < 500)) || { echo "stub: too many proxy checks" >&2; exit 97; }
  echo "${w[n]:-${w[-1]}}"
}
STUB
  cat >"$1/podman" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
echo "podman $*" >>"$STUB_LOG"
[ "${1-}" != --version ] || { echo "podman version ${STUB_PODMAN_CLIENT:-6.2.1}"; exit 0; }
# options of podman itself
runtime='' flags=''
while [[ ${1-} == --runtime* ]]; do
  case $1 in --runtime=*) runtime=${1#*=} ;; *) flags+=" ${1#*=}" ;; esac
  shift
done
sub=${1-}
shift || true
last=${*: -1}
fail() { echo "Error: $1" >&2; exit 125; }
failing() { [[ " ${STUB_FAIL-} " == *" $1 "* ]]; }
known() { [ -d "$ctr/c/$last" ] || fail "no container with name or ID \"$last\" found: no such container"; }
# an ID stands for itself
image_id() { [[ ! $1 =~ ^[0-9a-f]{64}$ ]] || { echo "$1"; return; }; printf '%s%s' "$1" "${STUB_IMAGE_SALT-}" | sha256sum | cut -c1-64; }
image_here() {
  [ ! -e "$ctr/image.$(image_id "$1")" ] || return 0
  [[ " ${STUB_NO_IMAGE-} " != *" $1 "* && ${STUB_NO_IMAGE-} != '*' ]]
}
# without rights, runsc needs both flags at each start
runsc_flags() {
  [ "$(<"$ctr/c/$last/runtime")" != runsc ] || [ "$flags" = ' ignore-cgroups overlay2=none' ] ||
    fail 'OCI runtime error: runsc: creating container: systemd error: Interactive authentication required.'
}
! failing "$sub" || fail "stub: $sub failed"
case $sub in
  version)
    [ -n "${STUB_PODMAN_SERVER-6.2.1}" ] || fail 'unable to connect'
    echo "${STUB_PODMAN_SERVER-6.2.1}" ;;
  manifest)
    created=''
    for a in ${STUB_CREATED-}; do
      [[ $last != *"@${a%%=*}" ]] || created=${a#*=}
    done
    jq -n --arg c "$created" '{manifests: [
      {platform: {os: "unknown", architecture: "unknown"},
        annotations: {"org.opencontainers.image.created": "1999-01-01T00:00:00Z"}},
      {platform: {os: "linux", architecture: "amd64"}} +
        if $c == "" then {} else {annotations: {"org.opencontainers.image.created": $c}} end]}' ;;
  machine)
    case $* in
      *State*) printf '%s\n' "${STUB_MACHINE_STATE-running}" ;;
      *PodmanSocket*) printf '%s\n' "${STUB_MACHINE_SOCK-/tmp/podman-machine.sock}" ;;
    esac ;;
  events)
    for i in ${STUB_PULLED-}; do echo "$i"; done ;;
  image)
    image_here "$last" || fail "$last: image not known"
    if [[ $* == *RepoDigests* ]]; then
      # the digest of the last pull, else that of $STUB_LOCAL_SALT
      d=$ctr/digest.$(printf %s "$last" | sha256sum | cut -c1-64)
      [ -e "$d" ] || printf '%s' "$last${STUB_LOCAL_SALT-}" | sha256sum | cut -c1-64 >"$d"
      echo "${last%:*}@sha256:$(<"$d")"
      exit 0
    fi
    image_id "$last" ;;
  pull)
    : >"$ctr/image.$(image_id "$last")"
    printf '%s' "$last${STUB_DIGEST_SALT-}" | sha256sum | cut -c1-64 \
      >"$ctr/digest.$(printf %s "$last" | sha256sum | cut -c1-64)" ;;
  build)
    while (($# > 1)); do
      [ "$1" != --tag ] || : >"$ctr/image.$(image_id "$2")"
      shift
    done ;;
  network)
    case $1 in
      create)
        ! failing "network:${last##*.}" || fail 'stub: network create failed'
        [ ! -e "$ctr/net.$last" ] || exit 0
        n=$(cat "$ctr"/net.* 2>/dev/null | grep -c .)
        printf '%s ' "10.89.$n.0/24" "$@" >"$ctr/net.$last"
        echo >>"$ctr/net.$last" ;;
      inspect)
        read -ra o <"$ctr/net.$last"
        jq -n --arg subnet "${o[0]}" --arg all " ${o[*]} " '[{driver: "bridge", subnets: [{subnet: $subnet}],
          ipv6_enabled: false, internal: ($all | contains(" --internal ")),
          dns_enabled: ($all | contains(" --disable-dns ") | not),
          options: (if $all | contains(" --opt=isolate=strict ") then {isolate: "strict"} else {} end),
          labels: {"sbxctr.project": ($all | capture("--label=sbxctr.project=(?<p>[^ ]*)").p)}}]' |
          jq "${STUB_NET:-.}" ;;
      ls)
        for f in "$ctr"/net.*; do
          [ ! -e "$f" ] || ! grep -q -- "--label=${last#--filter=label=} " "$f" || echo "${f##*/net.}"
        done ;;
      rm) rm "$ctr/net.$last" ;;
      connect | disconnect)
        known
        cmd=$1 ip=''
        [[ $2 != --ip=* ]] || { ip=:ip=${2#*=}; shift; }
        [[ $2 != --mac-address=* ]] || { ip+=,mac=${2#*=}; shift; }
        [ -e "$ctr/net.$2" ] || fail "unable to find network with name or ID $2: network not found"
        ! failing "$cmd" || fail "stub: network $cmd failed"
        f=$ctr/c/$last/args
        if [ "$cmd" = connect ]; then
          ! grep -q "^--network=$2\(:\|$\)" "$f" || fail "container is already connected to network $2"
          echo "--network=$2$ip" >>"$f"
        else
          sed -i "/^--network=$2\(:\|$\)/d" "$f"
        fi ;;
    esac ;;
  volume)
    # a folder per volume in memory; it is empty while no proxy runs
    v=$ctr/vol.$last
    [ "$1" != import ] || v=$ctr/vol.$2
    case $1 in
      create)
        [ ! -d "$v" ] || exit 0
        mkdir -p "$v/files"
        printf '%s ' "$@" >"$v/args" ;;
      inspect)
        jq -n --arg all " $(<"$v/args") " '[{Driver: "local",
          Labels: {"sbxctr.project": ($all | capture("--label=sbxctr.project=(?<p>[^ ]*)").p)},
          Options: {type: ($all | capture("--opt=type=(?<t>[^ ]*)").t), o: ($all | capture("--opt=o=(?<o>[^ ]*)").o)}}]' |
          jq "${STUB_VOLUME:-.}" ;;
      ls)
        for d in "$ctr"/vol.*/; do
          d=${d%/}
          [ ! -e "$d" ] || ! grep -q -- "--label=${last#--filter=label=} " "$d/args" || echo "${d##*/vol.}"
        done ;;
      rm) ! failing volume:rm || fail 'stub: volume rm failed'; rm -r "$v" ;;
      import)
        [ -d "$v" ] || fail "no such volume $2"
        # Podman says nothing when the volume is not mounted
        [ -e "$ctr/c/${2%.credentials*}/running" ] || { cat >/dev/null; exit 0; }
        tar -xf - -C "$v/files" ;;
      export)
        [ -d "$v" ] || fail "no such volume $last"
        tar -cf - -C "$v/files" . ;;
    esac ;;
  create)
    stub_hold create
    name='' image=''
    for a in "$@"; do
      case $a in --name=*) name=${a#*=} ;; esac
    done
    role=${name%.new} role=${role##*.}
    ! failing "create:$role" || fail "stub: create failed"
    [ ! -d "$ctr/c/$name" ] || fail "the container name \"$name\" is already in use"
    mkdir "$ctr/c/$name"
    printf '%s\n' "$@" >"$ctr/c/$name/args"
    for a in "$@"; do
      case $a in
        --label=*) a=${a#*=}; printf '%s' "${a#*=}" >"$ctr/c/$name/label.${a%%=*}" ;;
        --) image=next ;;
        *) [ "$image" != next ] || image=$a ;;
      esac
    done
    echo "${STUB_RUNTIME:-${runtime:-crun}}" >"$ctr/c/$name/runtime"
    image_id "$image" >"$ctr/c/$name/image" ;;
  update)
    known
    shift $(($# > 1 ? 0 : 1))
    env=$ctr/c/$last/env
    touch "$env"
    for a in "$@"; do
      case $a in
        --env=*) a=${a#--env=}; sed -i.bak "/^${a%%=*}=/d" "$env"; printf '%s\n' "$a" >>"$env" ;;
        --unsetenv=*) sed -i.bak "/^${a#--unsetenv=}=/d" "$env" ;;
      esac
    done ;;
  inspect)
    known
    case $* in
      *'{{.OCIRuntime}}'*) cat "$ctr/c/$last/runtime"; exit 0 ;;
      *'{{json .Config.Cmd}}'*) sed '1,/^--$/d' "$ctr/c/$last/args" | tail -n +2 | jq -Rnc '[inputs]'; exit 0 ;;
      *'{{.State.Running}}'*) [ -e "$ctr/c/$last/running" ] && echo true || echo false; exit 0 ;;
      *'{{.State.Pid}}'*) [ -e "$ctr/c/$last/running" ] && echo "${STUB_PID:-4242}" || echo 0; exit 0 ;;
    esac
    # the variables of the agent, as one list
    if [[ $* == *.Config.Env* ]]; then
      { echo PATH=/bin; sed -n 's/^--env=//p' "$ctr/c/$last/args"; cat "$ctr/c/$last/env" 2>/dev/null; } | jq -Rnc '[inputs]'
      exit 0
    fi
    [[ $* != *'{{.Image}}'* ]] || { cat "$ctr/c/$last/image"; exit 0; }
    f=$ctr/c/$last/args
    opt() { sed -n "s/^--$1=//p" "$f" | head -n 1; }
    has() { grep -qx -- "--$1" "$f" && echo true || echo false; }
    # the mounts as inspect shows them
    mounts=$(sed -n 's/^--mount=type=bind,source=\([^,]*\),target=\([^,]*\)\(.*\)/\1\t\2\t\3/p' "$f" |
      jq -Rn '[inputs | split("\t") | {Type: "bind", Name: "", Source: .[0], Destination: .[1], RW: (.[2] | contains(",ro") | not)}]')
    mounts=$(sed -n 's/^--mount=type=volume,source=\([^,]*\),target=\([^,]*\)\(.*\)/\1\t\2\t\3/p' "$f" |
      jq -Rn --argjson binds "$mounts" '$binds + [inputs | split("\t") | {Type: "volume", Name: .[0], Source: "/volumes", Destination: .[1], RW: (.[2] | contains(",ro") | not)}]')
    [ "$(opt cap-drop)" = all ] && caps='[]' || caps='["CAP_CHOWN"]'
    jq -n --arg runtime "$(<"$ctr/c/$last/runtime")" --arg image "$(<"$ctr/c/$last/image")" --argjson caps "$caps" --arg user "$(opt user)" \
      --argjson nets "$(sed -n 's/^--network=//p' "$f" |
        jq -Rn '[inputs | sub(",mac=.*"; "") | split(":ip=") | {(.[0]): {IPAddress: (.[1] // "10.89.0.9")}}] | add // {}')" --arg sec "$(opt security-opt)" --argjson ro "$(has read-only)" \
      --argjson mounts "$mounts" --arg userns "$(opt userns)" \
      '[{Image: $image, OCIRuntime: $runtime, EffectiveCaps: $caps, BoundingCaps: $caps, Config: {User: $user}, Mounts: $mounts,
        NetworkSettings: {Networks: $nets},
        HostConfig: {NetworkMode: "bridge", Privileged: false, ReadonlyRootfs: $ro, SecurityOpt: [$sec],
          PidMode: "private", IpcMode: "shareable", Devices: [],
          UsernsMode: (if $userns == "host" then "" else "private" end)}}]' |
      jq "${STUB_WALLS:-.}" ;;
  ps)
    want='' role='' ca='' names=''
    for a in "$@"; do
      case $a in
        --filter=label=sbxctr.project=*) want=${a##*=} ;;
        --filter=label=sbxctr.role=*) role=${a##*=} ;;
        --filter=label=sbxctr.ca=*) ca=${a##*=} ;;
        --filter=name=*) names=${a#--filter=name=} ;;
        --format=*) form=${a#*=} ;;
      esac
    done
    [[ $form != table* ]] || { echo 'NAMES  IMAGE'; form=table; }
    if [[ $form == *root* ]] && [ -n "${STUB_PS_DIRS-}" ]; then
      printf '%s\n' "$STUB_PS_DIRS"
      exit 0
    fi
    # all agents, with their state
    if [[ $role == agent && $form == *State* ]]; then
      for d in "$ctr"/c/*/; do
        [ "$(cat "$d/label.sbxctr.role" 2>/dev/null)" = agent ] || continue
        [ -e "$d/running" ] && state=running || state=exited
        echo "$(basename "$d")|$state"
      done
      exit 0
    fi
    if [ -n "$names" ]; then
      for d in "$ctr"/c/*/; do basename "$d"; done | grep -E "$names"
      exit 0
    fi
    # the running containers with a role and a CA, of all projects
    if [ -n "$role" ]; then
      for d in "$ctr"/c/*/; do
        [ -e "$d/running" ] || continue
        [ "$(cat "$d/label.sbxctr.role") $(cat "$d/label.sbxctr.ca")" != "$role $ca" ] || basename "$d"
      done
      exit 0
    fi
    for d in "$ctr"/c/*/; do
      [ -e "$d/args" ] && [ "$(cat "$d/label.sbxctr.project" 2>/dev/null)" = "$want" ] || continue
      state=exited
      [ ! -e "$d/running" ] || state=running
      case $form in
        table) basename "$d" ;;
        *root*) cat "$d/label.sbxctr.root"; echo ;;
        *) printf '%s|%s|%s|%s\n' "$(basename "$d")" $state "$(<"$d/label.sbxctr.config")" "$(<"$d/label.sbxctr.credentials")" ;;
      esac
    done ;;
  start)
    known
    stub_hold start
    runsc_flags
    : >"$ctr/c/$last/running" ;;
  restart) known; runsc_flags ;;
  info)
    [[ " ${STUB_NO_RUNTIME-} " != *" $runtime "* ]] || fail "default OCI runtime \"$runtime\" not found: invalid argument"
    case $runtime in
      krun) printf 'krun|crun version %s\ncommit: c5854df\n+SYSTEMD %s\n' "${STUB_KRUN_VERSION:-1.32}" "${STUB_LIBKRUN-+LIBKRUN}" ;;
      *) printf '%s|%s version release-20261230.0\nspec: 1.2.1\n' "$runtime" "$runtime" ;;
    esac ;;
  stop)
    known
    stub_hold stop
    [[ $last != *.proxy ]] || rm -f "$ctr/vol.$last.credentials"*/files/*
    rm -f "$ctr/c/$last/running" ;;
  rm)
    [[ " $* " != *" --ignore "* ]] || [ -d "$ctr/c/$last" ] || exit 0
    known
    rm -r "$ctr/c/$last" ;;
  rename)
    last=$1
    known
    [ ! -d "$ctr/c/$2" ] || fail "name \"$2\" is in use"
    mv "$ctr/c/$1" "$ctr/c/$2" ;;
  healthcheck)
    word=$(proxy_health_next)
    echo "proxy-health: $word" >>"$STUB_LOG"
    [ "$word" = healthy ] ;;
  container) [ -d "$ctr/c/$last" ] || exit 1 ;;
  run)
    # the question to a proxy in a microVM
    [[ " $* " != *' timeout '*'/dev/tcp/'* ]] || exit "${STUB_PROBE_RC:-0}"
    # Squid names each rule that it reads
    [ -n "${STUB_OLD_IMAGE-}${STUB_PARSE_RC-}" ] ||
      echo 'Processing: acl credential_host dstdomain -n "/config/credential-hosts"' >&2
    exit "${STUB_PARSE_RC:-0}" ;;
  exec)
    # a script of a credential comes through a pipe
    if [ "$1" = -i ]; then
      cat >"$STUB_LOG.script"
      [ -z "${STUB_SCRIPT_HANG-}" ] || exec "$REAL_SLEEP" 60
      [ -z "${STUB_SCRIPT_ERR-}" ] || { printf '%s\n' "$STUB_SCRIPT_ERR" >&2; exit 1; }
      exit 0
    fi
    printf '%s\n' "${STUB_EXEC_OUT-git version 2.53.0}"
    exit "${STUB_EXEC_RC:-0}" ;;
  *) echo "stub: podman $sub is not known" >&2; exit 98 ;;
esac
STUB
  cat >"$1/podman-api.py" <<'STUB'
"""The API of Podman for the lookup of digests; ends after 20 s without a call."""
import hashlib
import json
import os
import re
import socket
import sys

path, salt, error = sys.argv[1:]
s = socket.socket(socket.AF_UNIX)
# a shorter name than the socket itself, which must fit as well
new = os.path.dirname(path) + "/new"
s.bind(new)
s.listen(8)
os.rename(new, path)
s.settimeout(20)
try:
    while True:
        c, _ = s.accept()
        line = c.recv(4096).decode().split("\r\n")[0]
        with open(os.environ["STUB_LOG"], "a") as log:
            print("socket", line, file=log)
        ref = re.fullmatch(r"GET /v1\.41/distribution/(.+)/json HTTP/1\.0", line)
        if error or not ref:
            code, body = "500 Error", {"message": error or "bad request"}
        else:
            digest = hashlib.sha256((ref[1] + salt).encode()).hexdigest()
            code, body = "200 OK", {"Descriptor": {"digest": "sha256:" + digest}}
        c.sendall(f"HTTP/1.0 {code}\r\n\r\n{json.dumps(body)}".encode())
        c.close()
except TimeoutError:
    pass
STUB
  cat >"$1/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"$STUB_LOG"
[[ $* == *"start podman.socket"* ]] || exit 0
sock=$XDG_RUNTIME_DIR/podman/podman.sock
mkdir -p "${sock%/*}"
# a new server for each call, as the variables can change between them
[ ! -f "$STUB_LOG.server" ] || kill "$(<"$STUB_LOG.server")" 2>/dev/null
rm -f "$sock"
python3 "${BASH_SOURCE[0]%/*}/podman-api.py" "$sock" "${STUB_DIGEST_SALT-}" "${STUB_RESOLVE_ERR-}" \
  </dev/null >/dev/null 2>"$STUB_LOG.server-error" 3>&- 4>&- &
echo $! >"$STUB_LOG.server"
for ((i = 0; i < 500; i++)); do
  [ ! -S "$sock" ] || exit 0
  kill -0 $! 2>/dev/null || break
  command -p sleep 0.02
done
echo "stub: no podman socket: $(tail -n 1 "$STUB_LOG.server-error")" >&2
exit 1
STUB
  cat >"$1/uname" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_UNAME:-Linux}"
STUB
  # sleep and date +%s share a fake clock, so waits end fast and
  # deterministically
  cat >"$1/sleep" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
echo "$1" >>"$STUB_LOG.sleep"
n=0
[ ! -f "$ctr/clock" ] || n=$(<"$ctr/clock")
awk -v a="$n" -v b="${1%[smhd]}" 'BEGIN { printf "%d\n", a + b + 0.999 }' >"$ctr/clock"
"$REAL_SLEEP" 0.01
STUB
  cat >"$1/date" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
if [ "$*" = +%s ]; then
  n=0
  [ ! -f "$ctr/clock" ] || n=$(<"$ctr/clock")
  [ -f "$ctr/epoch" ] || "$REAL_DATE" +%s >"$ctr/epoch"
  echo $(($(<"$ctr/epoch") + n))
  exit 0
fi
exec "$REAL_DATE" "$@"
STUB
  # its "encrypted" file is a first line with the key, then the text
  cat >"$1/age" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
[ "${1-}" != --version ] || { echo v1.2.1; exit 0; }
echo "age $*" >>"$STUB_LOG"
[ -z "${STUB_AGE_HANG-}" ] || { stty -echo </dev/tty; echo 'Enter passphrase:' >/dev/tty; exec "$REAL_SLEEP" 60; }
key=passphrase
all="$* "
[[ $all != *" -i "* ]] || { key=${all#*-i }; key=$(<"${key%% *}"); }
[ -z "${STUB_AGE_FAIL-}" ] || { echo 'age: error: incorrect passphrase' >&2; exit 1; }
case $1 in
  -d)
    file=${*: -1}
    [ "$(head -n 1 "$file")" = "sealed for $key" ] || { echo 'age: error: no identity matched' >&2; exit 1; }
    tail -n +2 "$file" ;;
  *)
    echo "sealed for $key"
    cat ;;
esac
STUB
  chmod +x "$1/systemctl" "$1/podman" "$1/uname" "$1/sleep" "$1/date" "$1/age"
}

# The digest the stub of Podman's API reports for reference $1 with the
# STUB_DIGEST_SALT $2
stub_digest() {
  local d
  d=$(printf '%s%s' "$1" "${2-}" | sha256sum)
  echo "sha256:${d%% *}"
}

# The arguments of podman create of the container for role $1, one per line
created() {
  cat "$STUB_LOG.ctr/c/${DEMO_NAME:-demo}.$1/args"
}

# The values of option --$2 of that call
created_opt() {
  created "$1" | sed -n "s/^--$2=//p"
}

# The image of that call
created_image() {
  created "$1" | sed -n '/^--$/{n;p;q}'
}

# The podman calls that change something, without their arguments but the last
changes() {
  # rm --ignore looks for a container that a create left behind
  grep -v '^podman rm .*--ignore' "$STUB_LOG" |
    sed -nE 's/^podman (create|start|stop|rm|pull|build)( .*)? ([^ ]+)$/\1 \3/p' |
    sed -E 's/^create .*/create/'
}

# Fails when a command changed a container or an image
no_change() {
  [ -z "$(changes)" ] || { echo "unexpected calls: $(changes)" >&2; return 1; }
}

output_has_line() {
  grep -Fxq -- "$1" <<<"$output"
}

stderr_has_line() {
  grep -Fxq -- "$1" <<<"$stderr" || {
    printf 'stderr lacks the line: %s\nstderr:\n%s\n' "$1" "$stderr" >&2
    return 1
  }
}

# Asserts the usage error of spec-cli ER-01 after `run --separate-stderr`:
# exit 2, empty stdout, and on stderr exactly the line "<PROG>: error: $1" and
# the hint "see '<PROG> help $2'" ($2 may be empty), or the hint $4 if given;
# $3 is PROG (default sbxctr.sh)
assert_usage_error() {
  local prog=${3:-sbxctr.sh} want
  want="$prog: error: $1"$'\n'"hint: ${4:-see '$prog help${2:+ $2}'}"
  [ "$status" -eq 2 ] || { echo "status $status, stderr: $stderr" >&2; return 1; }
  [ "$stderr" = "$want" ] || {
    printf 'stderr differs\nwant: %s\ngot:  %s\n' "$want" "$stderr" >&2
    return 1
  }
  [ -z "$output" ] || { echo "stdout not empty: $output" >&2; return 1; }
}

# Asserts a runtime error (ER-03, HN-01) after `run --separate-stderr`:
# exit 1, the stderr line "<PROG>: $1", then one "hint: " line, continued
# only by lines indented two spaces (HN-03), and nothing else; $2 is PROG
# (default sbxctr.sh); with $3 the hint line must be "hint: $3"
assert_runtime_error() {
  local want="${2:-sbxctr.sh}: error: $1" l n=0 bad=0
  [ "$status" -eq 1 ] || { echo "status $status, stderr: $stderr" >&2; return 1; }
  while IFS= read -r l; do
    n=$((n + 1))
    case $n in
      1) [ "$l" = "$want" ] || bad=1 ;;
      2) [[ $l == "hint: "* ]] || bad=1
        [ -z "${3-}" ] || [ "$l" = "hint: $3" ] || bad=1 ;;
      *) [[ $l == "  "* ]] || bad=1 ;;
    esac
  done <<<"$stderr"
  ((n >= 2 && bad == 0)) || {
    printf 'stderr differs\nwant: %s\nhint: %s\ngot:  %s\n' "$want" \
      "${3:-<any>}" "$stderr" >&2
    return 1
  }
}

# assert_error_hint <message> <hint>: assert_runtime_error with PROG
# sbxctr.sh and the hint line "hint: <hint>"
assert_error_hint() {
  assert_runtime_error "$1" '' "$2"
}

# Fails unless the stderr line right after "<PROG>: $1" is "hint: $2"
# (HN-01; for errors that are not the only stderr line)
hint_after() {
  local next
  next=$(awk -v l="sbxctr.sh: error: $1" 'p { print; exit } $0 == l { p = 1 }' <<<"$stderr")
  [ "$next" = "hint: $2" ] || {
    printf 'line after "%s" is "%s", not "hint: %s"\nstderr:\n%s\n' "$1" \
      "$next" "$2" "$stderr" >&2
    return 1
  }
}

# Fails if stderr has a hint line (HN-02 hints = "off", warnings)
no_hint() {
  if grep -q '^hint: ' <<<"$stderr"; then
    printf 'unexpected hint line\nstderr:\n%s\n' "$stderr" >&2
    return 1
  fi
}

file_has_line() {
  grep -Fxq -- "$2" "$1"
}

file_lacks() {
  if grep -Fq -- "$2" "$1"; then
    echo "$1 unexpectedly contains: $2" >&2
    return 1
  fi
}

checksum() {
  sha256sum <"$1"
}

# Paths, types, modes, and checksums below folder $1, for "writes nothing"
# checks
tree_sum() {
  # bats leaves separate-stderr-* files here after run --separate-stderr
  (cd "$1" && find . ! -name 'separate-stderr-*' -printf '%y %m %p\n' | LC_ALL=C sort &&
    find . -type f ! -name 'separate-stderr-*' -exec sha256sum {} + | LC_ALL=C sort)
}

# Sets [agent] mounts in the project file to one entry per argument: a path that
# is source and target, or a whole entry with a colon
set_mounts() {
  local p list=''
  for p in "$@"; do
    [[ $p == *:* ]] || p="$p:/home/vscode/$p"
    list+="  \"$p\",\n"
  done
  awk -v list="$list" '
    $0 == "[agent]" { print; printf "mounts = [\n%s]\n", list; done = 1; insec = 1; next }
    /^\[/ { insec = 0 }
    insec && /^mounts = / { skip = 1 }
    skip { if (/\]$/) skip = 0; next }
    { print }
    END { if (!done) printf "[agent]\nmounts = [\n%s]\n", list }' "$PROJFILE" >"$PROJFILE.new"
  mv "$PROJFILE.new" "$PROJFILE"
}

# Prints the one backup of file $1 made by --force (<file>.bak-<UTC time>)
backup_of() {
  local -a baks
  mapfile -t baks < <(find "${1%/*}" -maxdepth 1 -name "${1##*/}.bak-*")
  [ ${#baks[@]} -eq 1 ] || { echo "backups of $1: ${baks[*]}" >&2; return 1; }
  [[ ${baks[0]} =~ \.bak-[0-9]{8}T[0-9]{6}Z$ ]] || return 1
  echo "${baks[0]}"
}

# Stubs `date -u +%Y%m%dT%H%M%SZ` to print $1; other calls run the real date
stub_date() {
  local real
  real=$(command -v date)
  printf '#!/usr/bin/env bash\n[ "$*" = "-u +%%Y%%m%%dT%%H%%M%%SZ" ] && { echo %q; exit; }\nexec %q "$@"\n' \
    "$1" "$real" >"$TMP/stubs/date"
  chmod +x "$TMP/stubs/date"
}

# Shows a diff and fails unless file $1 equals the text on stdin
assert_file_is() {
  diff -u - "$1" >&2
}

# Bare repo at $1 with the files of folder $2 (default: one README)
make_repo() {
  local bare=$1 src=${2:-} work=$1.work
  git init -q --bare -b main "$bare"
  git init -q -b main "$work"
  if [ -n "$src" ]; then
    rsync -a --exclude=/.git "$src/" "$work/"
  else
    echo x >"$work/README"
  fi
  git -C "$work" add -A
  git -C "$work" -c user.name=t -c user.email=t@t commit -q -m init
  git -C "$work" push -q "$bare" main
}

# Env defaults for init: code_dir in $TMP/code and the repo project.git of
# the template (read only); PROJ is the folder of `init --name demo`
init_fixture() {
  REPO=$FIXTURE/repos/project.git
  export SBXCTR_CODE_DIR=$TMP/code
  PROJ=$SBXCTR_CODE_DIR/demo
}

# Runs `sbxctr.sh init <args>` from $TMP with stdin from /dev/null
run_init() {
  cd "$TMP" || return 1
  run --separate-stderr "$SCRIPT" init "$@" </dev/null
}

# Runs `sbxctr.sh init <args>` from $TMP; stdin is $1, one answer per line
run_init_input() {
  local input=$1
  shift
  cd "$TMP" || return 1
  run bash -c 'printf "%s\n" "$1" | "$2" init "${@:3}"' _ "$input" "$SCRIPT" "$@"
}

# Runs `sbxctr.sh init <args>` like run_init, with stderr in file $ERR_FILE:
# bats strips the leading spaces of $stderr, which hides the indentation of
# Git's lines when they come first (O54, O68)
run_init_errfile() {
  ERR_FILE=$TMP/init.err
  cd "$TMP" || return 1
  run bash -c '"$1" init "${@:3}" 2>"$2" </dev/null' _ "$SCRIPT" "$ERR_FILE" "$@"
}

# Fails unless file $ERR_FILE holds 1 to 5 lines indented by 4 spaces (Git's
# last lines), then the hint: the first line is 'hint: ' + $1, and the lines
# after it are not Git's (O68)
errfile_tail_then_hint() {
  local n
  n=$(grep -n '^hint: ' "$ERR_FILE" | head -n 1 | cut -d: -f1)
  if [[ -n $n && $n -ge 2 && $n -le 6 ]] &&
    ! sed -n "1,$((n - 1))p" "$ERR_FILE" | grep -qv '^    [^ ]' &&
    [[ $(sed -n "${n}p" "$ERR_FILE") == "hint: $1"* ]] &&
    ! sed -n "$((n + 1)),\$p" "$ERR_FILE" | grep -q '^    '; then
    return 0
  fi
  printf "stderr lacks Git's indented lines, then 'hint: %s':\n" "$1" >&2
  cat "$ERR_FILE" >&2
  return 1
}

# Writes the config file from the lines given as arguments
write_conf() {
  mkdir -p "$(dirname "$CONF")"
  printf '%s\n' "$@" >"$CONF"
}

# Writes the project file from the lines given as arguments, with the name
# demo unless they set one
write_proj() {
  printf '%s\n' "$@" | with_name demo >"$PROJFILE"
}

# Fails if the stub log has a line starting with $1
log_lacks() {
  if grep -q "^$1" "$STUB_LOG"; then
    echo "unexpected call: $(grep "^$1" "$STUB_LOG")" >&2
    return 1
  fi
}

# Fails unless the stub log has a line starting with $1
log_has() {
  grep -q "^$1" "$STUB_LOG" || {
    printf 'no call starts with: %s\n--- log\n%s\n' "$1" "$(cat "$STUB_LOG")" >&2
    return 1
  }
}

# Sets PATH to one folder with links to all commands on PATH except $1, so
# the stub and the host copy of $1 are both hidden. One GNU cp -s per folder;
# -n keeps the first match, as a PATH lookup does
hide_command() {
  local farm=$TMP/path-without-$1 d
  local -a dirs
  mkdir -p "$farm"
  IFS=: read -ra dirs <<<"$PATH"
  for d in "${dirs[@]}"; do cp -sn -- "$d"/* "$farm"/ 2>/dev/null || true; done
  rm -f -- "$farm/$1"
  export PATH=$farm
}

# Puts a git first on PATH that reports version $1 for `git --version` and
# runs $REAL_GIT otherwise, so tests do not depend on the host Git version
fake_git_version() {
  mkdir -p "$TMP/fakegit"
  printf '#!/usr/bin/env bash\n[ "$*" != --version ] || { echo %q; exit 0; }\nexec %q "$@"\n' \
    "git version $1" "$REAL_GIT" >"$TMP/fakegit/git"
  chmod +x "$TMP/fakegit/git"
  export PATH=$TMP/fakegit:$PATH
}

# Runs the shell command string $1 on a pseudo terminal and returns its exit
# status; util-linux script takes -c, BSD script (macOS) takes the command as
# arguments and returns the child status by default; callers skip when
# script is missing, as skip does not work inside run
run_in_tty() {
  if script --version 2>&1 | grep -q util-linux; then
    script -qefc "$1" /dev/null
  else
    script -q /dev/null bash -c "$1"
  fi
}

# Runs up on a terminal and types $1 at its question; sets output and status. The
# input ends after up, as a terminal stays open, too
up_answer() { answer "$1" up; }

# answer <text> <argument>...: the same for another command
answer() {
  local text=$1 out=$TMP/tty.out i
  : >"$out"
  rm -f "$TMP/tty.end"
  {
    for ((i = 0; i < 400; i++)); do
      ! grep -qF '[y/N]' "$out" || break
      command -p sleep 0.05
    done
    echo "$text"
    for ((i = 0; i < 400; i++)); do
      [ ! -e "$TMP/tty.end" ] || break
      command -p sleep 0.05
    done
  } | { run_in_tty "'$SCRIPT' ${*:2} --console plain" >"$out" && status=0 || status=$?
    touch "$TMP/tty.end"; exit "$status"; } && status=0 || status=$?
  output=$(<"$out")
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# Like run_in_tty, for command $2 on a terminal that is $1 columns wide (OUT-11)
run_in_cols() { run_in_tty "stty cols $1; $2"; }

# Fails unless every line of $output, as the terminal shows it, has at most $1
# columns; color codes do not count
max_columns() {
  local l re=$'\e\\[[0-9;]*m'
  while IFS= read -r l; do
    while [[ $l =~ $re ]]; do l=${l/"${BASH_REMATCH[0]}"/}; done
    # one character each, also in a C locale, where ${#l} counts bytes
    l=${l/@(✔|✘|…)/x}
    ((${#l} <= $1)) || { echo "${#l} columns, not $1: '$l'" >&2; return 1; }
  done < <(tty_lines)
}

stub_log() {
  cat "$STUB_LOG"
}

# Number of the first line of the stub log that matches the ERE $1,
# at or after line $2 (default 1)
log_line() {
  stub_log |
    awk -v re="$1" -v from="${2:-1}" 'NR >= from && $0 ~ re { print NR; exit }'
}

# Fails unless the EREs match stub log lines in the given order
assert_order() {
  local from=1 n re
  for re in "$@"; do
    n=$(log_line "$re" "$from")
    [ -n "$n" ] || {
      printf 'no line from %s matches: %s\n--- log\n%s\n' "$from" "$re" \
        "$(stub_log)" >&2
      return 1
    }
    from=$((n + 1))
  done
}

# --- held commands: lock, interrupt, and race tests ---

# Directories below $TMP, without the stub state that changes while running
dirs_now() {
  find "$TMP" -path "$STUB_LOG.ctr" -prune -o -type d -print | LC_ALL=C sort
}

# spawn_session OUT ARGS...: runs the script in the background in its own
# session and process group, with SIGINT at its default (a background shell
# ignores it); sets SPAWN_PID. STUB_HOLD from the caller applies
spawn_session() {
  local out=$1
  shift
  python3 -c '
import os, signal, sys
os.setsid()
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])' "$SCRIPT" "$@" >"$out" 2>&1 3>&- &
  SPAWN_PID=$!
}

# start_held POINT ARGS...: spawns the script with the stub blocked at POINT
# (up, start, stop, probe, age) and returns when the stub is there. HELD_PID,
# HELD_OUT, and HELD_NEW (the new directories) are set
start_held() {
  local point=$1 i
  shift
  rm -f "$TMP/held" "$TMP/release"
  dirs_now >"$TMP/dirs.before"
  HELD_OUT=$TMP/held.out
  STUB_HOLD=$point spawn_session "$HELD_OUT" "$@"
  HELD_PID=$SPAWN_PID
  for ((i = 0; i < 400; i++)); do
    if [ -e "$TMP/held" ]; then
      HELD_NEW=$(comm -13 "$TMP/dirs.before" <(dirs_now))
      return 0
    fi
    kill -0 "$HELD_PID" 2>/dev/null || break
    command -p sleep 0.05
  done
  echo "start_held: '$point' not reached: $(cat "$HELD_OUT")" >&2
  return 1
}

# The lock directory that the held command created: the one new innermost
# directory, or the one new directory named like a lock
held_lock_dir() {
  local d e skip
  local -a top=() named=()
  while read -r d; do
    [ -n "$d" ] || continue
    skip=0
    while read -r e; do
      [[ -z $e || $e != "$d"/* ]] || skip=1
    done <<<"$HELD_NEW"
    ((skip)) || top+=("$d")
  done <<<"$HELD_NEW"
  for d in "${top[@]}"; do
    [[ ${d,,} != *lock* ]] || named+=("$d")
  done
  if ((${#top[@]} == 1)); then
    echo "${top[0]}"
  elif ((${#named[@]} == 1)); then
    echo "${named[0]}"
  else
    echo "held_lock_dir: expected one new lock directory while the command was held; new: '${HELD_NEW}'" >&2
    return 1
  fi
}

# Lets the held stub go on
release_held() {
  : >"$TMP/release"
}

# Waits up to 10 s for the held command; sets HELD_STATUS
wait_held() {
  local i
  for ((i = 0; i < 200; i++)); do
    kill -0 "$HELD_PID" 2>/dev/null || break
    command -p sleep 0.05
  done
  if kill -0 "$HELD_PID" 2>/dev/null; then
    kill -KILL -- "-$HELD_PID" 2>/dev/null || true
    echo "wait_held: the command did not end: $(cat "$HELD_OUT")" >&2
    return 1
  fi
  HELD_STATUS=0
  wait "$HELD_PID" || HELD_STATUS=$?
}

# Sends the signal $1 to the process group of the held command
signal_held() {
  kill "-$1" -- "-$HELD_PID"
}

# For teardown: leaves no held process group behind
cleanup_held() {
  [ -z "${HELD_PID-}" ] || kill -KILL -- "-$HELD_PID" 2>/dev/null || true
  return 0
}

# Takes the lock of the shared proxy with the file 9 of the test; macOS has no flock
hold_lock() {
  exec 9<"$XDG_CONFIG_HOME/sbxctr/proxy"
  python3 -I -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX)' 9<&9
}
