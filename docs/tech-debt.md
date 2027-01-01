# Tech debt – agent sandbox

These entries are known design limits of `sbxctr`, the agent image, and the test workflow.
TD-01 to TD-09 and TD-11 to TD-25 are not workarounds for upstream defects, so no upstream issue exists.
TD-12 to TD-20 are the Copilot findings F5 to F13 of the second review round of PR #52, accepted as edge cases.
TD-21 is the `/code-review` finding BUG-08 of PR #52, out of scope under the threat model.
TD-22 lists edge cases that the review of AD-78 to AD-81 found and the maintainer accepted.
Entries marked "resolved" stay here for their number; the tag `10.0.0` has their text.
TD-10 is a workaround for an upstream defect and links it; TD-26 is an upstream limit without a workaround in `sbxctr`.

## TD-01 – Docker UID remap changes owners only under `/home/vscode`

- `images/agent/Dockerfile` remaps `vscode` to `AGENT_UID` and `AGENT_GID` and runs `chown -R` on `/home/vscode` only
- Files elsewhere in the image that belong to UID 1000 keep that owner, so the remapped user may lose write access to them
- Published agent images are built with UID 1000 (AD-57 in `docs/arch-decisions.md`)
  - On Docker with another host UID, the published image does not fit: with `AGENT_UID=$(id -u)` the container user does not own `/home/vscode`, and with `AGENT_UID=1000` the files that the agent writes in `mnt-workspaces/` belong to host UID 1000
  - Workaround: build the agent image by hand with your IDs and set `SBX_AGENT_IMAGE` (`INSTRUCTIONS.md`, section 11)
  - Rootless Podman is not affected: `keep-id` maps UID 1000 to the host user
