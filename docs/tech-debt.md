# Tech debt – agent sandbox

These entries are known design limits of `sbxctr`, the agent image, and the test workflow.
TD-01 to TD-09 and TD-11 to TD-25 are not workarounds for upstream defects, so no upstream issue exists.
TD-12 to TD-20 are the Copilot findings F5 to F13 of the second review round of PR #52, accepted as edge cases.
TD-21 is the `/code-review` finding BUG-08 of PR #52, out of scope under the threat model.
TD-22 lists edge cases that the review of AD-78 to AD-81 found and the maintainer accepted.
TD-03, TD-19, TD-20, and TD-23 are resolved and stay here as a record.
TD-10 is a workaround for an upstream defect and links it; TD-26 is an upstream limit without a workaround in `sbxctr`.

## TD-01 – Docker UID remap changes owners only under `/home/vscode`

- `images/agent/Dockerfile` remaps `vscode` to `AGENT_UID` and `AGENT_GID` and runs `chown -R` on `/home/vscode` only
- Files elsewhere in the image that belong to UID 1000 keep that owner, so the remapped user may lose write access to them
- Published agent images are built with UID 1000, and a local `build` passes `AGENT_UID=1000` too (AD-57 in `docs/arch-decisions.md`)
  - On Docker with another host UID, the published image therefore loses the remap that a local build with `AGENT_UID=$(id -u)` gave in version 6: with `AGENT_UID=$(id -u)` the container user does not own `/home/vscode`, and with `AGENT_UID=1000` the files that the agent writes in `mnt-workspaces/` belong to host UID 1000
  - Workaround: build the agent image by hand with your IDs and set `SBX_AGENT_IMAGE` (`INSTRUCTIONS.md`, section 11)
  - Rootless Podman is not affected: `compose.podman.yaml` maps UID 1000 to the host user
