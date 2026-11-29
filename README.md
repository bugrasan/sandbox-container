# Agent sandbox, phase 1

Runs a coding agent in a container with no network, next to a Squid proxy sidecar that allows only a reviewed list of hostnames.
This is phase 1 of the handover (DEC-10, CFG-01-compose): the agent container and the proxy only.
Service containers, agent sockets, CFG-01-devc, and CFG-01-gha are later steps (S-03, S-04, S-09).
`sbxctr.sh` creates the project layout and runs compose for you.

| File | Purpose |
|---|---|
| `sbxctr.sh` | Sandbox control: `init` creates a project folder; `pm` runs compose on rootless Podman; `cf` checks and seeds local files and manages mounts; `sh` and `zsh` print shell completion; see `./sbxctr.sh -h` |
| `cfg-01-compose.yaml` | Compose project: `socket-owner` (one-shot), `egress-proxy`, `agent` |
| `cfg-01-compose-podman.yaml` | Override for rootless Podman: maps UID 1000 to the host user |
| `Dockerfile.agent` | `ghcr.io/bugrasan/devcontainer-base-ai/base:latest` plus `socat`, `dnsutils`, `iproute2`, `xxd`; `sudo` removed |
| `Dockerfile.proxy` | `mcr.microsoft.com/devcontainers/base:trixie` plus `squid` and `socat`; runs as UID 13 |
| `templates/` | Committed baselines with commented examples: `squid.conf` (egress allowlist, CFG-00-squid) and `compose.mounts.yaml` (home mounts); do not edit them for one project |
| `local/` | Per-project copies of the templates; only `local/.gitkeep` is committed, Git ignores the rest |
| `.gitignore` | `/local/*` and `!/local/.gitkeep` |
| `docs/` | `dev-faq.md`, `arch-decisions.md`, `tech-debt.md` |
| `tests/acceptance.sh` | AT-01 to AT-06, AT-09, AT-10, AT-16, AT-20, and AT-L1 to AT-L6 against a running project |
| `tests/sbxctr.bats` | Tests of `sbxctr.sh` with stubbed container tools; no container engine needed |

## Layout

`sbxctr.sh init` creates one project folder per sandbox.
`<name>` is the project folder name without the leading `_`.
`<code dir>` is `~/code` unless you set `SBXCTR_CODE_DIR` or pass `--dir`.

```text
<code dir>/_<name>/            # project folder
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
| `sandbox/local/squid.conf` | `/config/squid.conf` in `egress-proxy`, read-only |

The project folder, `sandbox/`, `sandbox-local`, and `.hidden` are not mounted into the agent.
The agent therefore cannot rewrite its own policy (handover 0.4).

## Run

Rootless Podman, after the one-time setup in `INSTRUCTIONS.md`.

Create the project folder from any clone of this repository:

```bash
./sbxctr.sh init --name <name> --repo <git URL or path> --sandbox-url <sandbox URL or path>
cd ~/code/_<name>/sandbox
```

- `init` asks nothing; add `--interactive` for prompts and a confirmation
- `init` sets `worktree.useRelativePaths` in the repo clone; `--no-relative-worktrees` skips it
- The default sandbox URL is `https://github.com/bugrasan/sandbox-container`
  - The files are maintained in `.agent-policy/` of `bugrasan/devcontainer-base-ai` and published to that repository (see `docs/dev-faq.md`, "How are the sandbox files published?")
  - If `init` reports a missing `local/` or `templates/`, the URL points to a repository without the sandbox files; pass `--sandbox-url` with one that has them

Set defaults once in `~/.config/sbxctr/sbxctr.conf` (or `$XDG_CONFIG_HOME/sbxctr/sbxctr.conf`).
`sbxctr.sh` parses the file and never sources it; shell syntax stays literal.
A command-line option beats an environment variable, which beats the file:

```ini
# KEY=value; same names as the environment variables
SBXCTR_CODE_DIR=~/code
SBXCTR_SANDBOX_URL=/path/to/sandbox
SBXCTR_COMPLETE_NAMES="sbx"
```

