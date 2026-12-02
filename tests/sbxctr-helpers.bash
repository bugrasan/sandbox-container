# Fixture and assertion helpers for the sbxctr*.bats files (plain bats, no
# bats-assert); $output, $stderr, and $status are set by bats `run`
# shellcheck shell=bash disable=SC2034,SC2154

# Copies this sandbox folder to $TMP/_demo/sandbox with local/ seeded from
# templates/ and the sbxctr.toml marker in $TMP/_demo; stubs docker-compose,
# systemctl, and podman; HOME and XDG_* point into the test's temp dir; the
# test starts in the project's sandbox/ folder, where detection finds the root
setup_fixture() {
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
    STUB_BROKER_IDS STUB_BROKER_EXISTS

  DEMO=$TMP/_demo
  SBX=$DEMO/sandbox
  mkdir -p "$SBX"
  # local/ as in a fresh clone: only .gitkeep; /.git exists when this folder
  # is the root of the sandbox-container repo and must not be copied
  rsync -a --exclude=/.git --include=/local/.gitkeep --exclude='/local/*' \
    "$BATS_TEST_DIRNAME/../" "$SBX/"
  mkdir "$DEMO/demo" "$DEMO/worktrees" "$DEMO/mounts"
  PROJFILE=$DEMO/sbxctr.toml
  printf '# test marker\n' >"$PROJFILE"
  SCRIPT=$SBX/sbxctr.sh
  LOCAL=$SBX/local
  TEMPLATES=$SBX/templates
  SQUID_FILE=$LOCAL/squid.conf
  MOUNTS_FILE=$LOCAL/compose.mounts.yaml
  seed_local

  export STUB_LOG=$TMP/stub.log XDG_RUNTIME_DIR=$TMP/xdg
  : >"$STUB_LOG"
  mkdir -p "$XDG_RUNTIME_DIR" "$TMP/stubs"
  write_stubs "$TMP/stubs"
  export PATH="$TMP/stubs:$PATH"
  cd "$SBX" || return 1
}

# Copies both templates to local/, as 'config policy' does
seed_local() {
  cp "$TEMPLATES/squid.conf" "$SQUID_FILE"
  cp "$TEMPLATES/compose.mounts.yaml" "$MOUNTS_FILE"
}

# docker-compose logs its arguments and the exported SBXI_G* and SBXI_BROKER* variables; `exec`
# prints $STUB_EXEC_OUT (default: a current Git) and exits $STUB_EXEC_RC;
# `exec ... token-broker` logs its stdin and exits $STUB_BROKER_RC; age logs
# its arguments and prints a fake key; uname prints $STUB_UNAME (default
# Linux); `podman machine inspect` prints $STUB_MACHINE_STATE (default
# running) or $STUB_MACHINE_SOCK, by its --format; brew and sysctl are
# stubbed on demand by the tests
write_stubs() {
  cat >"$1/docker-compose" <<'STUB'
#!/usr/bin/env bash
# the key arrives first, so the log shows age before this call
if [ "${1-}" = exec ] && [[ " $* " == *" token-broker true "* ]]; then
  echo "docker-compose $*" >>"$STUB_LOG"
  [ "${STUB_BROKER_RUNNING:-0}" = 1 ]
  exit
fi
if [ "${1-}" = ps ] && [ "${2-}" = -q ]; then
  echo "docker-compose $*" >>"$STUB_LOG"
  n=$(grep -c '^docker-compose ps -q' "$STUB_LOG")
  read -ra ids <<<"${STUB_BROKER_IDS:-id1}"
  echo "${ids[n - 1]:-${ids[-1]}}"
  exit 0
fi
if [ "${1-}" = exec ] && [[ " $* " == *" token-broker "* ]]; then key=$(cat); fi
echo "docker-compose $* | COMPOSE_FILE=${COMPOSE_FILE-} SBXI_NAME=${SBXI_NAME-} SBX_NAME=${SBX_NAME-} SBX_SQUID_CONF=${SBX_SQUID_CONF-} AGENT_UID=${AGENT_UID-} AGENT_GID=${AGENT_GID-} DOCKER_HOST=${DOCKER_HOST-} COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME-}" >>"$STUB_LOG"
echo "$PATH" >"$STUB_LOG.path"
{ echo; env | grep -E '^SBXI_(G|BROKER)'; } >"$STUB_LOG.env"
if [ "${1-}" = exec ] && [[ " $* " == *" token-broker "* ]]; then
  echo "key-stdin: $key" >>"$STUB_LOG"
  exit "${STUB_BROKER_RC:-0}"
fi
if [ "${1-}" = exec ]; then
  printf '%s\n' "${STUB_EXEC_OUT-git version 2.53.0}"
  exit "${STUB_EXEC_RC:-0}"
fi
STUB
  cat >"$1/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"$STUB_LOG"
STUB
  cat >"$1/podman" <<'STUB'
#!/usr/bin/env bash
echo "podman $*" >>"$STUB_LOG"
[ "${1-}" != --version ] || { echo "podman version 5.4.0"; exit 0; }
[ "${1-} ${2-}" != "container exists" ] || [ "${STUB_BROKER_EXISTS:-0}" = 1 ] || exit 1
if [ "${1-} ${2-}" = "machine inspect" ]; then
  case $* in
    *State*) printf '%s\n' "${STUB_MACHINE_STATE-running}" ;;
    *PodmanSocket*) printf '%s\n' "${STUB_MACHINE_SOCK-/tmp/podman-machine.sock}" ;;
  esac
  exit 0
