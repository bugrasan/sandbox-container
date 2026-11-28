# Architecture decisions – agent sandbox

Decisions behind `sbxctr.sh` and the project layout.
Layout rules (L-, G-, C-, and M- IDs) refer to the project directory layout spec.
Later decisions do not delete older ones; they mark the superseded parts.

## AD-01 – name and paths derived from the project folder

Context:
- Phase 1 read the project name `P` and the workspace path `WS` from a `.env` file
- The new layout fixes the paths: `~/code/_<name>/` holds `<name>/`, `worktrees/`, `mounts/`, and `sandbox/`

Decision:
- `sbxctr.sh` takes `<name>` from the parent folder of its own folder, which must be named `_<name>`
- It exports `SBX_NAME`; compose mounts `../${SBX_NAME}` and `../worktrees` relative to the sandbox folder
  - superseded by AD-11: the variable is `SBXCTR_NAME`
- `.env`, `P`, and `WS` are removed

Consequences:
- No configuration file can drift from the folder layout
- The sandbox works only inside the layout; `sbxctr.sh init` creates it
- `pm` and `cf` never read the config file of AD-08; only `init` and the completion commands do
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
  - superseded by AD-07: auto-mount, `cf gen`, and `compose.automounts.yaml` are removed; the file is required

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
  - amended by AD-06: `local/` is committed with only `.gitkeep`; `.gitignore` holds `/local/*` and `!/local/.gitkeep`
- A project allowlist is a full copy of `squid.conf` at `local/squid.conf`; `sbxctr.sh` uses it when present
  - superseded by AD-06: `local/squid.conf` is always used, seeded from `templates/squid.conf`; there is no root `squid.conf`
- `init` creates the relative symlink `sandbox-local -> sandbox/local/` in the project folder

Consequences:
- `git pull` in `sandbox/` never touches project files
- Upstream changes to `squid.conf` need a manual merge into each local copy
  - still true; AD-06 adds a version line, so `sbxctr.sh` reports outdated copies
- Re-cloning `sandbox/` deletes `local/`; users must back it up

## AD-04 – `COMPOSE_FILE` exported instead of `-f` options

Context:
- `pm` commands and `pm test` (`tests/acceptance.sh`) must use the same list of compose files
- The list depends on the engine and, before AD-07, on which mounts file exists

Decision:
- `sbxctr.sh` exports `COMPOSE_FILE` with absolute paths joined by `:`
- Order: `cfg-01-compose.yaml`, `cfg-01-compose-podman.yaml` (Podman), then the active mounts file
  - amended by AD-07: the mounts file is always `local/compose.mounts.yaml`
- Compose runs without `-f`; `tests/acceptance.sh` requires `COMPOSE_FILE` and `SBX_NAME`
  - superseded by AD-11: `SBXCTR_NAME`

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

## AD-06 – templates seeded into a committed but ignored `local/` with fixed paths

Context:
- AD-03 used `local/squid.conf` when present, else the root `squid.conf`; users could not tell which file was active without `cf show`
- `local/` was created by `init`; a re-cloned sandbox had none
- Upstream changes to baselines went unnoticed in local copies

Decision:
- `templates/` holds the committed baselines `squid.conf` and `compose.mounts.yaml`, with commented examples; there is no root `squid.conf`
- `local/` is committed with only `.gitkeep`; `.gitignore` holds `/local/*` and `!/local/.gitkeep`
  - Git cannot re-include a file whose parent directory is excluded, so `/local/` would hide `.gitkeep` ([gitignore.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/gitignore.adoc))
- Compose and `pm` always use `local/squid.conf` and `local/compose.mounts.yaml`; `SBX_SQUID_CONF` is removed
- `init` and `cf local` copy missing templates into `local/` and never overwrite; `cf local --force` keeps a timestamped backup `local/<file>.bak-<UTC time>` and never overwrites one
- Line 1 of each template is `# sbxctr-template: <n>`; a local file with a lower or missing version is reported as outdated
- `sbxctr.sh` never creates `local/`; a missing `local/` is restored with `git checkout -- local`
- Supersedes the copy logic of AD-03; its reasons for ignored per-project files stay valid

Consequences:
- One fixed path per file; the proxy mounts `local/squid.conf` read-only
- `pm` fails until both local files exist; `cf local` seeds them
- Template changes still need a manual merge, but `cf check`, `pm up`, and `cf local --diff` point to them
- Re-cloning `sandbox/` still deletes the local files

## AD-07 – no auto-mount

Context:
- AD-02 mounted every top-level entry of `mounts/` when `local/compose.mounts.yaml` was missing, through the generated `compose.automounts.yaml`
- Two modes made the active mounts depend on whether a file existed; a new entry in `mounts/`, for example a credential folder, was mounted without review

