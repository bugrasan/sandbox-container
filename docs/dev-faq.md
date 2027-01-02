# Dev FAQ – agent sandbox

Sources: this repository (`src/`, `images/`, `.github/`), and the Docker, Podman, and Git docs linked below.
Statements marked "unverified" or "untested" have not been run.

## Layout

**Where does the project name come from, and why not from the folder name?**
- `[project] name` in `sbxctr.toml` is the only source; `init` always writes it (AD-78 in `arch-decisions.md`, WS-07 in `spec-layout-v2.md`)
- It matches `^[a-z0-9][a-z0-9_-]{0,30}$`, with at most 31 characters
- A project can be moved, renamed, or published without losing its name, because the folder name does not matter
- The project name and the repo folders in `mnt-workspaces/` are independent; no project name is reserved, but a repo folder cannot be `worktrees`
- `init` creates `<code dir>/<name>`; `--here` uses the current folder, and `--dir` a folder of your choice
- The name has no environment variable: one left over in a shell would point `up` or `down` in every project at the containers of one
- Without a valid name, the commands that act on containers stop; `update`, `config show`, `config gen`, and `config keys` still work

**Why does `sbxctr` stop with `the name '<name>' is in use by <folder>`?**
- The containers are named after the project, so `up` in a second folder of the same name would replace the containers of the first
- `sbxctr` reads the folder from the label `sbxctr.root` of the containers, and stops when it is another folder that still exists (CM-11 in `spec-layout-v2.md`)
- A copied project folder keeps the name of the original; set another `[project] name` in the copy
- TD-22 in `tech-debt.md` lists the edge cases that the check does not cover

**Where can I run `sbxctr` from?**
- From any folder at or below a folder that holds `sbxctr.toml`: the command walks up from the current folder (`pwd -P`) to the first such folder
- It never uses its own location; a project holds no copy of `sbxctr` (`docs/spec-layout-v2.md`, CM-01)
- Without a marker: `no project root found: no sbxctr.toml in <folder> or above; run '<command> init --here' ...`; run `init --here` in the project folder of an existing project, or `cd` into a project
- The installed `<dir>/sbxctr` is a copy, not a link; the aliases are symlinks to it (AD-14, AD-111)
- To update it, download the release asset of your platform and run `./sbxctr install --force`
- Nested projects: the nearest `sbxctr.toml` above the current folder wins; one in `mnt-workspaces/` or `mnt-home/` of another project is refused, because the agent can write there (AD-93)

**What does `sbxctr.toml` in the project folder hold?**
- It is the root marker and the project config file; `init` and `config gen --project` write it from one template
- It is TOML, like the user config file, and the same parser reads both; neither is sourced (AD-20)
- The section says the scope: `[user]` only in the user file; `[project]`, `[agent]`, and `[proxy]` in both files, as defaults in the user file and overrides in `sbxctr.toml` (AD-74)
- Every key belongs to exactly one section; `config keys` prints the section and the files of each key
- Precedence: command-line option, environment variable, project file, user file, default; each file is read in the one section of the key, with no fallback
- The user file is `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`; `sbxctr.conf` and `.sbxctr` are ignored (AD-28)

**Which commands read the config files?**
- Every command that needs a setting: `init`, `pm`, `config`, `exec`, `update`, `install`, the top-level commands, and the completion commands; `config keys` and `config gen --user` do not need a project
- v4 read the user file only in `init` and the completion commands; AD-15 changed that
- The user file holds `[user]` (`code_dir`, `install_dir`, `aliases`, `hints`, `hint_alias`) and defaults for the other sections, such as `runtime` and `image`; it never sets the project name or the paths
- `sbxctr config gen --user` writes a file with every section and key commented out; `config keys` lists each key with its files, sections, and default; `config show` shows the effective values and their origin

