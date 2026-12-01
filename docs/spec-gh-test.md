# Spec – manual PR test matrix (`gh-test`)

This spec is the single source of truth for the GitHub Actions workflow that tests a pull request on demand.
The workflow is generic: it tests whatever the PR head contains and names no branch or feature.

## G1 – files

| file | role |
|---|---|
| `.github/workflows/gh-test.yml` | triggers, jobs, permissions |
| `.github/scripts/gh-test-cells.sh` | turns a cell selection into the matrix |
| `.github/scripts/gh-test-install.sh` | installs the tools of one cell on its runner |
| `.github/scripts/gh-test-run.sh` | runs the tests of one cell and writes its result |
| `.github/scripts/gh-test-report.sh` | builds the PR comment from all cell results |
| `tests/gh-test.bats` | tests of `gh-test-cells.sh` and `gh-test-report.sh` |

- All scripts are bash, start with `#!/usr/bin/env bash` and `set -euo pipefail`, and pass `shellcheck`
- `gh-test-cells.sh` and `gh-test-report.sh` run on Linux only (setup and report jobs) and need no tool beyond bash and coreutils; no `jq`
- `gh-test-install.sh` and `gh-test-run.sh` run on Linux and macOS; on macOS they run with the Homebrew bash after install
- The setup and report jobs and the install step run the scripts from the default branch (trusted); only `gh-test-run.sh` executes code from the PR head, and it is also taken from the default branch

## G2 – triggers

- `workflow_dispatch` with inputs
  - `pr`: PR number, required (type number)
  - `cells`: cell selection (G3), default `default`
- `issue_comment` with type `created`
  - only on a PR (`github.event.issue.pull_request` is set)
  - the first line of the comment, split on whitespace, must start with the word `/gh-test` exactly (`/gh-testing` does not match); the remaining words are the cell selection
  - only when `github.event.comment.author_association` is `OWNER`, `MEMBER`, or `COLLABORATOR`, and the actor's repository permission (`gh api repos/<repo>/collaborators/<actor>/permission --jq .permission`) is `admin`, `maintain`, or `write`; otherwise `run=false` with a note in the job summary
  - any other comment starts no test job
- There is no label trigger and no `pull_request` trigger
- Both triggers require the workflow file on the default branch (GitHub rule)

## G3 – cells and selection

The cell table lives only in `gh-test-cells.sh`:

| id | slug | platform | runtime | runner |
|---|---|---|---|---|
| `linux-amd64:podman` | `linux-amd64-podman` | `linux-amd64` | `podman` | `ubuntu-26.04` |
| `linux-amd64:docker` | `linux-amd64-docker` | `linux-amd64` | `docker` | `ubuntu-26.04` |
| `linux-arm64:podman` | `linux-arm64-podman` | `linux-arm64` | `podman` | `ubuntu-26.04-arm` |
| `linux-arm64:docker` | `linux-arm64-docker` | `linux-arm64` | `docker` | `ubuntu-26.04-arm` |
| `macos` | `macos` | `macos` | `none` | `macos-26` |

Selection words, combined as a union, in table order, without duplicates:
- empty selection or `default` → the four Linux cells
- `all` → all five cells
- a cell id → that cell
- a platform (`linux-amd64`, `linux-arm64`, `macos`) → its cells
- a runtime (`podman`, `docker`) → its cells; the macOS runtime `none` is not a selection word
- `linux` → the four Linux cells
- any other word → error `gh-test-cells.sh: unknown cell 'x'; use default, all, linux, linux-amd64, linux-arm64, macos, podman, docker, or a cell id`, exit 2
- a word that does not match `^[a-z0-9:-]{1,32}$` is an unknown cell; at most 10 words are accepted, more is an error
- the error echoes the word with characters outside `[a-z0-9:-]` removed, cut to 32 characters

