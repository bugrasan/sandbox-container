# Spec – manual PR test matrix (`gh-test`)

This spec is the single source of truth for the GitHub Actions workflow that tests a pull request on demand.
The workflow is generic: it tests whatever the PR head contains and names no branch or feature.

## G1 – files

| file | role |
|---|---|
| `.github/workflows/gh-test.yaml` | triggers, jobs, permissions |
| `.github/scripts/gh-test-cells.sh` | turns a cell selection into the matrix |
| `.github/scripts/gh-test-select.sh` | checks the chosen tests, and names the files that a full run leaves out |
| `.github/scripts/gh-test-install.sh` | installs the tools of one cell on its runner |
| `.github/scripts/gh-test-deps.sh` | prints the apt or brew packages of the dependency manifest |
| `.github/scripts/gh-test-run.sh` | runs the tests of one cell and writes its result |
| `.github/scripts/gh-test-report.sh` | builds the PR comment from all cell results |
| `tests/deps.tsv` | extra test dependencies that a PR declares (G4) |
| `tests/gh-test.bats` | tests of `gh-test-cells.sh`, `gh-test-select.sh`, `gh-test-report.sh`, `gh-test-deps.sh`, the name resolution of `gh-test-install.sh`, and the time limits, the choice of files, and the e2e steps of `gh-test-run.sh` |

- All scripts are bash, start with `#!/usr/bin/env bash` and `set -euo pipefail`, and pass `shellcheck`
- `gh-test-cells.sh`, `gh-test-select.sh`, and `gh-test-report.sh` run on Linux only (setup and report jobs) and need no tool beyond bash, coreutils, and `grep`; no `jq`
- `gh-test-install.sh`, `gh-test-deps.sh`, and `gh-test-run.sh` run on Linux and macOS; on macOS they run with the Homebrew bash after install
- The setup and report jobs and the install step run the scripts from the branch of the workflow (trusted): the default branch for a comment, the chosen branch for a dispatch (AD-96); only `gh-test-run.sh` executes code from the PR head, and it comes from the same branch

## G2 – triggers

- `workflow_dispatch` with inputs
  - `pr`: PR number, required (type number)
  - `cells`: cell selection (G3), default `default`
  - `tests`: the tests to run (G3), default `all`; a comment always runs `all`
- `issue_comment` with type `created`
  - only on a PR (`github.event.issue.pull_request` is set)
  - the first line of the comment, split on whitespace, must start with the word `/gh-test` exactly (`/gh-testing` does not match); the remaining words are the cell selection
  - only when `github.event.comment.author_association` is `OWNER`, `MEMBER`, or `COLLABORATOR`, and the actor's repository permission (`gh api repos/<repo>/collaborators/<actor>/permission --jq .permission`) is `admin`, `maintain`, or `write`; otherwise `run=false` with a note in the job summary
  - any other comment starts no test job
- There is no label trigger and no `pull_request` trigger
- Both triggers require the workflow file on the default branch (GitHub rule); a comment runs that file, a dispatch runs the file of the chosen branch
- A PR against `feat/rust-port` needs a dispatch on that branch, because the scripts of `main` do not build the Rust binary (AD-96):
  `gh workflow run gh-test.yaml --ref feat/rust-port -f pr=<n> -f cells=default`

## G3 – cells and selection

The cell table lives only in `gh-test-cells.sh`:

| id | slug | platform | runtime | runner |
|---|---|---|---|---|
| `linux-amd64:unit` | `linux-amd64-unit` | `linux-amd64` | `none` | `ubuntu-26.04` |
| `linux-amd64:podman` | `linux-amd64-podman` | `linux-amd64` | `podman` | `ubuntu-26.04` |
| `linux-amd64:docker` | `linux-amd64-docker` | `linux-amd64` | `docker` | `ubuntu-26.04` |
| `linux-arm64:podman` | `linux-arm64-podman` | `linux-arm64` | `podman` | `ubuntu-26.04-arm` |
| `linux-arm64:docker` | `linux-arm64-docker` | `linux-arm64` | `docker` | `ubuntu-26.04-arm` |
| `macos:1` | `macos-1` | `macos` | `none` | `macos-26` |
| `macos:2` | `macos-2` | `macos` | `none` | `macos-26` |

