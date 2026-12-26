# Fixture and assertion helpers for the sbxctr*.bats files (plain bats, no
# bats-assert); $output, $stderr, and $status are set by bats `run`
# Layout v2 (docs/spec-layout-v2.md, version 8); there is no v6 fixture
# shellcheck shell=bash disable=SC2034,SC2154

# RUN of spec-cli PR-02 for PROG sbxctr.sh: the hint text the user runs
RUN_HINT=sbxctr.sh
# The hint about a folder at the path of a file to install (IM-09, CO-11)
FOLDER_FIX='remove or rename the folder, then run the command again'

# Builds the per-file template $BATS_FILE_TMPDIR/fixture once (AD-52; call
# it from setup_file; no test may change it): checkout/ (this repo as one
# commit; commit holds its sha), base.git (the base repo, see
# build_template), project/ (copied by setup_fixture), repos/project.git
# (for init --repo), and stubs/ (see write_stubs)
fixture_template() {
  local tpl=$BATS_FILE_TMPDIR/fixture wip=$BATS_FILE_TMPDIR/fixture.wip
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
  rsync -a --exclude=/.git "$BATS_TEST_DIRNAME/../" "$wip/checkout/"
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
# dir; exports SCRIPT (a copy of sbxctr.sh in $TMP/bin), DEMO, BASE
# (sbx-base), LOCAL (sbx-local), WS (mnt-workspaces), and SBXCTR_BASE_REPO
# (the template's base.git; private_base_repo makes a writable copy)
setup_fixture() {
  FIXTURE=$BATS_FILE_TMPDIR/fixture
  [ -d "$FIXTURE" ] || {
    echo "setup_fixture: setup_file must call fixture_template" >&2
    return 1
  }
  REAL_COMPOSE=$(command -v docker-compose || true)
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
  unset COMPOSE_FILE COMPOSE_PROJECT_NAME SBX_NAME SBX_SQUID_CONF \
    SBX_MOUNT_TARGETS SBXI_NAME SBXI_MOUNT_TARGETS SBXCTR_CODE_DIR \
    SBXCTR_SANDBOX_URL SBXCTR_COMPLETE_NAMES SBXCTR_ALIASES SBXCTR_RUNTIME SBXCTR_INSTALL_DIR BASH_COMPLETION_USER_DIR \
    AGENT_UID AGENT_GID DOCKER_HOST PODMAN_RC SQUID_IMAGE STUB_EXEC_OUT \
    STUB_EXEC_RC SBXCTR_BROKER SBXCTR_GH_APPS_TOKEN_REPOS SBXCTR_GH_APPS_TOKEN_PERMS \
    SBXCTR_BROKER_REFRESH SBXCTR_BROKER_MAX_RUNTIME SBXCTR_GIT_AUTHOR \
    SBXCTR_GH_APPS_CLIENT_ID SBXCTR_GH_APPS_INSTALLATION_ID SBXCTR_GH_APPS_KEY_FILE \
    SBXCTR_AGE_IDENTITY SBXCTR_BROKER_KEY_TIMEOUT SBXCTR_GIT_APP_NAME \
    SBXCTR_GIT_APP_EMAIL STUB_UNAME STUB_MACHINE_STATE STUB_MACHINE_SOCK \
    STUB_BROKER_RC STUB_AGE_RC SBXCTR_ROOT STUB_BROKER_RUNNING \
    STUB_BROKER_EXISTS STUB_BROKER_STATE STUB_BROKER_FRESH STUB_BROKER_AFTER_KEY \
    STUB_BROKER_ADVANCE STUB_BROKER_UP_RECREATES STUB_UP_BROKER_RC \
    STUB_PROBE_FAIL STUB_PROXY_HEALTH STUB_AGENT_RUNNING STUB_CHECK_OUT \
    STUB_CHECK_RC STUB_HOLD SBXCTR_BROKER_REVOKE_GRACE SBXI_BROKER_MAX_RUNTIME \
    SBXI_BROKER_REVOKE_GRACE SBXCTR_DOWN_NOW_TIMEOUT STUB_OLD_CONTAINERS \
    SBXCTR_PROXY_TIMEOUT AGENT_IMAGE BROKER_IMAGE DOCKER_BUILDKIT \
    SBX_PRIMARY SBX_WORKING_DIR SBX_AGENT_IMAGE SBX_PROXY_IMAGE SBX_BROKER_IMAGE \
    SBXCTR_BASE_SOURCE SBXCTR_PRIMARY SBXCTR_STALE_SHADOW SBXCTR_IMAGES \
    SBXCTR_BASE_REPO SBXCTR_BASE_REF SBXCTR_BASE_IMAGE SBXCTR_GITHUB_URL \
    SBXCTR_RELATIVE_WORKTREES SBXCTR_HINTS SBXCTR_BROKER_ENABLED \
    SBXCTR_AGENT_WORKING_DIR SBXCTR_AGENT_BUILD SBXCTR_PROXY_BUILD \
    SBXCTR_BROKER_BUILD SBXCTR_AGENT_PULL_POLICY SBXCTR_PROXY_PULL_POLICY \
    SBXCTR_BROKER_PULL_POLICY SBXCTR_IMAGE SBXCTR_BUILD SBXCTR_PULL_POLICY \
    SBXCTR_ENABLED SBXCTR_WORKING_DIR STUB_CONFIG_RC STUB_BUILD_RC \
    STUB_COMPOSE_PULL_RC STUB_IMAGES STUB_DIGEST_SALT \
    SBXCTR_CONSOLE STUB_CONFIG_ERR STUB_PS_DIRS STUB_PS_RC \
    STUB_PODMAN_CLIENT STUB_PODMAN_SERVER STUB_RESOLVE_ERR STUB_CREATED \
    STUB_ROOTFS STUB_CTR_RUNNING STUB_CTR_MOUNTS STUB_INSPECT_RC \
    STUB_CP_FAIL STUB_CP_MODE STUB_CP_EMPTY STUB_CP_LINK

  FIX_COMMIT=$(<"$FIXTURE/commit")
  BASE_REPO=$FIXTURE/base.git
  export SBXCTR_BASE_REPO=$BASE_REPO
  mkdir -p "$TMP/bin"
  cp "$FIXTURE/checkout/sbxctr.sh" "$TMP/bin/sbxctr.sh"
  SCRIPT=$TMP/bin/sbxctr.sh
  # The base snapshot of the fixture is release v8, so the script is too: the
  # tests do not depend on the repository version, which can be a dev build
  sed -i 's/^readonly VERSION=.*$/readonly VERSION=8/' "$SCRIPT"
  DEMO=$TMP/_demo
  BASE=$DEMO/sbx-base
  LOCAL=$DEMO/sbx-local
  WS=$DEMO/mnt-workspaces
  PROJFILE=$DEMO/sbxctr.toml
  MOUNTS_FILE=$LOCAL/compose.mounts.yaml
  cp -a "$FIXTURE/project" "$DEMO"
  base_lock
  export SCRIPT DEMO BASE LOCAL WS

  export STUB_LOG=$TMP/stub.log XDG_RUNTIME_DIR=$TMP/xdg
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

# Tag v9 of the base repo: main plus a line '# v9' in sbx-base/squid.conf,
# selected with env SBXCTR_BASE_REF=v9 (the default ref is v8); NEW_SHA is
# its commit
release_v9_squid() {
  base_change main 'printf "# v9\n" >>sbx-base/squid.conf'
  base_tag v9
  export SBXCTR_BASE_REF=v9
}

# A 40-hex fake commit sha derived from $1
fake_sha() {
  local s
  s=$(printf '%s' "$1" | sha1sum)
  echo "${s%% *}"
}

# Gives $SCRIPT the version of the repository script back, which setup pins
repo_version() {
  local line
  line=$(grep -m1 '^readonly VERSION=' "$BATS_TEST_DIRNAME/../sbxctr.sh")
  sed -i "s/^readonly VERSION=.*\$/$line/" "$SCRIPT"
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

# The stubs emulate the broker container as a state machine (CMD-31); the
# state lives in $STUB_LOG.ctr/logical and persists across commands of a test:
#   STUB_BROKER_STATE   initial state: none (default), init, waiting, minting,
#                       serving, stale, or serving-nosock (state file says
#                       serving, socket missing); STUB_BROKER_RUNNING=1 means
#                       serving; set_broker_state changes it mid-test
#   STUB_BROKER_FRESH   state of a started or recreated broker (default waiting)
#   STUB_BROKER_AFTER_KEY  state after a successful key load (default serving)
#   STUB_BROKER_ADVANCE "<state>:<n>[:<next>]" words; the probe after the first
#                       n probes in <state> sees <next> (default: init to
#                       waiting, minting to serving); a state without a word
#                       never advances
#   STUB_BROKER_UP_RECREATES=1  `up ... broker` recreates a running
#                       broker, as compose does after a configuration change
#   STUB_UP_BROKER_RC   `up` that includes the broker fails with this status
#   STUB_BROKER_RC      status of `exec -T broker broker-load-key`
#   STUB_PROBE_FAIL     number of state probes that fail with exit 1, or
#                       "always"; a probe is any other `exec -T broker`
#   STUB_PROXY_HEALTH   words consumed one per proxy health check (starting,
#                       unhealthy, healthy); the last one repeats; default
#                       healthy; checks: `podman healthcheck run|inspect
#                       <name>.proxy` and `docker-compose exec -T proxy ...`
#   STUB_AGENT_RUNNING  0: the agent is not running (ps -q is empty, exec fails)
#   STUB_CHECK_OUT, STUB_CHECK_RC  output and status of
#                       `exec -T agent gh-token-client check ...`
#   STUB_HOLD           words of hold points (up, start, stop, probe, age); the
#                       stub touches $TMP/held and waits for $TMP/release
# A probe runs its command with /tmp/broker, /tmp/key, and /run/broker mapped
# to a fake folder that shows the state, and with a stub broker-health on PATH,
# so any probe made of sh, cat, test, and broker-health works. Waits use sleep
# and `date +%s`, both stubbed with a fake clock ($STUB_LOG.sleep lists the
# sleeps); loops must not use $SECONDS. docker-compose logs its arguments,
# COMPOSE_FILE, SBX_SQUID_CONF, the three image variables
# (SBX_AGENT_IMAGE, SBX_PROXY_IMAGE, SBX_BROKER_IMAGE; "(unset)" when unset),
# and more, plus the exported SBXI_G* and SBXI_BROKER* variables; `exec`
# prints $STUB_EXEC_OUT (default: a current Git) and exits $STUB_EXEC_RC; the
# key-load call logs its stdin; age logs its arguments and prints a fake key
# (STUB_AGE_RC); uname prints $STUB_UNAME (default Linux); `podman machine
# inspect` prints $STUB_MACHINE_STATE (default running) or $STUB_MACHINE_SOCK,
# by its --format; brew and sysctl are stubbed on demand by the tests;
# STUB_COMPOSE_GATE=1 makes `up` of the named broker, without --no-deps, wait
# for a healthy proxy like compose does, and the key-load call writes its PID
# to $STUB_LOG.ctr/load.pid; STUB_IGNORE_TERM=1 makes age and the key-load
# call ignore TERM; STUB_STOP_PROBE_AGE=1 logs whether age still ran at `stop`;
# STUB_STOP_RC makes a stop of the broker fail with that code
#
# Layout v2 additions:
#   docker-compose config  runs the real docker-compose with the same
#                       arguments and environment (IV-01, IM-05 read its
#                       JSON); it writes the SBXI_* environment of the call to
#                       $STUB_LOG.env.config; STUB_CONFIG_RC makes it fail
#                       with that status and the error output
#                       $STUB_CONFIG_ERR instead (IV-05)
#   docker-compose build  logs like every call and exits $STUB_BUILD_RC
#                       (default 0); `pull` exits $STUB_COMPOSE_PULL_RC
#   override (BI-03)    every logged call copies the last file of
#                       COMPOSE_FILE, the generated override, to
#                       $STUB_LOG.override and $STUB_LOG.override.<subcommand>,
#                       as the script removes it at exit (see ovr); the log
#                       line also shows DOCKER_BUILDKIT
#   podman ps           the lookup of CM-11: prints $STUB_PS_DIRS, the label
#                       com.docker.compose.project.working_dir of each
#                       container, one per line (default: no containers), and
#                       exits $STUB_PS_RC (default 0)
#   podman version      prints $STUB_PODMAN_SERVER (default 6.2.1; empty: it
#                       fails); --version names $STUB_PODMAN_CLIENT
#   podman manifest inspect <repo>@<digest>  an index with the build date that
#                       $STUB_CREATED holds for the digest, if any
#   docker-compose config --resolve-image-digests  adds the fake digest
#                       sha256:<sha256 of <ref>$STUB_DIGEST_SALT> to each
#                       image (see stub_digest); change STUB_DIGEST_SALT for
#                       a rebuilt image; $STUB_RESOLVE_ERR is a failure
#   podman inspect --type, cp, container exists  with STUB_ROOTFS set (keep,
#                       KP): folder $STUB_ROOTFS/<container> is the file system
#                       of a container; STUB_CTR_RUNNING (true or false) and
#                       STUB_CTR_MOUNTS (one path per line) are its state;
#                       STUB_CP_FAIL=<n> makes the n-th cp fail after its copy,
#                       STUB_CP_MODE sets the mode of all it copied,
#                       STUB_CP_EMPTY=1 copies nothing with exit 0, and
#                       STUB_CP_LINK leaves a symlink to that path; cp is a
#                       hold point of STUB_HOLD
# There is no curl stub: version 8 fetches with Git only (SY-03)
write_stubs() {
  local real_sleep real_date real_compose
  real_sleep=$(command -v sleep)
  real_date=$(command -v date)
  real_compose=$(command -v docker-compose || true)
  cat >"$1/_stublib.bash" <<STUB
# shellcheck shell=bash
REAL_SLEEP=$real_sleep
REAL_DATE=$real_date
REAL_COMPOSE=$real_compose
STUB
  cat >>"$1/_stublib.bash" <<'STUB'
ctr=$STUB_LOG.ctr
mkdir -p "$ctr"

ctr_state() {
  if [ ! -f "$ctr/logical" ]; then
    local s=${STUB_BROKER_STATE:-none}
    [ -n "${STUB_BROKER_STATE-}" ] || [ "${STUB_BROKER_RUNNING:-0}" != 1 ] || s=serving
    printf '%s\n' "$s" >"$ctr/logical"
    echo 0 >"$ctr/seen"
  fi
  cat "$ctr/logical"
}

ctr_set() {
  printf '%s\n' "$1" >"$ctr/logical"
  echo 0 >"$ctr/seen"
}

# Blocks while the hold point $1 is named in STUB_HOLD; the signal that
# interrupts a test's command kills this loop
stub_hold() {
  local i
  [[ " ${STUB_HOLD-} " == *" $1 "* ]] || return 0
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
  echo "proxy-health: ${w[n]:-${w[-1]}}" >>"$STUB_LOG"
}

# Applies the STUB_BROKER_ADVANCE rule "state:n[:next]" of the current state
# once n probes saw it; init and minting advance after one probe by default
ctr_advance() {
  local s seen rule st n next hit=0
  s=$(ctr_state)
  seen=$(<"$ctr/seen")
  for rule in ${STUB_BROKER_ADVANCE-}; do
    IFS=: read -r st n next <<<"$rule"
    [ "$st" = "$s" ] || continue
    hit=1
    if [ -z "$next" ]; then
      case $s in init) next=waiting ;; minting) next=serving ;; *) continue ;; esac
    fi
    if ((seen >= n)); then ctr_set "$next"; fi
  done
  ((hit)) || ((seen < 1)) || case $s in
    init) ctr_set waiting ;;
    minting) ctr_set serving ;;
  esac
}