Interface:
- `gh-test-cells.sh [--comment] <text>`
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
- apt: `bats`, `uidmap`, `age`, `zsh`, `nftables`, `socat`, `jq`, `openssl`, `python3` (macOS ships zsh)
- the install runs in a child shell with `set -E` and an `ERR` trap that prints `gh-test-install: failed at line <n>: <command>` to stderr, so a failing step is never silent
- the token reaches only the `gh api` call of `docker-compose` (passed as `GH_TEST_API_TOKEN`, not `GH_TOKEN`), never Homebrew or apt
- `docker-compose`: the standalone binary of the latest release of `docker/compose` (resolved through `gh api repos/docker/compose/releases/latest`), asset `docker-compose-linux-x86_64` or `docker-compose-linux-aarch64`, checked against the release `checksums.txt`, installed to `/usr/local/bin/docker-compose`

Linux podman cells:
- Homebrew on Linux: installed when `brew` is missing; then `brew install podman` (latest; Ubuntu ships an older one)
- the Homebrew `bin` folder is put first on `PATH` for later steps (`$GITHUB_PATH`); this happens only on podman and macOS cells
- rootless setup:
  - `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0` when the key exists (Ubuntu limits user namespaces for binaries without a profile)
  - subordinate IDs for the runner user in `/etc/subuid` and `/etc/subgid` when missing
  - `~/.config/containers/policy.json` (insecureAcceptAnything) and `registries.conf` (`unqualified-search-registries = ["docker.io"]`) when missing
  - `~/.config/containers/storage.conf`, always overwritten: `[storage]` with `driver = "overlay"`, `graphroot = "$HOME/.local/share/containers/storage"`, and `runroot = "$XDG_RUNTIME_DIR/containers"`; the Homebrew podman otherwise uses rootful paths (`XDG_RUNTIME_DIR` is set before this file is written)
  - `~/.config/containers/gh-test.conf`, always overwritten (an existing `containers.conf` must not skip it): `[engine]` with `static_dir = "$HOME/.local/share/containers/storage/libpod"` and `tmp_dir = "$XDG_RUNTIME_DIR/libpod/tmp"` (rootless defaults) and `[network]` with `firewall_driver = "nftables"` (the Homebrew netavark otherwise fails with `Must provide a valid firewall backend, got iptables`)
  - `CONTAINERS_CONF_OVERRIDE` points to `gh-test.conf`: exported in the install, appended to `$GITHUB_ENV`, and set as `Environment=` in `podman.service`, so the API service reads it too
  - user units `~/.config/systemd/user/podman.socket` (ListenStream `%t/podman/podman.sock`) and `podman.service` (ExecStart the Homebrew `podman system service --time=0`, Environment `PATH` with the Homebrew `bin` first), Environment `CONTAINERS_CONF_OVERRIDE`, then `systemctl --user daemon-reload`
  - lingering for the runner user and `XDG_RUNTIME_DIR=/run/user/<uid>` exported through `$GITHUB_ENV` when not set
- diagnostics (errors ignored): the network backend and its version from `podman info`, and the firewall driver
- checks: `podman --version` resolves to the Homebrew binary; `podman info` succeeds rootless; `systemctl --user start podman.socket`, then through `podman --url unix://$XDG_RUNTIME_DIR/podman/podman.sock` a `network create gh-test-smoke` and `run --rm --network gh-test-smoke docker.io/library/busybox true` (the netavark bridge path, as `docker-compose` uses it) succeed, and the network is removed; any failure fails the install with a clear message

Linux docker cells:
- remove the image's `moby-*` packages (finding none is not an error), add Docker's apt repository for the runner's Ubuntu codename, install `docker-ce`, `docker-ce-cli`, `containerd.io`, `docker-buildx-plugin`, and `docker-compose-plugin`, start the service, and add the runner user to group `docker`
- check: `sudo docker info` succeeds

