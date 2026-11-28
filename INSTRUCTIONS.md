# Run the agent sandbox: step by step

Run all commands as your normal user, never with `sudo`.
`sbxctr.sh` needs `docker-compose` and Bash; Podman runs through its user API socket.
Run `./sbxctr.sh -h` for all commands.

## 1. Create a project folder (`init`)

Run `sbxctr.sh init` from any clone of this folder; it does not need a project folder.

```bash
./sbxctr.sh init
```

It asks for:
- the sandbox name `<name>`: lowercase letters, digits, and `-`; starts with a letter; at most 40 characters
  - reserved, because they collide with the layout: `sandbox`, `worktrees`, `mounts`, and `sandbox-local`
- the repository to sandbox: a Git URL or a path

It prints a summary, asks `Proceed? [y/N]`, and then creates:
- `~/code/_<name>/` with `mounts/`, `worktrees/`, and `.hidden` (single line `mounts`)
- `~/code/_<name>/<name>/`: a clone of your repository
- `~/code/_<name>/sandbox/`: a clone of the sandbox repository
- `~/code/_<name>/sandbox/local/` and the symlink `sandbox-local -> sandbox/local/`

A failed clone prints the manual `git clone` command; `init` then continues and exits with code 1.
`init` stops if `~/code/_<name>` exists.

Recommended: let Git link worktrees with relative paths, so they work on the host and in the container:

```bash
git -C ~/code/_<name>/<name> config worktree.useRelativePaths true
```