- Untested: no container engine was available
- Decision: [AD-05](arch-decisions.md#ad-05--docker-uid-mapping-via-build-arguments-that-remap-vscode)

## TD-02 – the mounts parser checks only one-line short-syntax entries (resolved)

- Resolved in version 11: the mounts are a TOML list, and an entry of another form is an error (AD-97)

## TD-03 – local copies of templates need a manual merge (resolved)

- Resolved in version 11: there are no local copies of files of this repository (AD-109)

## TD-04 – fixed container names allow one project per name and one container per service

- The containers are named `<name>.<service>` (CT-02 in `spec-layout-v2.md`)
- Two project folders with the same `<name>`, for example in two code folders, cannot run at the same time: they share the names of the containers and networks; `sbxctr` stops with a message (CM-11)
- Workaround for the user: give the second project another name (`init --name`)
- Decision: [AD-97](arch-decisions.md#ad-97--sbxctr-makes-the-containers-itself-with-the-podman-cli)

## TD-05 – `socket` uses an unpinned image tag (resolved)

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

- The macOS path (Podman machine socket lookup, `doctor`) was written from documentation only
- The tests stub `uname` and `podman`; no Podman machine ran `sbxctr`
- `tests/live` has the tests with real containers; it has not run on a Mac
- Tests that need containers are exempt on the macOS cell of `gh-test`, because GitHub's runners have no nested virtualization (`docs/spec-gh-test.md`, G9)
- Bind mounts rely on the machine's default share of `$HOME` ([podman machine init](https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html)); mounts outside `$HOME` are untested
- Fix: run `bats tests/live` on a Mac (FUT-07)
- Decision: [AD-37](arch-decisions.md#ad-37--macos-runs-through-homebrew-gnu-tools-and-a-podman-machine)

## TD-10 – Linux test runners replace uutils with GNU coreutils

- uutils 0.10.0 `timeout 0` does not forward TERM, so a test that uses it can hang on the Ubuntu 26.04 runners (BUG-01)
- The Linux cells of `gh-test` therefore install `coreutils-from-gnu` (`docs/spec-gh-test.md`, G4)
- Upstream fix: [uutils/coreutils#15448](https://github.com/uutils/coreutils/pull/15448), first in uutils 0.13.0; Ubuntu 26.04 has not shipped it
- Fix: drop `coreutils-from-gnu` once the runner image ships uutils 0.13.0 or later
- Tracked in [#44](https://github.com/bugrasan/sandbox-container/issues/44); revisit on 2027-01-04
- Decision: [AD-44](arch-decisions.md#ad-44--gnu-coreutils-on-the-linux-test-runners)

## TD-11 – bats does not run on linux-arm64

- `gh-test` runs bats once per OS: on `linux-amd64:unit` and `macos`; the arm64 cells run the live tests only
- A defect in a code path that only bats covers and that depends on the CPU architecture stays unseen
- The risk is low: the bats tests stub the runtime tools
- Fix: add a `linux-arm64:unit` cell when an arm64-only defect shows up
- Decision: [AD-51](arch-decisions.md#ad-51--gh-test-splits-cells-into-unit-and-e2e-cells)

## TD-12 – the invariant check misses bind-backed named volumes (F5) (resolved)

- Resolved in version 11: there are no compose files (AD-97)

## TD-13 – the invariant check ignores `volumes_from` (F6) (resolved)

- Resolved in version 11: there are no compose files (AD-97)

## TD-14 – `IMAGES.lock` ignores a literal image in a shadowed `compose.yaml` (F7) (resolved)

- Resolved in version 11: there are no compose files (AD-97)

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

## TD-17 – `update --rebuild` does not check the working folder first (F10) (resolved)

- Resolved in version 11: the option `--rebuild` is gone (AD-109)

## TD-18 – `update --rebuild` releases the project lock between its steps (F11) (resolved)

- Resolved in version 11: the option `--rebuild` is gone (AD-109)

## TD-19 – a failed hash during the fetch of `init` (F12, resolved)

- Resolved in version 11: there is no base and no `MANIFEST` (AD-109)

## TD-20 – a failed `MANIFEST` write during the fetch of `init` (F13, resolved)

- Resolved in version 11: there is no base and no `MANIFEST` (AD-109)

## TD-21 – local `repo` of `cred install` with symlinked refs or objects inside `.git`

- The SY-02 check resolves the repo folder, a `.git` symlink, the `gitdir:` of a `.git` file, and its `commondir`, then refuses any of them that the agent can write
- It does not follow symlinks inside those folders (`refs/`, `packed-refs`, `objects/`), nor `objects/info/alternates`
- Symlinked `refs/` or `packed-refs` into `mnt-workspaces/` would let the agent move `branch` when it is a branch or tag; the legacy `git-new-workdir` script creates such symlinks
- Impact: `cred install` offers a credential file that the agent wrote; you see its hosts and its script, and confirm them, before it is installed
- Symlinked `objects/` or alternates only let the agent break the fetch: Git checks object hashes, and a test with a replaced object failed with `fatal: missing blob object`
- Rating: SSVC (CISA table) none, no, partial, low gives track; CVSS `CVSS:3.1/AV:L/AC:H/PR:L/UI:R/S:C/C:L/I:L/A:N` gives 3.9; until version 10 it was higher, as the base held a script that ran on the host
- Why accepted: it needs a setup you build by hand on the host, which the threat model puts out of scope ([TM-05](threat-model.md#tm-05--out-of-scope-trusted-by-assumption))
- Workaround: for a local `repo`, use a plain clone or `git worktree`, or set `branch` to a full commit hash
- Fix: also run the check on the real path of `refs/`, `packed-refs`, and `objects/` in each resolved folder, and on each alternates entry
- Decision: [AD-76](arch-decisions.md#ad-76--a-threat-model-as-the-yardstick-for-review-findings)

## TD-22 – accepted edge cases of project names and containers

A project is found by its name and its folder (WS-07 and CM-11 in `spec-layout-v2.md`).
These cases are judged too rare for more code:

- `[project] name` is changed while the containers run: `up` starts a second sandbox, and `down` stops only the new one (RV-06)
  - Workaround: run `sbxctr down` before you change the name; else set the old name back and run it
- The original project was moved, and then a copy with the same name is started: the copy takes over the containers of the original
- A project was moved, and later a new folder appears at the old path: CM-11 refuses, because some containers keep the old folder in their label (RV-09)
  - Workaround: remove or rename the folder at the old path; or remove the containers with `podman rm -f <name>.agent <name>.proxy`
- Without a valid `[project] name`, `stop` and `down` always fail (RV-08)
  - Workaround: set the name, then run the command again
- Idea for the first three: a unique ID per project, issue [#53](https://github.com/bugrasan/sandbox-container/issues/53)
- Decision: [AD-78](arch-decisions.md#ad-78--the-project-name-is-a-setting-and-repos-are-independent-of-it)

## TD-23 – the broker socket has a short connection queue (BUG-06, resolved)

- Resolved in version 11: there is no broker (AD-97)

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
- Impact: the walls stay as they are; only the record of the requests is incomplete, and the acceptance tests can fail AT-16
- SSVC: Exploitation none, Automatable yes, Technical Impact partial, Mission and Well-Being Impact low → track; CVSS:3.1/AV:L/AC:L/PR:L/UI:N/S:C/C:N/I:L/A:N
- Possible fix: a way from Squid to the output of the container in the proxy image, for example a program of its own that gets the lines, so that `podman logs` works in a microVM too
- Workaround: `sbxctr proxy-restart`, or the proxy in a container or in gVisor
- Decision: [AD-107](arch-decisions.md#ad-107--a-microvm-as-a-choice-for-agent-and-proxy)

## TD-28 – a name can change its address between the check of Squid and its connection

- Squid checks the address of a host at `CONNECT`, and connects when the TLS greeting of the agent arrives. An agent that waits until the DNS answer is too old, with a name whose server belongs to an attacker, could get a connection to a private address. This follows from how Squid keeps DNS answers; it is not tried out
- With an open proxy (AD-112), the agent can use any name; else only one of the allowed hosts
- Impact: low. Squid passes on a request only after the server showed a valid certificate for the name, which a server of the LAN does not have. So the agent can learn whether a TLS server answers at an address, and gets no data from it
- SSVC: Exploitation none, Automatable no, Technical Impact partial, Mission and Well-Being Impact low → track; CVSS:3.1/AV:L/AC:H/PR:L/UI:N/S:C/C:L/I:N/A:N
- Possible fix: a firewall rule in the network of the proxy against private addresses
- Decision: [AD-112](arch-decisions.md#ad-112--the-proxy-can-be-opened-for-all-public-hosts)
