#!/usr/bin/env bats
# Tests of a credential (AD-102) with a real login: git over HTTPS with a private
# repository on GitHub, from the agent, which has no login. Each run adds 1 to the
# number in README.md there. In no other test run; the job `credential` of
# .github/workflows/gh-test.yaml starts it, or by hand:
#   bats tests/remote/github-git.bats
# SBX_REMOTE_CONFIG: a config folder (XDG_CONFIG_HOME) in which `cred set
#   github-git` has stored a token that can only write to the test repository
# SBX_TEST_GIT_REPO: that repository, as <owner>/<name>
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

setup_file() {
  [ -n "${SBX_REMOTE_CONFIG:-}" ] || { echo 'SBX_REMOTE_CONFIG is not set' >&2; return 1; }
  [[ ${SBX_TEST_GIT_REPO:-} =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] ||
    { echo 'SBX_TEST_GIT_REPO is not <owner>/<name>' >&2; return 1; }
  SRC=$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)
  export SRC NAME=sbxgit$$ SBXCTR=${SBXCTR_BIN:-$SRC/target/release/sbxctr}
  export SBXCTR_PROXY_MODE=dedicated XDG_CONFIG_HOME=$SBX_REMOTE_CONFIG URL=https://github.com/$SBX_TEST_GIT_REPO.git
  podman build -q -t "localhost/$NAME:test" -f "$SRC/images/proxy/Dockerfile" "$SRC"
  podman build -q -t "localhost/$NAME-agent:test" -f "$SRC/images/agent/Dockerfile" "$SRC"
  mkdir "$BATS_FILE_TMPDIR/project"
  cd "$BATS_FILE_TMPDIR/project" || return
  # init also locks the images, which these tests do not use: only that may fail
  "$SBXCTR" init --here --name "$NAME" --base-repo "$SRC" \
    --base-ref "$(git -C "$SRC" rev-parse HEAD)" </dev/null >../init.log 2>&1 ||
    grep -q '^sbx-local/IMAGES.lock Error' ../init.log || { cat ../init.log >&2; return 1; }
  sed -i.bak -e "s|^\[proxy\]\$|&\nimage = \"localhost/$NAME:test\"|" \
    -e "s|^\[agent\]\$|&\nimage = \"localhost/$NAME-agent:test\"|" sbxctr.toml
  # a proxy of its own, with the credentials of the config folder (AD-103)
  local dir=$XDG_CONFIG_HOME/sbxctr
  sed -i.bak "s|^\[proxy\.credentials\]\$|&\nfolder = \"$dir/credentials.enabled\"\nage_file = \"$dir/credentials.age\"|" sbxctr.toml
  grep -q '^age_file = ' sbxctr.toml
  "$SBXCTR" cred enable --yes github-git
  "$SBXCTR" up
}

teardown_file() {
  cd "$BATS_FILE_TMPDIR/project" && "$SBXCTR" down --now
  podman rmi "localhost/$NAME:test" "localhost/$NAME-agent:test" >/dev/null || true
  chmod -R u+rwx "$BATS_FILE_TMPDIR" || true
}

setup() { cd "$BATS_FILE_TMPDIR/project" || return; }

# agent <command>...: in the agent, for at most 60 s; git asks for nothing
agent() {
  podman exec -w /tmp -e GIT_TERMINAL_PROMPT=0 "$NAME.agent" timeout 60 "$@"
}

# lacks <text> <place>: fails when stdin has the text, without showing it. grep gets
# it through a pipe, as others can read a command line
lacks() {
  if grep -aF -f <(printf '%s\n' "$1") >/dev/null; then
    echo "the secret is in $2" >&2
    return 1
  fi
}

@test "AD-102 the agent clones and pushes to a private repository without a login" {
  # the repository can be empty at the first run
  run -0 agent git clone "$URL" one
  local old new
  old=$(agent sh -c 'grep -oE "[0-9]+" one/README.md 2>/dev/null | head -n 1' || true)
  new=$((${old:-0} + 1))
  run -0 agent sh -c 'cd one && printf "# Test of sbxctr\n\nRun %s\n" "$1" >README.md && git add README.md &&
    git -c user.name=sbxctr-test -c user.email=sbxctr-test@users.noreply.github.com commit -qm "Run $1" &&
    git push -q origin HEAD:main' - "$new"
  run -0 agent git clone -q --branch main "$URL" two
  run -0 agent cat two/README.md
  [[ $output == *"Run $new"* ]]
  run -0 agent sh -c 'cd one && git fetch -q origin main && git log -1 --format=%s FETCH_HEAD'
  [ "$output" = "Run $new" ]
}

@test "AD-102 the token is nowhere in the agent, also not as Base64" {
  local secret changed s
  secret=$(age -d -i "$SBXCTR_CREDENTIALS_AGE_IDENTITY" "$XDG_CONFIG_HOME/sbxctr/credentials.age" |
    sed -n 's/^secret = "\(.*\)"$/\1/p')
  [ "${#secret}" -gt 20 ]
  changed=$(podman diff --format json "$NAME.agent" | jq -r '(.added // []) + (.changed // []) | .[]')
  # the search finds something: the repository of the test before
  run agent sh -c 'grep -rlsF -- "Test of sbxctr" /tmp'
  [[ $output == */tmp/one/README.md* ]]
  # the search runs here, so that the secret does not get into the agent by it
  for s in "$secret" "$(printf 'x-access-token:%s' "$secret" | base64 -w0)"; do
    podman exec "$NAME.agent" sh -c 'cat /proc/[0-9]*/environ /proc/[0-9]*/cmdline 2>/dev/null; true' |
      lacks "$s" 'a process of the agent'
    podman exec -i "$NAME.agent" sh -c 'tr "\n" "\0" | xargs -0 cat 2>/dev/null; true' <<<"$changed" |
      lacks "$s" 'a file of the agent'
    podman logs "$NAME.proxy" 2>&1 | lacks "$s" 'the log of the proxy'
  done
}

@test "AD-102 without the credential, the same repository is closed" {
  "$SBXCTR" cred disable --yes github-git
  "$SBXCTR" up
  run ! agent git clone -q "$URL" three
}
