# Architecture decisions – agent sandbox

Decisions behind `sbxctr.sh` and the project layout.
Layout rules (L-, G-, C-, and M- IDs) refer to the project directory layout spec.

## AD-01 – name and paths derived from the project folder

Context:
- Phase 1 read the project name `P` and the workspace path `WS` from a `.env` file
- The new layout fixes the paths: `~/code/_<name>/` holds `<name>/`, `worktrees/`, `mounts/`, and `sandbox/`

Decision:
- `sbxctr.sh` takes `<name>` from the parent folder of its own folder, which must be named `_<name>`
- It exports `SBX_NAME`; compose mounts `../${SBX_NAME}` and `../worktrees` relative to the sandbox folder
- `.env`, `P`, and `WS` are removed

Consequences:
- No configuration file can drift from the folder layout
- The sandbox works only inside the layout; `sbxctr.sh init` creates it
- Renaming a project means renaming its folder and recreating the containers

## AD-02 – `local/compose.mounts.yaml` as a compose override with one-line entries

Context:
- Home mounts need an explicit list with a chosen depth, for example `.cache/uv` (M-04, M-05)
- Open item O-01 of the layout spec asked for the file format

Decision:
- The mount list is a compose override file that adds `services.agent.volumes`
- Each mount is one short-syntax line: `- "../mounts/<S>:/home/vscode/<T>"`, with an optional mode (`ro`, `rw`, `z`, `Z`, comma-separated) and trailing comment
- `sbxctr.sh` checks these lines with a regular expression and warns about other lines
- Without the file, `cf gen` writes `local/compose.automounts.yaml` from the top-level entries of `mounts/`

Consequences:
- Compose reads the file directly; no conversion step and no extra format
- Users can add any compose setting, but only one-line entries are checked (TD-02 in `tech-debt.md`)
- O-01 is closed

## AD-03 – per-project files in the ignored `sandbox/local/`

Context:
- `sandbox/` is a clone of the shared sandbox repository; per-project edits there would conflict with `git pull`
- Squid has an `include` directive, but a split allowlist is harder to review as one file

Decision:
- Per-project files live in `sandbox/local/`, which `/local/` in `.gitignore` excludes
- A project allowlist is a full copy of `squid.conf` at `local/squid.conf`; `sbxctr.sh` uses it when present
- `init` creates the relative symlink `sandbox-local -> sandbox/local/` in the project folder

Consequences:
- `git pull` in `sandbox/` never touches project files
- Upstream changes to `squid.conf` need a manual merge into each local copy
- Re-cloning `sandbox/` deletes `local/`; users must back it up

## AD-04 – `COMPOSE_FILE` exported instead of `-f` options

Context:
- `pm` commands and `pm test` (`tests/acceptance.sh`) must use the same list of compose files
- The list depends on the engine and on which mounts file exists

Decision:
- `sbxctr.sh` exports `COMPOSE_FILE` with absolute paths joined by `:`
- Order: `cfg-01-compose.yaml`, `cfg-01-compose-podman.yaml` (Podman), then the active mounts file
- Compose runs without `-f`; `tests/acceptance.sh` requires `COMPOSE_FILE` and `SBX_NAME`

Consequences:
- One place builds the file list; the tests cannot drift from `pm up`
- Relative paths resolve from the folder of the first file, the sandbox folder
- Manual compose calls outside `sbxctr.sh` must pass `-f` or set the variables themselves

## AD-05 – Docker UID mapping via build arguments that remap `vscode`

Context:
- On Docker the agent runs as `AGENT_UID:AGENT_GID`; a UID without an account breaks tools that expect a home and a user name (OPEN-15)
- Rootless Podman maps UID 1000 to the host user through `cfg-01-compose-podman.yaml` instead

Decision:
- `Dockerfile.agent` takes `AGENT_UID` and `AGENT_GID` as build arguments (default 1000)
- When they differ from 1000, it changes the IDs of `vscode` with `groupmod -o` and `usermod -o` and runs `chown -R` on `/home/vscode`
- `pm` always builds with 1000, so the Podman image stays unchanged

Consequences:
- Files the agent writes in the repo belong to the Docker host user
- The image is built per user ID; images built for other IDs are not interchangeable
- Files outside `/home/vscode` keep UID 1000 (TD-01 in `tech-debt.md`)
- Untested: no container engine was available