**Why does `sbxctr` warn that `[user]` or a key belongs elsewhere?**
- `[user]` holds `code_dir`, `install_dir`, `aliases`, `hints`, and `hint_alias`; only `config.toml` may hold it (AD-74)
- These keys describe your machine, and `init`, `install`, and `completion` run before or outside a project, so a value in `sbxctr.toml` would never apply
- `[user]` in `sbxctr.toml` prints `<file>:<n>: [user] is allowed in the user file only` once, and its keys are skipped
- A key under the wrong section prints `<file>:<n>: '<key>' is not a key of [<this section>]`, with the right section in the hint, and is skipped, for example `runtime` under `[agent]`
- Fix: move the line to the file and section that the message names; the first line of `sbxctr config show --user` has the real path of the user file
- `[project] name`, `[agent] working_dir`, and `[agent] mounts` are project-only keys; in the user file, `working_dir` for example prints `<file>:<n>: 'working_dir' is a project setting; put it in the sbxctr.toml of the project` and is skipped
- The scope limits only the files: an env variable overrides both, but `name` has none
- `sbxctr config keys` shows the `section:` and `files:` lines of each key, and `config gen --project` writes only the keys that the project file may hold

**How are the environment names of the keys formed?**
- A unique key has the env name `SBXCTR_` plus the key in uppercase, for example `SBXCTR_RUNTIME` and `SBXCTR_PROXY_TIMEOUT` (`docs/spec-toml-config.md`, S13.3)
- A key that exists in more than one section adds the section: `SBXCTR_AGENT_PULL_POLICY` and `SBXCTR_PROXY_PULL_POLICY`
- So do names that are not specific on their own: `mode` is `SBXCTR_PROXY_MODE`, and `working_dir` is `SBXCTR_AGENT_WORKING_DIR`
- `image` has no `SBXCTR_` name; its variable is `SBX_AGENT_IMAGE` or `SBX_PROXY_IMAGE`
- `[project] name` has no env name, because an exported variable would apply to every project (AD-78)
- `config keys` prints the env name of each key

**Why is `sbxctr` a Rust program, and where is the old script?**
- It was a Bash script of 6677 lines until version 8; the port keeps the commands, texts, files, and exit codes (AD-88)
- The tag `10.0.0` has `sbxctr.sh` and `docs/port-map.md`, which lists where each function went
- The host needs no `getopt`, `jq`, `sha256sum`, or GNU tools any more

**Why is `mnt-workspaces/` mounted as one folder?**
- With relative paths, `mnt-workspaces/worktrees/<repo>/<branch>/.git` holds `gitdir: ../../../<repo>/.git/worktrees/<id>`, and `<repo>/.git/worktrees/<id>/gitdir` points back the same way
- These links resolve only if the repos and `worktrees/` keep their places on both sides; one bind mount of `mnt-workspaces/` at `/workspaces` keeps them (AD-53)
- A repo cloned into `mnt-workspaces/` later appears at `/workspaces/<repo>` at once
- Absolute links (the Git default) break in the container, because host paths differ from container paths