Edit the egress allowlist:
- `init` seeds `local/squid.conf` and `local/compose.mounts.yaml` from `templates/`; `sandbox-local/` in the project folder points to the same files
- Add your project hosts to `local/squid.conf`: uncomment `acl project`, comment out the short `acl allowlist` line, and uncomment the long one below it
- Remove `lan` from the long line unless you also uncomment `acl lan` and `http_access allow lan`; Squid stops on a name it cannot find (`ACL not found: lan`)
- After a change, run `./sbxctr.sh pm proxy-restart`; it checks the file and restarts only the proxy
- `./sbxctr.sh cf local` re-seeds missing local files and keeps existing ones

Start and stop:

```bash
./sbxctr.sh cf mounts --update    # optional: enable or add the entries of ../mounts/ in local/compose.mounts.yaml;
                                  # for .config and .cache it enables only the template lines .config/gh and .cache/uv
./sbxctr.sh cf check              # check the local files and the mounts
./sbxctr.sh pm up --build
./sbxctr.sh pm test               # acceptance tests
./sbxctr.sh pm down               # stop and remove everything, including the socket volume
```

`./sbxctr.sh cf show` prints the name, the paths, the local files, and the mounts.
`sbxctr.sh` has no `exec` command.
Start an agent session with the project name; `exec` needs no mounts file:

```bash
DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock SBXCTR_NAME=<name> \
  docker-compose -p <name> -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml exec agent claude
```

Shell completion for `sbxctr.sh` and `sbxctr` (default paths; see `INSTRUCTIONS.md`, "Shell completion"):

```bash
./sbxctr.sh sh-file               # bash: writes ~/.local/share/bash-completion/completions/sbxctr.sh
./sbxctr.sh zsh-file              # zsh: writes ~/.local/share/zsh/site-functions/_sbxctr; add the printed fpath line to ~/.zshrc
```

Docker: the `dk` group of `sbxctr.sh` is not implemented yet.
The manual path is untested:
- Export `SBXCTR_NAME=<name>`, `AGENT_UID=$(id -u)`, and `AGENT_GID=$(id -g)`; unset `COMPOSE_PROJECT_NAME`, which would override the project name
- Pass `-f cfg-01-compose.yaml -f local/compose.mounts.yaml`
- Plain `docker compose` does not find `cfg-01-compose.yaml`: the default file names are `compose.yaml` and `docker-compose.yaml` ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/))

## Status

Untested: the handover marks CFG-01-compose as untested (S-02), and this environment had no container engine.
Run AT-01 to AT-26 (handover section 12) and AT-L1 to AT-L6 on Docker and on Podman before relying on it.
Open points that affect this build: IPv6 (OPEN-08) and agent UID without an account (OPEN-15).
The `project` and `lan` ACLs in `templates/squid.conf` are commented examples; add real hosts in `local/squid.conf`.

## Todo

- Phase 2: test the `egress` volume as a tmpfs-backed named volume (SVC-14) via `driver_opts` `type: tmpfs`, `device: tmpfs`, `o: uid=13,gid=13`
  - Goal: no stale `http.sock` after `down` without `-v`, and possibly no need for `socket-owner`
  - Check on Docker and on rootless Podman: Podman documents mount options other than `uid`/`gid` as needing root privileges, so rootless tmpfs volumes may fail (unverified)
  - Check that docker-compose passes the options through Podman's API socket (AT-26, OPEN-21)
- Phase 2: implement the `dk` group of `sbxctr.sh` for Docker
- Phase 3 or later (optional): hide the host username and home path that `mount` shows inside rootless Podman containers
  - Cause: the overlay mount options (`lowerdir`, `upperdir`, `workdir`) list the host's Podman storage path under `~/.local/share/containers/storage`
  - Option: set `graphroot` in `~/.config/containers/storage.conf` to a neutral path, or run the sandbox under a dedicated host user (untested)
  - See [`docs/dev-faq.md`](docs/dev-faq.md)

## License

MIT; see `LICENSE`.
