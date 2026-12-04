# Agent sandbox, phase 1

Runs a coding agent in a container with no network, next to a Squid proxy sidecar that allows only a reviewed list of hostnames.
This is phase 1 of the handover (DEC-10, CFG-01-compose): the agent container and the proxy only.
Service containers, agent sockets, CFG-01-devc, and CFG-01-gha are later steps (S-03, S-04, S-09).
`sbxctr.sh` creates the project layout and runs compose for you.

| File | Purpose |
|---|---|
| `sbxctr.sh` | Sandbox control (version 5-toml_conf_broker; needs util-linux `getopt`): `init` creates a project folder (`init --here` uses the current one); `update` pulls the sandbox repo and shows template changes; `exec` runs a command in a container (`--service agent|proxy|broker`); `pm` (`podman`) runs compose on rootless Podman; `dk` (`docker`) is not implemented yet; `config` (`cf`) shows, writes, and checks the config and policy files and manages mounts; `completion` prints or installs shell completion; `doctor` checks the host tools; `install` copies the script to `~/.local/bin/sbxctr.sh`, links `sbxctr` and your aliases to it, and installs shell completion (a tagged version such as `5-toml_conf_broker` needs `--force`); `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, and `test` run the group of the default runtime; see `./sbxctr.sh help` and `./sbxctr.sh help <group>` |
| `cfg-01-compose.yaml` | Compose project: `socket` (one-shot, image `docker.io/library/debian:trixie-slim`, only `chown`), `proxy`, `agent` (built from `Dockerfile.agent`); containers are named `<name>.socket`, `<name>.proxy`, and `<name>.agent` |
| `cfg-01-compose-podman.yaml` | Override for rootless Podman: maps UID 1000 to the host user |
| `cfg-02-broker.yaml` | Override for the token broker (`broker = "on"`): adds the `broker` service (`<name>.broker`, no network), its socket volumes, the agent's read-only mount of the token socket, and the health checks of the broker and (in this file only) the proxy; untested on a container engine |
| `Dockerfile.agent` | `ghcr.io/bugrasan/devcontainer-base-ai/base:latest` plus `socat`, `dnsutils`, `iproute2`, `xxd`, and `gh-token-client` (with a `gh` shim and a system Git credential helper for the broker); `sudo` removed |
| `Dockerfile.broker` | `docker.io/library/debian:trixie-slim` plus `bash`, `openssl`, `curl`, `jq`, `socat`; runs as UID 10015 |
| `broker/` | Scripts of the token broker: `gh-app-token` (mints and refreshes tokens), `broker-entrypoint`, `broker-load-key` (key over stdin into a FIFO), `broker-health` (health check), and `gh-token-client` (agent side: git credential helper, `gh` shim, and `check` for `broker-check`) |
| `Dockerfile.proxy` | `mcr.microsoft.com/devcontainers/base:trixie` plus `squid` and `socat`; runs as UID 13 |
| `templates/` | Committed baselines with commented examples: `squid.conf` (egress allowlist, CFG-00-squid; template version 4 with a comment above every directive, the `github` group, the broker listener on port 3129, and commented examples to open up the proxy) and `compose.mounts.yaml` (home mounts); do not edit them for one project |
| `local/` | Per-project copies of the templates; only `local/.gitkeep` is committed, Git ignores the rest |
| `.gitignore` | `/local/*` and `!/local/.gitkeep` |
| `docs/` | `github-app-setup.md` (one-time GitHub App setup for the broker), `spec-gh-token-broker.md`, `dev-faq.md`, `arch-decisions.md`, `tech-debt.md` |
| `CHANGELOG.md` | Changes per version of `sbxctr.sh`; add each change under `[Unreleased]` in the same commit |
| `tests/acceptance.sh` | AT-01 to AT-06, AT-09, AT-10, AT-16, AT-20, and AT-L1 to AT-L6 against a running project; AT-B01 to AT-B07 with the broker on |
| `tests/sbxctr*.bats` | Tests of `sbxctr.sh` with stubbed container tools; no container engine needed |
| `tests/broker.bats`, `tests/mock-github-api.py` | Tests of the broker scripts against a mock GitHub API; no container engine needed |

## Layout

`sbxctr.sh init` creates one project folder per sandbox; `init --here` turns the current folder into one.
`<name>` is the project folder name without one leading `_`.
`<code dir>` is `~/code` unless you set `code_dir` (file or `SBXCTR_CODE_DIR`) or pass `--dir`.
The file `sbxctr.toml` marks the project root; with `--dir`, the folder name may have the `_` or not.

```text
<code dir>/_<name>/            # project folder; the folder with sbxctr.toml is the project root
├── sbxctr.toml                # root marker and project config (TOML)
├── .hidden                    # single line "mounts"
├── <name>/                    # clone of the project repo
├── worktrees/                 # Git worktrees of <name>
├── mounts/                    # files and folders mounted into the container home
├── sandbox/                   # clone of the sandbox repo; holds sbxctr.sh
│   ├── templates/             # committed baselines: squid.conf, compose.mounts.yaml
│   └── local/                 # committed with only .gitkeep; per-project files
│       ├── squid.conf         # seeded from templates/, yours to edit
│       └── compose.mounts.yaml
└── sandbox-local -> sandbox/local/
```

| Host path | Container path |
|---|---|
| `_<name>/<name>/` | `/workspaces/<name>` (working directory) |
| `_<name>/worktrees/` | `/workspaces/worktrees` |
| `_<name>/mounts/<source>` | `/home/vscode/<target>`, as listed in `local/compose.mounts.yaml` |
| `sandbox/local/squid.conf` | `/config/squid.conf` in `proxy`, read-only |

The project folder, `sbxctr.toml`, `sandbox/`, `sandbox-local`, and `.hidden` are not mounted into the agent.
The agent therefore cannot rewrite its own policy (handover 0.4).
With the broker on, the agent also mounts the volume `broker-sock` at `/run/broker`, read-only; it holds only the token socket.

## Run

Rootless Podman, after the one-time setup in `INSTRUCTIONS.md`.
`sbxctr.sh` needs util-linux `getopt`: Linux has it; on macOS run `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH` (the formula is keg-only).

Create the project folder from any clone of this repository:

```bash
./sbxctr.sh init --repo <git URL or path> --sandbox-url <sandbox URL or path>
cd ~/code/_<name>/sandbox
```

- `init` asks nothing; add `--interactive` for prompts and a confirmation
- `init --here` in an existing folder keeps what exists and needs no `--repo`; see `INSTRUCTIONS.md`, "Use the current folder"
- Without `--name`, `init` derives `<name>` from the repo URL: last part, `.git` removed, lowercase, invalid characters to `-`, leading non-letters removed, at most 40 characters
- `--code-dir <path>` sets the folder that holds the project folders for one run; it beats `SBXCTR_CODE_DIR` and the file key `code_dir`, and excludes `--dir`
- `init` sets `worktree.useRelativePaths` in the repo clone; `--no-relative-worktrees` skips it
- The default sandbox URL is `https://github.com/bugrasan/sandbox-container`
  - This repository started as `.agent-policy/` of `bugrasan/devcontainer-base-ai` (see `docs/dev-faq.md`, "Where does this repository come from?")
  - If `init` reports a missing `local/` or `templates/`, the URL points to a repository without the sandbox files; pass `--sandbox-url` with one that has them

Set defaults once in `~/.config/sbxctr/config.toml` (or `$XDG_CONFIG_HOME/sbxctr/config.toml`).
The file is TOML with sections; `sbxctr.sh` parses it and never sources it, so shell syntax stays literal.
A command-line option beats an environment variable (`SBXCTR_<KEY>`), which beats the project `sbxctr.toml`, which beats this file:

```toml
[general]
code_dir = "~/code"
sandbox_url = "/path/to/sandbox"
aliases = "sc,sbx"
install_dir = "~/.local/bin"
runtime = "podman"
```

`./sbxctr.sh config gen --user` writes this file with every section and key commented out, its default, and a one-line explanation; add `--dry-run` to print it, `--diff` to compare, or `--force` to replace an existing file and keep a backup `<file>.bak-<UTC time>`.
`./sbxctr.sh config gen --project` does the same for `sbxctr.toml`.
`./sbxctr.sh config keys` lists each key with its sections, default, and explanation.
`./sbxctr.sh config show` prints the effective value of every key and where it comes from; `config path` prints the file paths; `config validate` checks the files.
`runtime` (`podman` or `docker`, default `podman`) picks the runtime of the top-level commands; `docker` is not implemented yet.
`aliases` (comma-separated) lists extra command names for `install` and `completion`; `install_dir` is the folder of `install`.
The keys `code_dir`, `sandbox_url`, `aliases`, and `install_dir` belong to the user file only; `sbxctr.toml` accepts `runtime` only, and `config keys` shows the files of each key.
An environment variable overrides its key for every section and container; it cannot target one container, and this may change in a future version.
Sections, keys, and the TOML subset: `INSTRUCTIONS.md`, section 1.

Edit the egress allowlist:
- `init` seeds `local/squid.conf` and `local/compose.mounts.yaml` from `templates/`; `sandbox-local/` in the project folder points to the same files
- Add your project hosts to `local/squid.conf`: uncomment `acl project`, comment out the short `acl allowlist` line, and uncomment the long one below it
- Remove `lan` from the long line unless you also uncomment `acl lan` and `http_access allow lan`; Squid stops on a name it cannot find (`ACL not found: lan`)
- After a change, run `./sbxctr.sh pm proxy-restart`; it checks the file and restarts only the proxy
- To allow all hosts except a deny list, or to disable filtering, enable an "Open up the proxy" example in `local/squid.conf` (see `INSTRUCTIONS.md`, "Open up the proxy"); the agent can then reach any public host
- `./sbxctr.sh config policy` re-seeds missing local files and keeps existing ones; `./sbxctr.sh update` pulls the sandbox repo and diffs changed templates against `local/`; every diff goes from your file to the template, and is colored on a terminal unless `NO_COLOR` is set

Start and stop:

```bash
./sbxctr.sh config mounts         # optional: enable or add the entries of ../mounts/ in local/compose.mounts.yaml;
                                  # for .config and .cache it enables only the template lines .config/gh and .cache/uv
./sbxctr.sh config validate       # check the config files, the local files, the mounts, and the broker settings
./sbxctr.sh pm up --build
./sbxctr.sh pm test               # acceptance tests
./sbxctr.sh pm stop               # stop the containers; keep them and the socket volume
./sbxctr.sh pm start              # start them again
./sbxctr.sh pm down               # stop and remove everything, including the socket volume
./sbxctr.sh pm down --now         # same, with a short per-container stop timeout (`down_now_timeout`, default 3 s); can skip token revocation
```

Aliases: `pm` = `podman`, `dk` = `docker`, `cf` = `config`.
The commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, and `test` also work without a group, for example `./sbxctr.sh up --build`; they run the group of the default runtime (`runtime`, default `podman`).

Install a copy to run it from any folder of a project:

```bash
./sbxctr.sh install [--install-dir <dir>] [--aliases <list>] [--completion <list>|--no-completion] [--force]
```

- It writes `<dir>/sbxctr.sh` (default `~/.local/bin`), the symlink `<dir>/sbxctr`, one symlink per alias, and completion for the shell in `$SHELL` (`bash` or `zsh`)
- `--aliases sc,sbx` adds the names `sc` and `sbx`; `--completion bash,zsh` picks the shells; `--no-completion` skips completion
- It checks every target first and writes nothing when one fails; `--force` replaces only the existing targets selected for this run (by `<dir>`, the aliases, and the completion shells), without a backup
- A tagged version such as `5-toml_conf_broker` is refused with `install: version <VERSION> is a tagged build; use --force to continue`; `--force` allows it
- `completion bash|zsh --write` follows the same rules for the completion files of that shell
- Run `./sbxctr.sh install -h` for the options

Every copy of the script, in `sandbox/` or installed, walks up from the current folder to the first folder that holds a file `sbxctr.toml`, and works on that project.
It never looks at its own location, and it warns if its version is older than the project copy, but only when both versions are plain numbers; a tagged version such as `5-toml_conf_broker` skips the check.
Without a marker it stops with `no project root found`; add one to an existing project with `./sbxctr.sh init --here` in the project folder.
`sbxctr.toml` also holds project settings and beats the user config file (see `INSTRUCTIONS.md`, section 1).

The containers are named `<name>.agent`, `<name>.proxy`, and `<name>.socket`.
The network and the volume keep the compose names (`<name>_default`, `<name>_egress`).
`socket` runs `docker.io/library/debian:trixie-slim` and only changes an owner; the `agent` service builds `Dockerfile.agent`.
The first `pm up` can take minutes (see `INSTRUCTIONS.md`, "Troubleshooting").

`./sbxctr.sh config show` prints the config file paths, the local files, and the effective value of every key.
Open a shell or start an agent session in a running container from any folder of the project:

```bash
./sbxctr.sh exec                    # bash in the agent
./sbxctr.sh exec claude             # an agent session
./sbxctr.sh exec --service proxy    # bash in the proxy
./sbxctr.sh exec --service broker   # a command in the broker (broker = "on")
```

Upgrading from version 4: see `INSTRUCTIONS.md`, "Upgrade a v4 project folder".
Version `5-toml_conf` has no migration: see "Upgrade to version 5-toml_conf".
Version `5-toml_conf_broker` needs a merge of the new `squid.conf` template: see "Upgrade to version 5-toml_conf_broker".
The `squid.conf` template version 4 sets `shutdown_lifetime 15 seconds`; an existing `local/squid.conf` is not changed: see "Shorter proxy shutdown" in `INSTRUCTIONS.md`.

Shell completion for `sbxctr.sh`, `sbxctr`, and your aliases; `install` does this for you (default paths; see `INSTRUCTIONS.md`, "Shell completion"):

```bash
./sbxctr.sh completion bash --write   # bash: writes ~/.local/share/bash-completion/completions/sbxctr.sh and a link per name
./sbxctr.sh completion zsh --write    # zsh: writes ~/.local/share/zsh/site-functions/_sbxctr; add the printed fpath line to ~/.zshrc
```

GitHub token broker (optional, off by default): short-lived GitHub App tokens for `git` and `gh` in the agent, with the app key outside the agent container.

```bash
./sbxctr.sh doctor                # check the host tools
./sbxctr.sh pm up --build         # with broker = "on": asks for the key on the host terminal
./sbxctr.sh pm broker-restart     # recreate the broker and load the key again (alias: broker-restart)
./sbxctr.sh broker-restart --max-runtime=2h --revoke-grace=800   # restart with a new run time and grace, this run only
./sbxctr.sh broker-check          # report the broker state and test the token and gh in the agent; changes nothing
```

- Broker keys (`broker`, `broker_*`, `gh_apps_*`, `age_identity`, `git_*`) go into `config.toml` or `sbxctr.toml`; `gh_apps_key_file` and `age_identity` resolve a relative path against `~/` in the user file and against the project root in the project file
- `broker_max_runtime` (default `4h`; `0` for no limit) and `broker_revoke_grace` (default `600` s, range 60 to 3600 − `broker_refresh` − 60) also work in `[general]` and `[container]`; the options `--max-runtime` and `--revoke-grace` of `up`, `start`, and `broker-restart` beat the keys for one run
- Lifecycle: `pm up` and `pm start` read the broker state (`none`, `init`, `waiting`, `minting`, `serving`, `stale`) and load the key only when the broker needs it; every wait is bounded; one lifecycle command at a time per project
- The broker stops by itself (fail closed) when no refresh succeeds before the token expires, or at `broker_max_runtime`; it prints the recovery command, and `broker-restart` brings it back with a new key load
- One-time setup: [`docs/github-app-setup.md`](docs/github-app-setup.md); settings and troubleshooting: `INSTRUCTIONS.md`, section 12
- Decisions: AD-32 to AD-39 in `docs/arch-decisions.md`; limits: TD-07 to TD-09 in `docs/tech-debt.md`
- Phase A: rootless Podman on Linux and macOS; the key is decrypted on the host by `age` and sent over stdin into the broker's memory

Docker: the `dk` group of `sbxctr.sh` is not implemented yet; planned after `pm` is stable.
The manual path is untested (full steps: `INSTRUCTIONS.md`, section 11):
- Export `SBXI_NAME=<name>`, `AGENT_UID=$(id -u)`, and `AGENT_GID=$(id -g)`; unset `COMPOSE_PROJECT_NAME`, which would override the project name
- Pass `-f cfg-01-compose.yaml -f local/compose.mounts.yaml`
- Plain `docker compose` does not find `cfg-01-compose.yaml`: the default file names are `compose.yaml` and `docker-compose.yaml` ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/))

## Status

Untested: the handover marks CFG-01-compose as untested (S-02), and this environment had no container engine.
Run AT-01 to AT-26 (handover section 12) and AT-L1 to AT-L6 on Docker and on Podman before relying on it.
Open points that affect this build: IPv6 (OPEN-08) and agent UID without an account (OPEN-15).
The token broker (`5-toml_conf_broker`) and the macOS support are untested on a container engine; the broker scripts and `sbxctr.sh` are tested with a mock GitHub API and stubbed tools (`bats tests/`).
Run AT-B01 to AT-B07 on Linux and macOS, and check `exec -T` stdin on Podman, before relying on it (FUT-07 in `docs/spec-gh-token-broker.md`).
The 2026-12-02 macOS `gh-test` cell ran with failures; a successful run after the planned fixes is unverified.
The lifecycle, health, `broker-check`, and revoke-grace behavior follows the settled spec (`docs/spec-gh-token-broker.md`, v4); no container-engine run has verified it.
The `project` and `lan` ACLs in `templates/squid.conf` are commented examples; add real hosts in `local/squid.conf`.

## Todo

- Token broker, later phases (see `docs/spec-gh-token-broker.md`, section 14)
  - Evaluate [`jdx/fnox`](https://github.com/jdx/fnox) (an encrypted and remote secret manager) and [`isometry/ghait`](https://github.com/isometry/ghait) (GitHub App installation tokens) for phase B or C
  - Decide between a one-way socket from the host (T2) and the current stdin pipe (T1)
  - Make the broker opt-out instead of opt-in
  - Revoke tokens at a maximum age even when the refresh fails ([issue #7](https://github.com/bugrasan/sandbox-container/issues/7), key `broker_token_max_age`)
  - Broker end-to-end tests in CI against a mock GitHub API ([issue #8](https://github.com/bugrasan/sandbox-container/issues/8), status to be decided)
  - Run the macOS test: AT-B01 to AT-B07 on Linux and macOS, and a full `pm up` on a Podman machine
  - Phase A, with an authorized `gh`: check that the read-only Actions, Checks, and Commit statuses permissions are enough for `gh pr checks` and `gh run view` (unverified: `gh pr checks` uses the GraphQL field `statusCheckRollup`), and capture the push error without the Workflows permission
  - Phase B: Azure Key Vault signing, so the key never reaches the host
  - Phase B or C: YubiKey PIV signing, so the key never reaches memory
- Phase 2: test the `egress` volume as a tmpfs-backed named volume (SVC-14) via `driver_opts` `type: tmpfs`, `device: tmpfs`, `o: uid=13,gid=13`
  - Goal: no stale `http.sock` after `down` without `-v`, and possibly no need for `socket`
  - Check on Docker and on rootless Podman: Podman documents mount options other than `uid`/`gid` as needing root privileges, so rootless tmpfs volumes may fail (unverified)
  - Check that docker-compose passes the options through Podman's API socket (AT-26, OPEN-21)
- Phase 2: implement the `dk` group of `sbxctr.sh` for Docker
- Move the per-project files from `<root>/sandbox/local/` to `<root>/local/`
  - Goal: re-cloning `sandbox/` no longer deletes `squid.conf` and `compose.mounts.yaml`
  - `<root>/local/` sits next to the `sbxctr.toml` marker, outside the sandbox clone
- Mount one workspace folder: create `<root>/workspaces/worktrees/` and mount `<root>/workspaces/` at `/workspaces`, instead of mounting `<root>/<name>/` and `<root>/worktrees/` separately
  - Goal: agents can work with several repos in one sandbox
  - Goal: each extra container added later mounts its own folders
  - Relative worktree links must still resolve on the host and in the container
- Skeleton for home mounts: a folder under `~/.config/sbxctr/` or `~/.local/share/sbxctr/` whose files are copied into `<root>/mounts/`
  - Goal: no manual copying of home files from several places for each project
  - Open: which of the two folders, and whether `init` copies the skeleton automatically
- Phase 3 or later (optional): hide the host username and home path that `mount` shows inside rootless Podman containers
  - Cause: the overlay mount options (`lowerdir`, `upperdir`, `workdir`) list the host's Podman storage path under `~/.local/share/containers/storage`
  - Option: set `graphroot` in `~/.config/containers/storage.conf` to a neutral path, or run the sandbox under a dedicated host user (untested)
  - See [`docs/dev-faq.md`](docs/dev-faq.md)

## License

MIT; see `LICENSE`.