**Why do relative worktrees need Git 2.48 or later on the host and in the image?**
- Git 2.48 added relative worktree links and a repository extension that protects them from older Git ([Git 2.48 release notes](https://raw.githubusercontent.com/git/git/master/Documentation/RelNotes/2.48.0.adoc))
- Setting `worktree.useRelativePaths` to `true` implies `extensions.relativeWorktrees` and makes the repository incompatible with older Git ([git-worktree](https://git-scm.com/docs/git-worktree))
- A relative worktree sets `extensions.relativeWorktrees` and `core.repositoryformatversion=1`; extensions need version 1 ([extensions](https://raw.githubusercontent.com/git/git/master/Documentation/config/extensions.adoc))
- Git that does not know an extension of a version 1 repository must not operate on it ([repository-version](https://raw.githubusercontent.com/git/git/master/Documentation/technical/repository-version.adoc))
- So an older Git on either side refuses the whole repository, not only the worktree
- `up` sets `worktree.useRelativePaths` in the agent (AD-69); see "How is the Git version checked?" for the warnings

**What is in `sbx-local/`?**
- `IMAGES.lock` with the digests of the images, the files that `up` mounts into the proxy, and the credentials of a project with its own proxy (`docs/spec-layout-v2.md`, LY-01)
- It is not mounted into the agent, so the agent cannot change its own rules (LY-05)
- Until version 10 there were also base files in `sbx-base/` and your copies of them, the shadows; version 11 has neither (AD-109)

**How is the Git version checked?**
- Relative worktrees need Git 2.48 or later on the host and in the agent image
- `init` runs `git --version` on the machine it runs on, which is usually the host, and prints the warning line `! git  Outdated  <version> is older than 2.48; ...` below 2.48
- `up` checks the host Git before it sets `worktree.useRelativePaths`; below 2.48 it sets nothing and warns once
- `pm up` runs `git --version` in the agent container after the start and warns below 2.48; if the call fails or takes more than 60 seconds, it prints `warning: could not check Git in the agent` with the reason
- Neither check changes the exit code

**Why does `up` set `worktree.useRelativePaths` in the agent?**
- With absolute links, a worktree's `.git` file names a host path that does not exist in the container, so Git fails there
- Git in the container also sees the host worktrees as deleted; `git worktree prune` or automatic cleanup removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))
- `up` sets it after the agent has started, for each repo in `mnt-workspaces/` that lacks it, so a repo cloned later gets it too; `init` no longer sets it on the host (AD-69)
- `[project] relative_worktrees = "off"` turns it off, and `init --no-relative-worktrees` writes that line

**Which Git identity does the agent use, and where does it start?**
- `[agent] git_author` is `none` by default: `sbxctr` does not touch the agent's Git config, so the agent cannot commit until a repo or a mounted Git config has an identity
- With `host` or `app`, `up` runs `git config --global` in the agent; an identity in a repo's own `.git/config` wins (AD-79)
- It does not depend on the credentials: a token authenticates pushes, while the identity only creates commits
- `sbxctr` uses no `GIT_AUTHOR_*` variables, because they would override the identity of every repo
- Without `[agent] working_dir`, the agent starts in the working directory of its image, `/home/vscode` for the published image

## Containers

**What is the difference between `stop` and `down`?**
- `stop` keeps the containers, stopped, and their networks; `start` starts them again, creates nothing, and applies no changed setting
- `down` removes the containers and their networks; the next `up` creates them again, and files of the agent outside its mounts are lost
- `up` alone applies a changed setting: it makes only the container new that it concerns
- Mounted folders are never affected

**Why does `sbxctr` not use Podman's API or compose for the containers?**
- The Docker-compatible API of Podman ignores the runtime and starts a normal container instead of gVisor or krun; the CLI honors it (tested on 2026-12-30)
- With the CLI, `podman inspect` can check the settings before the first start (IV-02)

**Why is the user of the proxy not mapped to me, as that of the agent?**
- Files of the agent in `mnt-workspaces/` must belong to you, so its UID 1000 is you on the host (`keep-id`)
- The proxy writes no file on the host; its UID 13 is a UID on the host without any rights, so a way out of the proxy gives nothing

**How are the containers named, and why?**
- `<name>.agent`, and `sbxctr.shared.proxy` for the proxy of all projects, or `<name>.proxy` with `mode = "dedicated"` (AD-103)
- A stable name lets you run `podman logs sbxctr.shared.proxy` without `sbxctr`

## Operations

**What do I do after I deleted the folder of the CA (`~/.config/sbxctr/ca/`)?**
- Run `sbxctr down` and `sbxctr up` in each project: the next `up` makes a new CA, but a running container still has the deleted files (AD-98)

**How do I open up the proxy, and what does it cost?**
- For now: `sbxctr proxy-restart --allow-all-hosts`; for good: `allow_all_hosts = true` in `[proxy]` (AD-112; `INSTRUCTIONS.md`, section 9)
- Cost: the agent can send data to any public host, so a prompt injection can leak code and secrets

**Why do diffs go from the current file to the new result?**
- `-` lines show what the new result removes from your file, and `+` lines show what it adds; that is the question before you write (AD-31)
- `config mounts --diff` and `config gen --diff` follow it
- A missing file compares as `/dev/null`, so the whole result shows as `+` lines
- Scripts and tests that parse the diff direction must follow it

**When does `sbxctr` color its output?**
- Only when the stream has the terminal form (`--console`, OUT-04), is a terminal, and `NO_COLOR` is unset; an empty `NO_COLOR=` also turns it off
- So a pipe, a file, and a test harness get plain text
- To test the color, use a pseudo-terminal such as `script` (the helper `run_in_tty` in `tests/sbxctr-helpers.bash`)

**Can I reload Squid instead of making the proxy new?**
- No: a mounted file that was replaced keeps its old content in a running container, and `squid.conf` sets `pid_filename none`
- `sbxctr up` and `sbxctr proxy-restart` check the files, then make only the proxy new

**Why does `keep` not pause or stop the container?**
- A pause gives no consistent copy: a program that is in the middle of a write stays there, with half of its data in the file
- A `keep` that is killed after the pause would leave the container paused
- A stop deletes the files in a `tmpfs`, such as `/tmp` of the proxy
- A stop also interrupts a running agent session, so you decide when: `keep` only warns, and `sbxctr stop` before `keep` gives a consistent copy (AD-87)

**Why does `keep` copy to a staging folder first?**
- `podman cp` that fails leaves a partial copy, so a folder in `sbx-keep/` without `.partial.` in its name is always complete (KP-10, KP-11)
- `podman cp` can also exit 0 and copy nothing, so `keep` checks that each copy exists (checked with Podman 6.2.1 and a symlink to `/proc`)

## Podman specifics

**Why does `up` wait for the proxy?**
- Without the wait, `up` returned when the containers started, and the first request of the agent could reach a proxy that does not listen yet; curl then reports `000` (issue #37)
- The health check of the proxy passes when port 3128 accepts a connection at an address that is not the loopback one (CT-10)
- `up` and `start` poll it for at most `proxy_timeout` seconds (default 60)
- Open point: the wait uses `podman healthcheck run`; a Docker runtime needs its own variant, for example `docker inspect --format '{{.State.Health.Status}}'` (unverified)

**Why `http_proxy = false` in `containers.conf`?**
- `podman run` copies the host's proxy variables into containers, which could let the agent bypass Squid (PIT-01, HRD-05)
- `sbxctr` passes `--http-proxy=false` for its containers (CT-07), so the setting only helps the other containers of the host
- Cost: no container gets your host proxy, for example during builds

**Why does Docker not need it?**
- Docker injects proxy variables only from `proxies` in `~/.docker/config.json`: https://docs.docker.com/engine/cli/proxy/
- If you set `proxies`, the same bypass risk applies

## Build and run issues (Podman)

**Why does the agent image build fail at `apt-get purge -y sudo`?**
- The `sudo` pre-removal script refuses to run when no root password is set, so `apt-get` exits with code 100
- `images/agent/Dockerfile` sets `SUDO_FORCE_REMOVE=yes` for this step; the image must ship without sudo (HRD-02)

**Why does `mount` in a container show my host username and home directory?**
- It prints the root overlay options (`lowerdir`, `upperdir`, `workdir`), which are host paths in Podman's storage under `~/.local/share/containers/storage`
- Only path metadata leaks; the container cannot reach those paths (no capabilities, no-new-privileges)
- No container option hides it; a neutral `graphroot` or a dedicated host user would (untested, optional item in the README Todo)

## Testing a pull request on GitHub

**How do I start a test run for a pull request?**
- Comment `/gh-test` on the PR to run the default cells: `linux-amd64:unit` (bats) plus `linux-amd64:podman` and `linux-arm64:podman` (real containers)
- Comment `/gh-test linux-arm64:podman` to run that single cell
- Words combine as a union: `/gh-test linux-arm64 podman` runs `linux-amd64:podman`, `linux-arm64:podman`, and `linux-arm64:docker`
- The unit cells (`linux-amd64:unit`, `macos:1`, `macos:2`) run `tests/`, and the podman cells `tests/live/` with real containers (AD-51)
- Or open the Actions tab, pick `gh-test`, choose "Run workflow", and fill in `pr` (the PR number), `cells`, and `tests`
- For a PR against `feat/rust-port`, use this second way and pick the branch `feat/rust-port`, or run `gh workflow run gh-test.yaml --ref feat/rust-port -f pr=<n> -f cells=default`; a comment runs the scripts of `main`, which do not build the Rust binary (AD-96)
- The comment must start with `/gh-test` as its first word; `/gh-testing` does nothing
- Selection words are in `INSTRUCTIONS.md`, "Testing a pull request on GitHub"

**How do I run only some of the tests?**
- `gh workflow run gh-test.yaml --ref <branch> -f pr=<n> -f cells="linux-amd64:unit podman" -f tests="sbxctr-init live/keep"` runs these two files; the names are those of `tests/` without `.bats`
- Such a partial run has its own comment and the commit status `gh-test-partial`; the status `gh-test` comes only from a full run (AD-105)
- Before the merge, a full run on the final state: `-f cells="default macos"`, without `tests`
- The full run leaves out the tests of the CI scripts when the PR does not change what they check; the comment names them

**Who may start a run?**
- A comment starts a run only when its author is the owner, a member, or a collaborator; other comments are ignored
- The author must also have admin, maintain, or write permission on the repository; otherwise the job summary notes the refusal and no test runs
- `workflow_dispatch` needs write access to the repository
- The PR must be open and come from a branch of this repository; fork PRs are refused
- The workflow file must exist on the default branch

**How do I read the report?**
- The bot posts one comment and updates it: first a `pending` note, then a table with one row per cell
- Columns: status (`pass`, `fail`, `not implemented`, `error`, `no result`), tests, failed, skipped, and e2e; `–` marks a column that does not apply to the cell kind
- `error` means the install step failed or bats produced no output; `no result` means the cell left no result
- A `<details>` block under the table lists up to 20 failing test names per failing cell, and another one the 10 slowest tests of each cell
- The block "tool versions" lists the versions each cell used; compare them when a run breaks without a code change
- The full logs are in the run linked in the comment; the commit status `gh-test` shows the overall result

**Why does macOS have no Podman or Docker?**
- arm64 macOS runners have no nested virtualization, so no container engine can start a VM
- The macOS cells run bats only, each with about half of the tests
- The macOS setup puts Homebrew bash and the GNU `gnubin` folders (`coreutils`, `findutils`, `gnu-sed`) first on `PATH`, because the tests need them

**How does a PR add a tool its new tests need?**
- Add one line to `tests/deps.tsv`: `name<TAB>apt package<TAB>brew formula`, with `-` for a platform without a package, for example `shellcheck	shellcheck	shellcheck`
- `/gh-test` installs it from the PR's file, so the PR is testable before it merges; the install script itself stays on the default branch
- Only apt and brew packages; each field must match `^[a-z0-9]([a-z0-9+.@-]{0,62}[a-z0-9+])?$` (AD-45, AD-47)
- An invalid line fails the install with `tests/deps.tsv:<line>: <reason>` before any package is installed
- Check a manifest locally: `.github/scripts/gh-test-deps.sh tests/deps.tsv apt`

**Why did a cell time out, and where are the limits?**
- `gh-test-run.sh` gives each cell a budget: Linux unit 9 min, macOS 10 min per cell, podman 10 min, docker 1 min; one test may take 60 s (`BATS_TEST_TIMEOUT`)
- A timeout fails the cell and adds a `gh-test: ... timed out` line to `bats.tap` or `e2e.log`; the meta key `timeout` names the phase
- The meta keys `bats_seconds` and `e2e_seconds` hold the durations; recompute the limits from them as average plus 20 %, rounded up (AD-46)
- Override for one run with `GH_TEST_RUN_MINUTES`, or the parallel jobs with `GH_TEST_BATS_JOBS`

**Why do the tests run in parallel, and what must a new test respect?**
- bats runs with `--jobs <CPU count>` through GNU `parallel` (AD-50)
- Use a free port, a temporary folder under `$BATS_TEST_TMPDIR`, and no fixed timing between concurrent processes
- Locally: `TMPDIR=/tmp/bt bats --jobs "$(nproc)" tests`; a short `TMPDIR` keeps socket paths under the length limit
- A file that cannot run its tests in parallel sets `BATS_NO_PARALLELIZE_WITHIN_FILE=true`

**Which tests use real containers?**
- `tests/live/` runs `sbxctr` with a real Podman; `bats tests` does not include this folder, because a machine without Podman cannot run it
- It runs the program that `SBXCTR_BIN` names, by default the binary of the bats suite (`target/bats/sbxctr`)
- Run it with `bats --jobs 4 tests/live` as a normal user, not as root; a missing or unsupported Podman (`PODMAN_MIN` in `src/images.rs`) or a missing image fails the run; only a test that is exempt on macOS is skipped there
- `acceptance.bats` takes a project from `init` to `down` and runs the acceptance tests in `acceptance.sh`, also against `api.github.com`; `shared-proxy.bats` and `isolation.bats` run this script too
- All tests of `keep` are there, and those of the life cycle (`lifecycle.bats`, AD-97) and of the proxy image (`proxy-image.bats`, AD-95, and `squid-conf.bats`, AD-99): these two build the image, or test the one that `SBX_PROXY_IMAGE` names, and need `curl`, `openssl`, `python3`, and network for the images
- `shared-proxy.bats` (AD-103) uses two projects with one proxy, a build of the agent image, and the internet; each test has a config folder and a proxy name of its own (`SBX_TEST_SHARED`, only in a build with `test-hooks`), so yours stays as it is
- `ca.bats` (AD-98) checks the CA of `config ca` with builds of the agent and the proxy image, or those that `SBX_AGENT_IMAGE` and `SBX_PROXY_IMAGE` name; it needs `openssl` and network for the images, also for one of Red Hat
- `credentials.bats` (AD-102) runs `up` with the files of `credentials/`, `age` with a throwaway key, and `claude`, `git`, and `gh` of a build of the agent image against a stub that plays their hosts; it needs `age`, `jq`, and `openssl`
- `tests/remote/` has the tests with a real login, which nothing runs by itself: `gh workflow run gh-test.yaml --ref <branch> -f pr=<n> -f cells=unit -f credential=true` (`docs/spec-gh-test.md`, G7)
- Only the proxy image: `bats tests/live/proxy-image.bats`; `bats tests/proxy-image.bats` tests its token helper without a container
- `/gh-test podman` runs it on the Podman cells
- macOS is exempt in `gh-test`; `docs/spec-gh-test.md` (G9) has the list and the reason

**How do I run the container tests by hand on a Mac?**
- Only on Apple silicon, with the tools of `INSTRUCTIONS.md` (macOS), `bats-core` from Homebrew, and a running Podman machine
- In the repository folder, build the program first: `cargo build --profile bats --features test-hooks --locked`
- Then: `{ sw_vers; podman version; bats tests/live; } 2>&1 | tee live-macos.log`
- Report the file `live-macos.log`; it holds the versions and the output of each failed test
- These tests have not run on a Mac yet, so a failure can also come from the test itself

**What do the other tests check?**
- The other tests of `sbxctr` replace `podman` with a script, so they check the calls and messages of `sbxctr`, not the behavior of Podman

**What does `doctor.txt` show?**
- The output of `sbxctr doctor` on the runner after the install, in each cell artifact (AD-49); it never fails the cell

**Why do the Linux cells install GNU coreutils?**
- Ubuntu 26.04's uutils `timeout 0` does not forward TERM, so a test can hang (TD-10, AD-44)
- The report's tool versions show `coreutils`, `timeout`, and `timeout-path` for each Linux cell

## Testing `sbxctr`

**How do I run the tests?**
- `cargo test` runs the unit tests, and `cargo clippy --all-targets --all-features -- -D warnings` the lints
- `bats --jobs "$(nproc)" tests` runs the suite, which is the specification; it first builds `target/bats/sbxctr` with `cargo` (`tests/setup_suite.bash`)
- `SBXCTR_BIN=<path>` runs the same tests against another program, which must be a build with the feature `test-hooks`
- The tests keep temporary files for each test, so set `TMPDIR` to a folder on disk when `/tmp` is small

**What does the feature `test-hooks` do?**
- It lets the tests set the version (`SBXCTR_TEST_VERSION`), move `/proc` and `/sys` (`SBXCTR_ROOT`), use stubs for the clock, `sleep`, and `uname`, and call the image check alone (`__check-images`)
- A release build has none of this

**How do I test `install` and `completion --write` with a plain or a tagged version?**
- A release has a plain version such as `10.0.0`, so `install` and `completion --write` run without `--force`; between releases the repository has a tagged version such as `10.0.0-dev`, which needs `--force`; without it, they refuse and write nothing (`install: version 7-my_tag is a tagged build; use --force to continue`, exit 1)
- With `--force`, a tagged build installs and replaces existing targets without a backup; the folder and same-file checks still apply
- In a bats test, `set_version <version>` of `tests/sbxctr-helpers.bash` sets the version, and `repo_version` gives the version of the repository back
- By hand, with a test build:
  ```bash
  SBXCTR_TEST_VERSION=8-my_tag HOME="$TMP/home" SHELL=/bin/bash target/bats/sbxctr install --install-dir "$TMP/home/bin"
  ```
- Set `HOME` (and `XDG_DATA_HOME`, `BASH_COMPLETION_USER_DIR`, `XDG_CONFIG_HOME` when needed) to a temporary folder, and set `SHELL`, because `install` reads `$SHELL` to pick the completion shell

**How do I keep a new bats test fast?**
- In a `tests/sbxctr*.bats` file, define `setup_file() { fixture_template; }`; `setup_fixture` and `init_fixture` then copy a per-file template instead of building it per test (AD-52)
- Poll in 0.02 s steps and multiply the tries, so the bound stays the same
- Never shorten a window that detects a defect (an expiry, a refresh period, a "no limit" wait); a test may wait for fewer cycles only when the detection margin stays the same
- Test one form per command when the forms share a code path (`X` and `pm X`)
- Run many calls of a read-only check in one child `bash`, not with `run` in a loop; see the help test H-01 H-03 H-04 H-11

## Shutdown time

**Why do `stop` and `down` take about 16 seconds, and what does `--now` change?**
- Squid waits for `shutdown_lifetime`; the `squid.conf` of the image sets 15 seconds (Squid's default is 30), so `stop` and `down` take about 16 seconds for the proxy, plus the agent
- The stop timeout of the proxy (45 s, CT-07) must stay above the lifetime, or Podman kills Squid first
- An own `squid_file` has its own value
- `stop --now` and `down --now` give each container `down_now_timeout` seconds (default 3), so a graceful end of Squid is not guaranteed

## Releases and images

**How is a release made?**
- Set `version` in `Cargo.toml`, for example to `10.0.0`, run `cargo check` to update `Cargo.lock`, and add the changes to `CHANGELOG.md`; then push the tag `10.0.0`, which must equal the version, without a `v` (AD-94)
- Between releases, the version is that of the next release with `-dev`, for example `10.0.0-dev`; do not push a tag for it, as the release workflow accepts only `<major>.<minor>.<patch>`
- `.github/workflows/release.yaml` runs on the tag: it fails unless each built binary prints the version of the tag and its commit
- It creates the GitHub release with one binary for each target and `SHA256SUMS` (RL-01 to RL-03)

**How do I bump an image version?**
- Each image has its own semantic version in `images/<image>/VERSION`, starting at `1.0.0` (AD-57)
- Any change to the files of an image needs a higher `VERSION` in the same PR; `.github/scripts/image-checks.sh` fails the `images.yaml` checks otherwise (RL-07)
- The files of an image are `images/<image>/**` (RL-05)
- A patch or minor bump needs nothing else: CI publishes `:X.Y.Z`, `:X.Y`, `:X`, and a dated tag, and the next `sbxctr update` of a project offers it, as it looks up `:X` (AD-109)
- A major bump also changes the major in the default in `src/config.rs`, for example `ghcr.io/bugrasan/sbx-agent:2`; the check fails when the two differ. CI publishes the new major only after the merge, so tests must build the image until then
- Check a range locally: `.github/scripts/image-checks.sh <base sha> <head sha>`
- Images are published from `main` and from `feat/rust-port`; an image that changes on `feat/rust-port` gets a new major version, else it is built but not published, because `main` owns the tags of its major (AD-96)
- A newly published image stays private until the owner sets it to public in the package settings on GHCR, after its first CI run; GHCR package visibility is set by the owner, not by CI

**How do I try a pull request branch?**
- Build the program from the branch: `cargo build --release`, then `target/release/sbxctr`
- `gh-test` tests the program and the images of the branch (`docs/spec-gh-test.md`, G5)

**How do I build the images locally, and how do I use an own one?**
- With Podman, in the repository folder: `podman build -t localhost/my-agent:1 -f images/agent/Dockerfile .`, and the same for `images/proxy/Dockerfile`
- Then name it in `sbxctr.toml`: `image = "localhost/my-agent:1"` in `[agent]`; for the proxy in `[proxy]` of the user file, or with `mode = "dedicated"`
- `sbxctr` builds no images (AD-109), and it neither pulls nor locks a `localhost/` image
- The live tests build the images of the checkout themselves

## Security reviews

**How are security findings from reviews triaged?**
- Against `docs/threat-model.md`: a finding that needs a setup from TM-05 (out of scope) is closed with a reference to it
- Other findings get an SSVC rating (TM-06): act or attend means a fix in the same pull request, track means a `docs/tech-debt.md` entry
- AD-76 in `docs/arch-decisions.md` records this rule

## Origin

**Where does this repository come from?**
- It started as the folder `.agent-policy/` of `bugrasan/devcontainer-base-ai` and moved here once, with its history
- The move used `git filter-branch --subdirectory-filter .agent-policy`, so the commit hashes differ from the original repository
- The commits sit on top of this repository's first commit, which added `LICENSE`
- `bugrasan/devcontainer-base-ai` no longer holds the folder; changes happen here