Cell kind (`docs/arch-decisions.md`, AD-51):
- runtime `none` is a unit cell: bats only (`linux-amd64:unit`, `macos:1`, `macos:2`)
- runtime `podman` or `docker` is an e2e cell: the runtime install and the e2e test only, no bats
- the two macOS cells share out the test files, as macOS is the slowest (AD-105)
- the bats tests stub every runtime tool, so they run once per OS; linux-arm64 has no unit cell (`docs/tech-debt.md`, TD-11)

Selection words, combined as a union, in table order, without duplicates:
- empty selection or `default` → `linux-amd64:unit`, `linux-amd64:podman`, and `linux-arm64:podman`; docker cells only on request while `dk` is not implemented
- `all` → all seven cells
- `unit` → the unit cells: `linux-amd64:unit` and both macOS cells
- a cell id → that cell; in a full run, one of the macOS cells brings the other one, as each has only a part of the tests
- a platform (`linux-amd64`, `linux-arm64`, `macos`) → its cells
- a runtime (`podman`, `docker`) → its cells; the macOS runtime `none` is not a selection word
- `linux` → the five Linux cells
- any other word → error `gh-test-cells.sh: unknown cell 'x'; use default, all, linux, unit, linux-amd64, linux-arm64, macos, podman, docker, or a cell id`, exit 2
- a word that does not match `^[a-z0-9:-]{1,32}$` is an unknown cell; at most 10 words are accepted, more is an error
- the error echoes the word with characters outside `[a-z0-9:-]` removed, cut to 32 characters

Tests (`gh-test-select.sh "<words>" <files> <changed>`, AD-105), at most 20 words:
- empty or `all` → the full run: everything that the cells have, except files that only check what the PR does not change
  - `broker` runs only when `images/broker/`, `tests/broker.bats`, `tests/mock-github-api.py`, or what installs its tools changes: `tests/deps.tsv` and `gh-test-install.sh`, `gh-test-deps.sh`, and `gh-test-run.sh`
  - `ci-scripts` only when `.github/`, `images/`, `sbx-base/`, `src/config.rs`, or `tests/ci-scripts.bats` changes
  - `gh-test` only when `.github/`, `images/`, `tests/gh-test.bats`, or `tests/deps.tsv` changes
  - all three run when the list of changed files is not known, for example with 3000 files or more, where GitHub cuts it
- a file of `tests/` without `.bats`, such as `sbxctr-init` or `live/keep` → that file; it must exist in the PR head
- `e2e` → the end-to-end test
- anything but `all` is a partial run: the unit cells run the files of `tests/`, the podman cells those of `tests/live/`, and the e2e cells the end-to-end test only with `e2e`
- a selected cell without one of the tests is left out, and only one macOS cell stays; when no cell is left, the setup job fails
- any other word is an error, exit 2; the message echoes it with characters outside `[a-z0-9/-]` removed, cut to 64 characters
- output: `tests=<all, or the words>` and `left_out=<file names>`

Interface:
- `gh-test-cells.sh [--comment] [--tests <tests>] <text>`
  - without `--comment`: `<text>` is the selection
  - with `--comment`: `<text>` is the comment body; when its first line does not start with the word `/gh-test`, the script prints `run=false` and exits 0
- Output on stdout, three lines in `key=value` form, ready for `$GITHUB_OUTPUT`:
  - `run=true`
  - `cells=<ids separated by one space>`
  - `matrix=<compact JSON>`: `{"include":[{"cell":"linux-amd64:podman","slug":"linux-amd64-podman","platform":"linux-amd64","runtime":"podman","runner":"ubuntu-26.04"},...]}`

