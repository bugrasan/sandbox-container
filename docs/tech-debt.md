# Tech debt – agent sandbox

These entries are known design limits of `sbxctr.sh`, the agent image, and the test workflow.
TD-01 to TD-09 are not workarounds for upstream defects, so no upstream issue exists.
TD-03 is resolved and stays here as a record.
TD-10 is a workaround for an upstream defect and links it.

## TD-01 – Docker UID remap changes owners only under `/home/vscode`

- `images/agent/Dockerfile` remaps `vscode` to `AGENT_UID` and `AGENT_GID` and runs `chown -R` on `/home/vscode` only
- Files elsewhere in the image that belong to UID 1000 keep that owner, so the remapped user may lose write access to them
- Published agent images are built with UID 1000, and a local `build` passes `AGENT_UID=1000` too (AD-57 in `docs/arch-decisions.md`)
  - On Docker with another host UID, the published image therefore loses the remap that a local build with `AGENT_UID=$(id -u)` gave in version 6: with `AGENT_UID=$(id -u)` the container user does not own `/home/vscode`, and with `AGENT_UID=1000` the files that the agent writes in `mnt-workspaces/` belong to host UID 1000
  - Workaround: build the agent image by hand with your IDs and set `SBX_AGENT_IMAGE` (`INSTRUCTIONS.md`, section 11)
  - Rootless Podman is not affected: `compose.podman.yaml` maps UID 1000 to the host user
- Untested: no container engine was available
- Decision: [AD-05](arch-decisions.md#ad-05--docker-uid-mapping-via-build-arguments-that-remap-vscode)

## TD-02 – the mounts parser checks only one-line short-syntax entries

- `sbxctr.sh` reads the effective `compose.mounts.yaml` (`sbx-local/` or `sbx-base/`) line by line, without a YAML parser
- It checks only lines of the form `- "../mnt-home/<S>:/home/vscode/<T>"`, with an optional mode and trailing comment
- It warns about other lines, and compose applies them unchecked, for example long-syntax mounts or extra settings
- In those lines it only finds `../mnt-home/<X>` and `/home/vscode/<Y>` by pattern: `--update` adds no duplicate of `X`, and a repeated or nested `Y` is an error
- The checks ignore commented entry lines; `config mounts` uses them only to find a line to uncomment
- Decision: [AD-02](arch-decisions.md#ad-02--localcomposemountsyaml-as-a-compose-override-with-one-line-entries)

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

## TD-05 – `socket` uses an unpinned image tag

- `sbx-base/compose.yaml` pulls `docker.io/library/debian:trixie-slim` by tag at `pm up`, without the proxy; `images lock` never locks it
- The container runs as root with `CHOWN`, so a changed image runs with those rights
- Fix: pin a digest (`debian:trixie-slim@sha256:<digest>`) and update it on purpose
- Decision: [AD-17](arch-decisions.md#ad-17--containers-named-nameservice-and-a-minimal-socket-owner-image)

## TD-06 – `gh-test-install.sh` runs the unpinned Homebrew installer

- On Linux podman cells without `brew`, the script runs the Homebrew `install.sh` from the `HEAD` of its repository
- A changed installer runs with `sudo` rights on the runner
- The spec requires the latest Homebrew, so a pin needs a deliberate update
- Fix: pin a commit of `Homebrew/install` and update it on purpose
- Decision: [AD-26](arch-decisions.md#ad-26--manual-pr-test-matrix-on-github-hosted-runners)

## TD-07 – the in-memory key can reach swap

- The app key is decrypted by `age` on the host and held in the memory of the host pipeline and of `gh-app-token` in the broker
- The operating system can write that memory to swap; an unencrypted swap area then holds the key on disk
- `sbxctr doctor` reports the swap state (`no swap`, `zram (in memory)`, `encrypted`, `not encrypted`, `encryption unknown`, or `unknown`); it never fails on it
- `encryption unknown` also covers a device-mapper swap that is not dm-crypt, and swap files and other devices
- A process that runs as UID 10015 in the broker may read the memory of `gh-app-token`; whether `no-new-privileges` prevents it is unverified
- Fix: sign outside process memory with Azure Key Vault or a YubiKey (FUT-01, FUT-02), or enable encrypted swap on the host
- Decision: [AD-34](arch-decisions.md#ad-34--the-key-travels-over-stdin-into-broker-memory-t1)

## TD-08 – git helpers in user-writable config can bypass the broker helper

- The agent image sets the broker's credential helper at the system level: `credential.helper` is reset with an empty value, then set to `gh-token-client credential`
- `~/.gitconfig` and `.git/config` in the agent are writable by the agent and can add helpers after the system level
- A mount of `.config/gh` or `.config` can bring personal `gh` credentials into the agent; `config validate` only warns about it
- The setup is a convenience, not a control: the real limits are the token's repos, permissions, and lifetime, and the proxy allowlist
- The agent can also read the token from the socket and use it without any helper (LIM-02 in `spec-gh-token-broker.md`)
- Fix: none planned
- Decision: [AD-33](arch-decisions.md#ad-33--the-token-broker-runs-without-a-network)

## TD-09 – macOS support is untested

- The macOS path (Bash 4.3 check, Homebrew GNU tools on `PATH`, Podman machine socket lookup, `doctor`) was written from documentation only
- The tests stub `uname`, `brew`, and `podman`; no macOS host and no Podman machine ran the script
- Bind mounts rely on the machine's default share of `$HOME` ([podman machine init](https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html)); mounts outside `$HOME` are untested
- Fix: run `pm up` and the acceptance tests AT-B01 to AT-B07 on a Mac (FUT-07)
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