fi
exit "${PODMAN_RC:-0}"
STUB
  cat >"$1/age" <<'STUB'
#!/usr/bin/env bash
echo "age $*" >>"$STUB_LOG"
[ "${1-}" != --version ] || { echo v1.2.1; exit 0; }
echo FAKE-KEY
exit "${STUB_AGE_RC:-0}"
STUB
  cat >"$1/uname" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_UNAME:-Linux}"
STUB
  chmod +x "$1/docker-compose" "$1/systemctl" "$1/podman" "$1/age" "$1/uname"
}

# Last docker-compose call in the stub log, except the image Git check (exec)
compose_call() {
  grep '^docker-compose ' "$STUB_LOG" | grep -v '^docker-compose exec ' |
    tail -n 1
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
# exit 2, empty stdout, and on stderr exactly the line "<PROG>: $1" and the
# line "see '<PROG> help $2'" ($2 may be empty); $3 is PROG (default sbxctr.sh)
assert_usage_error() {
  local prog=${3:-sbxctr.sh} want
  want="$prog: $1"$'\n'"see '$prog help${2:+ $2}'"
  [ "$status" -eq 2 ] || { echo "status $status, stderr: $stderr" >&2; return 1; }
  [ "$stderr" = "$want" ] || {
    printf 'stderr differs\nwant: %s\ngot:  %s\n' "$want" "$stderr" >&2
    return 1
  }
  [ -z "$output" ] || { echo "stdout not empty: $output" >&2; return 1; }
}

# Asserts a runtime error (ER-03) after `run --separate-stderr`: exit 1 and
# exactly one stderr line "<PROG>: $1"; $2 is PROG (default sbxctr.sh)
assert_runtime_error() {
  local want="${2:-sbxctr.sh}: $1"
  [ "$status" -eq 1 ] || { echo "status $status, stderr: $stderr" >&2; return 1; }
  [ "$stderr" = "$want" ] || {
    printf 'stderr differs\nwant: %s\ngot:  %s\n' "$want" "$stderr" >&2
    return 1
  }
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

# Paths, types, and checksums below folder $1, for "writes nothing" checks
tree_sum() {
  # bats leaves separate-stderr-* files here after run --separate-stderr
  (cd "$1" && find . ! -name 'separate-stderr-*' -printf '%y %p\n' | LC_ALL=C sort &&
    find . -type f ! -name 'separate-stderr-*' -exec sha256sum {} + | LC_ALL=C sort)
}

# Entry line for source $1 and target $2 (default: same as source)
entry() {
  printf '      - "../mounts/%s:/home/vscode/%s"\n' "$1" "${2:-$1}"
}

# Commented entry line, as 'config mounts --update' disables an entry
commented_entry() {
  printf '      # - "../mounts/%s:/home/vscode/%s"\n' "$1" "${2:-$1}"
}

# Version line of templates/compose.mounts.yaml, so test files are current
template_version_line() {
  head -n 1 "$TEMPLATES/compose.mounts.yaml"
}

# Writes local/compose.mounts.yaml with the version line and one entry per
# argument (source = target)
write_mounts_file() {
  local p
  {
    template_version_line
    printf 'services:\n  agent:\n    volumes:\n'
    for p in "$@"; do entry "$p"; done
  } >"$MOUNTS_FILE"
}

# Prints file $1 with the commented entry line of source $2 uncommented
uncommented() {
  awk -v p="# - \"../mounts/$2:" '{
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

# Project repo and a sandbox repo made from the fixture copy (its .gitignore
# keeps only local/.gitkeep); env defaults for init
init_fixture() {
  make_repo "$TMP/repos/project.git"
  make_repo "$TMP/repos/sandbox.git" "$SBX"
  REPO=$TMP/repos/project.git
  export SBXCTR_CODE_DIR=$TMP/code SBXCTR_SANDBOX_URL=$TMP/repos/sandbox.git
  PROJ=$SBXCTR_CODE_DIR/_demo
}

# Runs `sbxctr.sh init <args>` from $TMP with stdin from /dev/null
run_init() {
  cd "$TMP" || return 1
  run "$SCRIPT" init "$@" </dev/null
}

# Runs `sbxctr.sh init <args>` from $TMP; stdin is $1, one answer per line
run_init_input() {
  local input=$1
  shift
  cd "$TMP" || return 1
  run bash -c 'printf "%s\n" "$1" | "$2" init "${@:3}"' _ "$input" "$SCRIPT" "$@"
}

# Writes the config file from the lines given as arguments
write_conf() {
  mkdir -p "$(dirname "$CONF")"
  printf '%s\n' "$@" >"$CONF"
}

# Writes the project file from the lines given as arguments
write_proj() {
  printf '%s\n' "$@" >"$PROJFILE"
}

# Fails if the stub log has a line starting with $1
log_lacks() {
  if grep -q "^$1" "$STUB_LOG"; then
    echo "unexpected call: $(grep "^$1" "$STUB_LOG")" >&2
    return 1
  fi
}

# Sets PATH to a folder with links to all commands on PATH except $1; the
# stubs stay first, so a stubbed command is hidden as well
hide_command() {
  local farm=$TMP/path-without-$1 d f name
  local -a dirs
  mkdir -p "$farm"
  IFS=: read -ra dirs <<<"$PATH"
  for d in "${dirs[@]}"; do
    for f in "$d"/*; do
      [[ -x $f && ! -d $f ]] || continue
      name=${f##*/}
      [[ $name == "$1" || -e $farm/$name || -L $farm/$name ]] && continue
      ln -s "$f" "$farm/$name"
    done
  done
  export PATH=$farm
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

# Turns the broker on for the fixture: app keys in [container.broker] of the
# user file, broker in [general] of the project file, a key file, a git origin and
# identity in the repo folder, and a squid.conf with the broker listener
broker_fixture() {
  mkdir -p "$HOME/.config/sbxctr"
  printf 'age-encrypted\n' >"$HOME/.config/sbxctr/gh-app.pem.age"
  write_conf '[container.broker]' 'gh_apps_client_id = "Iv1.abc"' \
    'gh_apps_installation_id = "12345"'
  write_proj '[general]' 'broker = "on"'
  git init -q -b main "$DEMO/demo"
  git -C "$DEMO/demo" remote add origin https://github.com/acme/widgets.git
  git -C "$DEMO/demo" config user.name 'Test User'
  git -C "$DEMO/demo" config user.email test@example.com
  add_broker_listener
}

# Adds the PRX-07 line to local/squid.conf
add_broker_listener() {
  printf 'http_port 127.0.0.1:3129 name=broker\n' >>"$SQUID_FILE"
}

# Prints the stub log lines for docker-compose, age, without the Git check
call_log() {
  grep -Ev '^docker-compose (exec -T agent |exec -T token-broker true|ps -q)' "$STUB_LOG" |
    sed 's/ | COMPOSE_FILE=.*//'
}