## G4 – install (`gh-test-install.sh <runtime>`)

Runtime is `podman`, `docker`, or `none`.
Every run installs the latest versions, never the image or distro defaults.

Linux (all cells):
- GNU coreutils first, right after `apt-get update`: `apt-get install -y coreutils-from-gnu coreutils-from-uutils- --allow-remove-essential`
  - the reason: Ubuntu 26.04 ships uutils 0.10.0 by default, and its `timeout 0` does not forward TERM, so a test of `broker-entrypoint` hangs (BUG-01); fixed upstream in uutils 0.13.0 ([uutils/coreutils#15448](https://github.com/uutils/coreutils/pull/15448)); tracked in `docs/tech-debt.md` (TD-10)
- apt: `bats`, `parallel`, `uidmap`, `age`, `zsh`, `nftables`, `socat`, `jq`, `openssl`, `python3` (macOS ships zsh); GNU `parallel` lets bats run tests in parallel (G5)
- then the apt column of the dependency manifest (see below)
- the install runs in a child shell with `set -E` and an `ERR` trap that prints `gh-test-install: failed at line <n>: <command>` to stderr, so a failing step is never silent

Linux podman cells:
- Homebrew on Linux: installed when `brew` is missing; then `brew install podman` (latest; Ubuntu ships an older one)
  - the reason: podman publishes no official `.deb`, and Ubuntu 26.04 ships podman 5.7.0 while upstream is at 6.x; the tests need the latest podman (`docs/arch-decisions.md`, AD-42)
- the Homebrew `bin` folder is put first on `PATH` for later steps (`$GITHUB_PATH`); this happens only on podman and macOS cells
- amd64 only: gVisor, release 20261230.0, checked against the SHA-512 in the script, as `runsc` and `gvisor-bin/` in `/usr/local/bin`, for `tests/live/isolation.bats` (AD-106). On arm64 these tests are exempt and show as skipped; on amd64, a missing `runsc` fails them. Its tests with a microVM (AD-107) are exempt in all cells, as the `crun` of Homebrew is built without libkrun; the development host runs them
- rootless setup:
  - `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0` when the key exists (Ubuntu limits user namespaces for binaries without a profile)
  - subordinate IDs for the runner user in `/etc/subuid` and `/etc/subgid` when missing
  - `~/.config/containers/policy.json` (insecureAcceptAnything) and `registries.conf` (`unqualified-search-registries = ["docker.io"]`) when missing
  - `~/.config/containers/storage.conf`, always overwritten: `[storage]` with `driver = "overlay"`, `graphroot = "$HOME/.local/share/containers/storage"`, and `runroot = "$XDG_RUNTIME_DIR/containers"`; the Homebrew podman otherwise uses rootful paths (`XDG_RUNTIME_DIR` is set before this file is written)
  - `~/.config/containers/gh-test.conf`, always overwritten (an existing `containers.conf` must not skip it): `[engine]` with `static_dir = "$HOME/.local/share/containers/storage/libpod"` and `tmp_dir = "$XDG_RUNTIME_DIR/libpod/tmp"` (rootless defaults) and `[network]` with `firewall_driver = "nftables"` (the Homebrew netavark otherwise fails with `Must provide a valid firewall backend, got iptables`)
  - `CONTAINERS_CONF_OVERRIDE` points to `gh-test.conf`: exported in the install, appended to `$GITHUB_ENV`, and set as `Environment=` in `podman.service`, so the API service reads it too
  - user units `~/.config/systemd/user/podman.socket` (ListenStream `%t/podman/podman.sock`) and `podman.service` (ExecStart the Homebrew `podman system service --time=0`, Environment `PATH` with the Homebrew `bin` first), Environment `CONTAINERS_CONF_OVERRIDE`, then `systemctl --user daemon-reload`
  - lingering for the runner user and `XDG_RUNTIME_DIR=/run/user/<uid>` exported through `$GITHUB_ENV` when not set
- name resolution: when `api.github.com` resolves to a loopback address, `/etc/resolv.conf` becomes a link to `/run/systemd/resolve/stub-resolv.conf`, and the log says so; when that does not help, the install fails
  - the reason: some runners send this name to a proxy at `127.0.0.2`, which in a container is the container itself, so AT-01 failed by chance ([#107](https://github.com/bugrasan/sandbox-container/issues/107), [runner-images#15583](https://github.com/actions/runner-images/issues/15583))
- diagnostics (errors ignored): the network backend and its version from `podman info`, and the firewall driver
- checks: `podman --version` resolves to the Homebrew binary; `podman info` succeeds rootless; `systemctl --user start podman.socket`, then through `podman --url unix://$XDG_RUNTIME_DIR/podman/podman.sock` a `network create gh-test-smoke` and `run --rm --network gh-test-smoke docker.io/library/busybox true` (the netavark bridge path, as the proxy uses it) succeed, and the network is removed; any failure fails the install with a clear message

Linux docker cells:
- remove the image's `moby-*` packages (finding none is not an error), add Docker's apt repository for the runner's Ubuntu codename, install `docker-ce`, `docker-ce-cli`, `containerd.io`, `docker-buildx-plugin`, and `docker-compose-plugin`, start the service, and add the runner user to group `docker`
- check: `sudo docker info` succeeds

macOS (`none`):
- `brew install bash coreutils findutils gnu-sed gnu-getopt bats-core parallel age socat jq openssl@3 python3`, then the brew column of the dependency manifest
- the install puts the Homebrew `bin` folder, the `gnu-getopt` and `openssl@3` `bin` folders, and the `gnubin` folders (`$(brew --prefix)/opt/<tool>/libexec/gnubin` for `coreutils`, `findutils`, and `gnu-sed`) first on `PATH`, in this order of precedence: `gnubin` folders, `$(brew --prefix openssl@3)/bin`, `$(brew --prefix gnu-getopt)/bin`, Homebrew `bin`, system folders
- `gnu-getopt` is keg-only: the install also puts `$(brew --prefix gnu-getopt)/bin` on `PATH`, ahead of the Homebrew `bin`, so `getopt -T` exits 4 as `sbxctr.sh`, the reference, requires (`docs/spec-cli.md`, PR-03)
- `openssl@3` is keg-only: the install also puts `$(brew --prefix openssl@3)/bin` on `PATH`, ahead of the Homebrew `bin`, so `openssl` is version 3 even when Homebrew links another version
- `python3` is the Homebrew alias of the current `python@3.x`
- the reason: the tests, and `sbxctr.sh` as their reference, need Homebrew bash, the GNU tools, and util-linux `getopt` on `PATH`
- the install fails with a clear message when a `gnubin` folder, the `getopt` binary, or the `openssl@3` binary is missing
- the versions file records the Homebrew bash version and the first line of `sed --version`, `find --version`, and `realpath --version` (for example `sed: GNU sed 4.9`), and the output of `getopt --version`

Dependency manifest (all cells):
- a PR declares extra test tools in `tests/deps.tsv`, so a PR whose new tests need a new tool can be tested before it merges
- the workflow passes the PR's file as `GH_TEST_DEPS_FILE=src/tests/deps.tsv`; the install script of the workflow branch reads it with `gh-test-deps.sh <file> <apt|brew>`, as data only: never sourced or run
- format: one tool per line, `name<TAB>apt<TAB>brew`; `-` means no package on that platform; blank lines and lines that start with `#` are ignored
- each field must match `^[a-z0-9]([a-z0-9+.@-]{0,62}[a-z0-9+])?$`, a line needs exactly three fields, and at most 100 entries are allowed; the last character is never `-`, which apt reads as remove; there is no allowlist (`docs/arch-decisions.md`, AD-47)
- an invalid file prints one `<file>:<line>: <reason>` line per error to stderr and exits 1; nothing is printed for a file with any error, so nothing is installed and the install fails before it installs any package
- a missing file prints nothing and exits 0 (branches from before the manifest)
- Linux installs the apt column with `apt-get install -y`; macOS installs the brew column with `brew install`; each after the fixed list

Every run writes `$RUNNER_TEMP/gh-test-versions.txt` with one `name: version` line each for: os, arch, bash, git, bats, parallel, and, where installed, podman and docker.
On Linux it also records `coreutils` (the installed `coreutils-from-*` package), `timeout` (the first line of `timeout --version`), and `timeout-path` (`readlink -f` of `timeout`), so a report shows whether GNU or uutils ran the tests.
On every cell (Linux and macOS), only when the install succeeded, the script then checks in the parent shell, after Homebrew and the GNU tools are back on `PATH`, that `bats`, `parallel`, `timeout`, `age`, `socat`, `jq`, `openssl`, and `python3` are on `PATH`; a missing tool fails the install with `required tool missing: <name>`.
A failed install exits non-zero; `gh-test-run.sh` still runs and reports status `error` for the cell (G5).

## G5 – run (`gh-test-run.sh <cell> <runtime> <src> <out>`)

- `<src>`: the PR head checkout; `<out>`: the folder for the cell result (it may already hold the doctor files of G7)
- Time limits (`docs/arch-decisions.md`, AD-46): the recent average of the "Run tests" step plus 20 %, rounded up to full minutes
  - run budget per cell: 10 min for each macOS cell (an estimate: half of 588 to 790 s in runs 53047759464 and 53054786298, and room for a slow runner) and 9 min for the Linux unit cell (from runs 51699853107, 51702357950, and 51703909674; the Linux value is an estimate, because two of its runs were cut off at 7 min), 10 min for podman (run 53063425648: 372 s on arm64; amd64 was cut off at 6 min), 1 min for docker (from runs 47330900652 and 47338701216); `GH_TEST_RUN_MINUTES` or `GH_TEST_RUN_SECONDS` override it
  - each phase runs under `timeout -k 30s <seconds left of the budget>`; `down` runs under `timeout -k 10s 120s`, so cleanup still runs after a timeout
  - `BATS_TEST_TIMEOUT=60` (unless set) limits each test to 60 s; the slowest test took 24 s
  - a timeout (exit 124, or 137 after the KILL) fails the phase and appends `gh-test: ... timed out` to `bats.tap` or `e2e.log`; a phase that cannot start because the budget is used up fails the same way
  - the job limit of 30 min (G7) stays as the backstop; the budget leaves time to upload the result
- Steps (G3 cell kind):
  1. bats, only on unit cells: in `<src>`, `bats --jobs <n> --timing --formatter tap <files>` → `<out>/bats.tap`; exit code kept
     - `<files>` are the chosen files of `tests/`, or all but those of `GH_TEST_LEFT_OUT` (`GH_TEST_TESTS` and `GH_TEST_LEFT_OUT` have the output of `gh-test-select.sh`); without a file, the cell is an `error`
     - in a full run, `macos:1` and `macos:2` share out the files: sorted by their number of tests, each goes to the part that has fewer tests so far
     - `<n>` is `GH_TEST_BATS_JOBS`, else the CPU count (`nproc`, else `getconf _NPROCESSORS_ONLN`), else 1
  2. e2e, only on e2e cells (runtime `podman` or `docker`), with group `pm` for podman and `dk` for docker:
     - make a throwaway project repo: `git init` in `$RUNNER_TEMP/e2e/repo` with one commit
     - `<sbxctr>` is `<src>/target/release/sbxctr`, which the workflow built (G7), or `<src>/sbxctr.sh` when the PR has no `Cargo.toml`; a missing program is an e2e `error`
     - `<sbxctr> init --name demo --repo <repo> --code-dir $RUNNER_TEMP/e2e/code --base-repo "$src" --base-ref "$(git -C "$src" rev-parse HEAD)"`: the PR checkout is a local `base_repo`, so the base snapshot and its `images/` come from the PR head commit (`docs/spec-layout-v2.md`, SY-02, SY-03)
       - a failed `init` does not fail the cell when its only error is that the registry does not have the agent or proxy version of `<src>` (`manifest unknown`): a PR that raises it is published after the merge, and the cell builds both images
     - set `build = "sbx-base/images/agent"` under `[agent]` and `build = "sbx-base/images/proxy"` under `[proxy]`, there also `mode = "dedicated"` and `allowed_hosts = ["api.github.com"]` for AT-01 (AD-104), in `$RUNNER_TEMP/e2e/code/demo/sbxctr.toml` (an active `build` line of those sections is replaced; a missing section is appended), so `build` and `up` use the images built from the fetched snapshot (BI-01)
     - in the project root `$RUNNER_TEMP/e2e/code/demo` (the project holds no `sbxctr` and no `sandbox/` folder): `<sbxctr> <group> build`, `up`, `test`, the `keep` check, the live tests, then always `down`
     - the `keep` check runs after a successful `up`, also when `test` failed, and only with podman, because `keep` is not implemented for docker (KP-03 of `docs/spec-cli.md`)
       - `<sbxctr> exec sh -c "echo kept >/home/vscode/.gh-test-keep"` creates a file in the agent, and `<sbxctr> keep .gh-test-keep` copies it
       - exactly one `sbx-keep/agent.*/home/vscode/.gh-test-keep` must exist and hold `kept`; anything else fails the e2e
     - the live tests, `bats --jobs <n> --timing` with the chosen files of `<src>/tests/live` and `SBXCTR_BIN=<src>/target/bats/sbxctr`, the build with `test-hooks`, so that the tests of the shared proxy can name their own (AD-103), run only with podman, also when an earlier step failed; they start containers of their own, and one that fails fails the e2e
     - a partial run with live tests but without `e2e` runs only the live tests; with `e2e` but without a live test, only the end-to-end test
     - all output → `<out>/e2e.log`
     - only the `build` and `up` commands can end the e2e as `not-implemented`: exit code 1 and a last non-empty output line that ends with `not implemented yet; see INSTRUCTIONS.md` or contains `is not implemented`; never `test`
- `<out>/meta` holds `key=value` lines:
  - `cell`, `kind` (`unit` or `e2e`), `runner`, `status`, `bats` (`pass`, `fail`, `error`, or `skipped` on e2e cells), `e2e` (`pass`, `fail`, `not-implemented`, `skipped`, or `error`), `tests`, `failed`, `skipped`
  - `bats_seconds` and `e2e_seconds` (the duration of each phase), `bats_jobs`, and `timeout` (`bats`, `e2e`, or empty: the first phase that timed out)
  - `versions` lines copied from `gh-test-versions.txt`, each prefixed `version.`
- Cell `status`:
  - `error` when the install step failed or bats did not produce TAP
  - `fail` when bats or e2e failed
  - `not-implemented` when e2e is `not-implemented` (e2e cells run no bats)
  - `pass` otherwise (a unit cell's bats passed, or an e2e cell's e2e passed)
- Exit code: 0 for `pass` and `not-implemented`, 1 otherwise; `meta` is always written

## G6 – report (`gh-test-report.sh`)

Interface: `gh-test-report.sh --results <dir> --cells "<ids>" --pr <n> --sha <sha> --trigger <text> --run-url <url> --state <file> [--tests <tests>] [--left-out <files>] [--running]`
- `<dir>` holds one folder per cell slug (the cell id with `:` replaced by `-`), each with `meta`, `bats.tap`, and `e2e.log` (each may be missing); `--results` is not needed with `--running`
- Prints Markdown on stdout; the first line is exactly `<!-- gh-test-report -->`, or `<!-- gh-test-partial -->` for a partial run, which has a comment of its own, so the last full result stays
- A partial run names its tests and says that it is no result for the merge; a full run names the files that it left out
- Prints the overall state as one word (`success`, `failure`, or `pending`) to the file named by `--state <file>`, a required option
- `--running`: a short body that names the cells, the head SHA, and the run link with state `pending`; no table
- Full body:
  - heading `gh-test results` and a line with short SHA (7 chars), trigger, and run link
  - a table `| cell | status | tests | failed | skipped | e2e |`, one row per expected cell in `--cells` order; a cell without `meta` shows status `no result`
  - status words shown as `pass`, `fail`, `not implemented`, `error`, `no result`
  - a column that does not apply to the cell kind shows `–`: e2e on unit cells; tests, failed, and skipped on e2e cells
  - per cell with failing tests in `bats.tap` or `e2e.log` (the live tests), whatever its status, a `<details>` block with up to 20 failing test names (`not ok <n> <name>` lines, the name only, without the time of `--timing`), then `and <k> more` when there are more
  - a `<details>` block "slowest tests" with the 10 slowest tests per cell, in seconds, when the lines have times
  - a `<details>` block "tool versions" with one sub-list per cell
  - `|` in names is escaped as `\|`; names are cut to 200 characters
  - test names and version values are shown in code spans (a backtick inside becomes `'`), so links, images, and mentions stay inert
- Overall state: `success` when every expected cell is `pass` or `not-implemented`; `failure` otherwise

## G7 – workflow jobs

- `permissions: {}` at the top; each job sets its own
- `concurrency`: group `gh-test-<pr>` (a partial run: `gh-test-partial-<pr>`, so it never cancels a full one, whose status it does not set) with `cancel-in-progress: true` for dispatch and matching `/gh-test` comments; every other event gets a unique group (`gh-test-ignore-<run id>`) so an unrelated comment never cancels a run
- Job `setup` (`ubuntu-26.04`, 5 min; `contents: read`, `pull-requests: write`, `statuses: write`)
  - checks out the branch of the workflow (scripts only)
  - for comments: runs `gh-test-cells.sh --comment` with the body passed through an env variable, never inlined into the script; a non-matching comment or a non-allowed author ends with `run=false`
  - resolves the PR with `gh api`: refuses when the PR is not open or its head repo is not this repo (fork), with a clear message in the job summary
  - reads the files of the PR head and the changed files of the PR with `gh api`, and passes them to `gh-test-select.sh`; then `gh-test-cells.sh --tests` keeps the cells that have one of the tests (G3)
  - outputs `run`, `pr`, `sha`, `cells`, `matrix`, `tests`, `left_out`, `trigger`
  - posts or updates the sticky comment with `--running` and sets commit status `pending`; the context is `gh-test` for a full run and `gh-test-partial` for a partial one, so a partial success never looks like a full one
  - this step has `continue-on-error: true`, so a reporting failure never blocks the tests
- Job `test` (`needs: setup`, `if: run == 'true'`, matrix from setup, `fail-fast: false`, `runs-on: ${{ matrix.runner }}`, 30 min; `contents: read`)
  - checks out the PR head SHA into `src` with `persist-credentials: false`
  - checks out the branch of the workflow into `ci` for the scripts
  - runs `ci/sbxctr.sh doctor` (the copy of that branch) into `$RUNNER_TEMP/gh-test-out/doctor-before.txt` (`continue-on-error`; a diagnostic, never a gate; `docs/arch-decisions.md`, AD-49); no PR code runs before the install step, which holds the token
  - runs `ci/.github/scripts/gh-test-install.sh <runtime>` with `GH_TEST_DEPS_FILE=src/tests/deps.tsv` (`continue-on-error` so the run step still writes a result; the run step learns the failure through an env flag)
  - builds the PR head with `cargo` (`continue-on-error`): the release build, and on unit cells also the build of the bats suite; the runner images bring `rustup`, which installs the toolchain of `rust-toolchain.toml`; a PR without `Cargo.toml` skips this
  - runs `doctor` of that build into `doctor-after.txt` (`continue-on-error`)
  - runs `ci/.github/scripts/gh-test-run.sh`
  - uploads `<out>` as artifact `gh-test-<slug>` with `if: always()`; a repeated job (`gh run rerun <run id> --failed`) replaces it
- Job `report` (`needs: [setup, test]`, `if: !cancelled() && run == 'true'`, `ubuntu-26.04`, 5 min; `contents: read`, `pull-requests: write`, `statuses: write`)
  - downloads all `gh-test-*` artifacts; `gh-test-collect.sh <artifacts dir> <results dir> "<ids>"` moves each into its own folder named after the slug
    - `actions/download-artifact` extracts a single artifact directly into the target folder, so its slug comes from the `cell` line of its `meta`; a cell that is not part of the run is left out
  - `!cancelled()` instead of `always()`, so a cancelled run never overwrites the newer run's comment and status
  - runs `gh-test-report.sh`, updates the sticky comment (found by the marker among comments of `github-actions[bot]`), sets commit status `success` or `failure` with the run link, and writes the body to the job summary
- All actions pinned to full commit SHAs with the version in a comment:
  - `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`
  - `actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2`
  - `actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2`
- No `${{ }}` expression with user-controlled text (comment body, PR title, branch name) appears inside a `run:` block; such values pass through `env:`
- `GH_TOKEN: ${{ github.token }}` for `gh` calls

### `credential`: a real login

- The head of the PR must be the commit of the dispatched branch, as the environment trusts the branch, not the PR; else the job fails before it builds anything
- Runs only for a dispatch with `-f credential=true`, never for a comment; it is no cell, and the report and the status `gh-test` do not include it
- Environment `credential-test`, which branches `rust-*` can use: the secret `SBX_TEST_GIT_TOKEN`, a fine-grained token of GitHub that can write to one private test repository only and is valid for a few days, and the variable `SBX_TEST_GIT_REPO`, `<owner>/<name>` of this repository
- One step has the secret; it masks its Base64 form too, and stores it with `sbxctr cred set` and a throwaway `age` key
- `tests/remote/github-git.bats` then clones, commits, and pushes from the agent, looks for the token there, and checks that the repository is closed without the credential; each run adds 1 to the number in its `README.md`

## G8 – out of scope

- the `dk` implementation
- an automatic "low impact" verdict
- fork PRs

## G9 – macOS: exempt tests

Only macOS on Apple silicon (arm64) is supported; Intel Macs are neither supported nor tested.

These tests need containers, so they are exempt on the macOS cells:

| exempt on macOS | what stays unverified on macOS |
|---|---|
| `tests/live` | the life cycle and `keep` with real containers, and the proxy image: certificate checks, rights, tokens, logs |
| the e2e test: `init`, `pm build`, `pm up`, `pm test` with the acceptance tests, `exec`, `keep`, `pm down` | images, network rules, mounts, and the lifecycle in a Podman machine |

- Reason: Podman on macOS needs a virtual machine, and GitHub's arm64 macOS runners do not support nested virtualization ([GitHub-hosted runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners))
- Evidence: on 2026-12-26, `podman machine start` with Podman 6.2.1 on `macos-26` ended with `krunkit exited unexpectedly with exit code 1`
- Exempt is its own result: it counts neither as passed nor as failed, so no result of a macOS cell says anything about containers on a Mac
- The exemption ends when a runner with virtualization exists, for example a self-hosted Mac on Apple silicon
- Until then, a user runs them by hand on a Mac (`docs/dev-faq.md`) and reports the results; each change keeps these tests up to date and able to run on macOS

One test of `tests/live` is exempt on every Mac, also by hand, and shows as skipped there:
- "KP-07 a container that podman lists but cannot inspect is an error": it needs a container storage of its own, but on macOS the storage is inside the Podman machine
