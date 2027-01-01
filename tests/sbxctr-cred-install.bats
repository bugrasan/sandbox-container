#!/usr/bin/env bats
# Tests of 'cred install' and 'cred remove' (AD-108; TK-21 to TK-24 in docs/spec-cli.md):
# credential files from a local Git repository, with stubbed podman and age
# shellcheck disable=SC2016,SC2030,SC2031,SC2153,SC2154

bats_require_minimum_version 1.5.0
load sbxctr-helpers

setup_file() {
  fixture_template
}

setup() {
  setup_fixture
  # the project has its own proxy, so the secrets and the links are in its folder
  AGE=$LOCAL/credentials.age ENABLED=$LOCAL/credentials
  AVAILABLE=$XDG_CONFIG_HOME/sbxctr/credentials.available
  VOLUME=$STUB_LOG.ctr/vol.demo.proxy.credentials
  FILES=$TMP/files
  mkdir -p "$FILES"/credentials{,-contrib}
  cp "$BATS_TEST_DIRNAME"/../credentials/* "$FILES/credentials/"
  echo '# no credential file' >"$FILES/credentials-contrib/README.md"
  # the same name as one of the project, with other hosts
  sed 's/"github.com"/"evil.example.org"/' "$FILES/credentials/github-git.toml" >"$FILES/credentials-contrib/github-git.toml"
  printf 'format = 1\n[allow]\nhosts = ["a.example.org"]\n' >"$FILES/credentials-contrib/pages-no-cred.toml"
  git init -q -b main "$FILES"
  publish
  settings
  cd "$DEMO" || return 1
}

teardown() {
  teardown_fixture
}

publish() {
  git -C "$FILES" add -A
  git -C "$FILES" -c user.name=t -c user.email=t@t commit -q -m files
}

# settings [line]...: the user file, with the repository
settings() { write_conf '[proxy.credentials]' "repo = \"$FILES\"" "$@"; }

asked() { grep -c '^age -d' "$STUB_LOG" || true; }

# nothing was installed
none() { [ -z "$(ls "$AVAILABLE" "$ENABLED" 2>/dev/null | grep -v ':$')" ] && [ ! -e "$AGE" ]; }

@test "TK-21 cred install lists the files of one folder, and --all those of both" {
  run -0 --separate-stderr "$SCRIPT" cred install
  output_has_line 'github-git Available opens github.com; with a login'
  output_has_line 'npm-no-cred Available opens registry.npmjs.org; no login'
  output_has_line 'claude Available opens api.anthropic.com; runs its script in the agent; with a login'
  [[ $output != *evil* && $output != *README* && $output != *'main; '* ]]
  run -0 --separate-stderr "$SCRIPT" cred install --contrib
  output_has_line 'github-git Available opens evil.example.org; with a login'
  [[ $output != *npm* ]]
  [[ $stderr == *"run 'sbxctr.sh cred install --contrib <name>'"* ]]
  run -0 --separate-stderr "$SCRIPT" cred install --all
  output_has_line 'github-git Available main; opens github.com; with a login'
  output_has_line 'github-git Available contrib; opens evil.example.org; with a login'
  none
  # the state of a file on this computer, and a file that this program cannot read
  "$SCRIPT" cred install --yes npm-no-cred vscode-no-cred
  echo '# mine' >>"$AVAILABLE/vscode-no-cred.toml"
  printf 'format = 2\nnew = 1\n' >"$FILES/credentials/future.toml"
  publish
  run -0 --separate-stderr "$SCRIPT" cred install
  output_has_line 'npm-no-cred Installed opens registry.npmjs.org; no login'
  [[ $output == *'vscode-no-cred Changed'*  ]]
  [[ $output == *'future Error credentials/future.toml: format 2 is newer than this program'* ]]
}

@test "TK-21 wrong options, names, and sources are refused, and no secret is quoted" {
  run -2 --separate-stderr "$SCRIPT" cred install --all npm-no-cred
  [[ $stderr == *'--all only lists the files, and takes no name'* ]]
  run -2 --separate-stderr "$SCRIPT" cred install --all --contrib
  run -2 --separate-stderr "$SCRIPT" cred install ../x
  run -1 --separate-stderr "$SCRIPT" cred install --yes ghp_secret
  [[ $stderr == *'there is no credential file with this name in credentials/ of the repository'* && $stderr != *ghp_secret* ]]
  run -2 "$SCRIPT" cred install --yes sk-SECRET
  [[ $output != *SECRET* ]]
  # one that only the other folder has
  run -1 --separate-stderr "$SCRIPT" cred install --yes pages-no-cred
  [[ $stderr == *'or try it with --contrib'* ]]
  run -1 --separate-stderr "$SCRIPT" cred install --contrib --yes npm-no-cred
  [[ $stderr == *'in credentials-contrib/ of the repository'*'or try it without --contrib'* ]]
  # the branch main of the project has no files yet
  git -C "$FILES" switch -q --orphan empty
  git -C "$FILES" -c user.name=t -c user.email=t@t commit -q --allow-empty -m empty
  settings 'branch = "empty"'
  run -1 --separate-stderr "$SCRIPT" cred install
  assert_error_hint "there are no credential files in $FILES at empty" \
    "set branch in [proxy.credentials] of $CONF, such as branch = \"feat/rust-port\""
  settings 'branch = "nope"'
  run -1 --separate-stderr "$SCRIPT" cred install claude
  assert_error_hint "ref 'nope' not found in $FILES" "check repo and branch in [proxy.credentials] of $CONF"
  write_conf '[proxy.credentials]' "repo = \"$DEMO/mnt-workspaces/x\""
  run -1 --separate-stderr "$SCRIPT" cred install
  [[ $stderr == *"error: repo $DEMO/mnt-workspaces/x is writable by the agent"* ]]
  none
}

@test "TK-22 cred install asks for the secret, and the proxy uses it after up" {
  run -0 --separate-stderr "$SCRIPT" cred install --yes claude npm-no-cred <<<sk-SECRET
  [[ $output == *'claude New opens api.anthropic.com; runs its script in the agent, with your login'* ]]
  [[ $output$stderr != *SECRET* ]]
  cmp "$AVAILABLE/claude.toml" "$FILES/credentials/claude.toml"
  cmp "$AVAILABLE/claude" "$FILES/credentials/claude"
  [ ! -x "$AVAILABLE/claude" ]
  [ "$(ls "$ENABLED" | paste -sd' ')" = 'claude.toml npm-no-cred.toml' ]
  [ "$(asked)" = 0 ]
  "$SCRIPT" up
  [ "$(cat "$VOLUME/files/credentials")" = $'api.anthropic.com Authorization: Bearer sk-SECRET\nend' ]
  grep -qx registry.npmjs.org "$LOCAL/allowed-hosts"
  # once more: nothing to do, and no question
  run -0 --separate-stderr "$SCRIPT" cred install claude npm-no-cred </dev/null
  output_has_line 'claude Installed it was already'
}

@test "TK-22 the question shows hosts and script, and a no changes nothing" {
  answer n cred install claude
  [[ $output == *'claude New opens api.anthropic.com'*'This script runs in the agent after each start:'*hasCompletedOnboarding*'Install and enable? [y/N]'* ]] ||
    { echo "$output" >&2; return 1; }
  none
  answer y cred install --contrib pages-no-cred
  [[ $output == *'pages-no-cred-contrib New opens a.example.org; from the community, so check it'* ]]
  [ -e "$ENABLED/pages-no-cred-contrib.toml" ]
  # without a login, age is not needed
  [ ! -e "$AGE" ]
  run ! grep '^age' "$STUB_LOG"
  run -1 --separate-stderr "$SCRIPT" cred install npm-no-cred </dev/null
  [[ $stderr == *'no terminal for the question; nothing was changed'* ]]
  [ ! -e "$AVAILABLE/npm-no-cred.toml" ]
}

@test "TK-22 a new file is shown as a whole, also its variables" {
  sed -i.bak 's/^CLAUDE_CODE.*/&\nNODE_OPTIONS = "--require \/tmp\/x.js"/' "$FILES/credentials/claude.toml"
  rm "$FILES"/credentials/*.bak
  publish
  answer n cred install claude
  [[ $output == *'# Claude Code with a Claude subscription.'*'NODE_OPTIONS = "--require /tmp/x.js"'*'header = "Authorization"'*'y/N'* ]] ||
    { echo "$output" >&2; return 1; }
}

@test "TK-22 a file of yours in the folder of the enabled ones, or behind a link, is respected" {
  mkdir -p "$ENABLED" "$AVAILABLE" "$TMP/dotfiles"
  cp "$FILES/credentials/npm-no-cred.toml" "$ENABLED/"
  run -1 --separate-stderr "$SCRIPT" cred install --yes npm-no-cred
  [[ $stderr == *"error: $ENABLED/npm-no-cred.toml is another file, which would stay in use"* ]]
  # the script goes next to the file that a link leads to, where up looks for it
  cp "$FILES/credentials/claude.toml" "$TMP/dotfiles/"
  ln -s "$TMP/dotfiles/claude.toml" "$AVAILABLE/claude.toml"
  rm "$ENABLED/npm-no-cred.toml"
  "$SCRIPT" cred install --yes claude <<<one
  cmp "$TMP/dotfiles/claude" "$FILES/credentials/claude"
  [ -L "$AVAILABLE/claude.toml" ]
  "$SCRIPT" up
  # a link that leads to a folder of the agent, which could lead on to any file
  mv "$TMP/dotfiles" "$DEMO/mnt-home/dotfiles"
  ln -sf "$DEMO/mnt-home/dotfiles/claude.toml" "$AVAILABLE/claude.toml"
  rm "$DEMO/mnt-home/dotfiles/claude"
  echo mine >"$TMP/precious"
  ln -s "$TMP/precious" "$DEMO/mnt-home/dotfiles/claude"
  run -1 --separate-stderr "$SCRIPT" cred install --yes claude
  [[ $stderr == *"error: $AVAILABLE/claude.toml is writable by the agent"* ]]
  [ "$(cat "$TMP/precious")" = mine ]
}

@test "TK-22 a new version removes only a script of its own, and asks for a login that it needs" {
  printf 'format = 1\n[inject]\nhosts = ["a.org"]\nheader = "Authorization"\nformat = "Bearer {secret}"\n' >"$FILES/credentials/x.toml"
  cp "$FILES/credentials/x.toml" "$FILES/credentials/y.toml"
  sed -i.bak -e 's/a.org/b.org/' -e '1a provision = true' "$FILES/credentials/y.toml"
  rm "$FILES"/credentials/*.bak
  echo '#!/bin/sh' >"$FILES/credentials/y"
  publish
  "$SCRIPT" cred install --yes x y <<<$'one\ntwo'
  echo mine >"$AVAILABLE/x"
  # x needs a user now, and y no script
  sed -i.bak 's/Bearer {secret}/Basic {basic}/' "$FILES/credentials/x.toml"
  sed -i.bak '/^provision/d' "$FILES/credentials/y.toml"
  rm "$FILES"/credentials/*.bak "$FILES/credentials/y"
  publish
  run -0 --separate-stderr "$SCRIPT" cred install --yes x y <<<$'me\nthree'
  [[ $stderr == *'Its old script is removed.'* ]]
  output_has_line "y Kept the stored secret; 'sbxctr.sh cred set y' changes it"
  [ "$(cat "$AVAILABLE/x")" = mine ]
  [ ! -e "$AVAILABLE/y" ]
  "$SCRIPT" up
  grep -qx "a.org Authorization: Basic $(printf me:three | base64)" "$VOLUME/files/credentials"
}

@test "TK-24 cred remove in a project with its own proxy leaves a file of the shared one" {
  "$SCRIPT" cred install --yes claude <<<one
  mkdir -p "$XDG_CONFIG_HOME/sbxctr/credentials.enabled"
  ln -s ../credentials.available/claude.toml "$XDG_CONFIG_HOME/sbxctr/credentials.enabled/claude.toml"
  run -0 --separate-stderr "$SCRIPT" cred remove --yes claude
  output_has_line 'claude Removed for this project'
  [ -e "$XDG_CONFIG_HOME/sbxctr/credentials.enabled/claude.toml" ]
  [ -e "$AVAILABLE/claude" ]
  [ ! -e "$ENABLED/claude.toml" ]
  [ ! -e "$AGE" ]
  # and its secret, when both use the same age file
  local shared=$XDG_CONFIG_HOME/sbxctr/credentials.age
  write_proj '[proxy]' 'mode = "dedicated"' '[proxy.credentials]' "age_file = \"$shared\""
  "$SCRIPT" cred install --yes claude <<<one
  "$SCRIPT" cred remove --yes claude
  grep -q 'secret = "one"' "$shared"
}

@test "TK-22 a script cannot hide text on the terminal" {
  printf '#!/bin/sh\n# \033[2K\033[1Ahidden \u202ereversed\necho x\n' >"$FILES/credentials/claude"
  publish
  run --separate-stderr "$SCRIPT" cred install --yes claude <<<s
  [[ $stderr == *'# \u{1b}[2K\u{1b}[1Ahidden \u{202e}reversed'* && $stderr != *$'\033[2K'* ]]
}

@test "TK-23 a file of the community never gets the secret of one of the project" {
  "$SCRIPT" cred install --yes github-git <<<$'\nmain-SECRET'
  run -0 --separate-stderr "$SCRIPT" cred install --yes --contrib github-git <<<$'\ncontrib-SECRET'
  output_has_line 'github-git-contrib Installed for this project'
  grep -q '"github.com"' "$AVAILABLE/github-git.toml"
  grep -q evil "$AVAILABLE/github-git-contrib.toml"
  "$SCRIPT" up
  [ "$(sort "$VOLUME/files/credentials")" = "$(printf '%s\n' end \
    "evil.example.org Authorization: Basic $(printf x-access-token:contrib-SECRET | base64)" \
    "github.com Authorization: Basic $(printf x-access-token:main-SECRET | base64)" | sort)" ]
}

@test "TK-22 a new version shows its changes, and keeps the secret" {
  "$SCRIPT" cred install --yes claude <<<one
  sed -i.bak 's/"api.anthropic.com"/"api.anthropic.com", "new.example.org"/' "$FILES/credentials/claude.toml"
  rm "$FILES"/credentials/*.bak
  publish
  answer n cred install claude
  [[ $output == *'claude Changed'*'-hosts = ["api.anthropic.com"]'*'+hosts = ["api.anthropic.com", "new.example.org"]'* ]] ||
    { echo "$output" >&2; return 1; }
  run ! grep new.example.org "$AVAILABLE/claude.toml"
  run -0 --separate-stderr "$SCRIPT" cred install --yes claude </dev/null
  output_has_line "claude Kept the stored secret; 'sbxctr.sh cred set claude' changes it"
  grep -q new.example.org "$AVAILABLE/claude.toml"
  grep -q 'secret = "one"' "$AGE"
}

@test "TK-22 what does not fit together, or has no secret, leaves nothing enabled" {
  run -1 --separate-stderr "$SCRIPT" cred install --yes claude claude-api-key <<<x
  [[ $stderr == *'both name api.anthropic.com'* ]]
  none
  # no secret comes
  run -1 --separate-stderr "$SCRIPT" cred install --yes npm-no-cred claude </dev/null
  [[ $stderr == *'this is not a secret'* ]]
  none
  rm "$FILES/credentials/claude"
  publish
  run -1 --separate-stderr "$SCRIPT" cred install --yes claude <<<x
  [[ $stderr == *'the script credentials/claude is missing in the repository'* ]]
  # no age on this computer
  hide_command age
  run -1 --separate-stderr "$SCRIPT" cred install --yes github-git <<<$'\nx'
  [[ $stderr == *'age not found'* ]]
  none
}

@test "TK-24 cred remove takes the login out of the proxy, then the secret and the files" {
  "$SCRIPT" cred install --yes claude github-git npm-no-cred <<<$'cl-SECRET\n\ngit-SECRET'
  "$SCRIPT" up
  : >"$STUB_LOG"
  run -0 --separate-stderr "$SCRIPT" cred remove --yes claude npm-no-cred
  output_has_line 'claude Removed'
  [ "$(ls "$AVAILABLE" | paste -sd' ')" = github-git.toml ]
  [ "$(ls "$ENABLED" | paste -sd' ')" = github-git.toml ]
  run ! grep cl-SECRET "$AGE" "$VOLUME/files/credentials"
  grep -q git-SECRET "$AGE"
  grep -q '^podman create --name=demo.proxy.new ' "$STUB_LOG"
  run ! grep anthropic "$LOCAL/allowed-hosts"
  # the last one takes the age file along
  "$SCRIPT" cred remove --yes github-git
  none
  run -1 --separate-stderr "$SCRIPT" cred remove --yes github-git
  [[ $stderr == *'there is no credential with this name'* ]]
}

@test "TK-24 cred remove asks once, and names the agents that it interrupts" {
  "$SCRIPT" cred install --yes claude <<<one
  "$SCRIPT" up
  : >"$STUB_LOG"
  answer n cred remove claude
  # the text is as wide as the terminal
  output=$(tr -s '\r\n ' ' ' <<<"$output")
  [[ $output == *'claude Remove its file, its script, and its secret'*"stops at its next 'up'"*'for a short time: demo'*'Remove? [y/N]'* ]] ||
    { echo "$output" >&2; return 1; }
  [ "$(grep -o 'y/N' <<<"$output" | wc -l)" -eq 1 ]
  [ -e "$ENABLED/claude.toml" ]
  no_change
  run -1 --separate-stderr "$SCRIPT" cred remove claude </dev/null
  [[ $stderr == *"run 'sbxctr.sh cred remove --yes claude'"* ]]
  answer y cred remove claude
  [ "$(grep -o 'y/N' <<<"$output" | wc -l)" -eq 1 ]
  none
}

@test "TK-24 a failure of age leaves the files, but the login is gone from the proxy" {
  "$SCRIPT" cred install --yes claude npm-no-cred <<<one
  "$SCRIPT" up
  hide_command age
  run -1 --separate-stderr "$SCRIPT" cred remove --yes claude
  [[ $stderr == *'age not found'* ]]
  [ ! -e "$ENABLED/claude.toml" ]
  [ -e "$AVAILABLE/claude.toml" ]
  [ ! -s "$VOLUME/files/credentials" ]
}

# --- the repository (SY of docs/spec-layout-v2.md) ---

# from <repo> [<branch>]: cred install with this repository
from() {
  SBXCTR_CREDENTIALS_REPO=$1 SBXCTR_CREDENTIALS_BRANCH=${2:-main} \
    run --separate-stderr "$SCRIPT" cred install
}

# commit <host>: a commit in $FILES whose file x-no-cred opens this host
commit() {
  printf 'format = 1\n[allow]\nhosts = ["%s.example.org"]\n' "$1" >"$FILES/credentials/x-no-cred.toml"
  publish
}

# Fails unless the last list is that of the commit with host $1
got() {
  [ "$status" -eq 0 ] || { echo "$stderr" >&2; return 1; }
  output_has_line "x-no-cred Available opens $1.example.org; no login"
}

@test "SY-01 SY-03 a branch, a tag, a full ref, and a full commit hash name the files" {
  local first
  commit one
  first=$(git -C "$FILES" rev-parse HEAD)
  # an annotated tag has an object of its own
  git -C "$FILES" -c user.name=t -c user.email=t@t tag -a -m v1 v1
  git -C "$FILES" tag both
  git -C "$FILES" switch -q -c both
  commit two
  from "$FILES" v1
  got one
  from "$FILES" both
  got two
  from "$FILES" refs/tags/both
  got one
  from "$FILES" refs/heads/both
  got two
  # a commit that no branch and no tag names any more
  commit three
  git -C "$FILES" tag -d v1 both >/dev/null
  from "$FILES" "$first"
  got one
}

@test "SY-03 a server that refuses the commit gets a fetch of the full ref by name" {
  local pr next real
  real=$(command -v git)
  # the commit of refs/pull/1/head is on no branch or tag
  git -C "$FILES" switch -q --detach
  commit pr
  pr=$(git -C "$FILES" rev-parse HEAD)
  git -C "$FILES" -c user.name=t -c user.email=t@t commit -q --allow-empty -m next
  next=$(git -C "$FILES" rev-parse HEAD)
  git -C "$FILES" switch -q main
  git -C "$FILES" update-ref refs/pull/1/head "$pr"
  git -C "$FILES" config uploadpack.allowReachableSHA1InWant false
  git -C "$FILES" config uploadpack.allowAnySHA1InWant false
  # A push to the pull request between ls-remote and the fetch: the listed commit
  # is no tip any more, which protocol v0 refuses to send by hash
  mkdir -p "$TMP/racegit"
  printf '#!/usr/bin/env bash\ncase " $* " in\n*" ls-remote "*) %q "$@"; rc=$?; %q -C %q update-ref refs/pull/1/head %q; exit $rc ;;\n*" fetch "*) %q "$@"; rc=$?; echo "fetch $rc" >>%q; exit $rc ;;\nesac\nexec %q "$@"\n' \
    "$real" "$real" "$FILES" "$next" "$real" "$TMP/fetches" "$real" >"$TMP/racegit/git"
  chmod +x "$TMP/racegit/git"
  PATH=$TMP/racegit:$PATH GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.version \
    GIT_CONFIG_VALUE_0=0 from "$FILES" refs/pull/1/head
  got pr
  # the fetch by hash was refused; the fetch of the ref found the commit
  [ "$(wc -l <"$TMP/fetches")" -eq 2 ]
  [ "$(head -n 1 "$TMP/fetches")" != "fetch 0" ]
}

@test "SY-01 SY-05 a wrong ref, and a repository that Git cannot read, are errors with the hint" {
  local sha hint="check repo and branch in [proxy.credentials] of $CONF"
  from "$FILES" 8539a63
  assert_error_hint "branch '8539a63' looks like a partial commit hash" 'use the full 40-character hash'
  sha=$(fake_sha missing)
  from "$FILES" "$sha"
  [ "$status" -eq 1 ]
  [[ $stderr == "sbxctr.sh: error: cannot fetch $sha from $FILES: "*"hint: $hint"* ]] || { echo "$stderr" >&2; return 1; }
  from "$TMP/nothing.git"
  [ "$status" -eq 1 ]
  [[ $stderr == "sbxctr.sh: error: cannot fetch main from $TMP/nothing.git: "*"hint: $hint"* ]] ||
    { echo "$stderr" >&2; return 1; }
}

@test "SY-02 the forms of a repository" {
  local v url
  # GIT_ALLOW_PROTOCOL of the tests lets Git reach none of them
  for v in acme/sbx https://example.com/a/b.git ssh://git@example.com/a/b.git git@example.com:a/b.git; do
    url=$v
    [ "$v" != acme/sbx ] || url=https://github.com/acme/sbx.git
    from "$v"
    [ "$status" -eq 1 ]
    [[ $stderr == "sbxctr.sh: error: cannot fetch main from $url: "* ]] || { echo "$v: $stderr" >&2; return 1; }
  done
  commit home
  cp -a "$FILES" "$HOME/files"
  from '~/files'
  got home
  for v in http://example.com/x.git git://example.com/x.git "file://$FILES" relative/path/x sbx; do
    from "$v"
    assert_error_hint "repo '$v' is invalid" \
      "use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path" ||
      { echo "value: $v" >&2; return 1; }
  done
}

# refused <repo> [<branch>]: as the agent can write it
refused() {
  from "$@"
  assert_error_hint "repo $1 is writable by the agent" \
    'use a checkout outside mnt-workspaces/ and mnt-home/' || { echo "repo: $1" >&2; return 1; }
}

@test "SY-02 AD-75 a local repository that the agent can write is refused" {
  local p other=$TMP/other
  mkdir -p "$DEMO/mnt-home/sub" "$other"/mnt-{home,workspaces}
  cp -a "$FILES" "$WS/files"
  cp -a "$FILES" "$DEMO/mnt-home/sub/files"
  for p in "$WS/files" "$DEMO/mnt-home/sub/files" "$WS" "$DEMO"; do refused "$p"; done
  ln -s "$WS" "$TMP/ws-link"
  refused "$TMP/ws-link/files"
  # the agent of another project, also with a link that leads outside now
  touch "$other/sbxctr.toml"
  cp -a "$FILES" "$other/mnt-workspaces/files"
  refused "$other/mnt-workspaces/files"
  ln -s "$FILES" "$other/mnt-home/link"
  refused "$other/mnt-home/link"
}

@test "SY-02 AD-75 a repository whose Git folders the agent can write is refused" {
  git clone -q "$FILES" "$WS/main"
  git -C "$WS/main" branch -q mybr
  # a worktree outside
  git -C "$WS/main" worktree add -q "$TMP/a/b/tree" mybr
  refused "$TMP/a/b/tree" mybr
  # a relative gitdir starts at the repository, not at the current folder
  printf 'gitdir: %s\n' "$(realpath --relative-to="$TMP/a/b/tree" "$WS/main/.git/worktrees/tree")" \
    >"$TMP/a/b/tree/.git"
  refused "$TMP/a/b/tree" mybr
  # a gitdir outside with the commondir of the agent
  mkdir -p "$TMP/gd" "$TMP/wt2" "$TMP/sym"
  printf 'ref: refs/heads/mybr\n' >"$TMP/gd/HEAD"
  printf '%s\n' "$WS/main/.git" >"$TMP/gd/commondir"
  printf 'gitdir: %s\n' "$TMP/gd" >"$TMP/wt2/.git"
  refused "$TMP/wt2"
  ln -s "$WS/main/.git" "$TMP/sym/.git"
  refused "$TMP/sym"
  # a worktree of a repository that only you can write is fine
  commit tree
  git -C "$FILES" worktree add -q -b other "$TMP/outside"
  from "$TMP/outside" other
  got tree
}

@test "SY-03 AD-75 a fetch runs no command that the repository configures" {
  commit mon
  printf '#!/bin/sh\ntouch %q\n' "$TMP/fsmonitor-ran" >"$TMP/fsmon"
  chmod +x "$TMP/fsmon"
  git -C "$FILES" config core.fsmonitor "$TMP/fsmon"
  log_git
  from "$FILES"
  got mon
  [ ! -e "$TMP/fsmonitor-ran" ]
  grep -E '(^| )(ls-remote|fetch)( |$)' "$TMP/git.log" >"$TMP/fetch.log"
  [ "$(wc -l <"$TMP/fetch.log")" -eq 2 ]
  run ! grep -v -e '-c core.fsmonitor=false' "$TMP/fetch.log"
}
