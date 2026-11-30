# Changelog

All notable changes to `sbxctr.sh` and the sandbox files are listed in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versions are the `VERSION` of `sbxctr.sh`, not Semantic Versioning.
Each release has a Git tag `v<n>`; v1 to v3 have none.
Upgrade steps are in `INSTRUCTIONS.md`, sections "Upgrade a v3 project folder" and "Upgrade a v4 project folder".

## [Unreleased] – v5-broker

### Added

- GitHub token broker sidecar, opt-in with `SBXCTR_GH_BROKER=on`: service `token-broker` (no network, UID 10015) built from `Dockerfile.broker`, compose override `cfg-02-broker.yaml`, scripts in `broker/`
- Short-lived GitHub App installation tokens for `git` (HTTPS) and `gh` in the agent through `gh-token-client`; tokens refresh before expiry and are revoked on stop and at a maximum runtime
- The app key stays `age`-encrypted on the host and travels over stdin into the broker's memory at `pm up`, `pm start`, and `pm broker-restart`
- `pm broker-restart` and the top-level `broker-restart`
- `doctor`: checks host tools and prints swap encryption; no project needed
- Config keys `SBXCTR_GH_BROKER`, `SBXCTR_GH_REPOS`, `SBXCTR_GH_PERMS`, `SBXCTR_GH_REFRESH`, `SBXCTR_GH_MAX_RUNTIME`, `SBXCTR_GIT_AUTHOR` (project keys, accepted in `.sbxctr`), and `SBXCTR_GH_CLIENT_ID`, `SBXCTR_GH_INSTALLATION_ID`, `SBXCTR_GH_KEY_FILE`, `SBXCTR_GH_AGE_IDENTITY`, `SBXCTR_GH_KEY_TIMEOUT`, `SBXCTR_GIT_APP_NAME`, `SBXCTR_GIT_APP_EMAIL` (user keys)
- `cf check` warns when a mount target exposes personal `gh` credentials while the broker is on
- Version label `5-broker`; `VERSION` stays `5`
- macOS support through Homebrew GNU tools and a Podman machine; untested
- Tests: `tests/broker.bats`, `tests/mock-github-api.py`, `tests/sbxctr-*.bats`, and acceptance tests AT-B01 to AT-B07; `pm test` exports `SBXCTR_GH_BROKER=on`
- Shell completion for `broker-restart` and `doctor`; `-v` and the usage text show the `5-broker` label
- `GH_BROKER_TIMEOUT` (default 10 s) sets how long `gh-token-client` waits for the broker
- `doctor` reports `encryption unknown` for a device-mapper swap that is not dm-crypt
- `docs/github-app-setup.md`, `INSTRUCTIONS.md` section 12, AD-20 to AD-25, TD-06 to TD-08, and broker entries in `docs/dev-faq.md`

### Changed

- `templates/squid.conf` is version 3: a `github` group in the agent allowlist, a second listener on port 3129 with its own rules for the broker; with the broker on, `pm up` stops when `local/squid.conf` lacks the listener (`cf local --diff` shows the change)
- `cfg-01-compose.yaml`: `egress-proxy` forwards a second socket for the broker when its folder is mounted
- `Dockerfile.agent`: adds `gh-token-client`, a `gh` shim, and a system-level Git credential helper; with the broker off they change nothing
- `templates/squid.conf` version 3 makes `cf check`, `pm up`, and `cf local` warn about an outdated `local/squid.conf` for every user, broker on or off; with the broker off, merging is optional; merging adds the `github` group, which widens the agent allowlist for `github.com`, `api.github.com`, and `codeload.github.com` (see "Upgrade a v4 project folder")
- `sbxctr.sh` prepends the Homebrew GNU tools to `PATH` on macOS; `script_version` uses a rewritten `sed` expression
- `sbxctr.sh` needs Bash 4.3 or later and exits with code 2 and a hint when it is older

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
