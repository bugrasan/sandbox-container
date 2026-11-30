# Changelog

All notable changes to `sbxctr.sh` and the sandbox files are listed in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versions are the `VERSION` of `sbxctr.sh`, not Semantic Versioning.
Each release has a Git tag `v<n>`; v1 to v3 have none.
Upgrade steps are in `INSTRUCTIONS.md`, sections "Upgrade a v3 project folder" and "Upgrade a v4 project folder".

## [Unreleased]

### Added

- Manual PR test matrix on GitHub-hosted runners: `/gh-test [<cells>]` in a PR comment or the `gh-test` workflow in the Actions tab runs bats and end-to-end tests on Linux (amd64, arm64; Podman, Docker) and macOS (bats only), and posts one report comment
- `INSTRUCTIONS.md`: "Testing a pull request on GitHub"; `docs/arch-decisions.md`: AD-26

### Fixed

- `gh-test` macOS cell: the install puts the GNU `gnubin` folders (`coreutils`, `findutils`, `gnu-sed`) first on `PATH`, so tests no longer fail on BSD `sed` and `find`
- Terminal tests (`init` error colors, `mark` prompt) run on macOS: the `run_in_tty` test helper uses BSD `script` syntax there

### Removed

- Four bats tests that ran the host `squid -k parse`: `sbxctr.sh` parses `squid.conf` only inside the proxy image, and the Podman end-to-end cells cover that path

## [5-toml] - 2026-11-30

### Changed

- Breaking: config files are TOML with the sections `[general]`, `[project]`, `[container]`, `[container.agent]`, `[container.proxy]`, and `[container.broker]`; `KEY=value` files are not read
- Breaking: the project root marker and project config is `sbxctr.conf` instead of `.sbxctr`; a leftover `.sbxctr` is ignored
- Breaking: config keys have no `SBXCTR_` prefix (`code_dir`, `sandbox_url`, `complete_names`, `install_dir`, `runtime`); the environment names `SBXCTR_<KEY>` stay
- Breaking: internal compose variables `SBXCTR_NAME` and `SBXCTR_MOUNT_TARGETS` are `SBXI_NAME` and `SBXI_MOUNT_TARGETS`
- Breaking: the compose service `egress-proxy` is `proxy`, and its container is `<name>.proxy`
- Precedence: option, environment, project file, user file, default; within a file `[container.<name>]`, `[container]`, `[project]`, `[general]`
- `uc gen`, `init`, and `mark` write every section and every key commented out; `uc keys` prints `<section>.<key>`
- An environment variable overrides its key for every section and container; it cannot target one container (may change in a future version)
- Version `5-toml`: `install` refuses a tagged version
- No migration: write new files with `uc gen` and `mark`

## [5] - 2026-11-29

### Added

- Project root marker `.sbxctr`: the script walks up from the current folder to it; it also holds project settings (`SBXCTR_RUNTIME`)
- `mark [<dir>] [--force]` writes the marker for an existing project, after a confirmation
- `install [--install-dir <dir>] [--force]` copies the script to `~/.local/bin/sbxctr`; it warns when it is older than the project copy
- `uc gen [--force]` writes the user config file with all keys commented out; `uc keys` lists the keys
- `pm stop` and `pm start` keep the containers and the socket volume
- Top-level `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, and `test` run the group of `SBXCTR_RUNTIME` (default `podman`)
- Aliases `podman` (`pm`), `docker` (`dk`), `config` (`cf`), and `user-config` (`uc`)
- Config keys `SBXCTR_RUNTIME` and `SBXCTR_INSTALL_DIR`
- `init --code-dir <path>`
- `templates/squid.conf` version 2: a comment above every directive, and commented examples to open up the proxy
- `INSTRUCTIONS.md`: "Open up the proxy", and the plain `docker-compose` steps for Docker and rootless Podman

### Changed

- `init` derives the project name from the repo URL; `--interactive` asks for the repo first and offers that name
- `init --dir` accepts a folder with or without a leading `_`
- Containers are named `<name>.agent`, `<name>.egress-proxy`, and `<name>.socket-owner`
- `socket-owner` runs on `debian:trixie-slim` instead of the agent image
- `pm` and `cf` read the config file; precedence: option, environment, `.sbxctr`, user config file, default
- Config warnings print once per run

### Removed

- Project detection from the script's own folder (`_<name>/sandbox/`); a missing `.sbxctr` is an error

## [4] - 2026-11-29

### Added

- `templates/` with `squid.conf` and `compose.mounts.yaml`, seeded into the committed but ignored `local/`
- `cf check` and `cf local [--force] [--diff]`, with timestamped backups
- User config file `~/.config/sbxctr/sbxctr.conf`, parsed and never sourced
- Bash and zsh completion: `sh`, `zsh`, `sh-file`, and `zsh-file`
- Non-interactive `init` with `--name` or `--dir`, `--repo`, `--sandbox-url`, `--no-relative-worktrees`, and `--interactive`
- `init` sets `worktree.useRelativePaths`; warnings for Git below 2.48
- Default sandbox URL `https://github.com/bugrasan/sandbox-container`

### Changed

- All variables use the prefix `SBXCTR_`
- `cf mounts` enables commented template lines instead of mounting every entry of `mounts/`
- The repository moved from `.agent-policy/` of `bugrasan/devcontainer-base-ai` to its own repository, with its history

### Removed

- Auto-mount, `cf gen`, and `local/compose.automounts.yaml`
- The root `squid.conf` and `SBX_SQUID_CONF`

## [3] - 2026-11-28

### Added

- `sbxctr.sh` (renamed from `pm-comp.sh`) with the groups `init`, `pm`, `dk` (stub), and `cf`
- Project folder `_<name>/` with the repo, `worktrees/`, `mounts/`, and `sandbox/`
- Home mounts from `mounts/`; per-project files in `sandbox/local/`
- Docker UID and GID remap through build arguments
- Bats tests and layout checks in the acceptance tests

### Changed

- The project name and the repo mount come from the folder name; `.env`, `P`, and `WS` are gone

### Fixed

- `sbxctr.sh` runs only from `_<name>/sandbox/`, so a copy elsewhere cannot mount the policy into the agent

## [2] - 2026-11-27

### Added

- `pm-comp.sh` wrapper for docker-compose on rootless Podman, with `proxy-restart`
- Instructions to update the allowlist

### Changed

- `up` builds only with `--build`

## [1] - 2026-11-26

### Added

- Phase 1 compose project: agent without network, Squid sidecar, and a Unix-socket bridge
- Agent and proxy images, and acceptance tests