macOS (`none`):
- `brew install bash coreutils findutils gnu-sed gnu-getopt bats-core docker-compose age socat jq openssl@3 python3`
- the install puts the Homebrew `bin` folder, the `gnu-getopt` and `openssl@3` `bin` folders, and the `gnubin` folders (`$(brew --prefix)/opt/<tool>/libexec/gnubin` for `coreutils`, `findutils`, and `gnu-sed`) first on `PATH`, in this order of precedence: `gnubin` folders, `$(brew --prefix openssl@3)/bin`, `$(brew --prefix gnu-getopt)/bin`, Homebrew `bin`, system folders
- `gnu-getopt` is keg-only: the install also puts `$(brew --prefix gnu-getopt)/bin` on `PATH`, ahead of the Homebrew `bin`, so `getopt -T` exits 4 as `sbxctr.sh` requires (`docs/spec-cli.md`, PR-03)
- `openssl@3` is keg-only: the install also puts `$(brew --prefix openssl@3)/bin` on `PATH`, ahead of the Homebrew `bin`, so `openssl` is version 3 even when Homebrew links another version
- `python3` is the Homebrew alias of the current `python@3.x`
- the reason: the macOS prerequisite of `sbxctr.sh` is Homebrew bash plus the GNU tools and util-linux `getopt`, and `sbxctr.sh` expects all required tools on `PATH`
- the install fails with a clear message when a `gnubin` folder, the `getopt` binary, or the `openssl@3` binary is missing
- the versions file records the Homebrew bash version and the first line of `sed --version`, `find --version`, and `realpath --version` (for example `sed: GNU sed 4.9`), and the output of `getopt --version`

Every run writes `$RUNNER_TEMP/gh-test-versions.txt` with one `name: version` line each for: os, arch, bash, git, bats, docker-compose, and, where installed, podman and docker.
On every cell (Linux and macOS), only when the install succeeded, the script then checks in the parent shell, after Homebrew and the GNU tools are back on `PATH`, that `bats`, `age`, `socat`, `jq`, `openssl`, and `python3` are on `PATH`; a missing tool fails the install with `required tool missing: <name>`.
A failed install exits non-zero; `gh-test-run.sh` still runs and reports status `error` for the cell (G5).

## G5 – run (`gh-test-run.sh <cell> <runtime> <src> <out>`)

- `<src>`: the PR head checkout; `<out>`: an empty folder for the cell result
- Steps:
  1. bats: in `<src>`, `bats --formatter tap tests` → `<out>/bats.tap`; exit code kept
  2. e2e, only when runtime is `podman` or `docker`, with group `pm` for podman and `dk` for docker:
     - make a throwaway project repo: `git init` in `$RUNNER_TEMP/e2e/repo` with one commit
     - `git -C <src> checkout -B gh-test` so the PR head can be cloned as the sandbox repo
     - `<src>/sbxctr.sh init --name demo --repo <repo> --code-dir $RUNNER_TEMP/e2e/code --sandbox-url <src>`
     - in `$RUNNER_TEMP/e2e/code/_demo/sandbox`: `./sbxctr.sh <group> build`, `up`, `test`, then always `down`
     - all output → `<out>/e2e.log`
     - only the `build` and `up` commands can end the e2e as `not-implemented`: exit code 1 and a last non-empty output line that ends with `not implemented yet; see INSTRUCTIONS.md` or contains `is not implemented`; never `test`
- `<out>/meta` holds `key=value` lines:
  - `cell`, `runner`, `status`, `bats` (`pass`, `fail`, or `error`), `e2e` (`pass`, `fail`, `not-implemented`, `skipped`, or `error`), `tests`, `failed`, `skipped`
  - `versions` lines copied from `gh-test-versions.txt`, each prefixed `version.`
- Cell `status`:
  - `error` when the install step failed or bats did not produce TAP
  - `fail` when bats or e2e failed
  - `not-implemented` when bats passed and e2e is `not-implemented`
  - `pass` otherwise (bats passed, e2e passed or skipped)
- Exit code: 0 for `pass` and `not-implemented`, 1 otherwise; `meta` is always written

## G6 – report (`gh-test-report.sh`)