This needs Git 2.48 or later on the host and in the container image; older Git cannot use the repository ([git-worktree](https://git-scm.com/docs/git-worktree)).
`init` prints your host Git version and warns below 2.48.

Run all later commands from the sandbox folder:

```bash
cd ~/code/_<name>/sandbox
```

`sbxctr.sh` derives the name and all paths from the parent folder `_<name>`; there is no `.env` file.

## 2. Podman: one-time setup (rootless)

1. Install `docker-compose` and enable Podman's API socket:
   ```bash
   systemctl --user start podman.socket
   export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
   ```
   `sbxctr.sh pm` starts the socket and sets `DOCKER_HOST` itself; you need the export only for manual `docker-compose` calls.
2. Stop Podman from copying host proxy variables into containers.
   Add to `~/.config/containers/containers.conf`:
   ```toml
   [containers]
   http_proxy = false
   ```

## 3. Home mounts

Files and folders in `~/code/_<name>/mounts/` survive container rebuilds, for example agent sessions and caches.
An entry `mounts/<path>` mounts at `/home/vscode/<path>` in the agent container.
`mounts/` starts empty; create or copy each entry you need, for example `mounts/.claude/` and `mounts/.claude.json`.

Two modes:
- Auto-mount (default): without `local/compose.mounts.yaml`, `pm up` mounts every top-level entry of `mounts/`; it writes `local/compose.automounts.yaml` (do not edit)
- Mount list: when `local/compose.mounts.yaml` exists, only its entries are mounted

Write and maintain the mount list with `cf mounts`:

| Command | Effect |
|---|---|
| `./sbxctr.sh cf mounts` | Write `local/compose.mounts.yaml` from the top-level entries of `mounts/`; fails if the file exists |
| `./sbxctr.sh cf mounts --force` | Overwrite the file |
| `./sbxctr.sh cf mounts --update` | Keep your lines and comments; remove entries whose source is gone; add new top-level entries |
| `./sbxctr.sh cf mounts --diff` | Show the change as a diff; write nothing; combine with `--update` |
| `./sbxctr.sh cf gen` | Check the mount list, or write `local/compose.automounts.yaml`; `pm up` runs it |
| `./sbxctr.sh cf show` | Print the name, paths, allowlist file, and mounts; write nothing |

`local/compose.mounts.yaml` is a compose override file.
Each mount is one line in short syntax:

```yaml
services:
  agent:
    volumes:
      - "../mounts/.claude:/home/vscode/.claude"
      - "../mounts/.cache/uv:/home/vscode/.cache/uv"
```

- Paths are relative to the sandbox folder; `../mounts` is the project's `mounts/` folder
- A deeper entry mounts only part of a folder: `.cache/uv` mounts `~/.cache/uv`, and the rest of `~/.cache` stays in the container
- `--update` does not add `.cache` when `.cache/uv` is listed
- An optional mode suffix is allowed: `ro`, `rw`, `z`, or `Z`, comma-separated, for example `:ro` or `:ro,z`
- A trailing comment is allowed, for example `- "../mounts/.cache:/home/vscode/.cache"  # build caches`
- The source must exist; otherwise the engine would create an empty folder
- Sources and the folders above them under `mounts/` must not be symlinks
- Sources and targets must not be absolute, contain `..` or `\`, repeat, or nest in each other
- `sbxctr.sh` checks only one-line entries of this form; it warns about other lines, and compose applies them unchecked
- In other lines, for example long syntax, `sbxctr.sh` still finds `../mounts/<path>` and `/home/vscode/<path>`: `--update` adds no duplicate of such a source, and a target that repeats or nests with another target is an error

Warnings:
- Mounting `.local` or `.config` hides the files of the image in that folder, for example herdr and `hc` in `~/.local/bin` and `~/.config/herdr/config.toml` (see `.devcontainer/base/devcontainer.json` in `bugrasan/devcontainer-base-ai`); mount a deeper path instead
- Entries may hold credentials or tokens; protecting them is your responsibility

## 4. Run on Podman (`pm`)

| Command | Effect |
|---|---|
| `./sbxctr.sh pm build` | Build the images |
| `./sbxctr.sh pm up` | Check mounts, then start all services; builds missing images only |
| `./sbxctr.sh pm up --build` | Build the images, then start |
| `./sbxctr.sh pm ps` | List all services; `socket-owner` exits with code 0 |
| `./sbxctr.sh pm down` | Stop and remove everything, including the socket volume (`down -v`) |
| `./sbxctr.sh pm proxy-restart` | Check the allowlist, then restart only the proxy |
| `./sbxctr.sh pm test` | Run `tests/acceptance.sh`; expect no `FAIL` lines; `SKIP`, `WARN`, and the `AT-20` note are informational |

`pm up` fails if `~/code/_<name>/<name>/` or `~/code/_<name>/worktrees/` is missing.

## 5. Open a shell or an agent session

`sbxctr.sh` has no `exec` command.
Run from the sandbox folder; `exec` needs only the project name and the service:

```bash
export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
SBX_NAME=<name> docker-compose -p <name> -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml exec agent claude
```

Open a shell in the proxy (read-only root, runs as UID 13):

```bash
SBX_NAME=<name> docker-compose -p <name> -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml exec egress-proxy bash
```

Read the proxy log with `logs egress-proxy` in place of `exec ...`.

## 6. Change the allowlist (`squid.conf`)

`sandbox/squid.conf` is shared and tracked by Git.
To customize it for one project, copy it to `local/squid.conf`:

```bash
cp squid.conf local/squid.conf
```

- `sbxctr.sh` uses `local/squid.conf` when it exists, else `squid.conf`; `./sbxctr.sh cf show` prints which one
- `local/squid.conf` is a full copy; later upstream changes to `squid.conf` need a manual merge
- The proxy mounts the file read-only, so edit it on the host; no rebuild is needed

Steps:
1. Edit `local/squid.conf`.
2. Check and restart the proxy:
   ```bash
   ./sbxctr.sh pm proxy-restart
   ```
   It parses the file in a temporary container first and restarts nothing on a broken file.
   Squid is not PID 1 here, so `kill -HUP 1` does not reload it.
   Egress stops for a moment; the agent container keeps running.
3. Check the new rule, for example with `./sbxctr.sh pm test`.

## 7. Docker

The `dk` group of `sbxctr.sh` is not implemented yet.
The manual path is untested.

1. Export the variables that `sbxctr.sh` would set:
   ```bash
   unset COMPOSE_PROJECT_NAME   # it would override the project name
   export SBX_NAME=<name> SBX_SQUID_CONF=./squid.conf AGENT_UID=$(id -u) AGENT_GID=$(id -g)
   ```
   Use `SBX_SQUID_CONF=./local/squid.conf` if you have a local copy.
2. Generate the mount file if you have no `local/compose.mounts.yaml`:
   ```bash
   ./sbxctr.sh cf gen
   ```
3. Build and start; pass the files with `-f`, since `docker compose` looks only for `compose.yaml` or `docker-compose.yaml` by default ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/)):
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml up -d --build
   ```
   Use `-f local/compose.automounts.yaml` instead in auto-mount mode.

`AGENT_UID` and `AGENT_GID` are build arguments as well: the agent image remaps its `vscode` user to your IDs, so files in the repo belong to you.
Files outside `/home/vscode` in the image keep UID 1000 (see `docs/tech-debt.md`, TD-01).

## Backup

Re-cloning `sandbox/` deletes `sandbox/local/`.
Copy `local/compose.mounts.yaml` and `local/squid.conf` before you remove or re-clone `sandbox/`.

## Troubleshooting

- `run the copy in _<name>/sandbox/`: you ran a copy of `sbxctr.sh` outside the sandbox folder, for example in `_<name>/<name>/`; run `~/code/_<name>/sandbox/sbxctr.sh` instead
- `the parent folder '...' must be named _<name>`: run `sbxctr.sh` from `~/code/_<name>/sandbox`, or create the layout with `sbxctr.sh init`
- `'<name>' is reserved`: rename the project folder; `sandbox`, `worktrees`, `mounts`, and `sandbox-local` collide with the layout
- `local/` missing: run `mkdir local` in the sandbox folder and `ln -s sandbox/local/ sandbox-local` in the project folder
- Source missing in mounts: create the entry under `mounts/`, or remove its line from `local/compose.mounts.yaml` (`./sbxctr.sh cf mounts --update` does it)
- A site is blocked (403): add its hostname to `local/squid.conf` as described in "Change the allowlist"
- Files in the repo have the wrong owner: on Podman start through `./sbxctr.sh pm`, which adds `cfg-01-compose-podman.yaml`; on Docker rebuild with `AGENT_UID` and `AGENT_GID` set
