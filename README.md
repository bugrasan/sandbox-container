# Agent sandbox, phase 1

Runs a coding agent in a container with no network, next to a Squid proxy sidecar that allows only a reviewed list of hostnames.
This is phase 1 of the handover (DEC-10, CFG-01-compose): the agent container and the proxy only.
Service containers, agent sockets, CFG-01-devc, and CFG-01-gha are later steps (S-03, S-04, S-09).
`sbxctr.sh` creates the project layout and runs compose for you.

| File | Purpose |
|---|---|
| `sbxctr.sh` | Sandbox control: `init` creates a project folder; `pm` runs compose on rootless Podman; `cf` manages mounts and shows the configuration; see `./sbxctr.sh -h` |
| `cfg-01-compose.yaml` | Compose project: `socket-owner` (one-shot), `egress-proxy`, `agent` |
| `cfg-01-compose-podman.yaml` | Override for rootless Podman: maps UID 1000 to the host user |
| `squid.conf` | Shared egress allowlist (CFG-00-squid); copy it to `local/squid.conf` to customize per project |
| `Dockerfile.agent` | `ghcr.io/bugrasan/devcontainer-base-ai/base:latest` plus `socat`, `dnsutils`, `iproute2`, `xxd`; `sudo` removed |
| `Dockerfile.proxy` | `mcr.microsoft.com/devcontainers/base:trixie` plus `squid` and `socat`; runs as UID 13 |
| `local/` | Per-project files, ignored by Git: `compose.mounts.yaml`, `compose.automounts.yaml`, `squid.conf` |
| `docs/` | `dev-faq.md`, `arch-decisions.md`, `tech-debt.md` |
| `tests/acceptance.sh` | AT-01 to AT-06, AT-09, AT-10, AT-16, AT-20, and AT-L1 to AT-L6 against a running project |
| `tests/sbxctr.bats` | Tests of `sbxctr.sh` with stubbed container tools; no container engine needed |

## Layout

`sbxctr.sh init` creates one project folder per sandbox.
`<name>` is the project folder name without the leading `_`.

```text
~/code/_<name>/              # project folder
├── .hidden                  # single line "mounts"
├── <name>/                  # clone of the project repo
├── worktrees/               # Git worktrees of <name>
├── mounts/                  # files and folders mounted into the container home
├── sandbox/                 # clone of this folder; holds sbxctr.sh
│   └── local/               # per-project files, ignored by Git
└── sandbox-local -> sandbox/local/
```

| Host path | Container path |
|---|---|
| `_<name>/<name>/` | `/workspaces/<name>` (working directory) |
| `_<name>/worktrees/` | `/workspaces/worktrees` |
| `_<name>/mounts/<entry>` | `/home/vscode/<entry>` |

The project folder, `sandbox/`, `sandbox-local`, and `.hidden` are not mounted.
The agent therefore cannot rewrite its own policy (handover 0.4).

## Run

Rootless Podman, after the one-time setup in `INSTRUCTIONS.md`:

```bash
./sbxctr.sh init                  # from any clone of this folder; creates ~/code/_<name>/
cd ~/code/_<name>/sandbox
./sbxctr.sh cf mounts             # optional: write local/compose.mounts.yaml to choose mounts
./sbxctr.sh pm up --build
./sbxctr.sh pm test               # acceptance tests
./sbxctr.sh pm down               # stop and remove everything, including the socket volume
```

`./sbxctr.sh cf show` prints the name, the paths, the allowlist file, and the mounts.
`sbxctr.sh` has no `exec` command.
Start an agent session with the project name; `exec` needs no mounts file:

```bash
DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock SBX_NAME=<name> \
  docker-compose -p <name> -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml exec agent claude
```

Docker: the `dk` group of `sbxctr.sh` is not implemented yet.
The manual path is untested:
- Export `SBX_NAME=<name>`, `SBX_SQUID_CONF=./squid.conf` (or `./local/squid.conf`), `AGENT_UID=$(id -u)`, and `AGENT_GID=$(id -g)`; unset `COMPOSE_PROJECT_NAME`, which would override the project name
- Pass `-f cfg-01-compose.yaml -f local/compose.mounts.yaml`, or `-f local/compose.automounts.yaml` after `./sbxctr.sh cf gen`
- Plain `docker compose` does not find `cfg-01-compose.yaml`: the default file names are `compose.yaml` and `docker-compose.yaml` ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/))

## Status

Untested: the handover marks CFG-01-compose as untested (S-02), and this environment had no container engine.
Run AT-01 to AT-26 (handover section 12) and AT-L1 to AT-L6 on Docker and on Podman before relying on it.
Open points that affect this build: IPv6 (OPEN-08), agent UID without an account (OPEN-15), and the `.codeberg.org` and LAN entries in `squid.conf`, which are placeholders.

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