Interface: `gh-test-report.sh --results <dir> --cells "<ids>" --pr <n> --sha <sha> --trigger <text> --run-url <url> --state <file> [--running]`
- `<dir>` holds one folder per cell slug (the cell id with `:` replaced by `-`), each with `meta` and `bats.tap` (either may be missing); `--results` is not needed with `--running`
- Prints Markdown on stdout; the first line is exactly `<!-- gh-test-report -->`
- Prints the overall state as one word (`success`, `failure`, or `pending`) to the file named by `--state <file>`, a required option
- `--running`: a short body that names the cells, the head SHA, and the run link with state `pending`; no table
- Full body:
  - heading `gh-test results` and a line with short SHA (7 chars), trigger, and run link
  - a table `| cell | status | tests | failed | skipped | e2e |`, one row per expected cell in `--cells` order; a cell without `meta` shows status `no result`
  - status words shown as `pass`, `fail`, `not implemented`, `error`, `no result`
  - per cell whose `bats.tap` has failing tests, whatever its status, a `<details>` block with up to 20 failing test names from `bats.tap` (`not ok <n> <name>` lines, the name only), then `and <k> more` when there are more
  - a `<details>` block "tool versions" with one sub-list per cell
  - `|` in names is escaped as `\|`; names are cut to 200 characters
  - test names and version values are shown in code spans (a backtick inside becomes `'`), so links, images, and mentions stay inert
- Overall state: `success` when every expected cell is `pass` or `not-implemented`; `failure` otherwise

## G7 – workflow jobs

- `permissions: {}` at the top; each job sets its own
- `concurrency`: group `gh-test-<pr>` with `cancel-in-progress: true` for dispatch and matching `/gh-test` comments; every other event gets a unique group (`gh-test-ignore-<run id>`) so an unrelated comment never cancels a run
- Job `setup` (`ubuntu-26.04`, 5 min; `contents: read`, `pull-requests: write`, `statuses: write`)
  - checks out the default branch (scripts only)
  - for comments: runs `gh-test-cells.sh --comment` with the body passed through an env variable, never inlined into the script; a non-matching comment or a non-allowed author ends with `run=false`
  - resolves the PR with `gh api`: refuses when the PR is not open or its head repo is not this repo (fork), with a clear message in the job summary
  - outputs `run`, `pr`, `sha`, `cells`, `matrix`, `trigger`
  - posts or updates the sticky comment with `--running` and sets commit status `pending` (context `gh-test`)
  - this step has `continue-on-error: true`, so a reporting failure never blocks the tests
- Job `test` (`needs: setup`, `if: run == 'true'`, matrix from setup, `fail-fast: false`, `runs-on: ${{ matrix.runner }}`, 30 min; `contents: read`)
  - checks out the PR head SHA into `src` with `persist-credentials: false`
  - checks out the default branch into `ci` for the scripts
  - runs `ci/.github/scripts/gh-test-install.sh <runtime>` (`continue-on-error` so the run step still writes a result; the run step learns the failure through an env flag)
  - runs `ci/.github/scripts/gh-test-run.sh`
  - uploads `<out>` as artifact `gh-test-<slug>` with `if: always()`
- Job `report` (`needs: [setup, test]`, `if: !cancelled() && run == 'true'`, `ubuntu-26.04`, 5 min; `contents: read`, `pull-requests: write`, `statuses: write`)
  - downloads all `gh-test-*` artifacts, each into its own folder named after the slug
  - `!cancelled()` instead of `always()`, so a cancelled run never overwrites the newer run's comment and status
  - runs `gh-test-report.sh`, updates the sticky comment (found by the marker among comments of `github-actions[bot]`), sets commit status `success` or `failure` with the run link, and writes the body to the job summary
- All actions pinned to full commit SHAs with the version in a comment:
  - `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`
  - `actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2`
  - `actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2`
- No `${{ }}` expression with user-controlled text (comment body, PR title, branch name) appears inside a `run:` block; such values pass through `env:`
- `GH_TOKEN: ${{ github.token }}` for `gh` calls

## G8 – out of scope

- macOS support in `sbxctr.sh`, and the `dk` implementation
- an automatic "low impact" verdict
- fork PRs