- Untested: no container engine was available
- Decision: [AD-05](arch-decisions.md#ad-05--docker-uid-mapping-via-build-arguments-that-remap-vscode)

## TD-02 – the mounts parser checks only one-line short-syntax entries (resolved)

- `sbxctr` reads the effective `compose.mounts.yaml` (`sbx-local/` or `sbx-base/`) line by line, without a YAML parser, so that `config mounts` keeps your comments and the commented examples
- It checks only lines of the form `- "../mnt-home/<S>:/home/vscode/<T>"`, with an optional mode and trailing comment
- It warns about other lines, and compose applies them unchecked, for example long-syntax mounts or extra settings
- In those lines it only finds `../mnt-home/<X>` and `/home/vscode/<Y>` by pattern: `--update` adds no duplicate of `X`, and a repeated or nested `Y` is an error
- The checks ignore commented entry lines; `config mounts` uses them only to find a line to uncomment
- Decision: [AD-02](arch-decisions.md#ad-02--localcomposemountsyaml-as-a-compose-override-with-one-line-entries)
- Resolved in version 11: the mounts are a TOML list, and an entry of another form is an error (AD-97)

## TD-03 – local copies of templates need a manual merge (resolved)

- Version 6 copied `squid.conf` and `compose.mounts.yaml` into the project once and never merged later changes; a version line on line 1 only reported outdated copies, and the user merged by hand
- Resolved in version 7 by shadows: `sbx-local/SHADOWS` and `sbx-local/.ancestor/` record the base file of each shadow, `update` lists stale shadows, `diff` shows a 3-way merge, and `shadow --ack` accepts the new base
- The merge itself is still done by hand, but the tool now detects every stale shadow, also without version lines
- Decision: [AD-54](arch-decisions.md#ad-54--base-snapshot-with-systemd-style-shadows)

## TD-04 – fixed container names allow one project per name and one container per service

- `sbx-base/compose.yaml` sets `container_name` to `<name>.<service>`
- Compose does not scale a service beyond one container when `container_name` is set; it reports an error ([Compose services](https://docs.docker.com/reference/compose-file/services/#container_name))
- Two project folders with the same `<name>`, for example in two code folders, cannot run at the same time: they share the container names, and the compose project name `<name>`, which also names the network and the volume
- How compose reports the clash is untested
- Workaround for the user: give the second project another name (`init --name`)
- Decision: [AD-17](arch-decisions.md#ad-17--containers-named-nameservice-and-a-minimal-socket-owner-image)

## TD-05 – `socket` uses an unpinned image tag (resolved)

- `sbx-base/compose.yaml` pulls `docker.io/library/debian:trixie-slim` by tag at `pm up`, without the proxy; `IMAGES.lock` never holds it
- The container runs as root with `CHOWN`, so a changed image runs with those rights
- Fix: pin a digest (`debian:trixie-slim@sha256:<digest>`) and update it on purpose
- Decision: [AD-17](arch-decisions.md#ad-17--containers-named-nameservice-and-a-minimal-socket-owner-image)
- Resolved in version 11: there is no `socket` container (AD-97)

## TD-06 – `gh-test-install.sh` runs the unpinned Homebrew installer

- On Linux podman cells without `brew`, the script runs the Homebrew `install.sh` from the `HEAD` of its repository
- A changed installer runs with `sudo` rights on the runner
- The spec requires the latest Homebrew, so a pin needs a deliberate update
- Fix: pin a commit of `Homebrew/install` and update it on purpose
- Decision: [AD-26](arch-decisions.md#ad-26--manual-pr-test-matrix-on-github-hosted-runners)

## TD-07 – a credential in memory can reach swap

- `age` and `sbxctr` hold the credentials for a moment, and the volume of the proxy and the helper `proxy-credential` as long as the proxy runs (AD-102)
- The operating system can write that memory to swap, also that of a volume of type `tmpfs`; an unencrypted swap area then holds the secret on disk
- `sbxctr doctor` reports the swap state (`no swap`, `zram (in memory)`, `encrypted`, `not encrypted`, `encryption unknown`, or `unknown`); it never fails on it
- `encryption unknown` also covers a device-mapper swap that is not dm-crypt, and swap files and other devices
- Fix: enable encrypted swap on the host
- Decision: [AD-102](arch-decisions.md#ad-102--the-proxy-gets-the-credentials-of-the-user-and-files-say-where-they-go)

## TD-09 – macOS support is untested

- The macOS path (Bash 4.3 check, Homebrew GNU tools on `PATH`, Podman machine socket lookup, `doctor`) was written from documentation only
- The tests stub `uname`, `brew`, and `podman`; no macOS host and no Podman machine ran the script
- `tests/live` covers `keep` with real containers on Linux; it has not run on a Mac
- Tests that need containers are exempt on the macOS cell of `gh-test`, because GitHub's runners have no nested virtualization (`docs/spec-gh-test.md`, G9)
- Bind mounts rely on the machine's default share of `$HOME` ([podman machine init](https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html)); mounts outside `$HOME` are untested
- Fix: run `pm up` and the acceptance tests AT-B01 to AT-B07 and `bats tests/live` on a Mac (FUT-07)
- Decision: [AD-37](arch-decisions.md#ad-37--macos-runs-through-homebrew-gnu-tools-and-a-podman-machine)

## TD-10 – Linux test runners replace uutils with GNU coreutils

- uutils 0.10.0 `timeout 0` does not forward TERM, so the test "entrypoint: max runtime 0 sets no limit" hangs on the Ubuntu 26.04 runners (BUG-01)
- The Linux cells of `gh-test` therefore install `coreutils-from-gnu` (`docs/spec-gh-test.md`, G4)
- Upstream fix: [uutils/coreutils#15448](https://github.com/uutils/coreutils/pull/15448), first in uutils 0.13.0; Ubuntu 26.04 has not shipped it
- Fix: drop `coreutils-from-gnu` once the runner image ships uutils 0.13.0 or later
- Tracked in [#44](https://github.com/bugrasan/sandbox-container/issues/44); revisit on 2027-01-04
- Decision: [AD-44](arch-decisions.md#ad-44--gnu-coreutils-on-the-linux-test-runners)

## TD-11 – bats does not run on linux-arm64

- `gh-test` runs bats once per OS: on `linux-amd64:unit` and `macos`; the arm64 cells run the e2e test only
- A defect in a code path that only bats covers and that depends on the CPU architecture stays unseen
- The risk is low: `sbxctr.sh` is Bash, and the bats tests stub the runtime tools
- Fix: add a `linux-arm64:unit` cell when an arm64-only defect shows up
- Decision: [AD-51](arch-decisions.md#ad-51--gh-test-splits-cells-into-unit-and-e2e-cells)

## TD-12 – the invariant check misses bind-backed named volumes (F5) (resolved)

- `up` and `config validate` check only `services.agent.volumes[]` entries of type `bind` against `sbx-base/`, `sbx-local/`, `sbxctr.toml`, and the user config (IV-01 in `spec-layout-v2.md`)
- A named volume whose `driver_opts` bind a host path (`type: none`, `o: bind`, `device: <path>`) mounts that path too, and the check does not follow it
- Why accepted: only a shadow that you write yourself can add such a volume; the agent can never write a shadow (LY-05), so the check guards against mistakes, not against the agent
- Fix: resolve the named volumes of the agent and check their `device` as a bind source
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)
- Resolved in version 11: there are no compose files, and no file can add a mount, a volume, or an image (AD-97)

## TD-13 – the invariant check ignores `volumes_from` (F6) (resolved)

- `volumes_from` gives the agent every mount of another service or container, but the check reads only the agent's own `volumes[]`
- A self-written shadow could so mount `sbx-local/` into the agent through another service
- Why accepted: the same reason as TD-12; no base compose file uses `volumes_from`
- Fix: fail the check when `services.agent.volumes_from` is set, or check the mounts of the named services
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)
- Resolved in version 11: there are no compose files, and no file can add a mount, a volume, or an image (AD-97)

## TD-14 – `IMAGES.lock` ignores a literal image in a shadowed `compose.yaml` (F7) (resolved)

- `init` and `update` take each image from the `image` key or the published default, not from the compose files (IM-04 and IL-01 in `spec-layout-v2.md`)
- A shadowed `compose.yaml` that names a literal image in place of `${SBX_<IMAGE>_IMAGE:-...}` is not seen by them, so the lock pins the default image, not the literal one
- Why accepted: the generated override sets the image of each service as the last file of `COMPOSE_FILE` (BI-03), so the `image` key, not a literal in a shadow, is the way to change an image
- Workaround: set `image` in `[agent]`, `[proxy]`, or `[broker]` instead of a literal in the shadow
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)
- Resolved in version 11: there are no compose files, and no file can add a mount, a volume, or an image (AD-97)

## TD-15 – `images.yaml` falls back to the parent of head on an API error (F8)

- A publishing run of `images.yaml` checks the range from the head of the last successful run on its branch (RL-06 in `spec-layout-v2.md`)
- When `gh run list` fails, the workflow uses the parent of head, so it checks and builds only the changes of the last commit
- An image change in an earlier commit of the same push then stays unpublished until a later run
- Why accepted: the weekly scheduled run and `workflow_dispatch` rebuild and push every image, and the workflow prints a notice with the base it used
- Fix: fail the run when `gh run list` fails, instead of the fallback
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)

## TD-16 – the first publish of `images.yaml` checks only the last commit (F9)

- Without any successful run on `main`, for example the first run in a fork, the range starts at the parent of head (RL-06)
- Image changes in earlier commits are neither checked nor built by that run
- Why accepted: it happens once per repository, and the weekly or a manual run builds every image
- Workaround: start the workflow with `workflow_dispatch` after the first push
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)

## TD-17 – `update --rebuild` does not check the working folder first (F10)

- Before any change, `update --rebuild` checks the value of `[agent] working_dir`, but not its host folder in `mnt-workspaces/` (CM-05 in `spec-layout-v2.md`)
- With the folder missing, it runs `pm down`, replaces `sbx-base/`, and only then fails in `pm up`, so the sandbox stays down
- Why accepted: `--rebuild` is a hidden option, and the error names the folder; clone the repo there or fix the key, then run `sbxctr up`
- Fix: check the host folder before the fetch, as `up` does
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)

## TD-18 – `update --rebuild` releases the project lock between its steps (F11)

- `update` holds the project lock of CMD-33 during the fetch and the swap, but `--rebuild` releases it for `pm down` and again before `pm up`, which take the lock themselves
- A lifecycle command started in such a gap, for example `pm up` in a second shell, can run between the steps
- Why accepted: it needs two commands on one project at the same moment; each step still holds the lock while it runs
- Fix: let `pm down` and `pm up` run under the lock that `update` holds
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)

## TD-19 – a failed hash during the fetch of `init` (F12, resolved)

- Resolved in version 10.0.0: the Rust binary ends the fetch at every failed read, hash, or write (AD-88); the rest describes `sbxctr.sh`
- `init` runs the fetch of `sbx-base/` inside a condition, where Bash's `set -e` is off
- A failed `sha256sum` of a fetched file may then go unnoticed, so `MANIFEST` could hold a wrong hash
- Why accepted: it needs a read error right after the fetch; `config validate` reports the mismatch (CM-09), and `sbxctr update` fetches the snapshot again
- Unverified: no test forces the read error
- Fix: check the status of each hash explicitly in the fetch
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)

## TD-20 – a failed `MANIFEST` write during the fetch of `init` (F13, resolved)

- Resolved in version 10.0.0: see TD-19
- For the same reason as TD-19, a write error of `sbx-base/MANIFEST` in the middle of the file may go unnoticed in `init`
- `sbx-base/` could then hold a short `MANIFEST`
- Why accepted: it needs a write error, such as a full disk, during `init`; `config validate` reports the missing records, and `sbxctr update` writes the file again
- Unverified: no test forces the write error
- Fix: write `MANIFEST` to a temporary file, check every write, then rename it
- Decision: [AD-75](arch-decisions.md#ad-75--copilot-review-findings-on-pr-52-second-round)

## TD-21 – local `base_repo` with symlinked refs or objects inside `.git`

- The SY-02 check resolves the repo folder, a `.git` symlink, the `gitdir:` of a `.git` file, and its `commondir`, then refuses any of them that the agent can write
- It does not follow symlinks inside those folders (`refs/`, `packed-refs`, `objects/`), nor `objects/info/alternates`
- Symlinked `refs/` or `packed-refs` into `mnt-workspaces/` would let the agent move `base_ref` when it is a branch or tag; the legacy `git-new-workdir` script creates such symlinks
- Impact: the next `update` installs a base the agent wrote; `sbxctr test` then runs its `acceptance.sh` with bash on the host, as you
- Symlinked `objects/` or alternates only let the agent break the fetch: Git checks object hashes, and a test with a replaced object failed with `fatal: missing blob object`
- Rating: SSVC (CISA table) none, no, total, low gives track; CVSS `CVSS:3.1/AV:L/AC:H/PR:L/UI:R/S:C/C:H/I:H/A:N` gives 7.2
  - an earlier rating (partial, `C:L/I:L`, 3.9) missed that `acceptance.sh` runs on the host
- Why accepted: it needs a setup you build by hand on the host, which the threat model puts out of scope ([TM-05](threat-model.md#tm-05--out-of-scope-trusted-by-assumption))
- Workaround: for a local `base_repo`, use a plain clone or `git worktree`, or set `base_ref` to a full commit hash
- Fix: also run the check on the real path of `refs/`, `packed-refs`, and `objects/` in each resolved folder, and on each alternates entry
- Decision: [AD-76](arch-decisions.md#ad-76--a-threat-model-as-the-yardstick-for-review-findings)

## TD-22 – accepted edge cases of project names and containers

A project is found by its name and its folder (WS-07 and CM-11 in `spec-layout-v2.md`).
These cases are judged too rare for more code:

- `[project] name` is changed while the containers run: `up` starts a second sandbox, and `down` stops only the new one (RV-06)
  - Workaround: run `sbxctr down` before you change the name; else set the old name back and run it
- The original project was moved, and then a copy with the same name is started: the copy takes over the containers of the original
- A project was moved, and later a new folder appears at the old path: CM-11 refuses, because some containers keep the old folder in their label (RV-09)
  - Workaround: remove or rename the folder at the old path; or run `docker-compose -p <name> down -v`, with `DOCKER_HOST` set to the Podman socket (`unix://$XDG_RUNTIME_DIR/podman/podman.sock` on Linux)
- A repo in `mnt-workspaces/` has its own compose file, and its folder has the name of the project: `docker-compose up --remove-orphans` in that folder removes the sandbox containers, because Compose sees one project (RV-07)
  - Workaround: give the project another name than the repo
- After an update of `sbxctr`, `stop` and `down` can fail with an old `sbx-base/`; without a valid `[project] name` they always fail (RV-08)
  - Workaround: run `sbxctr update`, or set the name, then run the command again
- `update --rebuild` does not check `git_author` before it removes the containers, so an invalid value stops it halfway (RV-11)
  - Workaround: correct the value and run `sbxctr up`
- Idea for the first three: a unique ID per project, issue [#53](https://github.com/bugrasan/sandbox-container/issues/53)
- Decisions: [AD-78](arch-decisions.md#ad-78--the-project-name-is-a-setting-and-repos-are-independent-of-it), [AD-81](arch-decisions.md#ad-81--two-checks-for-a-snapshot-that-does-not-match-sbxctr)

## TD-23 – the broker socket has a short connection queue (BUG-06, resolved)

- `images/broker/broker-entrypoint` started `socat UNIX-LISTEN` without `backlog=`, so at most 5 connections waited in the queue; the macOS cell of `gh-test` failed when a test opened 20 at once ([run 51709695841](https://github.com/bugrasan/sandbox-container/actions/runs/51709695841))
- Resolved in broker image 1.0.2: `backlog=64`

## TD-24 – the options are defined twice

- `src/cli.rs` defines the options for the parser, and `src/completion/` and `src/help/` hold them again for the completion scripts and the help
- A new option that misses one of them is not completed or not listed; the bats suite checks the help and the completion against fixed texts, not against the parser
- Why accepted: the texts of the help and the candidates are part of the specification, and the generators of `clap` do not make them
- Decision: [AD-90](arch-decisions.md#ad-90--completion-stays-a-hand-written-script)

## TD-25 – on macOS, `nohup` does not keep `sbxctr` running

- `sbxctr` ends with its cleanup on INT, TERM, and HUP; a signal that the caller ignores must stay ignored, as in a shell
- Linux names the ignored signals in `/proc/self/status`; on macOS only `sigaction` tells them, which needs `unsafe` code
- Impact: on macOS, a command started with `nohup` ends when the terminal closes, with its cleanup and exit status 129
- Workaround: run it in `tmux` or `screen`
- Fix: a crate with a safe call that reads the action of a signal

## TD-26 – containers can lose the internet when the host changes its network

- On a Linux laptop that changes from cable to Wi-Fi, for example, running containers do not reach the internet any more
- Upstream limit, not a defect of `sbxctr`: rootless Podman connects all containers of a user through one `pasta` process, and `pasta` copies the address of the host only when it starts; [report on the passt list](https://archives.passt.top/passt-dev/ama4jkMCI5z4tUNV@zatzit/)
- Checked with `pasta` 2025-05-03 and Podman 6.2.1:
  - after a change of the interface, the namespace keeps the address of the old one, and a new `pasta` has the new one
  - the process stays while any container with a network runs, also when the proxy is restarted or made new; it ends when all are stopped, and the next start makes a new one
  - in a simulated change, connections to an IP address still worked, so the lost part can be the name server, which `pasta` also reads only at its start (not verified on a laptop)
- With the shared proxy (AD-103), this affects all projects at once
- Impact: the proxy reaches no host; since AD-100 the agent keeps `pasta` running too, so a new proxy alone does not help
- Workaround: stop all containers that use a Podman network, then start them ([INSTRUCTIONS.md](../INSTRUCTIONS.md#change-of-the-network-laptops))
- Not tested: macOS, where `pasta` runs in the Podman machine
- Decision: [AD-100](arch-decisions.md#ad-100--an-internal-network-connects-each-agent-to-its-proxy)

## TD-27 – the log of a proxy in a microVM ends when its folder is full

- Squid writes each request to `/tmp/log/access.log`, a folder of 16 MB in memory, and to stdout for `podman logs`. In a microVM it cannot open stdout, so the file is the only log; nothing rotates it
- When the folder is full, later requests are missing without a message, until the proxy starts again. An agent can fill it on purpose, with about 150,000 requests
- Impact: the walls stay as they are; only the record of the requests is incomplete, and `sbxctr test` can fail AT-16
- SSVC: Exploitation none, Automatable yes, Technical Impact partial, Mission and Well-Being Impact low → track; CVSS:3.1/AV:L/AC:L/PR:L/UI:N/S:C/C:N/I:L/A:N
- Possible fix: a way from Squid to the output of the container in the proxy image, for example a program of its own that gets the lines, so that `podman logs` works in a microVM too
- Workaround: `sbxctr proxy-restart`, or the proxy in a container or in gVisor
- Decision: [AD-107](arch-decisions.md#ad-107--a-microvm-as-a-choice-for-agent-and-proxy)