# Shows the container state as files below $ctr/fs
ctr_materialize() {
  local fs=$ctr/fs
  rm -rf "$fs"
  mkdir -p "$fs/tmp/broker" "$fs/tmp/key" "$fs/run/broker" "$ctr/bin"
  case $1 in
    init | waiting | minting) echo "$1" >"$fs/tmp/broker/state" ;;
    *) echo serving >"$fs/tmp/broker/state" ;;
  esac
  [ "$1" != waiting ] || mkfifo "$fs/tmp/key/key.fifo"
  case $1 in
    serving | stale)
      : >"$fs/tmp/broker/token"
      (cd "$fs/run/broker" && python3 -c 'import socket; socket.socket(socket.AF_UNIX).bind("token.sock")') ;;
  esac
  [ "$1" != stale ] || : >"$fs/health_fail"
  cat >"$ctr/bin/broker-health" <<'EOS'
#!/bin/sh
[ -S "$STUB_CTR_FS/run/broker/token.sock" ] && [ ! -e "$STUB_CTR_FS/health_fail" ]
EOS
  chmod +x "$ctr/bin/broker-health"
}
STUB
  cat >"$1/docker-compose" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
sub=${1-}
log_call() {
  echo "docker-compose $* | COMPOSE_FILE=${COMPOSE_FILE-} SBXI_NAME=${SBXI_NAME-} SBX_NAME=${SBX_NAME-} SBX_SQUID_CONF=${SBX_SQUID_CONF-} SBX_AGENT_IMAGE=${SBX_AGENT_IMAGE-(unset)} SBX_PROXY_IMAGE=${SBX_PROXY_IMAGE-(unset)} SBX_BROKER_IMAGE=${SBX_BROKER_IMAGE-(unset)} AGENT_UID=${AGENT_UID-} AGENT_GID=${AGENT_GID-} DOCKER_HOST=${DOCKER_HOST-} DOCKER_BUILDKIT=${DOCKER_BUILDKIT-(unset)} COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME-}" >>"$STUB_LOG"
  # The override is the last file, outside sbx-base/ and sbx-local/ (RS-04);
  # cat, not cp, so the copies are writable; silent for read-only tests
  local ovr=${COMPOSE_FILE##*:} f
  case $ovr in */sbx-base/* | */sbx-local/*) ovr='' ;; esac
  if [ -n "$ovr" ] && [ -f "$ovr" ]; then
    for f in "$STUB_LOG.override" "$STUB_LOG.override.$1"; do
      { rm -f "$f" && cat "$ovr" >"$f"; } 2>/dev/null || true
    done
  fi
  echo "$PATH" >"$STUB_LOG.path"
  { echo; env | grep -E '^SBXI_(G|BROKER)'; } >"$STUB_LOG.env"
  echo "$* :: runtime=${SBXI_BROKER_MAX_RUNTIME-unset} grace=${SBXI_BROKER_REVOKE_GRACE-unset} refresh=${SBXI_BROKER_REFRESH-unset}" >>"$STUB_LOG.calls"
}
if [ "$sub" = ps ] && [[ " $* " == *" -q "* ]]; then
  echo "docker-compose $*" >>"$STUB_LOG"
  svc=${*: -1}
  case $svc in
    broker) [ "$(ctr_state)" = none ] || echo id1 ;;
    agent) [ "${STUB_AGENT_RUNNING:-1}" = 0 ] || echo agent1 ;;
    *) echo "$svc-1" ;;
  esac
  exit 0
fi
# The digest lookup (RD-01): the real docker-compose reads the file, and this
# stub adds the digests in place of the engine and its registry
if [[ $sub == config && " $* " == *" --resolve-image-digests "* ]]; then
  echo "docker-compose $* | DOCKER_HOST=${DOCKER_HOST-(unset)} COMPOSE_FILE=${COMPOSE_FILE-}" >>"$STUB_LOG"
  cat "$COMPOSE_FILE" >"$STUB_LOG.digests"
  [ -z "${STUB_RESOLVE_ERR-}" ] || { printf '%s\n' "$STUB_RESOLVE_ERR" >&2; exit 1; }
  json=$("$REAL_COMPOSE" config --format json) || exit 1
  while read -r svc ref; do
    d=$(printf '%s%s' "$ref" "${STUB_DIGEST_SALT-}" | sha256sum)
    json=$(jq --arg s "$svc" --arg i "$ref@sha256:${d%% *}" '.services[$s].image = $i' <<<"$json")
  done < <(jq -r '.services | to_entries[] | "\(.key) \(.value.image)"' <<<"$json")
  printf '%s\n' "$json"
  exit 0
fi
# The merged config comes from the real docker-compose, which needs no engine
if [ "$sub" = config ]; then
  log_call "$@"
  { echo; env | grep -E '^SBXI_' | LC_ALL=C sort; } >"$STUB_LOG.env.config"
  if [ "${STUB_CONFIG_RC:-0}" != 0 ]; then
    printf '%s\n' "${STUB_CONFIG_ERR-stub: bad compose file}" >&2
    exit "$STUB_CONFIG_RC"
  fi
  [ -n "$REAL_COMPOSE" ] || { echo 'stub: no real docker-compose' >&2; exit 98; }
  exec "$REAL_COMPOSE" "$@"
fi
# Models the depends_on service_healthy wait of compose: 40 checks 2 s apart,
# then the failure
gate_proxy() {
  local i
  for ((i = 0; i < 40; i++)); do
    [ "$(proxy_health_next)" != healthy ] || return 0
    "${BASH_SOURCE[0]%/*}/sleep" 2
  done
  echo 'dependency failed to start: container proxy is unhealthy' >&2
  return 1
}
targets=() force=0
for a in "${@:2}"; do
  case $a in
    --force-recreate) force=1 ;;
    -*) ;;
    *) targets+=("$a") ;;
  esac
done
broker_targeted() {
  ((${#targets[@]} == 0)) || [[ " ${targets[*]} " == *" broker "* ]]
}
fresh=${STUB_BROKER_FRESH:-waiting}
state=$(ctr_state)
case $sub in
  up)
    log_call "$@"
    stub_hold up
    if broker_targeted; then
      if [ "${STUB_COMPOSE_GATE:-0}" = 1 ] && ((${#targets[@]})) && [[ " $* " != *" --no-deps "* ]]; then
        gate_proxy || exit 1
      fi
      [ "${STUB_UP_BROKER_RC:-0}" = 0 ] || {
        echo 'dependency failed to start: container proxy is unhealthy' >&2
        exit "$STUB_UP_BROKER_RC"
      }
      if [ "$state" = none ] || { ((${#targets[@]})) && [ $force = 1 ]; } ||
        { [ "${STUB_BROKER_UP_RECREATES:-0}" = 1 ] && ((${#targets[@]})); }; then
        ctr_set "$fresh"
      fi
    fi
    exit 0 ;;
  start)
    log_call "$@"
    stub_hold start
    if broker_targeted && [ "$state" = none ]; then ctr_set "$fresh"; fi
    exit 0 ;;
  stop | down)
    log_call "$@"
    if [ "${STUB_STOP_RC:-0}" != 0 ] && broker_targeted; then
      echo 'stop failed' >&2
      exit "$STUB_STOP_RC"
    fi
    if [ "${STUB_STOP_PROBE_AGE:-0}" = 1 ] && read -r _ apid <"${STUB_LOG%/*}/held" 2>/dev/null; then
      if kill -0 "$apid" 2>/dev/null; then echo "stop: age running" >>"$STUB_LOG"; else echo "stop: age gone" >>"$STUB_LOG"; fi
    fi
    stub_hold stop
    if broker_targeted; then ctr_set none; fi
    exit 0 ;;
  exec) ;;
  build)
    log_call "$@"
    exit "${STUB_BUILD_RC:-0}" ;;
  pull)
    log_call "$@"
    exit "${STUB_COMPOSE_PULL_RC:-0}" ;;
  *)
    log_call "$@"
    exit 0 ;;
esac
# exec: skip options, then the service, then the command
shift
while [[ ${1-} == -* ]]; do shift; done
service=${1-}
shift || true
cmd=("$@")
log_call exec -T "$service" "${cmd[@]}"
case $service in
  broker)
    if [ "$state" = none ]; then
      echo 'service "broker" is not running' >&2
      exit 1
    fi
    if [ "${cmd[0]-}" = broker-load-key ]; then
      echo "$$" >"$ctr/load.pid"
      [ "${STUB_IGNORE_TERM:-0}" != 1 ] || trap '' TERM
      key=$(cat)
      echo "key-stdin: $key" >>"$STUB_LOG"
      [ "${STUB_BROKER_RC:-0}" = 0 ] || exit "$STUB_BROKER_RC"
      [ "$state" = waiting ] || { echo 'broker-load-key: no key FIFO' >&2; exit 3; }
      ctr_set "${STUB_BROKER_AFTER_KEY:-serving}"
      exit 0
    fi
    stub_hold probe
    n=0
    [ ! -f "$ctr/probes" ] || n=$(<"$ctr/probes")
    echo $((n + 1)) >"$ctr/probes"
    ((n < 500)) || { echo "stub: too many probes" >&2; exit 97; }
    failed=0
    [ ! -f "$ctr/failed" ] || failed=$(<"$ctr/failed")
    if [ "${STUB_PROBE_FAIL-}" = always ] || ((failed < ${STUB_PROBE_FAIL:-0})); then
      echo $((failed + 1)) >"$ctr/failed"
      echo "broker-probe: error" >>"$STUB_LOG"
      echo 'Error: exec failed' >&2
      exit 1
    fi
    ctr_advance
    state=$(ctr_state)
    if [ "$state" = none ]; then
      echo "broker-probe: none" >>"$STUB_LOG"
      echo 'service "broker" is not running' >&2
      exit 1
    fi
    echo $(($(<"$ctr/seen") + 1)) >"$ctr/seen"
    echo "broker-probe: $state" >>"$STUB_LOG"
    ctr_materialize "$state"
    fs=$ctr/fs
    out=()
    for a in "${cmd[@]}"; do
      for p in /tmp/broker /tmp/key /run/broker; do a=${a//"$p"/"$fs$p"}; done
      out+=("$a")
    done
    ((${#out[@]})) || exit 0
    PATH=$ctr/bin:$PATH STUB_CTR_FS=$fs exec "${out[@]}" ;;
  proxy)
    word=$(proxy_health_next)
    [ "$word" = healthy ]
    exit ;;
  agent)
    if [ "${STUB_AGENT_RUNNING:-1}" = 0 ]; then
      echo 'service "agent" is not running' >&2
      exit 1
    fi
    if [[ " ${cmd[*]} " == *" gh-token-client check "* ]]; then
      printf '%s\n' "${STUB_CHECK_OUT-check ok}"
      exit "${STUB_CHECK_RC:-0}"
    fi ;;
esac
printf '%s\n' "${STUB_EXEC_OUT-git version 2.53.0}"
exit "${STUB_EXEC_RC:-0}"
STUB
  cat >"$1/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"$STUB_LOG"
STUB
  cat >"$1/podman" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
echo "podman $*" >>"$STUB_LOG"
[ "${1-}" != --version ] || { echo "podman version ${STUB_PODMAN_CLIENT:-6.2.1}"; exit 0; }
case ${1-} in
  version)
    # an empty STUB_PODMAN_SERVER is a server that does not answer
    [ -n "${STUB_PODMAN_SERVER-6.2.1}" ] || { echo 'Error: unable to connect' >&2; exit 125; }
    echo "${STUB_PODMAN_SERVER-6.2.1}"
    exit 0 ;;
  manifest)
    # STUB_CREATED: words "<digest>=<time>"; other images have no build date
    created=''
    for a in ${STUB_CREATED-}; do
      [[ ${*: -1} != *"@${a%%=*}" ]] || created=${a#*=}
    done
    jq -n --arg c "$created" '{manifests: [
      {platform: {os: "unknown", architecture: "unknown"},
        annotations: {"org.opencontainers.image.created": "1999-01-01T00:00:00Z"}},
      {platform: {os: "linux", architecture: "amd64"}} +
        if $c == "" then {} else {annotations: {"org.opencontainers.image.created": $c}} end]}'
    exit 0 ;;
  ps)
    [ -z "${STUB_PS_DIRS-}" ] || printf '%s\n' "$STUB_PS_DIRS"
    exit "${STUB_PS_RC:-0}" ;;
esac
if [ -n "${STUB_ROOTFS-}" ]; then
  case "${1-} ${2-}" in
    "container exists") [ -d "$STUB_ROOTFS/$3" ]; exit ;;
    "inspect --type")
      [ -d "$STUB_ROOTFS/${*: -1}" ] || { echo "Error: no such container ${*: -1}" >&2; exit 125; }
      [ -z "${STUB_INSPECT_RC-}" ] || exit "$STUB_INSPECT_RC"
      echo "${STUB_CTR_RUNNING:-false}"
      [ -z "${STUB_CTR_MOUNTS-}" ] || printf '%s\n' "$STUB_CTR_MOUNTS"
      exit 0 ;;
    "cp "*)
      n=0
      [ ! -f "$ctr/cp.n" ] || n=$(<"$ctr/cp.n")
      echo $((n + 1)) >"$ctr/cp.n"
      [ "${STUB_CP_EMPTY:-0}" != 1 ] || exit 0
      # podman reads the container path as a glob: it refuses '*', and only a
      # backslash makes the other special characters literal
      p=${2#*:}
      [[ $p != *'*'* ]] || { echo 'Error: could not be found' >&2; exit 125; }
      p=$(compgen -G "$STUB_ROOTFS/${2%%:*}$p" | head -n 1) || p=''
      [ -n "$p" ] || { echo 'Error: could not be found' >&2; exit 125; }
      src=$p
      if [ -n "${STUB_CP_LINK-}" ]; then ln -s "$STUB_CP_LINK" "$3"; exit 0; fi
      # like podman, follows a symlink given as the path, and no other one
      cp -aH -- "$src" "$3" || exit 125
      [ -z "${STUB_CP_MODE-}" ] || find "$3" -depth -exec chmod "$STUB_CP_MODE" {} +
      stub_hold cp
      [ "${STUB_CP_FAIL:-0}" != $((n + 1)) ] || { echo 'Error: copy failed' >&2; exit 125; }
      exit 0 ;;
  esac
fi
if [ "${1-} ${2-}" = "container exists" ]; then
  name=${3-}
  case "$name" in
    *.socket-owner|*.token-broker) [ "${STUB_OLD_CONTAINERS:-0}" = 1 ] || exit 1 ;;
    *.broker) [ "${STUB_BROKER_EXISTS:-0}" = 1 ] || exit 1 ;;
  esac
fi
if [ "${1-} ${2-}" = "machine inspect" ]; then
  case $* in
    *State*) printf '%s\n' "${STUB_MACHINE_STATE-running}" ;;
    *PodmanSocket*) printf '%s\n' "${STUB_MACHINE_SOCK-/tmp/podman-machine.sock}" ;;
  esac
  exit 0
fi
last=${*: -1}
if [[ $last == *.proxy ]]; then
  case "${1-} ${2-}" in
    "healthcheck run") word=$(proxy_health_next); [ "$word" = healthy ]; exit ;;
    "inspect "* | "container inspect") word=$(proxy_health_next); echo "$word"; exit 0 ;;
  esac
fi
exit "${PODMAN_RC:-0}"
STUB
  cat >"$1/age" <<'STUB'
#!/usr/bin/env bash
# shellcheck source=/dev/null
. "${BASH_SOURCE[0]%/*}/_stublib.bash"
echo "age $*" >>"$STUB_LOG"
[ "${1-}" != --version ] || { echo v1.2.1; exit 0; }
[ "${STUB_IGNORE_TERM:-0}" != 1 ] || trap '' TERM
stub_hold age
echo FAKE-KEY
exit "${STUB_AGE_RC:-0}"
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
  chmod +x "$1/docker-compose" "$1/systemctl" "$1/podman" "$1/age" \
    "$1/uname" "$1/sleep" "$1/date"
}

# The digest the docker-compose stub reports for reference $1 with the
# STUB_DIGEST_SALT $2
stub_digest() {
  local d
  d=$(printf '%s%s' "$1" "${2-}" | sha256sum)
  echo "sha256:${d%% *}"
}

# jq filter $1 applied to the override of the last compose call (BI-03), or
# of the last call of subcommand $2; the override is JSON, so jq reads it
# directly; "null" when missing
ovr() {
  local f=$STUB_LOG.override
  [ -z "${2-}" ] || f=$STUB_LOG.override.$2
  [ -f "$f" ] || { echo "ovr: no override logged ($f)" >&2; return 1; }
  jq -r "$1" "$f"
}

# Last docker-compose call in the stub log, except the image Git check (exec)
compose_call() {
  grep '^docker-compose ' "$STUB_LOG" |
    grep -Ev '^docker-compose (exec |ps -q)' | tail -n 1
}

# Value of one exported variable in the last docker-compose call
compose_var() {
  compose_call | sed -n "s/.* $1=\([^ ]*\).*/\1/p"
}

# Compose arguments of the last call, e.g. "up -d"
compose_args() {
  compose_call | sed -n 's/^docker-compose \(.*\) | COMPOSE_FILE=.*/\1/p'
}

no_compose_call() {
  if grep -q '^docker-compose ' "$STUB_LOG"; then
    echo "unexpected compose call: $(grep '^docker-compose ' "$STUB_LOG")" >&2
    return 1
  fi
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

# True if $output contains $1 as a whole word (not part of e.g. sh-file)
output_has_word() {
  local re="(^|[^[:alnum:]_.-])$1([^[:alnum:]_.-]|\$)"
  [[ "$output" =~ $re ]]
}

assert_usage() {
  local w
  for w in init pm dk cf; do
    output_has_word "$w" || { echo "usage lacks '$w': $output" >&2; return 1; }
  done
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

# Entry line for source $1 and target $2 (default: same as source) (WS-06)
entry() {
  printf '      - "../mnt-home/%s:/home/vscode/%s"\n' "$1" "${2:-$1}"
}

# Commented entry line, as 'config mounts --update' disables an entry
commented_entry() {
  printf '      # - "../mnt-home/%s:/home/vscode/%s"\n' "$1" "${2:-$1}"
}

# Shadows compose.mounts.yaml and writes it with one entry per argument
# (source = target)
write_mounts_file() {
  local p
  [ -f "$MOUNTS_FILE" ] || make_shadow compose.mounts.yaml
  {
    printf 'services:\n  agent:\n    volumes:\n'
    for p in "$@"; do entry "$p"; done
  } >"$MOUNTS_FILE"
}

# Prints file $1 with the commented entry line of source $2 uncommented
uncommented() {
  awk -v p="# - \"../mnt-home/$2:" '{
    i = index($0, p)
    if (i && substr($0, 1, i - 1) ~ /^[ ]*$/) $0 = substr($0, 1, i - 1) substr($0, i + 2)
    print
  }' "$1"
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

# Turns the broker on for the fixture (S13): app keys in [broker] of the
# user file, the keys of write_broker_proj in the project file, and a key
# file; the base squid.conf has the broker listener (PRX-07)
broker_fixture() {
  mkdir -p "$HOME/.config/sbxctr"
  printf 'age-encrypted\n' >"$HOME/.config/sbxctr/gh-app.pem.age"
  write_conf '[broker]' 'gh_apps_client_id = "Iv1.abc"' \
    'gh_apps_installation_id = "12345"'
  write_broker_proj ''
}

# Writes the project file with the broker on and gh_apps_token_repos, which
# is required and allowed only there (CFG-10); the arguments are more lines
# of [broker], then of other sections
write_broker_proj() {
  write_proj '[broker]' 'enabled = "on"' 'gh_apps_token_repos = "widgets"' "$@"
}

# Prints the stub log without the compose environment. load_broker_key runs
# age and broker-load-key as two background processes, so their stub lines
# come in either order; a load-key line right before an age line is swapped
stub_log() {
  sed 's/ | COMPOSE_FILE=.*//' "$STUB_LOG" | awk '
    /^docker-compose exec -T broker broker-load-key$/ { held = $0; next }
    held != "" && /^age / { print; print held; held = ""; next }
    held != "" { print held; held = "" }
    { print }
    END { if (held != "") print held }'
}

# Prints the stub log lines for docker-compose, age, without the Git check
# and without the broker probes, proxy health checks, ps -q lookups, the
# config call of the invariant checks, and the container lookup of CM-11
call_log() {
  stub_log | awk '
    /^docker-compose (exec -T (agent|proxy) |exec -T broker true|ps -q)/ { next }
    /^docker-compose config/ { next }
    /^podman ps -a --filter label=com\.docker\.compose\.project=/ { next }
    /^docker-compose exec -T broker/ && !/broker-load-key/ { next }
    /^(broker-probe|proxy-health): / { next }
    /^podman (healthcheck run|container inspect|inspect) .*\.proxy$/ { next }
    /^podman container exists .*\.(socket-owner|token-broker)$/ { next }
    /^podman (stop|rm)( --time 60)? .*\.(socket-owner|token-broker)$/ { next }
    { print }'
}

# Number of the first line of the stripped stub log that matches the ERE $1,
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

# Number of stub log lines that match the ERE $1
log_count() {
  stub_log | grep -Ec -- "$1" || true
}

# The states of the broker probes in order, as one line of words
probe_states() {
  sed -n 's/^broker-probe: //p' "$STUB_LOG" | tr '\n' ' '
}

# The SBXI_NAME of the last compose call
sbxi_name() {
  sed -n 's/.* SBXI_NAME=\([^ ]*\) .*/\1/p' "$STUB_LOG" | tail -n 1
}

# Number of broker state probes the stub answered
probe_count() {
  log_count '^broker-probe: '
}

# Seconds the script slept on the fake clock
sleep_total() {
  awk '{ s += $1 } END { print s + 0 }' "$STUB_LOG.sleep" 2>/dev/null || echo 0
}

# SBXI_BROKER_* values of the last compose call: "runtime grace"
call_env() {
  sed -n 's/.* :: runtime=\([^ ]*\) grace=\([^ ]*\) .*/\1 \2/p' "$STUB_LOG.calls" |
    tail -n 1
}

# Runs the script bounded in real time; a hang shows as status 124
run_sbx() {
  run timeout -k 5 60 "$SCRIPT" "$@"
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