Decision:
- Mounts come only from `local/compose.mounts.yaml`; `cf gen`, `compose.automounts.yaml`, and auto-mount are removed
- `templates/compose.mounts.yaml` lists common entries as comments
- `cf mounts` uncomments a matching commented entry or appends one per top-level entry of `mounts/`
- `cf mounts --update` comments out entries whose source is gone and enables or adds new ones
- `cf check` replaces `cf gen` as the check that `pm up` runs
- Amends AD-02: the file format stays; the fallback is gone

Consequences:
- Every mount is listed in one reviewed file
- A new entry in `mounts/` needs `cf mounts --update` or an edit before it is mounted
- v3 projects in auto-mount mode must run `cf mounts` once

## AD-08 – config file parsed, never sourced

Context:
- `init` needs the code folder and the sandbox URL; the completion needs extra command names
- Sourcing a shell file runs any code in it and leaks variables into the script

Decision:
- `init` and the completion commands read `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/sbxctr.conf`; an empty `XDG_CONFIG_HOME` counts as unset
- The file holds `KEY=value` lines; `sbxctr.sh` parses it line by line and never sources it
  - comments and blank lines are skipped; spaces are trimmed; one pair of matching quotes is removed; a leading `~/` becomes `$HOME/`
  - `$`, backticks, and other shell syntax stay literal
  - an unknown key or a malformed line prints a warning with file and line number and is skipped
- Keys: `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, and `SBXCTR_COMPLETE_NAMES`, the same names as the environment variables
- Precedence: command-line option, environment variable (set and not empty), config file, default
- `pm` and `cf` never read the file (AD-01)

Consequences:
- The file cannot run code
- The same key works in the file and in the environment
- No variable expansion in values except `~`

## AD-09 – non-interactive `init` by default

Context:
- v3 `init` always prompted and asked for confirmation, so scripts and tests could not run it

Decision:
- `init` takes `--name <name>` or `--dir <path>`, `--repo <url>`, `--sandbox-url <url>`, and `--no-relative-worktrees`
- Without `--interactive` it never prompts; a missing name, folder, or repo is a usage error (exit code 2)
- `--interactive` prompts for missing values and asks for confirmation
- `init` prints the summary in both modes and stops if the project folder exists
- A failed step prints a red error with the manual command; `init` continues and exits with code 1

Consequences:
- `init` runs in scripts and tests with closed stdin
- `--dir` allows project folders outside the code folder

## AD-10 – `init` sets relative worktrees

Context:
- With absolute worktree links, host paths do not exist in the container: Git fails in a worktree there
- Git in the container also sees the host worktrees as deleted, so `git worktree prune` or automatic cleanup removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))
- v3 only recommended `worktree.useRelativePaths`

Decision:
- `init` runs `git -C <dir>/<name> config worktree.useRelativePaths true` after the clone; `--no-relative-worktrees` skips it
- `init` prints the Git version of the machine it runs on and warns below 2.48
- `pm up` runs `git --version` in the agent and warns below 2.48; the warning never changes the exit code

Consequences:
- Worktrees work on the host and in the container (G-01, G-03 in the layout spec)
- The repository needs Git 2.48 or later on both sides ([git-worktree](https://git-scm.com/docs/git-worktree))
- Clones made outside `init` still need the setting by hand

## AD-11 – `SBXCTR_` prefix for environment variables

Context:
- v3 used `SBX_NAME` and `SBX_SQUID_CONF`; the prefix `SBX_` is generic and does not name the script
- The config file of AD-08 uses the same names as the environment

Decision:
- All variables use the prefix `SBXCTR_`: `SBXCTR_NAME`, `SBXCTR_MOUNT_TARGETS`, `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, and `SBXCTR_COMPLETE_NAMES`
- `SBX_SQUID_CONF` is removed (AD-06)
- `AGENT_UID`, `AGENT_GID`, and `COMPOSE_FILE` keep their names

Consequences:
- Manual compose calls and `tests/acceptance.sh` use `SBXCTR_NAME`
- Scripts and aliases that set `SBX_NAME` must be updated

## AD-12 – completion generated by the script

Context:
- A separate completion file would drift from the commands of the script
- `pm.sh` in `bugrasan/scripts-misc` already prints its own bash and zsh completion ([pm.sh](https://github.com/bugrasan/scripts-misc/blob/main/pm/pm.sh))

Decision:
- `sbxctr.sh sh` and `sbxctr.sh zsh` print completion code; `sh-file` and `zsh-file` write it to the user completion folders
- The structure, messages, and sourcing guard follow `pm.sh`
- Names: `sbxctr.sh`, `sbxctr`, and the valid names in `SBXCTR_COMPLETE_NAMES`
- The generated code runs no commands; it completes fixed words, and folders after `init --dir`
- The script refuses to be sourced and points to `eval "$(sbxctr.sh sh)"`

Consequences:
- Completion changes with the script; rerun `sh-file --force` or `zsh-file --force` after an update
- Bash and zsh must return the same words; `tests/sbxctr.bats` checks both
