# Architecture decisions – agent sandbox

Decisions behind `sbxctr` (`sbxctr.sh` before version 10.0.0, AD-88) and the project layout.
Layout rules (L-, G-, C-, and M- IDs) refer to the project directory layout spec.
Later decisions do not delete older ones; they mark the superseded parts.

## AD-01 – name and paths derived from the project folder

Context:
- Phase 1 read the project name `P` and the workspace path `WS` from a `.env` file
- The new layout fixes the paths: `~/code/_<name>/` holds `<name>/`, `worktrees/`, `mounts/`, and `sandbox/`

Decision:
- `sbxctr.sh` takes `<name>` from the parent folder of its own folder, which must be named `_<name>`
  - amended by AD-14: a copy outside `_<name>/sandbox/` finds the project folder from the current folder
  - superseded by AD-19: the project root is the folder with the `.sbxctr` marker; the name is its folder name without one leading `_`
- It exports `SBX_NAME`; compose mounts `../${SBX_NAME}` and `../worktrees` relative to the sandbox folder
  - superseded by AD-11: the variable is `SBXCTR_NAME`
- `.env`, `P`, and `WS` are removed

Consequences:
- No configuration file can drift from the folder layout
- The sandbox works only inside the layout; `sbxctr.sh init` creates it
- `pm` and `cf` never read the config file of AD-08; only `init` and the completion commands do
  - superseded by AD-15: `pm`, `cf`, and the other commands read the config file as well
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
  - superseded by AD-28: `cf local` is `config policy`, and `cf check` is `config validate`
- Line 1 of each template is `# sbxctr-template: <n>`; a local file with a lower or missing version is reported as outdated
- `sbxctr.sh` never creates `local/`; a missing `local/` is restored with `git checkout -- local`
- Supersedes the copy logic of AD-03; its reasons for ignored per-project files stay valid

Consequences:
- One fixed path per file; the proxy mounts `local/squid.conf` read-only
- `pm` fails until both local files exist; `cf local` seeds them
- Template changes still need a manual merge, but `cf check`, `pm up`, and `cf local --diff` point to them
  - AD-18 raises the version of `templates/squid.conf` to 2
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
  - superseded by AD-28: the group verb is `config mounts`, and `--update` is its default
- `cf check` replaces `cf gen` as the check that `pm up` runs
  - superseded by AD-28: `config validate` is the check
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
  - superseded by AD-20 and AD-28: the user file is `config.toml`
- The file holds `KEY=value` lines; `sbxctr.sh` parses it line by line and never sources it
  - superseded by AD-20: the file is TOML with sections; it is still parsed and never sourced
  - comments and blank lines are skipped; spaces are trimmed; one pair of matching quotes is removed; a leading `~/` becomes `$HOME/`
  - `$`, backticks, and other shell syntax stay literal
  - an unknown key or a malformed line prints a warning with file and line number and is skipped
- Keys: `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, and `SBXCTR_COMPLETE_NAMES`, the same names as the environment variables
  - superseded by AD-20: file keys have no `SBXCTR_` prefix (`code_dir`, ...); the environment names stay
  - amended by AD-15: `SBXCTR_RUNTIME` and `SBXCTR_INSTALL_DIR` are added; one key table in the script defines them
- Precedence: command-line option, environment variable (set and not empty), config file, default
- `pm` and `cf` never read the file (AD-01)
  - superseded by AD-15: `pm` and `cf` read the file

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
  - amended by AD-16: the name is optional; without `--name` and `--dir`, it comes from the repo URL
- `--interactive` prompts for missing values and asks for confirmation
  - amended by AD-16: it asks for the repo first and offers the derived name as an editable default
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
  - superseded by AD-20: the config file uses keys without prefix; `SBXCTR_<KEY>` names remain for the environment only

Decision:
- All variables use the prefix `SBXCTR_`: `SBXCTR_NAME`, `SBXCTR_MOUNT_TARGETS`, `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, and `SBXCTR_COMPLETE_NAMES`
  - superseded by AD-21: `SBXCTR_NAME` and `SBXCTR_MOUNT_TARGETS` are `SBXI_NAME` and `SBXI_MOUNT_TARGETS`; `SBXCTR_` is reserved for config keys
- `SBX_SQUID_CONF` is removed (AD-06)
- `AGENT_UID`, `AGENT_GID`, and `COMPOSE_FILE` keep their names
  - amended by AD-15: the new keys `SBXCTR_RUNTIME` and `SBXCTR_INSTALL_DIR` use the same prefix

Consequences:
- Manual compose calls and `tests/acceptance.sh` use `SBXCTR_NAME`
- Scripts and aliases that set `SBX_NAME` must be updated

## AD-12 – completion generated by the script

Context:
- A separate completion file would drift from the commands of the script
- `pm.sh` in `bugrasan/scripts-misc` already prints its own bash and zsh completion ([pm.sh](https://github.com/bugrasan/scripts-misc/blob/main/pm/pm.sh))

Decision:
- `sbxctr.sh sh` and `sbxctr.sh zsh` print completion code; `sh-file` and `zsh-file` write it to the user completion folders
  - superseded by AD-28: `completion bash|zsh [--write [--force]]` replaces the four commands
- The structure, messages, and sourcing guard follow `pm.sh`
- Names: `sbxctr.sh`, `sbxctr`, and the valid names in `SBXCTR_COMPLETE_NAMES`
  - amended by AD-13 to AD-16: it also completes the aliases, the top-level commands, `install`, `uc`, and `init --code-dir`; `sbxctr` is the name of the installed copy (AD-14)
  - superseded by AD-30: the extra names are the comma-separated `aliases` (key `aliases`, option `--aliases`), not `SBXCTR_COMPLETE_NAMES`
- The generated code runs no commands; it completes fixed words, and folders after `init --dir`
- The script refuses to be sourced and points to `eval "$(sbxctr.sh sh)"`

Consequences:
- Completion changes with the script; rerun `sh-file --force` or `zsh-file --force` after an update
- Bash and zsh must return the same words; `tests/sbxctr.bats` checks both

## AD-13 – runtime dispatch and group aliases

Context:
- `pm` runs compose on rootless Podman; a `dk` group for Docker is planned, so users would type the group name every time
- Short names save typing, and completion must offer the same words in bash and zsh

Decision:
- Group aliases: `pm` = `podman`, `dk` = `docker`, `cf` = `config`, `uc` = `user-config`
  - superseded by AD-28: `uc` and `user-config` are removed
- The commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, and `test` also work at the top level; they run the same command in the group of the default runtime
- The default runtime is the config key `SBXCTR_RUNTIME` (`podman` or `docker`), default `podman`; any other value is an error
- `dk` and `SBXCTR_RUNTIME=docker` stop with `dk (Docker) is not implemented yet`; the `dk` group follows after `pm` is stable
- `pm stop` and `pm start` run `compose stop` and `compose start`: they keep the containers and the socket volume; `pm down` still removes everything (`down -v`)
- No `pm` command has the name of a group, an alias, or another top-level word, so a top-level word never means two things

Consequences:
- `sbxctr up` works the same after `dk` exists; only `SBXCTR_RUNTIME` changes
- A future `pm` command must not reuse a group name or alias; the completion words and the top-level list must change together
- `pm start` does not recreate containers, so a change of a compose file or local file needs `pm up`
- Users who need a pause without data loss use `pm stop`; the cost of `pm down` is a new socket volume and new containers

## AD-14 – project detection from the current folder, and `install`

Context:
- AD-01 ties the script to its place in `_<name>/sandbox/`; users must `cd` there or type its full path
- A copy on `PATH`, for example in `~/.local/bin`, is handy but has no project folder next to it

Decision:
- A script in a folder named `sandbox` uses the parent folder as the project folder, as before
  - superseded by AD-19: the script's own folder no longer decides
- A script anywhere else walks up from the current folder to the first folder named `_<name>` that holds `sandbox/sbxctr.sh`, and works on that project
  - superseded by AD-19: the walk looks for a `.sbxctr` file in every case
- Without such a folder it stops with `no project folder _<name> with sandbox/sbxctr.sh found above <folder>`
  - superseded by AD-19: without a `.sbxctr` it stops with an error that names `mark`
- It reads the `VERSION` line of the project copy and warns when its own version is lower; it never runs the project copy
- `install [--install-dir <dir>] [--force]` copies the script to `<dir>/sbxctr` with mode 755; `<dir>` comes from the option, `SBXCTR_INSTALL_DIR`, or `~/.local/bin`
  - superseded by AD-30: `install` copies the script to `<dir>/sbxctr.sh`, links `sbxctr` and the aliases to it, and installs completion
- `install` refuses to replace an existing target without `--force`, and warns when `<dir>` is not on `PATH`

Consequences:
- Compose files, templates, and tests always come from the project's `sandbox/`; the command logic comes from the installed copy, so the copies can differ
  - the version warning reports this; `install --force` from the project copy updates the installed one
- The installed copy cannot detect a project outside the current folder; run it inside the project
- Nested project folders resolve to the nearest `_<name>` above the current folder
  - superseded by AD-19: the nearest `.sbxctr` wins
- The installed copy is a plain copy, not a link: it does not follow `git pull` in `sandbox/`
  - amended by AD-30: `sbxctr` is a symlink to the copy `sbxctr.sh`; the copy is still a plain copy

## AD-15 – one config key table, read by all commands, and `uc`

Context:
- Settings were few, so the script had no single list of keys, defaults, and explanations
- `pm` and `cf` did not read the config file (AD-01, AD-08), but the default runtime (AD-13) and the install folder (AD-14) are settings that `pm` and the top-level commands need

Decision:
- The script holds one table of keys, each with a default and a one-line explanation; the parser, `uc gen`, and `uc keys` use it
- Keys: `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, `SBXCTR_COMPLETE_NAMES`, `SBXCTR_RUNTIME`, and `SBXCTR_INSTALL_DIR`
  - superseded by AD-20: keys are `code_dir`, `sandbox_url`, `complete_names`, `runtime`, and `install_dir`, each with its allowed sections
  - superseded by AD-29 and AD-30: `complete_names` is `aliases`, and each key also has a file scope
- `pm`, `cf`, `init`, `install`, the top-level commands, and the completion commands read the file; the file is still parsed, never sourced (AD-08), and the precedence is unchanged
- `uc gen [--force]` writes the config file with every key commented out, its default, and an explanation; it fails if the file exists, and `--force` keeps a backup `<file>.bak-<UTC time>`
- `uc keys` prints the keys
  - superseded by AD-28: `config gen --user` and `config keys` replace `uc`
  - superseded by AD-20: `uc gen` writes every section; `uc keys` prints `<section>.<key>` lines
Consequences:
- The names, defaults, and explanations of the keys cannot drift between `uc gen` and the parser
- Amends AD-01 and AD-08: the path of the sandbox still comes from the folder layout, but settings may come from the file
- A config file cannot change the name or the paths of a project; the folder layout decides them
- An existing file is never replaced without `--force`, so users copy values from the backup after `uc gen --force`

## AD-16 – `init` derives the name and takes `--code-dir`

Context:
- AD-09 required `--name` or `--dir`; the name usually repeats the last part of the repo URL
- `SBXCTR_CODE_DIR` fixed the code folder for every run; one project in another folder needed `--dir` and a full `_<name>` path

Decision:
- `--name` is optional; without `--name` and `--dir`, the name comes from the repo URL or path:
  - remove trailing `/` and `.git`, keep the part after the last `/` or `:`, lowercase it, replace invalid characters with `-`, merge repeated `-`, remove leading non-letters and trailing `-`, and cut it to 40 characters
  - if no valid or non-reserved name remains, `init` is a usage error and asks for `--name`
- `--interactive` asks for the repo first and offers the derived name as an editable default
- `--code-dir <path>` sets the code folder for one run; it beats `SBXCTR_CODE_DIR`, and it excludes `--dir`

Consequences:
- `init --repo <url>` is enough for most projects
- The derived name may differ from the name a user expects, for example `My_Repo` becomes `my-repo`; the summary shows the folder before anything is created
- Two repos with the same last part get the same name; the second `init` stops because the folder exists
- Names of the form `<digits>` or other names without letters cannot be derived

## AD-17 – containers named `<name>.<service>`, and a minimal `socket-owner` image

Context:
- Compose generates default container names from the project, the service, and a number, so a name is hard to type and hard to predict
- `socket-owner` built the agent image only to run `chown`, so the first `pm up` built that image for a helper

Decision:
- Each service sets `container_name`: `<name>.agent`, `<name>.egress-proxy`, and `<name>.socket-owner`
  - service name superseded by AD-40
  - superseded by AD-21: the proxy container is `<name>.proxy`
- The network and the volume keep the compose names (`<name>_default`, `<name>_egress`)
- `socket-owner` uses `docker.io/library/debian:trixie-slim`; the `agent` service builds `Dockerfile.agent` (`AGENT_UID` and `AGENT_GID` build arguments)
  - service name superseded by AD-40
- The hardening of `socket-owner` stays: only `CHOWN`, no network
  - service name superseded by AD-40

Consequences:
- Tools find a container by a stable name, for example `podman exec -it <name>.agent claude` (untested)
- `container_name` prevents scaling a service beyond one container ([Compose services](https://docs.docker.com/reference/compose-file/services/#container_name)); TD-04 in `tech-debt.md`
- v4 projects get new names: `pm down`, then `pm up --build`
- The first `pm up` pulls the `debian` image from a registry; `socket-owner` no longer depends on the agent build
- `socket-owner` no longer shares the agent image, so an agent image change cannot break it

## AD-18 – `templates/squid.conf` version 2 with open-up examples

Context:
- The template explained only the project and LAN examples; opening the proxy further had no guide
- Squid stops on a name without an active `acl` line, so examples must be commented out in full

Decision:
- Template version 2: a one-line comment above every directive
- Two commented-out examples: "Open up the proxy (a)" allows all hosts except a deny list; "(b)" disables filtering
  - both keep `http_access deny private`; both need two lines commented out (`http_access deny !allowlist` and `http_access allow allowlist`)
  - an optional note names the two lines to comment out for other ports and plain HTTP
- The template, and the template with each example enabled, parse with `squid -k parse` (checked locally with Squid 6.13)
- Existing local copies count as outdated (version 1); `cf local --diff` shows the change

Consequences:
- Opening up the proxy is a reviewed edit of one file plus `pm proxy-restart`
- An open proxy lets the agent send data to any public host; this removes the allowlist control of the handover
- Users merge the new comments by hand (TD-03)

## AD-19 – `.sbxctr` root marker and project config

Context:
- AD-01 and AD-14 guessed the project root from the folder name `_<name>`, the place of the script, and `sandbox/sbxctr.sh`
- The guess needs the `_` prefix, breaks when the script copy lives elsewhere, and cannot hold per-project settings

Decision:
- The project root is the first folder at or above the current folder (`pwd -P`) that holds a regular file `.sbxctr`
  - superseded by AD-20: the file name is `sbxctr.conf`; a leftover `.sbxctr` is ignored
  - the walk always starts at the current folder, never at the script's own folder, so any script copy can work on any project
  - the old guess is removed; there is no fallback
- The name is the root folder name without one leading `_`; it must match `^[a-z][a-z0-9-]{0,39}$` and not be reserved
- `<root>/sandbox` must exist and hold `sbxctr.sh` and `local/`; the version warning of AD-14 stays
- Without a marker the command stops with `no project root found: no .sbxctr in <folder> or above; run 'mark' ...`
- `.sbxctr` is also the project config file
  - superseded by AD-20: the marker and project config file is `sbxctr.conf`; a key filter per section replaces the single-key filter
  - the same parser as the user config file reads it (parsed, never sourced); a key filter allows only `SBXCTR_RUNTIME` for now
  - other known keys print `'<key>' is a user setting; put it in <user config file>` and are skipped
  - precedence: command-line option, environment variable, `.sbxctr`, user config file, default
- `init` writes `.sbxctr`; `init --dir` accepts a last component with or without `_`; `--name` still creates `<code dir>/_<name>`
- `mark [<dir>] [--force]` writes the marker into an existing project folder; it never overwrites a marker and asks for confirmation on a terminal
  - superseded by AD-28: `init --here` replaces `mark`
- `init` and `mark` generate the file from one template function; the key explanations come from the config key table of AD-15

Consequences:
- Projects made before this change need one `sbxctr mark` in the project folder (upgrade step in `INSTRUCTIONS.md`)
- Project folders need no `_` prefix; the marker, not the name, makes a folder a project
- The nearest `.sbxctr` wins: a stray one between the current folder and the real root hides the root and stops with a `sandbox missing` error; one above the real root is ignored
- Tests run the script from inside the project folder instead of relying on its location

## AD-20 – TOML config files with sections

Context:
- `KEY=value` files had one flat key space; the single-key filter of AD-19 separated user and project settings, and per-container settings had no place
- Planned keys (for example for a token broker) apply to one container and need a structure
- Users know TOML; a small subset is parseable in bash without sourcing

Decision:
- The user file `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/sbxctr.conf` and the project file `<root>/sbxctr.conf` are TOML; the same bash code parses both and never sources them
- The project file replaces `.sbxctr` as root marker and project config; there is no migration and no support for `.sbxctr` or `KEY=value` (hard break)
- Sections: `[general]`, `[project]`, `[container]`, `[container.agent]`, `[container.proxy]`, and `[container.broker]`; both files may hold every section
  - superseded by AD-29: both files may hold every section, but the file scope of a key decides which file may hold the key
- Keys are lowercase without the `SBXCTR_` prefix; each key lists its allowed sections in the one key table of AD-15
  - superseded by AD-29: each key also lists its files; `complete_names` is `aliases` (AD-30)
  - a key in a section that does not allow it, an unknown key, an unknown section, and a key before the first header print a warning and are skipped
- The parser accepts a TOML subset: comments, headers, bare keys, basic and literal strings, integers, and booleans
  - arrays, inline tables, multiline strings, dotted or quoted keys, and unquoted strings are rejected with a warning
  - values stay strings; a code comment marks where arrays go when a key needs them
- Precedence: command-line option, environment variable `SBXCTR_<KEY>`, project file, user file, default; within a file the order is `[container.<c>]`, `[container]`, `[project]`, `[general]`; empty values count as unset
- The env name is `SBXCTR_` plus the key in uppercase; the section is dropped, so key names are unique across all sections
- Limit: an environment variable overrides its key for every section and every container; it cannot target one container
  - this may change in a future version
- `uc gen`, `init`, and `mark` write every section and every key commented out; `uc keys` prints `<section>.<key>`
  - superseded by AD-29: the project body holds only the keys whose file scope includes the project file
- The version is `5-toml`; `install` refuses a tagged version, and the project-copy version check compares only plain `<n>` versions
  - amended by AD-41: `install` and `completion --write` accept a tagged version with `--force`
- AD-28 supersedes the file names (`config.toml`, `sbxctr.toml`), the `[project]` section, and the version `5-toml` (now `5-toml_conf`)

Consequences:
- Per-container settings fit the file without new key names
- Existing user and project files stop working; users write a new one with `uc gen` and `mark`
- A key that needs a different value per container cannot be set through the environment; use a file
- Because the env name drops the section, a new key must have a name that no other section uses

## AD-21 – `SBXI_` prefix for internal variables, and the `proxy` service

Context:
- With AD-20, every config key has an env name `SBXCTR_<KEY>`; the internal compose variables `SBXCTR_NAME` and `SBXCTR_MOUNT_TARGETS` could collide with a key
- The service name `egress-proxy` is long and does not match the section `[container.proxy]`

Decision:
- Internal variables use the prefix `SBXI_`: `SBXI_NAME` and `SBXI_MOUNT_TARGETS`; `SBXCTR_` is reserved for config keys
- The compose service `egress-proxy` is `proxy`; its container is `<name>.proxy`
- `pm proxy-restart` keeps its name and restarts the service `proxy`; the volume `egress` and the socket path `/run/egress/` keep their names

Consequences:
- Compose files, `tests/acceptance.sh`, manual compose calls, and messages use the new names
- Scripts that set `SBXCTR_NAME` or call `egress-proxy` must change; earlier changelog entries keep the old names
- Supersedes the names in AD-11 and AD-17

## AD-26 – manual PR test matrix on GitHub-hosted runners

Context:
- The owner cannot test every platform and runtime by hand: Linux amd64 and arm64, Podman and Docker, and macOS
- Details are in `docs/spec-gh-test.md`

Decision:
- G2: the workflow `gh-test.yml` starts only on request
  - a `/gh-test <cells>` comment by an owner, member, or collaborator on a PR
  - the actor must also have admin, maintain, or write permission, because an association such as `MEMBER` or `COLLABORATOR` does not imply write access
  - or `workflow_dispatch` with the inputs `pr` and `cells`
  - there is no label trigger and no `pull_request` trigger
- G3: a cell is a platform plus a runtime; the default selection is the four Linux cells, and `all` adds macOS
- G4: every run installs the latest tool versions on a GitHub-hosted runner and records them in the report
- G7: scripts come from the default branch; only the tests run code from the PR head
  - jobs have minimal permissions, actions are pinned to commit SHAs, and user text passes through `env:`
  - the result is one sticky PR comment and a commit status `gh-test`
  - `setup` and `report` need `pull-requests: write`, because run 46464075635 failed with HTTP 403 "Resource not accessible by integration" on `POST issues/<pr>/comments` with `issues: write`
  - the running comment in `setup` is best effort (`continue-on-error: true`), so a reporting failure never blocks the tests; the `report` step fails on error

Consequences:
- Fork PRs are not supported; the workflow refuses them
- The workflow file must be on the default branch, or neither trigger works
- macOS runs only bats, because arm64 macOS runners have no nested virtualization, so no container engine runs there
  - the install puts Homebrew bash and the GNU `gnubin` folders (`coreutils`, `findutils`, `gnu-sed`) first on `PATH`, because the macOS prerequisite is that all required tools are on `PATH`
- `dk` reports `not implemented`, so Docker cells end as `not implemented` when bats passes
- Latest tool versions mean a run can break when an upstream release changes; the report lists the versions to help find the cause

## AD-27 – util-linux `getopt` for long options

Superseded by AD-88: the Rust binary parses options with `clap`.

Context:
- The command line moves to long options (`--user`, `--dry-run`, `--service`) with `--opt value` and `--opt=value`, and every command needs `-h`
- The script is one Bash file; the project avoids dependencies beyond Bash 4, Git, and the container tools
- Alternatives:
  - `getopts` (Bash builtin): short options only, so `--dry-run` and `--service` do not work
  - a hand-rolled loop: no extra dependency, but every command repeats the code for `--opt=value`, a missing value, `--`, and unknown options, and the code can drift between commands
  - util-linux `getopt` (enhanced): long options, `--opt=value`, and clean handling of `--` and quoting in one call

Decision:
- Every command parses its arguments with util-linux `getopt`; short options exist only for `-h` and `-v`
- The script runs `getopt -T` before it reads any argument; it continues only when the status is exactly 4, and stops with an install hint otherwise (`docs/spec-cli.md`, PR-03 and PR-04)
  - a missing `getopt` gives status 127, and BSD `getopt` gives status 0
- util-linux `getopt` accepts unambiguous prefixes of long options; the script rejects them (OP-04)

Consequences:
- `getopt` is a prerequisite: Linux distributions ship it in `util-linux`
- macOS ships BSD `getopt`; the user runs `brew install gnu-getopt` and puts `$(brew --prefix gnu-getopt)/bin` first on `PATH`, because the formula is keg-only and Homebrew does not link it ([gnu-getopt](https://formulae.brew.sh/formula/gnu-getopt))
- The `gh-test` macOS cell installs `gnu-getopt` and sets the `PATH` next to the GNU `gnubin` folders (`.github/scripts/gh-test-install.sh`)
- Without the prerequisite even `-h` and `-v` fail, because the check runs first
- One parser path gives the same error messages and exit codes in every command

## AD-28 – one `config` group, new file names, and removed commands

Context:
- `cf`, `uc`, and `mark` split one concern over three groups, and the user and project file shared the name `sbxctr.conf`
- `[project]` repeated what the file scope already says

Decision:
- `config` (alias `cf`) has the verbs `show`, `path`, `gen`, `keys`, `validate`, `policy`, and `mounts`; read verbs default to both scopes, and `gen` needs `--user` or `--project`
  - `cf check` is `config validate`, `cf local` is `config policy`, and `cf mounts` is `config mounts` with `--update` as the default
  - there is no `get`, `set`, `unset`, or `edit`
- The user file is `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/config.toml`; the project file and root marker is `<root>/sbxctr.toml`
- The `[project]` section is removed; `runtime` is allowed in `[general]` only
- `uc` and `user-config`, `mark`, and `sh`, `zsh`, `sh-file`, and `zsh-file` are removed; `init --here` and `completion bash|zsh [--write [--force]]` take over
- `exec` and `update` are new; the version is `5-toml_conf`
- It is a hard break: removed names are unknown commands, and old files are ignored

Consequences:
- Existing users rewrite their config files and run `init --here` once per project (`INSTRUCTIONS.md`, "Upgrade to version 5-toml_conf")
- Version `5-toml` has no Git tag, so only users of an untagged build are affected
- Supersedes the names and commands of AD-07, AD-12, AD-13, AD-15, AD-19, and AD-20

## AD-29 – file scope per config key

Context:
- AD-20 let both files hold every key; a project file could then set `code_dir`, `sandbox_url`, or `install_dir`
- Those keys describe the user's machine, not one project: `init` runs before a project file exists, and `install` and `completion` run outside a project
- A machine setting in a project file is silently ignored by those commands, so it looks effective and is not

Decision:
- Each key in the one key table has a file scope: `user` or `user, project`
  - `code_dir`, `sandbox_url`, `aliases`, and `install_dir` are user-only; `runtime` is read from both files
- A user-only key in the project file prints `<file>:<n>: '<key>' is a user setting; put it in <user file>` and is skipped; `config validate` reports it as an error
  - the checks run in this order, and only the first failed one warns: unknown key, file scope, section
- The environment variable `SBXCTR_<KEY>` still overrides every key; the scope limits only the files
- Precedence step 3 (project file) applies only to keys whose scope includes the project file
- `config keys` shows the file scope (`files:`); in `config show`, a user-only key never has the origin `project`; `config show --project` lists only keys that the project file may hold
- `config gen --user` writes every key; `config gen --project` and `init` write only the keys whose scope includes the project file
- Supersedes the parts of AD-20 that let both files hold every key and write one shared body

Consequences:
- A new key needs a file scope next to its sections in the key table; keys of `feat/gh-auth-token` set theirs when they merge
- Users who kept machine settings in `sbxctr.toml` see a warning on every command and must move them to `config.toml`
- The warning names the real path of the user file, so the fix needs no lookup
- Settings that are per project and per user, such as `runtime`, keep both scopes

## AD-30 – `install` writes the copy, the links, and completion; one install helper

Context:
- AD-14 copied the script to `<dir>/sbxctr`; short names and completion were separate steps (`completion --write` and the key `complete_names`)
- Two commands wrote files with separate logic; the v4 `--force` could move a file into a folder of the target name, and a dangling symlink was replaced without `--force`

Decision:
- `install` copies the script to `<dir>/sbxctr.sh`, links `<dir>/sbxctr` and each alias to it with the relative value `sbxctr.sh`, and installs completion for each chosen shell
  - aliases come from `--aliases`, else the user-only key `aliases` (env `SBXCTR_ALIASES`); one list serves the links and the completion names
  - shells come from `--completion`, else the basename of `$SHELL`; `--no-completion` installs none
  - a link reports its own name as the program name (`sbxctr`, `sc`)
- `install` and `completion --write` call one helper
  - it checks every target before it writes any: tagged version, folder, same file, then existing target; the first failure stops with nothing written
  - it writes each target through a temporary entry in the same folder and `mv -f`, and a trap removes leftovers
  - `--force` replaces targets and keeps no backup
  - amended by AD-41: `--force` also allows a tagged version, so the tagged-version check fails only without it, and its message now ends `use --force to continue`
- `complete_names` is renamed `aliases` with comma-separated items (list rules: `docs/spec-cli.md`, OP-12 and IM-06); `complete_names` is an unknown key, and `SBXCTR_COMPLETE_NAMES` is not read
- `install` never removes or edits other files, and it never edits shell startup files

Consequences:
- One command gives a working `sbxctr`, aliases, and completion; `--no-completion` keeps the old copy-only result
- Both commands give the same errors, and a failed check leaves no half-written install
- A dropped alias keeps its old link; the user removes it by hand
- A plain file `<dir>/sbxctr` from an older install blocks the link until `--force`
- Tests of the tagged-build guard need a patched `VERSION` (`docs/dev-faq.md`)
  - amended by AD-41: a tagged build installs with `--force`; tests of the paths without `--force` and of the existing-target check still need a patched plain `VERSION`
- Supersedes the install target of AD-14 and the completion names of AD-12

## AD-31 – diffs go from the local file to the template; color only on a terminal

Context:
- `config policy --diff` printed the template as the old side and the local file as the new side, while `update`, `config mounts --diff`, and `config gen --diff` printed the local or current file first
- Users read `-` as "what the template takes away from my file" and `+` as "what it adds"
- Raw `diff -u` has no color, and `diff --color=auto` ignores `NO_COLOR` on GNU, while BSD and macOS also need `COLORTERM`

Decision:
- Every diff of `sbxctr.sh` goes from the current or local file (`---`, `-`) to the template or new result (`+++`, `+`); only `config policy` changed direction
  - a missing old file compares as `/dev/null`, so the new side shows as `+` lines
- The script runs plain `diff -u` and colors the output with one shared POSIX `awk` filter
  - color is on only when stdout is a terminal (`[ -t 1 ]`) and `NO_COLOR` is unset; an empty `NO_COLOR=` also turns it off
  - the test runs once in the script's own shell, never inside a command substitution, so a captured diff has no escape codes
  - the first two lines are bold, `@@` lines cyan, `-` lines red, and `+` lines green; messages of the script never get color
  - the header rule is positional, so a removed line `-- x` is red, not bold

Consequences:
- `patch -p1` from `sandbox/` applies a `config policy` or `update` diff to `local/<file>`
- Scripts and tests that parse the old direction of `config policy --diff` must change
- Piped, captured, and test output stays byte for byte plain `diff -u`
- The filter must not hide a `diff` status above 1

## AD-32 – one proxy listener and one allowlist per client

Context:
- The token broker needs `api.github.com`; the agent needs a wider list
- One shared allowlist would give the broker every host of the agent, and the agent the broker's access
- The original sandbox design (DEC-11) asks for one socket and one Squid port per client, so logs and allowlists stay apart

Decision:
- `proxy` gets a second listener, `http_port 127.0.0.1:3129 name=broker`, next to the agent listener on port 3128
- The broker connects through its own socket `/run/egress-broker/http.sock`, which `socat` in `proxy` forwards to port 3129
- `templates/squid.conf` (version 3) puts the broker rules first: `acl from_broker myportname broker`, deny all but CONNECT to port 443 for `api.github.com`, deny `private`, then allow
- The agent rules stay as before; a new `github` group (`github.com`, `api.github.com`, `codeload.github.com`) joins the agent allowlist so `git` and `gh` work
- With the broker on, `pm up` refuses to start when `local/squid.conf` has no line `http_port 127.0.0.1:3129 name=broker`

Consequences:
- The broker can reach one host; a compromised broker cannot use the agent's allowlist
- The agent's allowlist grows by three GitHub hosts, even though the broker token is the only credential it holds for them
- Local copies of `squid.conf` with version 1 or 2 need a manual merge (TD-03); `config policy --diff` shows it
- Each client adds a socket, a volume, and a listener; this scales by hand, not by configuration

## AD-33 – the token broker runs without a network

Context:
- The broker holds the app's private key in memory and must call the GitHub API
- A broker with a normal network could send the key or tokens to any host

Decision:
- `token-broker` uses `network_mode: none`, like the agent, and reaches the proxy only through its own socket (AD-32)
  - service name superseded by AD-40
- Inside the container, `socat` listens on `127.0.0.1:3128` and forwards to that socket, so `curl` gets `HTTPS_PROXY=http://127.0.0.1:3128`
- Hardening: user `10015:10015` (different from the agent's 1000 and Squid's 13), `read_only: true`, `tmpfs: [/tmp]`, `cap_drop: [ALL]`, `no-new-privileges:true`, `pids_limit: 64`, `init: true`, `restart: "no"`
- The broker serves the current token on `/run/broker/token.sock` in the volume `broker-sock`; the agent mounts it read-only
- The agent `depends_on` the broker with `service_healthy`; compose stops the agent first, then the broker, then the proxy, so the revoke call still finds its proxy

Consequences:
- An agent without a broker token gets nothing: `restart: "no"` fails closed
- The agent can read the current token (limited by repos, permissions, and an hour); it can never read the key
- `pids_limit` must stay at least `4 * BROKER_MAX_CLIENTS + 16`, because each socket connection costs about 4 processes
- A stop that takes more than 60 s, or a `SIGKILL`, leaves the token valid until its hour ends
- The broker adds one image to build (`Dockerfile.broker`), one more container name, and one more volume

## AD-34 – the key travels over stdin into broker memory (T1)

Context:
- The app's private key must reach the broker without a file, an environment variable, or a command line in the container
- Decrypting needs a person at the host (passphrase, or YubiKey PIN and touch)

Decision:
- The key sits on the host as an `age`-encrypted file; `sbxctr.sh` runs `age -d [-i <identity>] <file> | docker-compose exec -T token-broker broker-load-key`
  - service name superseded by AD-40
- `broker-entrypoint` creates a FIFO `/tmp/key/key.fifo` (mode 0600, folder 0700); `gh-app-token` reads it once into the unexported shell variable `APP_KEY`, then removes the FIFO
- `gh-app-token` signs with `openssl dgst -sha256 -sign <(printf '%s\n' "$APP_KEY") -binary`; the key passes through a `/dev/fd` pipe, never a file
- Every broker start repeats the load: `pm up`, `pm start`, and `pm broker-restart`
  - superseded by AD-38: load when the broker needs a key, not on every `up` or `start`
- Host mode stays: without `GH_APP_KEY_FIFO`, `gh-app-token` reads the file named by `GH_APP_KEY`

Rejected options:
- Podman secrets: the key would sit in the secret store Reasoning (unverified): the store is on disk, outside the encrypted file; KEY-09 forbids it
- A tmpfs file in the broker: the key would exist as a file for the life of the container, which KEY-09 forbids; the FIFO holds no data on the filesystem
- A host signer (a process on the host that signs for the broker): the key never enters the container, but the broker needs a channel to the host Reasoning (unverified): this weakens the no-network isolation; kept open as T2 (FUT-03)

Consequences:
- No key in a host file, a container file, an environment variable, a command line, `podman inspect`, or the Podman secret store; the stream passes through the host `age`, `docker-compose`, and Podman service processes (untested, FUT-07)
- Memory can be swapped to disk on the host and in the container; `doctor` reports swap encryption (TD-07 in `tech-debt.md`)
- A process running as UID 10015 in the broker may read the memory of `gh-app-token` (unverified under `no-new-privileges`)
- A new or recreated broker needs a person at the terminal; AD-38 allows reuse of a serving broker without another prompt
- Whether `exec -T` passes stdin on Podman through `docker-compose` is untested (FUT-07)

## AD-35 – broker keys in the TOML config files

Context:
- The broker adds 13 keys; the first draft used flat `KEY=value` lines with a `GH_` and `GIT_` prefix
- AD-20 replaced those files with TOML files that have sections, and `docs/spec-toml-config.md` S3 maps each broker key to its sections

Decision:
- The original broker enable key used `[general]`; the other broker keys used `[container.broker]`; `git_author`, `git_app_name`, and `git_app_email` used `[general]`, `[container]`, and `[container.agent]`
  - superseded by AD-38 and `spec-gh-token-broker.md` CFG-22 to CFG-24: the broker keys are renamed, `broker_max_runtime` and `broker_revoke_grace` also allow `[general]` and `[container]`, and revoke grace is new
- Every broker key has the files `user,project` (AD-29): both files may set it
- The encrypted key and age identity settings take paths: `~` or `~/` expands to `$HOME`; a relative path resolves against `~/` in the user file and against the project root in the project file, so a project file can point to a key next to the project
- The broker keys are looked up for container `broker`, the Git keys for container `agent`; precedence follows S6
- The GitHub App keys may sit in the project file too; the user file is the usual place, since one app serves all projects
- The environment names stay `SBXCTR_<KEY>` (S5); the values that `sbxctr.sh` passes to compose use the `SBXI_` prefix (AD-21), including `SBXI_GIT_NAME` and `SBXI_GIT_EMAIL`
- Every key has a check that runs before any compose command
  - superseded by AD-38 for `broker-check`: it reads broker settings without key preflight; stop and down also retain their cleanup behavior with broken settings
- The permissions are written as `name:level,...` and converted to JSON with `jq` for the broker

Consequences:
- The first draft's split into project keys and user keys by file is gone: every broker key may sit in either file
- An environment variable still overrides a key for every container (S5 limit)
- Long lists of repos or permissions stay one string; TOML arrays are a later change (S3)

## AD-36 – withdrawn: version label next to the numeric `VERSION`

- The first draft kept `VERSION=5` and added a separate label for the broker build
- Withdrawn: `5-toml` introduced the tagged format `<n>-<tag>` (spec S10), so the version is `readonly VERSION=5-toml_conf_broker`
- `install` refuses a tagged build, and the project-copy check skips tagged versions (S10)
  - amended by AD-41: `install` and `completion --write` accept a tagged build with `--force`

## AD-37 – macOS runs through Homebrew GNU tools and a Podman machine

Context:
- `sbxctr.sh` uses `realpath -m`, `readlink -f`, `find -printf`, and a Bash 4.3 feature (namerefs); the macOS tools and `/bin/bash` do not provide them
- On macOS, Podman runs in a virtual machine, so the API socket is not under `$XDG_RUNTIME_DIR`

Decision:
- The script needs Bash 4.3 or later; if `BASH_VERSINFO` is older it exits with code 2 and a hint to install Bash with Homebrew
- On Darwin it prepends the Homebrew GNU folders (`coreutils`, `findutils`, `gnu-sed`, each `libexec/gnubin`) to `PATH` when they exist; the Homebrew prefix comes from `brew --prefix`, else `/opt/homebrew`, then `/usr/local`
- `export_compose_env` reads the socket from `podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}'` and stops with `podman machine is not running; run: podman machine start` when the state is not `running`
- `script_version` avoids the GNU-only `sed` command `T`
- Bind mounts work only for folders shared into the machine; the default share is `$HOME`, so `~/code` works ([podman machine init](https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html))

Consequences:
- macOS users install `bash`, `coreutils`, `findutils`, and `gnu-sed` first; `doctor` checks them
- The script adds no macOS-specific code paths beyond `PATH`, the Bash check, and the socket lookup
- The 2026-12-02 macOS `gh-test` cell ran with failures; a successful run after the planned fixes is unverified.
  The tests also stub `uname`, `brew`, and `podman` (TD-09)

## AD-38 – state-driven broker lifecycle (S1)

Status: settled design; implementation and container-engine behavior remain unverified.

Context:
- A running broker may still be waiting for its key, minting, or serving a stale token; container status alone cannot decide whether to load the key
- The FIFO disappears before the first mint completes, so its absence alone does not mean the broker is ready
- A proxy that has started may not yet accept connections; a failed refresh can outlive a socket-only healthcheck
- Only a person at the host can supply the key, so an automatic broker restart cannot recover it

Decision:
- Use S1 in `spec-gh-token-broker.md` CMD-31 to CMD-33: report `none`, `init`, `waiting`, `minting`, `serving`, or `stale`, and load, wait, reuse, or recreate according to that state
- Start in order: completed `socket-owner`, healthy proxy, broker, key load when needed, serving broker, agent; `broker-restart` always recreates only the broker and loads its key
  - service name superseded by AD-40
- For `up`, start the proxy and its dependencies with `docker-compose up -d [--build] proxy`, then wait at most `broker_key_timeout` seconds for proxy health.
  Only then run `docker-compose up -d --no-deps [--build] token-broker` and inspect the resulting state; `--no-deps` avoids another compose dependency-health wait, and compose may recreate a broker when configuration changes.
  Warn if explicit per-run options cannot affect a reused broker.
  After the proxy is healthy, `start` with explicit options and no running broker recreates only the broker so those options apply
  - service name superseded by AD-40
- Serialize `up`, `start`, `broker-restart`, `stop`, and `down` per project regardless of the broker setting, with a PID-bearing `mkdir` lock, a sibling `<lock>.recover` claim for stale-owner recovery, and EXIT and signal cleanup (CMD-33)
- A broker healthcheck requires a socket and a fresh token file; the broker override alone adds proxy healthchecks for both sockets and ports
- On a missed token refresh deadline, stop serving, revoke during cleanup, and exit without an automatic restart; report a separate recovery message when maximum runtime ends the broker
- Add `broker-check` to report state and verify the agent's real `gh` path without exposing a token or loading the key
- Rename the broker settings by subject without aliases; add a per-run runtime option and a configurable, background-scheduled old-token revoke grace as specified in CFG-22 to CFG-24
- Supersede AD-34's requirement to load the key on every `up` or `start`, and the affected naming, section, and key-preflight details of AD-35; the key-custody model and file precedence remain

Consequences:
- A broker that remains serving after compose `up` is reused without a prompt; a waiting broker gets a key, while a stale one is recreated and needs a new key
- State polling, locks, signal handling, deadline handling, and background revocation add complexity and require focused tests
- Revocation grace may be shortened after a delayed refresh, and a failed revoke cannot guarantee revocation before expiry (spec OPEN-01)
- A stopped broker cannot mint tokens until a person restarts it and supplies the key; a running agent is not recreated by `broker-restart`
- Container-engine end-to-end testing against a mock API is deferred to issue #8; healthcheck scheduling on rootless Podman through `docker-compose` remains unverified

## AD-39 – alternative S2: recreate on every up and start

Status: alternative, not selected.

Context:
- S1 avoids unnecessary key prompts but depends on correct state detection and a bounded state machine
- Recreating the broker avoids distinguishing a running broker's intermediate or stale states

Decision:
- Keep S2 as the alternative: always recreate the broker and reload the key on every `up` and `start`
- Reconsider switching to S2 if state detection keeps failing, or if the number of states grows

Consequences:
- S2 would require a person to supply the key on every `up` and `start`, even when the previous broker was serving
- The selected design remains S1 under AD-38 until a later decision changes it

## AD-40 – rename the services `socket-owner` and `token-broker`

Context:
- The names `socket-owner` and `token-broker` are long and repeat the role in the container name
- The old containers carry service labels that no longer exist in the Compose files, so Compose treats them as orphans
- Neither `up` nor plain `down` removes them; plain `down` removes orphans only with `--remove-orphans`
- `VERSION` stays `5-toml_conf_broker`, so version checks do not flag the rename
  - Superseded in version `6`: `VERSION` is the plain `6` (`docs/spec-cli.md`, VE-01 and VE-05)

Decision:
- Rename the service and container `socket-owner` to `socket` (`<name>.socket`) and `token-broker` to `broker` (`<name>.broker`)
- Rename the default image `localhost/token-broker:1` to `localhost/broker:1`
- Before `up`, `start`, `stop`, `down`, and `broker-restart`, `sbxctr.sh` stops and removes containers with the old names
  - the old broker gets a 60 s grace period so it can revoke its token
  - removed in version 10.0.0 ([issue #30](https://github.com/bugrasan/sandbox-container/issues/30)); only `sbxctr.sh` still does it
- Keep `VERSION` unchanged; the file names `spec-gh-token-broker.md` and `Dockerfile.broker` stay

Consequences:
- Tagged builds are not installable, so users run `./sbxctr.sh` from `sandbox/`
  - superseded by AD-41: a tagged build installs with `--force`; users run `./sbxctr.sh` from `sandbox/` or replace the installed copy with `install --force`
- A `sbxctr.sh` on `PATH` that copies or links another checkout still calls the old names and fails with `no such service: token-broker`; run the sandbox copy, or point the `PATH` entry at it
- The old image stays on the host until `podman rmi localhost/token-broker:1`
- The removal code in `sbxctr.sh` and its tests keep the old names on purpose; delete them together with `sbxctr.sh`
- Text in earlier ADs and released changelog sections keeps the old names

## AD-41 – `--force` allows a tagged build for `install` and `completion --write`

Context:
- `install` and `completion --write` refused every tagged build (AD-20, AD-30), so a branch build could not install itself; users ran `./sbxctr.sh` from the clone
- The tagged-version check is the first check of the install helper and runs before config is read
- Issue #13 asks that `--force` bypasses the tagged-build restriction, that the restriction stays without `--force`, and that overwrite protections and other validation stay

Decision:
- `install` and `completion bash|zsh --write` accept a tagged build with `--force`
  - without `--force`, the check still runs first, before config is read, and writes nothing
  - the message is `<cmd>: version <VERSION> is a tagged build; use --force to continue`, exit 1
- `--force` keeps its meaning and also allows a tagged build: it replaces only the existing targets selected for this run, without a backup
  - the targets are the files the run writes (`docs/spec-cli.md`, IM-08 and CO-10): the copy and links in `<dir>`, one link per alias, and the completion files of the chosen shells; `--no-completion` chooses no shell, and `completion --write` writes only the files of its one shell
  - every other file stays as it is, such as the link of a dropped alias, the completion file of a shell the run does not choose, or a copy in another install directory
  - one flag serves both purposes; there is no second option
  - the folder and same-file checks and all other validation still apply
- The help text of `--force` for both commands is `allow tagged builds and replace existing targets`
- `completion` without `--write` still prints on any build, and `--force` without `--write` is still a usage error
- The project-copy version check is unchanged: it compares only plain `<n>` versions (spec-toml-config S10)

Consequences:
- A tagged build installs only with `--force`, so a run that selects an installed release copy `<dir>/sbxctr.sh` replaces it with the tagged copy
- `--force` skips the existing-target check, so tests of that check and of the paths without `--force` still patch `VERSION` to a plain number (`docs/dev-faq.md`)
- Amends the tagged refusal of AD-20, AD-30, and AD-36; supersedes the claim of AD-40 that tagged builds are not installable

## AD-42 – Podman on the Linux test runners comes from Homebrew

Context:
- `gh-test` must test against the latest podman, at least the latest major version
- Ubuntu 26.04 ships podman 5.7.0 (Launchpad publishes `5.7.0+ds2-3build1` in the resolute release pocket); upstream is at [v6.2.1](https://github.com/podman-container-tools/podman/releases/tag/v6.2.1)
- podman publishes no official `.deb`; its [installation guide](https://podman.io/docs/installation) points Linux users to the distribution packages

Decision:
- The podman cells install podman with Homebrew on Linux (`docs/spec-gh-test.md`, G4)
- This is intended; the Homebrew podman needs the rootless setup of G4

Consequences:
- The podman cells take longer to install than with apt
- A new Homebrew podman can break the cell before Ubuntu ships it; the cell then shows the break early

## AD-43 – Docker on the Linux test runners comes from Docker's apt repository

Context:
- Docker publishes current packages in its own apt repository ([Docker Engine on Ubuntu](https://docs.docker.com/engine/install/ubuntu/))

Decision:
- The docker cells keep Docker's apt repository (`docs/spec-gh-test.md`, G4)

Consequences:
- The docker cells run the latest Docker Engine without Homebrew

## AD-44 – GNU coreutils on the Linux test runners

Context:
- Ubuntu 26.04 ships uutils coreutils 0.10.0 by default; the runner image uses it ([actions/runner-images#15004](https://github.com/actions/runner-images/issues/15004#issuecomment-6312915936)), and the `coreutils` package accepts `coreutils-from-uutils` or `coreutils-from-gnu` ([packages.ubuntu.com](https://packages.ubuntu.com/resolute/coreutils))
- uutils 0.10.0 `timeout 0` does not forward TERM to its child; `broker-entrypoint` runs `timeout 0 socat` when the max runtime is 0, so the test "entrypoint: max runtime 0 sets no limit" hangs (BUG-01) and the podman cells hit the 30 min job limit
- uutils fixed it in 0.13.0 ([uutils/coreutils#15448](https://github.com/uutils/coreutils/pull/15448)); the Ubuntu update `0.10.0-1ubuntu2~26.04.1` holds only a `cp` fix ([changelog](https://changelogs.ubuntu.com/changelogs/pool/main/r/rust-coreutils/rust-coreutils_0.10.0-1ubuntu2~26.04.1/changelog))
- `broker-entrypoint` is right as it is; the defect is in the test host

Decision:
- The Linux cells install `coreutils-from-gnu` and remove `coreutils-from-uutils` first (`docs/spec-gh-test.md`, G4)
- The versions output records the coreutils package, `timeout --version`, and the `timeout` path
- If a test PR shows that GNU coreutils break the runner, the cells go back to uutils and the BUG-01 test is skipped with a link to its tracking issue

Consequences:
- A workaround for an upstream defect: [TD-10](tech-debt.md#td-10--linux-test-runners-replace-uutils-with-gnu-coreutils)
- Users on Ubuntu 26.04 with uutils still hit BUG-01 when they run the tests

## AD-45 – the test dependency manifest covers apt and brew only

Context:
- A PR can bring new tests that need a new tool; the install script comes from the default branch, so the PR could not be tested before merge
- The workflow already separates trusted scripts (`ci/`) from PR code (`src/`)

Decision:
- A PR declares extra tools in `tests/deps.tsv`; the default-branch install script reads it as data through `gh-test-deps.sh` and installs the apt or brew column (`docs/spec-gh-test.md`, G4)
- No pip, npm, or download URLs; only apt and brew packages

Consequences:
- A PR with a new test tool adds one line and can be tested at once
- A tool outside apt and brew still needs a change to the install script on the default branch first

## AD-46 – time limits of the test run

Context:
- Run 47256118912 hung in one test until the 30 min job limit; the report showed no result for the cell
- Recent "Run tests" averages: podman 710 s, docker 575 s, macOS 862 s; the slowest test took 24 s

Decision:
- Each limit is the recent average plus 20 %, rounded up to full minutes: podman 15 min, docker 12 min, macOS 18 min, one test 1 min (`BATS_TEST_TIMEOUT=60`)
- `gh-test-run.sh` runs each phase under GNU `timeout -k 30s` within the cell budget; the job limit of 30 min stays as the backstop
- The meta file records the duration of each phase, so the limits can be recomputed

Consequences:
- A hang ends as a failed cell with a report and a `timed out` line, not as a cancelled job
- The limits need a recompute when the suite grows or `--jobs` changes the durations

## AD-47 – the manifest gets a format check, no allowlist

Context:
- The PR code already runs on the runner with `sudo`; the job has `contents: read`, no secrets, and refuses fork PRs (`docs/spec-gh-test.md`, G7)
- One developer maintains the repository

Decision:
- Each manifest field must match `^[a-z0-9]([a-z0-9+.@-]{0,62}[a-z0-9+])?$` or be `-`; at most 100 entries; no allowlist of packages
- An invalid manifest fails the install before any package is installed

Consequences:
- A field can never become an option, a shell word, or an apt removal (a trailing `-`)
- Revisit when more developers join: an allowlist, or a review rule for `tests/deps.tsv`, may then be needed

## AD-48 – rollout of the faster `gh-test`

Context:
- The test job runs the scripts from the default branch, so a PR that changes them cannot test its own scripts

Decision:
- Merge the CI change first; then open a test PR that changes one blank line in a Markdown file and run `/gh-test` at most twice on all cells
- The test PR checks GNU coreutils, the BUG-01 test, the durations, and flaky tests; it is closed without merge

Consequences:
- A defect in the CI change shows only after its merge; the test PR finds it before other PRs depend on it

## AD-49 – `sbxctr.sh doctor` before and after the install

Context:
- A failed install left little evidence of which tools were missing on the runner image

Decision:
- The test job runs `sbxctr.sh doctor` before and after the install into `doctor-before.txt` and `doctor-after.txt` in the cell artifact, with `continue-on-error`
  - before: the default-branch copy `ci/sbxctr.sh`, so no PR code runs before the install step, which holds the token; PR code could otherwise change `ci/`, `$GITHUB_ENV`, or `$GITHUB_PATH` for that step
  - after: the PR copy `src/sbxctr.sh`, like the run step
- A diagnostic only, never a gate; the bats test of `doctor` stays as it is

Consequences:
- Each cell artifact shows the runner image's tools and the result of the install

## AD-50 – bats runs the test files in parallel

Context:
- The bats phase took most of the podman cell; locally the suite took 630 s serially and 328 s with `--jobs 4`
- Public repositories get runners with 4 vCPUs

Decision:
- `gh-test-run.sh` runs `bats --jobs <CPU count>`; the install adds GNU `parallel`, which bats needs for `--jobs`
- Tests that share host resources use free ones: the egress bridge test binds a free port instead of 39128
- The stub log helpers accept either order of the `age` and `broker-load-key` lines: `load_broker_key` runs both as background processes, so their order is not fixed under load

Consequences:
- A new test must not rely on a fixed port, path, or the timing of concurrent processes
- A file that cannot run in parallel sets `BATS_NO_PARALLELIZE_WITHIN_FILE=true`

## AD-51 – `gh-test` splits cells into unit and e2e cells

Context:
- The bats tests stub every runtime tool (`podman`, `docker-compose`, `systemctl`), so their result does not depend on the runtime
- In run 47330900652, every Linux cell ran the full bats suite (235–328 s), and the docker cells only ran bats, as `dk` is not implemented

Decision:
- Runtime `none` marks a unit cell, which runs bats only: `linux-amd64:unit` and `macos`
- The podman and docker cells are e2e cells: the runtime install and the e2e test only
- No unit cell on linux-arm64: bats runs once per OS
- `default` is `linux-amd64:unit`, `linux-amd64:podman`, and `linux-arm64:podman`; docker cells run only through `all`, `docker`, `linux`, a platform, or a cell id while `dk` is not implemented; macOS stays outside `default`
- The kind follows from the runtime, so the matrix and the script interfaces stay unchanged

Consequences:
- Each cell finishes sooner, and bats runs on 2 runners instead of 5 for `all`
- An arm64-only defect in the stubbed code paths stays unseen (TD-11)

## AD-52 – Faster bats tests without narrower timing windows

Context:
- A serial run of all 11 test files took 552 s for 1,017 tests
- `tests/broker.bats` took 115.7 s wall time but only 37.8 s CPU, so it waits on sleeps
- Each `tests/sbxctr*.bats` test copied the sandbox folder with `rsync` and wrote the stubs in `setup_fixture`; tests that call `init_fixture` also built two git repos (about 300 ms)
- Four help tests ran the same help calls (about 95) one after another
- Many tests ran a shared code path once per command form (`X`, `pm X`)

Decision:
- Per-file template: `setup_file` in each `tests/sbxctr*.bats` file calls `fixture_template`, which builds `$BATS_FILE_TMPDIR/fixture` (`sbx/`, `stubs/`, and `repos/` with `project.git` and `sandbox.git`); `setup_fixture` and `init_fixture` copy it with `cp -a`; the build sets `HOME` and `XDG_CONFIG_HOME` to hide the user's git config
- One pass over the same inputs: one test (H-01, H-03, H-04, H-11) runs every call of `all_help_calls` once in a child `bash` and reports all violations; `check_cmd_help` checks the layout once on `help <words>`, and `<words> -h` and `<words> --help` must give the same text
- One test form per shared code path: in `tests/sbxctr-broker.bats`, the lock, run option, reuse, and broker-restart tests run each command in one form, mixing `X` and `pm X`, because both reach `pm_exec` and share `parse_opts` and `check_run_opts`; every option form and every bad `--max-runtime` value runs on `pm up` only; the CFG-22 test of `broker_revoke_grace` uses spot checks, because CFG-23 keeps the full ladder and both keys use the same resolver; CO-07 checks the run options without the `podman` group, because `pm` and `podman` share one completion branch
- Faster polling in `tests/broker.bats`: loops sleep 0.02 s with five times the tries, so every bound stays the same; some tests wait for fewer refresh cycles at the same slack (for example `MINT ghs_8` in the revoker-count test and `--token-life 64` with a 2 s refresh in the near-deadline test)
- The mock API has `/_control/hold-mint` and `/_control/release-mint` (a mint waits at most 60 s); they replace `--mint-delay`
- Unchanged on purpose: real-time windows that detect a defect – "max runtime 0 sets no limit" (4 s), the expiry tests, the refresh-period tests, the long-running gh test, the "capped at its expiry" test, and the CFG-22 range and `--revoke-grace` range tests

Consequences:
- A new `tests/sbxctr*.bats` file must define `setup_file() { fixture_template; }`, or each test fails in setup with "setup_fixture: setup_file must call fixture_template"
- Tests of one file share the template, so the commit hashes in `project.git` and `sandbox.git` are the same across tests; no test may change `$BATS_FILE_TMPDIR/fixture`
- A speedup must not shorten a timing window that detects a defect; a test may poll faster or wait for fewer cycles when the detection margin stays the same
- A command form that shares a code path needs one test form, not every form
- The serial time of the 9 changed files dropped from 538 s to about 407 s; the suite has 1,014 tests

## AD-53 – layout v2: `mnt-*` and `sbx-*` folders

Context:
- A v6 project holds `<name>/`, `worktrees/`, `mounts/`, a `sandbox/` clone of this repo, and the link `sandbox-local` ([issue #48](https://github.com/bugrasan/sandbox-container/issues/48))
- Agents need several repos in one sandbox; each new repo needed a compose change

Decision:
- The project root holds `sbxctr.toml`, `mnt-home/`, `mnt-workspaces/`, `sbx-base/`, and `sbx-local/` (`docs/spec-layout-v2.md`, LY-01)
- `mnt-workspaces/` is one read-write bind mount at `/workspaces`; worktrees live in `mnt-workspaces/worktrees/<repo>/<branch>/`
- The key `primary` names the repo the agent starts in
- `sbx-base/` and `sbx-local/` are never mounted into the agent; the agent keeps a writable root filesystem

Consequences:
- Supersedes the folder names of AD-01
- A repo added under `mnt-workspaces/` appears in the container without a compose change
- Files in `~/` outside `mnt-home/` survive `stop` and `start`, not `down`

## AD-54 – base snapshot with systemd-style shadows

Context:
- v6 copied templates to `local/` and compared template version lines by hand (TD-03)

Decision:
- `sbx-base/` is a read-only per-project copy of the repo folder `sbx-base/`; it can be committed with the project
- A file `sbx-local/<f>` replaces `sbx-base/<f>`, as `/etc/` replaces `/usr/lib/` in systemd; no merging
- `shadow` records the ancestor in `sbx-local/.ancestor/` and `SHADOWS`; a shadow is stale when the ancestor differs from the current base; `diff` shows a 3-way merge with `git merge-file`
- `stale_shadow` decides whether `up` refuses or warns

Consequences:
- Resolves TD-03
- `diff` works offline, also for `-dirty` sources
- An untracked override of a base file is an error, because it could never be reported as stale

## AD-55 – base sources and `MANIFEST`

Context:
- Without a clone, `sbxctr` must fetch the base and know where it came from

Decision:
- `base_source` takes `tag:`, `git:`, or `file:` sources; `latest` is resolved at fetch time and never stored
- `git:` sources download the GitHub source archive of the commit and keep only `sbx-base/`; a download of such an archive was tested during design
- `MANIFEST` and `SHADOWS` are line-based tab-separated records; `MANIFEST` has a format version, and `sbxctr` refuses a newer format
- A fetch builds the new snapshot in a temp folder and swaps it in only after the hash check

Consequences:
- A project records the exact commit of its base
- An older `sbxctr.sh` cannot misread a newer base

## AD-56 – invariant checks on the merged compose config

Context:
- A shadowed `compose.yaml` can weaken the agent's isolation

Decision:
- `up` and `config validate` run `docker-compose config --format json` on the effective files and check with `jq`: agent `network_mode` is `none`, `cap_drop` has `ALL`, and no agent bind source is inside `sbx-base/` or `sbx-local/`
- `up --unsafe` starts anyway; `read_only` is not checked

Consequences:
- Shadowing stays possible for every file, with a guard on the properties that matter
- `jq` is a host requirement

## AD-57 – published images with per-image semver

Context:
- v6 built the images locally from the clone

Decision:
- CI builds `sbx-agent`, `sbx-proxy`, and `sbx-broker` and pushes them to `ghcr.io/<owner>/`; each image has its own `images/<image>/VERSION`
- A push publishes `:X.Y.Z`, `:X.Y`, `:X`, and an immutable dated tag; a weekly rebuild without cache refreshes them
- `compose.yaml` references only the floating major through a variable with a default
- CI fails when image files change without a `VERSION` bump, or when a major differs from the one `compose.yaml` references
- Builds use the repo root as context and target `linux/amd64` and `linux/arm64`

Consequences:
- A project needs no Dockerfile and no build
- The arm64 build fails when the agent base image has no arm64 variant; the base image's architectures were not checked

## AD-58 – optional image digest lock

Superseded by AD-85: `init` and `update` write the lock, and the commands `images lock` and `images update` are gone.

Decision:
- `images lock` writes `sbx-local/IMAGES.lock` with the digests of the published images; `up` exports them unless an image variable is set; `images update` refreshes the lock

Consequences:
- A floating tag update does not change a locked project

## AD-59 – project-scoped local image tags

Context:
- A shared local tag lets one project's build replace the image of every other project on the machine

Decision:
- Local builds are tagged `localhost/sbx-<image>:<project>-<version>`
- The key `images` (`published` or `local`) decides whether `up` uses them
- An image is local when `sbx-local/images/<image>/Dockerfile` exists or the base source is `file:`

Consequences:
- Two projects never share a locally built image

## AD-60 – `acceptance.sh` moves into the base snapshot

Context:
- `test` ran `tests/acceptance.sh` of the clone; a v7 project has no clone

Decision:
- The acceptance script is the base file `sbx-base/acceptance.sh`

Consequences:
- The script always matches the compose files of the snapshot, and it is shadowable like every base file

## AD-61 – no migration from the v6 layout

Decision:
- Version 7 does not detect, convert, or support v6 projects; a project is created again with `init`

Consequences:
- Simpler code; users move their repos and home mount sources by hand

## AD-62 – release tags stay `v<n>`

Superseded by AD-94 from version 10.0.0 on.

Context:
- The tags `v4` to `v6` are the plain `VERSION` of `sbxctr.sh`, not semver

Decision:
- A release tag `v<n>` equals the script `VERSION`; the release carries `sbxctr.sh` and `sbx-base-v<n>.tar.gz`
- The base version of a `tag:` source is the tag name

Consequences:
- `tag:latest` works only once a release exists; tags without a release are never fetched

## AD-63 – `config policy` and template version lines are removed

Decision:
- Shadows replace `config policy` and the `# sbxctr-template:` version lines

Consequences:
- One mechanism tracks local changes to base files

## AD-64 – custom images and the agent base image

Context:
- D26 asked for a local Dockerfile, an image name of its own, and a shadowed `compose.yaml`
- Users other than the maintainer want another base image for the agent

Decision:
- A custom Dockerfile lives in `sbx-local/images/<image>/`; `build` builds it under the project tag of AD-59, so no shadowed `compose.yaml` is needed
- `images/agent/Dockerfile` takes `ARG BASE_IMAGE`; the key `base_image` passes it to local builds

Consequences:
- Changes D26 of issue #48

## AD-65 – `base_repo` key and a test URL hook

Decision:
- The user key `base_repo` names the GitHub repo of `tag:` and `git:` sources (replaces `sandbox_url`)
- The hidden variable `SBXCTR_GITHUB_URL` replaces `https://github.com` in tests

Consequences:
- Forks keep working; tests fetch from local files

## AD-66 – `.yaml` for every YAML file

Decision:
- Every YAML file of the repo uses the extension `.yaml`; `gh-test.yml` becomes `gh-test.yaml`

Consequences:
- A dispatch by file name uses `gh-test.yaml`

## AD-67 – `base_source` is a pip VCS URL

Context:
- Manual testing of PR #52 (todo T6): `tag:latest` fails until a release exists, and `git:<sha>` makes the user track the newest commit of a branch
- pip already defines a Git URL with an optional ref: `git+https://host/repo.git@<ref>`, with `git+ssh` and `git+file` as well, where the ref is a branch, a tag, or a commit hash ([pip VCS support](https://raw.githubusercontent.com/pypa/pip/main/docs/html/topics/vcs-support.md))

Decision:
- `base_source` takes only that form; the default is `git+https://github.com/bugrasan/sandbox-container.git` (the default branch)
- `sbxctr` defines no source forms of its own: `tag:`, `git:`, `file:`, and the key `base_repo` are gone
- A fetch resolves the ref with `git ls-remote`, fetches that commit shallowly, and takes the repo folder `sbx-base/` plus `images/`; `MANIFEST` records the commit
- A branch ref is resolved at every fetch, so `update` follows the branch
- `git+file` sees committed content only, as in pip; the `-dirty` version is gone
- The release carries only `sbxctr.sh`; the base snapshot asset and `base-manifest.sh` are gone
- Every source can build local images, because `sbx-base/images/` comes with the base

Consequences:
- Supersedes the source parts of AD-55, AD-62 (the base snapshot asset), and AD-65
- Testing a local change needs a commit first; a local commit is enough
- Copilot finding 4935946177 (an agent-writable `git+file` source inside `mnt-workspaces/`) stays open; the fetch no longer runs `git status` in the source repo, which removes the `core.fsmonitor` path shown for that finding; whether `git fetch` from an agent-writable repo can run other repo-configured commands is unverified

## AD-68 – a hint line after every error

Context:
- Manual testing (todos T1 and T5): an error such as `no release found` named no next step

Decision:
- Every error that exits 1 prints one `hint:` line with the next step; errors without a specific step get a default hint
- The key `hints` (`on` by default) turns the hint lines off
- Warnings and check commands got hint lines later (AD-83)
- An error line says what failed, and the hint says what to do: messages that carry `; run ...` today are split

Consequences:
- Many messages and their tests change once
- Scripts that read stderr see one more line per error unless `hints = "off"`

## AD-69 – `up` sets relative worktrees in the agent

Context:
- Manual testing (todo T2): `init` printed a `git config` command even when it cloned no repo, and repos added later never got the setting

Decision:
- After the agent starts, `up` sets `worktree.useRelativePaths true` inside the agent for every repo in `mnt-workspaces/` that lacks it
- With a host Git older than 2.48, `up` sets nothing and warns, because the setting turns on a repo extension that older Git refuses
- The key `relative_worktrees` (`on` by default) turns this off; `init --no-relative-worktrees` writes `off`

Consequences:
- Supersedes the `init` step and the warn-only rule of O12 (WS-04)

## AD-70 – `init` result lines and copyable command blocks

Context:
- Manual testing (todos T3 and T4): the plan lines looked like results, and hint blocks mixed commands and text

Decision:
- `init` keeps its plan and then prints a result block with `[ok]`, `[keep]`, `[skip]`, and `[fail]`, colored only on a terminal
- Every multi-line block that the user may copy has commands without a prefix and text lines as `# ` comments

Consequences:
- The blocks can be pasted into a shell as they are

## AD-71 – `base_repo` and `base_ref` instead of one Git URL

Context:
- AD-67 chose pip's one-string form `git+https://host/repo.git@<ref>`
- chezmoi keeps the repo and the ref apart: `chezmoi init <repo>` takes a URL or a shorthand such as `user/repo` (GitHub by default) and the ref through `--branch`, `--tag`, or `--revision` ([chezmoi init](https://raw.githubusercontent.com/twpayne/chezmoi/master/assets/chezmoi.io/docs/reference/commands/init.md))
- A separate ref is simpler to change, and a plain Git URL can be pasted from the host's clone button without a `git+` prefix or `@` parsing

Decision:
- `base_repo` takes `<owner>/<name>` (GitHub when the host is omitted), an `https://` or `ssh://` URL, `git@<host>:<path>`, or a local path; the default is `bugrasan/sandbox-container`
- `base_ref` takes a branch, a tag, a full commit hash, or a full ref; the default is `v<VERSION>`, the tag of the running `sbxctr.sh`
- Both keys are allowed in the user and the project file; `init` has `--base-repo` and `--base-ref`; `base_source` is gone
- `MANIFEST` gets a `ref` record next to `source` and `commit`

Consequences:
- Supersedes the URL form of AD-67; the rest of AD-67 stays (fetch by Git, no base asset, `images/` fetched along, committed content only)
- A dev build of `sbxctr.sh` whose version has no tag yet needs `base_ref` set until that release exists

## AD-72 – images through Compose's `image`, `build`, and `pull_policy`

Context:
- Manual testing (todos T7 and T8): the first draft needed `images = "local"` plus a made-up local tag, had no config key for a ready-made image, and built without pulling newer base images
- The Compose spec already defines `image`, `build`, and `pull_policy`, and devcontainers split `image` and `build` the same way ([Compose spec](https://raw.githubusercontent.com/compose-spec/compose-spec/main/spec.md), [devcontainer.json reference](https://raw.githubusercontent.com/devcontainers/spec/main/docs/specs/devcontainerjson-reference.md))

Decision:
- `[agent]`, `[proxy]`, and `[broker]` each take `image`, `build`, and `pull_policy`; the key `images` is gone
- With `build` and no `image`, the name is `localhost/sbx-<image>:<project>-<version>`, so projects never share a local image (O31)
- `sbxctr` passes the fields to Compose in a generated override file; `build` and `up --build` run Compose's build
- With Podman, `sbxctr` exports `DOCKER_BUILDKIT=0`: tested with docker-compose 5.8.1 and Podman 6.2.1, Compose's built-in BuildKit could not use an image from Podman's local storage, while the classic builder could, including `COPY --chmod` and build arguments
- `IMAGES.lock` records the reference it pins, applies only while that reference is current, and never pins a built service

Consequences:
- Supersedes the `images` key and the local tag rules of AD-59 and the custom image rule of AD-64 (a custom image is now `build = "sbx-local/images/<image>"`)
- `build --pull` of the classic builder was not verified (registry rate limit during the test)

## AD-73 – no hash check of a fresh fetch

Context:
- After AD-67, `sbxctr` writes the `MANIFEST` hashes itself right after a Git fetch (todo T9)

Decision:
- A fetch only checks that the commit has base files; `MANIFEST` keeps the source, ref, commit, version, format, and hashes for edit detection

Consequences:
- Less code; edits in `sbx-base/` are still found by `config validate` and `update`

## AD-74 – config sections by scope, and `[agent] working_dir`

Context:
- `[general]` mixed user-only, project-only, and shared keys; `[container]` and the `[general]` fallback served six keys, none of which applies to more than one container (todo T10)

Decision:
- Sections say the scope: `[user]` (user file only), `[project]`, `[agent]`, `[proxy]`, and `[broker]` (a default in the user file, an override in the project file)
- Every key lives in exactly one section; `[general]`, `[container]`, and the section fallback are gone
- `primary` becomes `[agent] working_dir`, a container path as in Compose's `working_dir`; `broker` becomes `[broker] enabled`
- Env names stay `SBXCTR_<KEY>` for unique keys; keys in several sections, and `enabled` and `working_dir`, add the section (`SBXCTR_AGENT_BUILD`, `SBXCTR_BROKER_ENABLED`)

Consequences:
- Supersedes S2, S3, S5, S6, and S9 of `docs/spec-toml-config.md` and AD-35 for version 7
- A v6 `config.toml` warns once per old section; its keys must move by hand, which `CHANGELOG.md` lists

## AD-75 – Copilot review findings on PR #52, second round

Context:
- The re-review of `0564eed` reported 11 findings; with two earlier security findings, 13 were open

Decision:
- Fixed in version 7: a local `base_repo` inside `mnt-workspaces/` or `mnt-home/` is refused (agent-writable source); `config mounts --force` refreshes the ancestor; a non-empty agent `cap_add` fails the invariant check; a malformed `IMAGES.lock` record is an error
- Accepted as edge cases and listed in `docs/tech-debt.md`: bind-backed named volumes and `volumes_from` in a self-written shadow, a literal image in a shadowed `compose.yaml` with `images lock`, the `images.yaml` range fallbacks on API errors or a first publish, `update --rebuild` with a missing working folder or a concurrent lifecycle command, and a failed hash or `MANIFEST` write in `init`

Consequences:
- The invariant check guards against mistakes in self-written shadows only as far as listed; the agent itself can never write them (LY-05)

## AD-76 – a threat model as the yardstick for review findings

Context:
- Automated reviewers (Copilot, `/code-review`) report every theoretical path as a security finding
- Without a written threat model, each finding needed a new discussion; BUG-02 and BUG-08 of PR #52 differ only in how likely their setup is

Decision:
- `docs/threat-model.md` defines the system, assets, attacker, threats, and the out-of-scope assumptions, in the four questions of the Threat Modeling Manifesto, with STRIDE categories
- Security findings are triaged with its TM-06: out of scope when they need a TM-05 precondition; else SSVC (CISA decision table) decides between a fix now and a tech-debt entry
- BUG-08 (symlinked refs or objects inside a `.git` folder outside the project) needs a hand-made setup, so it is accepted as TD-21

Consequences:
- A change to a boundary, service, mount, or credential path updates `docs/threat-model.md` in the same pull request (TM-07)
- Reviewers can close a finding with a reference to TM-05 instead of a fix

## AD-77 – one output convention for all commands, after Docker Compose

Context:
- Version 7 had six output styles: `<PROG>: <what happened>` lines, diagnostics, the `ok`/`failed` words of `doctor`, the plan and `Result:` block of `init`, the `changed:` list of `update`, and passthrough output
- The plan of `init` listed every step before it ran and the `Result:` block listed it again, so each step appeared twice, and the plan lines said nothing about success

Decision:
- Each command prints one status line per object when its step ends (OUT-01 to OUT-03 of `docs/spec-cli.md`), in the form of Docker Compose: a glyph (`✔`, `-`, `!`, `✘`), the object, a capitalized status word, and details
  - elapsed times were part of the first version and are removed (O77): they differ between runs and rarely help
- Lines are only appended, as systemd does on its console; the `tty` mode only rewrites the working line of the current slow step, and `plain` never rewrites (OUT-04, AD-82)
- `init` prints no plan; `--interactive` shows the inputs and asks before any change; a failed step that later steps need stops `init`
- Diagnostics stay on stderr as `<PROG>: error: ...` and `<PROG>: warning: ...` (O106)
  - container tools have no common form: podman (`Error:`) and buildx (`ERROR:`) mark errors but do not name themselves, while docker and Compose mostly print the bare text
  - the program name stays, because `sbxctr` output mixes with the lines of these tools
- Check commands report problems as status lines on stdout
- Label lines align values after the colon, as `git log` does

Consequences:
- The message texts of earlier rules are replaced through the message map OUT-10; scripts that parse the old `<PROG>: wrote ...` lines must change
- Tests that match the old texts change with this rule

## AD-78 – the project name is a setting, and repos are independent of it

Context:
- The name came from the folder name without a leading `_`; the `_` dates from a layout where the repo lay next to the sandbox folder (AD-01)
- `init` cloned the repo into `mnt-workspaces/<name>/` and the agent always started there, so project, repo, and working directory had one name
- Compose tells projects apart only by name: tested with two folders of the same name, `up` in the second replaced the containers of the first, and `down -v` removed them, without a warning

Decision:
- `[project] name` in `sbxctr.toml` is the only source of the name; `init` always writes it (WS-07)
- The name follows the Compose rule, with at most 31 characters, so that `<name>.` in a container name has at most 32
- New project folders have no `_`; nothing is stripped from a folder name
- `init --repo` clones into `mnt-workspaces/<repo>/` and sets `[agent] working_dir` to it after a successful clone; without `working_dir` the container keeps the working directory of its image (WS-02, V7-14)
- The name has no environment variable: an exported one, left over in a shell, would point `up` or `down` in every project at the containers of one
- Before a command acts on containers, `sbxctr` compares the folder they were started from with the current one (CM-11)

Consequences:
- A project can be moved, renamed, or published without losing its name
- A copied project folder keeps the name of the original; CM-11 stops it until it gets its own name
- No migration: a project file without `name` is an error with a hint
- Supersedes the folder-name rule of AD-19 and the `working_dir` default of AD-74

## AD-79 – the Git identity of the agent is a choice, set with `git config --global`

Context:
- Only `compose.broker.yaml` set a Git identity, through `GIT_AUTHOR_*` and `GIT_COMMITTER_*`; without the broker the agent had none
- The broker does not need it: a token authenticates pushes, while the identity is needed only to create commits
- These variables override the identity in every repo, so a repo with its own work email got the wrong one

Decision (WS-08):
- `host` or `app`: `up` runs `git config --global` in the agent
  - for `host`, the values are what `git config --global` answers on the host; for both, a missing value is a warning, not an error
- You mount your own Git config: `sbxctr` leaves it alone and prints `Skipped`, because that file is then the place for your identity
- `none`, the default: `sbxctr` does not touch the agent's Git config; switching from `host` or `app` to `none` takes effect after `down` and `up`

Alternatives, tested in the agent image (Git 2.56.1):
- Environment variables: override the identity of each repo
- A file in `GIT_CONFIG_GLOBAL`: Git then ignores a mounted `.gitconfig`, aliases included
- `git config --system`: needs root in the container
- `git config --file ~/.config/git/config`: also works next to a mounted `.gitconfig`; rejected, because a mounted Git config is the place for the identity

Consequences:
- An identity in a repo's own `.git/config` wins
- With the default `none`, the agent cannot commit until a repo or a mounted Git config has an identity; Git says so itself

## AD-80 – the repos of the broker token are always listed by the user

Context:
- Without `gh_apps_token_repos`, the token covered the `origin` repo of `working_dir`; that assumed one repo per project
- A value in the user file applied to every project, so a new project could get a token for unrelated repos without a message

Decision:
- With the broker on, `gh_apps_token_repos` is required and allowed only in the project file, without an environment variable (CFG-10 of `docs/spec-gh-token-broker.md`)
- The other broker keys stay in both files: the App keys usually belong to one App, and `gh_apps_token_perms` is a policy with a default

Consequences:
- `up` and `config validate` name the missing key, also when the user file turns the broker on for all projects

## AD-81 – two checks for a snapshot that does not match `sbxctr`

Context:
- `sbxctr.sh` and `sbx-base/` are updated separately, so a new `sbxctr` can meet old base files
- Tested: when a compose file needs a variable that `sbxctr` no longer exports, `docker-compose config` fails and names the variable, but `sbxctr` hid that message

Decision:
- `up` and `config validate` warn when the release tag in `MANIFEST` differs from the `VERSION` of `sbxctr` (MF-06)
- A failing `docker-compose config` shows Compose's own message with the hint to run `update` (IV-05)

Alternatives:
- Only the version: a branch, a commit hash, and a fork have no comparable version
- Only Compose's message: an outdated file that still works stays unnoticed
- A higher `format` in `MANIFEST`: it describes how the file is written, which does not change, and someone would have to raise it by hand

Consequences:
- Nothing to maintain: tag and `VERSION` are equal by RL-01
- An outdated snapshot from a branch or a fork that does not make Compose fail stays unnoticed

## AD-82 – `--console` picks the output form, and the terminal form has a maximum width

Context:
- `--progress` named only one part of what it controls, and only commands with status lines took it
- Tables had no width limit: `config show` and `config validate` had lines of more than 120 characters

Decision (OUT-04, OUT-11 to OUT-14 of `docs/spec-cli.md`):
- `--console auto|tty|plain` and `SBXCTR_CONSOLE` replace `--progress` and `SBXCTR_PROGRESS`, without an alias
- The `tty` form uses the terminal width, from 80 to 120 columns; cells that do not fit are cut and marked with `...`, and one hint names `--console plain`, which shows everything
- Errors, warnings, and hints wrap instead, because a failed step may not fail the same way again
- A path is cut at its start: `sbxctr.sh`, `sbxctr`, and an alias in one long folder would look equal when cut at the end

Alternatives:
- `--color`, as in Git: names only the color
- `--output`: reads as a file or a data format
- A second option for cut cells, such as `--no-trunc` of Docker or `--full` of systemd: two options for one question
- `--console` is the name that [Gradle](https://raw.githubusercontent.com/gradle/gradle/v8.10.0/platforms/documentation/docs/src/docs/userguide/reference/command_line_interface.adoc) uses for the whole output style

Consequences:
- Scripts that pass `--progress` fail with a usage error; a leftover `SBXCTR_PROGRESS` has no effect
- `SBXCTR_CONSOLE=tty` in a shell profile also cuts output that a script captures; that is the choice of the user

## AD-83 – every warning has a hint, and `hints = "off"` drops it everywhere

Context:
- Warnings had no hint line, and `config validate` and `doctor` had the fix in their text, so the key `hints` changed nothing there

Decision (HN-01, HN-02, HN-07, and HN-08 of `docs/spec-layout-v2.md`; OUT-08 of `docs/spec-cli.md`):
- Every warning and every status line with `!` or `✘` has a hint line, directly below it
- One hint covers consecutive collected messages with the same fix, and unknown sections or keys of one file are one warning
- Hints never mention what an earlier version did: there is no backward compatibility, so only the current state counts
- Supersedes the parts of AD-68 and AD-77 that kept warnings and check commands without hint lines

Consequences:
- With hints off, a check says only what is wrong
- The warnings of a config file wait until the file is read; printing them earlier would need the `hints` key while that key is still being read

## AD-84 – `init` passes its values to the generator of the project file

Context:
- `init` replaced lines of the generated text by their exact start, such as `# base_repo = `, so any change of the template dropped its values without a message

Decision:
- The generator takes the values and writes these keys active; keys that stay commented out start with `#` without a blank (S13.5 of `docs/spec-toml-config.md`)

Alternatives:
- `yq`: adds the key as a new line and keeps the commented one; Homebrew and Debian ship two different tools under this name; and it accepts a duplicate key without a message

## AD-85 – `update` asks once, and images are locked by default

Context:
- The compose files use the major tag of the published images, and `pull_policy` is `missing`, so an image that exists on the machine was never replaced; new images did not reach existing projects, and nothing said so
- The major tag follows `main`, so a project on an older base could get images made for a newer one
- `sbx-base/` is pinned to a commit, but the images floated unless the user ran a separate command

Decision (CM-05, IM-04 to IM-08, and RL-10 of `docs/spec-layout-v2.md`):
- `update` changes files, `up` changes containers: `update` reports all changes of the base and the images, asks once, and then replaces `sbx-base/` and writes `IMAGES.lock`; `up` downloads and recreates
- The version of a locked default image is the `VERSION` file in `sbx-base/images/<image>/`, so base and images belong together
- `init` writes the lock right after it fetches the base; a project without a lock is asked, never locked silently, because the first lock changes the image name and so recreates every container, and files of the agent outside its mounts are lost
- Without a terminal, `update` changes nothing unless `--yes` is given, so that a script does not believe it has updated
- Digests come from `docker-compose config --resolve-image-digests`, which downloads nothing; Podman answers it from version 6.2, so 6.2 is the minimum for `doctor` and for locking
- The build date comes from the annotation `org.opencontainers.image.created`, which CI sets
- The command group `images` is gone, without an alias

Alternatives:
- `update` that only checks, with options that apply: an `update` that updates nothing surprises
- A question per part: a "no" to one of them leaves a new base with old images
- `skopeo`: reads digest and date in one call, but is one more required tool
- An `IMAGES` file with digests in the base: digests exist only after publishing, and a fixed base would never show a rebuild
- A second place for image overrides in `sbx-local/`: the key `image` in `sbxctr.toml` does this already

Consequences:
- Supersedes AD-58
- CI rebuilds only the versions named on `main`, so a project on an older base gets no later fixes of the packages in its images; updating the base brings them
- Ubuntu 26.04 ships Podman 5.7.0, so its users need a newer one, for example from Homebrew

## AD-86 – one form for all error output

Context:
- Warnings were orange and hints cyan, but error lines had no color
- Usage errors ended with a line `see '<PROG> help ...'` that was no hint: without color, and still there with `hints = "off"`
- Some errors held the step in their text and then printed the general hint, and the errors before the start had no hint at all

Decision (ER-01, ER-03, PR-04 to PR-06, and UP-10 of `docs/spec-cli.md`; HN-01 and HN-02 of `docs/spec-layout-v2.md`):
- Every error line is red, and every error has a hint line, also with exit 2
- A usage error with a step of its own shows only that step, as other errors do
- The text of an error says what is wrong, and the hint says what to do
- The hint of a failed isolation check never names `--unsafe`: the option turns the check off, and does not fix it
- The errors before the start stay without color and ignore `hints`, because no setting is read yet

Alternatives:
- Splitting an error text at more words after `;`: also splits texts such as `; nothing was changed`, and words that the user typed

Consequences:
- Supersedes the `see` line of AD-68 and AD-83
- Usage errors read the key `hints` from the user file

## AD-87 – `keep` copies to `sbx-keep/` and leaves the mounts alone

Context:
- Files of a container that no mount covers are lost with `down`, and with an `up` that recreates the container ([issue #65](https://github.com/bugrasan/sandbox-container/issues/65))
- The issue proposed a copy to `mnt-home/` that also enables the mount line
- Which files are worth keeping differs per project

Decision (KP of `docs/spec-cli.md`):
- `keep <path>...` copies to `sbx-keep/<service>.<time>/<path in the container>`; every run writes a new folder, so nothing is replaced and no backup is needed
- It changes no mount; it prints the steps that mount a copy
- A mounted path is refused, because its files are not lost with the container
- A running container is copied with a warning, not stopped or paused
- `--service` works as in `exec`; `broker` is allowed with a warning, because its `/tmp` holds the token

Alternatives:
- Copy to `mnt-home/` and enable the mount: needs rules for existing targets, backups, and a rollback of the mounts file
- Pause the container during the copy: still no clean state for a program that is writing, and a failure could leave it paused
- Copy the rest when a path contains a mount: the copy would look complete and is not

Consequences:
- Differs from the text of issue #65
- Copies stay until you delete them, and can hold credentials
- `proxy` and `broker` have a read-only file system, so only their `/tmp` holds files worth keeping, and only while they run

## AD-88 – `sbxctr` is one Rust binary

Context:
- `sbxctr.sh` had 6677 lines of Bash with parsers of its own for options and TOML
- It needed Bash 4.3, util-linux `getopt`, `jq`, `sha256sum`, and on macOS the GNU tools

Decision:
- Version 10.0.0 is a Rust program with the same commands, texts, files, and exit codes; the bats suite is the spec, and `docs/port-map.md` lists where each function went
- `sbxctr.sh` stays unchanged as the reference until version 10.0.0 is released; `SBXCTR_BIN=$PWD/sbxctr.sh bats tests` runs the suite against it
- Crates do what the script did by hand: `clap` (options), `toml_edit` (config), `serde_json` (compose config), `sha2`, `similar` (diffs), `rustyline` (prompts), `signal-hook`, `tempfile`, and `jiff` (time)
- Host programs run with an argument list, never through a shell, and `unsafe` code is forbidden
- The clock, the version, and `uname` of the tests come from the feature `test-hooks`, which no release has
- `doctor` no longer checks `jq`, `sha256sum`, and the GNU tools; Bash 4 is optional, because only the command `test` needs it, and so is the GNU `find` on macOS

Alternatives:
- Go: also one binary, but with weaker checks at compile time
- A port in steps with both programs in one command: two parsers of the same files, for a program that one person maintains

Consequences:
- Supersedes AD-27, and the Bash part of MAC-01, MAC-02, and MAC-04
- Tests of things that only Bash has, such as `getopt` and sourcing, skip for the binary (`script_only`)
- New supply chain: the crates in `Cargo.lock`; `cargo deny` checks advisories, licenses, and sources

## AD-89 – the App key goes through a pipe, not a FIFO

Context:
- The script made a FIFO in a temp folder, so that it could end `age` and `docker-compose exec` one by one on a signal
- That needed a cleanup, a warning when the cleanup failed, and two tests

Decision:
- The binary starts both programs itself and connects them with a pipe; the key never has a name in the file system
- INT, TERM, and a failure still end both programs, stop the broker, and give the same exit status

Consequences:
- The FIFO inside the broker container stays (KEY-04)
- A run with a real Podman and a stub of `gh-app-token` received the key unchanged

## AD-90 – completion stays a hand-written script

Context:
- `clap_complete` can generate completion scripts from the definition of the options

Decision:
- Keep the shell code of the script in `src/completion/`

Why:
- The suite pins its behavior: base files and shadows as candidates, aliases, and an fpath file for zsh
- The generated scripts cover none of these; the dynamic engine of `clap_complete` was not tried

Consequences:
- A new option must be added in `src/cli.rs` and in `src/completion/`

## AD-91 – releases carry one binary per target

Context:
- `cargo-dist` builds and publishes binaries, but reads the version from Semantic Versioning tags; tags here were `v<n>` (AD-62) when this was decided

Decision (RL-01 and RL-03 of `docs/spec-layout-v2.md`):
- `release.yaml` builds with plain `cargo` for `x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl`, and `aarch64-apple-darwin`, each on a runner of its own architecture
- The assets are `sbxctr-<target>` and `SHA256SUMS`
- `Cargo.toml` holds the version (AD-94), with `-<tag>` for a tagged build

Consequences:
- The Linux binaries are static, so they run on every distribution
- The macOS binary is not notarized; Gatekeeper is expected to block it after a browser download, but not after `curl` (untested)
- `install` still writes `sbxctr.sh` and the link `sbxctr`, so an update replaces the old script

## AD-92 – text that is not valid UTF-8 is refused, not changed

Context:
- The script passed the bytes of arguments, file names, and the mounts file on as they were
- The binary works with text in UTF-8, and a silent replacement of other bytes would name another file

Decision:
- The command words of `exec` are passed on byte by byte
- Any other argument that is not valid UTF-8 is a usage error (OP-13)
- `config mounts` refuses a mounts file that is not valid UTF-8, because it writes the text back, and skips such a name in `mnt-home/` with a warning

Consequences:
- `keep` cannot copy a file by a name that is not valid UTF-8; copy its folder instead
- Files that are only read, such as `config.toml`, may hold other bytes in comments

## AD-93 – a project in the mounted folders of another project is refused

Context:
- The nearest `sbxctr.toml` above the current folder wins, and the agent can write one into `mnt-workspaces/`
- `sbxctr` run there used the compose files and the `acceptance.sh` of the agent on the host

Decision:
- A project in `mnt-workspaces/` or `mnt-home/` of a project above it is refused (CM-01); its files are not read
- Commands that need no project, such as `config show`, run as outside a project
- There is no option to allow it: move such a project out, or work on it inside the container

Consequences:
- `sbxctr` run anywhere else in `mnt-workspaces/` still finds the outer project
- A `mnt-workspaces/` that is a symlink to another place is not covered: such a setup is built by hand (TM-05)

## AD-94 – versions are Semantic Versioning from 10.0.0 on

Context:
- The versions until 8 are whole numbers with tags `v<n>` (AD-62), which Cargo and most release tools do not accept

Decision:
- The Rust binary is released as `10.0.0`; there is no version 9
- A release tag is the version in `Cargo.toml`, without a `v`; it is also the default `base_ref`
- The release workflow of AD-91 stays, although `cargo-dist` would accept these tags now
- `--version` prints `sbxctr version 10.0.0, build <commit>`, as `docker --version` does; `build.rs` reads the commit from Git

Consequences:
- The tags `v4` to `v8` stay, and MF-06 compares `v<n>` as `<n>.0.0`
- The commit of a build with uncommitted changes is the last one, without a mark

## AD-95 – the proxy image can intercept TLS and add tokens

Context:
- In the coming isolation design (11.0.0), the proxy decrypts the traffic, checks the allowed hosts, and adds the real tokens, so that the agent holds none
- Debian's package `squid` uses GnuTLS: it cannot intercept TLS, and it accepted a forged server certificate and one for another host name
- `podman exec` does not work in a microVM (krun), and Squid cannot open `/dev/stdout` there

Decision:
- The image has `squid-openssl`, which refuses both certificates; its major version is 2
- `proxy-start` is the `CMD`, not the `ENTRYPOINT`: it creates the certificate database in `/tmp` and becomes Squid; `compose.yaml` and `proxy-restart` run their own command, as before
- Tokens reach the proxy with `podman volume import <volume> -`, through a pipe into a volume of type `tmpfs`, which the proxy mounts read-only at `/run/tokens`
- The volume holds one file `tokens`, with the full header per host and `end` as last line; `proxy-token` passes the header on, so a new kind of login needs no new image:

  ```text
  api.anthropic.com Authorization: Bearer <token>
  github.com Authorization: Basic <base64>
  end
  ```

- Only the headers `Authorization` and `X-Api-Key` are possible, and only exact host names; a bad line or a missing `end` means no token for any host, and Squid refuses the request
- Squid writes its access log to a file in `/tmp/log` and to stdout, each with `on-error=drop`; Squid takes only one `cache_log`, so that is a file, and `-d 1` prints the same messages to stderr

Rejected:
- Tokens through the standard input of the proxy: Podman closes it when the first sender ends, so a second token needs a restart
- `podman cp`: it cannot write to a folder in memory of a gVisor container
- A folder below `$XDG_RUNTIME_DIR`: every program of the host user can read it

Consequences:
- No token is on disk, and a program of the host user gets `Permission denied` for the volume; `podman unshare` still reaches it, as the host user is trusted (TM-05)
- The tokens survive a restart of the proxy; after a stop they are gone. An import while the proxy is stopped has no effect and reports no error, so the proxy must run first
- The helper knows only the host, so a `squid.conf` with tokens must first refuse requests without TLS (`http_access deny !CONNECT !https`); else `http://<host>/` would send the token unencrypted
- Besides `/tmp`, `/dev/shm` must be writable: without it, Squid does not start
- The file in the archive belongs to user 13; with `--userns keep-id:uid=13,gid=13`, which only krun needs, to user 0 of Podman's namespace
- While a new file arrives, a request can be refused for a moment
- In krun, the token helper needs `--annotation krun.use_passt=1` and `passt` on the host: Squid connects to such a helper over TCP on the loopback address, which fails with the default network of krun. A new token is seen there after up to 5 seconds
- The three runtimes container, gVisor, and krun were checked by hand with this image; `tests/live/proxy-image.bats` covers the normal container
- The log file is in memory and has no size limit yet
- The new `squid.conf` comes with a later change; until then only `tests/live/proxy-image.bats` uses interception and tokens

## AD-96 – images and PR tests from `feat/rust-port`

Context:
- The Rust work stays on `feat/rust-port` and is not merged into `main`, the default branch; its releases are tagged there
- `images.yaml` published only from `main`, so a new image of the Rust work would never be published
- `gh-test` took its scripts from the default branch, and those do not build the Rust binary

Decision:
- `images.yaml` publishes from `main` and from `feat/rust-port`; the first run of a branch checks the changes since it left `main`
- `main` owns the tags of its major versions: `feat/rust-port` publishes an image only when its major differs from that on `main`, so an image that changes there gets a new major version
- `gh-test` takes its scripts from the branch of the workflow; for a PR against `feat/rust-port`, start it by `workflow_dispatch` on that branch
- Trust is unchanged: a dispatch needs write access, and the scripts come from a branch of the repo, never from the PR head

Consequences:
- A comment `/gh-test` still runs the scripts of `main` (GitHub rule)
- The weekly rebuild runs only on the default branch (GitHub rule), so the images of `feat/rust-port` get fixes of their base images only by a dispatch: `gh workflow run images.yaml --ref feat/rust-port`
- Amends G7 of AD-26

## AD-97 – `sbxctr` makes the containers itself, with the Podman CLI

Context:
- Version 11 runs the agent in a container, in gVisor, or in a microVM; the API that compose uses ignores the runtime, the CLI honors it
- Compose files that a user can shadow needed a check of the merged result, a way around that check (`--unsafe`), and an entry format that compose applied unchecked

Decision:
- `src/container.rs` holds the settings of both containers, and `podman create` gets them as arguments; no file can change them (IV-01)
- `podman inspect` must show these settings before a container gets its name; else it is removed (IV-02)
- Labels name the project, the role, and a hash of the settings and the image ID; `up` makes a container new only when the hash changed
- The home mounts are the list `[agent] mounts` in `sbxctr.toml`, with source and target; `config mounts` maintains it
- The proxy keeps an unprivileged UID on the host; only the agent is mapped to the user
- The digest of an image comes from Podman's API socket, asked with a few lines of Rust instead of a new host program or a crate with an async runtime
- The token broker is switched off: its Rust code and its tests are gone, and tokens come back as a function of the proxy (AD-95)
- There is no migration: old compose files, `[broker]`, and containers of version 10 get no special treatment

Rejected:
- Docker-compatible API: ignores the runtime
- A temporary link between agent and proxy until Isolation 03: work for a state that is never released

Consequences:
- The host needs neither `docker-compose` nor `age`
- Between Isolation 02 and 03 the agent has no network, so this state is not for use
- `up --unsafe` is gone, as there is nothing left to skip
- A container of another tool with the name `<name>.agent` or `<name>.proxy` makes `podman create` fail; `sbxctr` does not touch it
- `socat` leaves the proxy image (2.1.0); the agent image keeps it and the client of the broker until its next version, because `main` owns the tags of its major version 1 (AD-96)
- Replaces AD-02, AD-17, AD-21, AD-33 to AD-39, AD-56, and AD-72 as far as they concern compose and the broker

## AD-98 – one CA per host user, in plain files

Context:
- In the coming isolation design (11.0.0), the proxy decrypts HTTPS, so it signs certificates with a CA that the agent trusts
- Squid runs as user 13 without `keep-id`, so on the host it is another user and cannot read a file of yours with mode `0600`
- The traffic between agent and proxy holds only dummy tokens, and nothing but the agents trusts this CA
- Since December 2026, P-256 is no longer recommended for a CA: [Chrome](https://blog.google/security/keeping-https-connections-safe-in-chrome/) drops public CAs with it on 2027-03-15, and [Go](https://go.dev/blog/go-256ecc-pqc), so also `gh`, can refuse it and may do so by default later

Decision:
- `sbxctr config ca` makes one CA per host user, for all proxies, in `~/.config/sbxctr/ca/`; `--replace` makes a new one
- `ca-key.pem` has key and certificate and is for the proxy; `ca.pem` has only the certificate and is for the agent; both are mounted read-only
- The files have mode `0644`, and the folder has `0700`: no other user of the host gets through the folder, and user 13 reads the mounted file, because a mount starts below the folder
- Both files are overwritten, never renamed: a mounted file stays the old one after a rename
- The key is ECDSA P-384, made with the crates `p384` and `x509-cert`; the CA can sign hosts, but no other CA
- It is valid for 100 days; from 30 days left on, `up` and `start` ask for a new one and `exec` warns; an expired one stops `up` and `start`
- `--replace` restarts the running proxies that use this CA; a label names its folder
- The certificate names only `sbxctr CA`, because the agent sees it
- In the agent, `ca.pem` replaces `/etc/ssl/certs/ca-certificates.crt`, so the tools of the agent accept the certificates of the proxy; the single files of the public CAs in `/etc/ssl/certs/` stay; four variables name this file, each for a tool that needs it:

  | Variable | Needed by |
  |---|---|
  | `NODE_EXTRA_CA_CERTS` | Node |
  | `REQUESTS_CA_BUNDLE` | Python `requests`, which has a list of its own |
  | `SSL_CERT_FILE` | `curl` and Python in images with other paths, such as Red Hat |
  | `GIT_SSL_CAINFO` | `git` in such images |

Rejected:
- The key in a volume in memory, as the tokens (AD-95), or in `podman secret`: more parts, for a key that protects no secret
- `keep-id` for the proxy: a way out of the container would then have your rights
- RSA: 1.1 ms (2048 bits) and 2.7 ms (3072 bits) for a signature on the development host, against 0.4 ms with P-384
- The program `openssl` on the host: one more program to install, and macOS has another one
- A crate with C code, such as `ring`: the static builds would need a C compiler for their target

Consequences:
- The backlog asked for mode `0600` of the key; `0644` in a folder with `0700` protects it the same way, as long as the folder keeps its mode, so `sbxctr` refuses an open folder
- Squid reads the key only at its start, so a new CA needs a restart of the proxy, but no new container; in the agent, programs that already run must start again
- `squid.conf` needs `sslproxy_cert_sign_hash sha384`: with the default SHA-256, `gh` fails with the strict setting of Go (`GODEBUG=tlsauth=no256ecc`)
- Squid copies the key identifier of the server into its certificate, and Python 3.13 refuses one without it; only test servers lack it
- A crash or a full disk while a file is written can damage it; `--replace` repairs that
- Nobody should add this CA to the trust store of a host or a browser: there, its key would be worth stealing
- `tests/live/ca.bats` checks `curl`, `git`, `gh`, `claude`, Node, and Python of the unchanged agent image, and an image of Red Hat
- `sbxctr` has no service in the background: a sandbox that runs until the CA expires loses HTTPS until `config ca --replace`
- Until Isolation 05 is complete, `sbxctr` mounts a `squid.conf` that does not decrypt, so the agent sees the certificates of the real servers. The usual tools accept them, as they also read the single files in `/etc/ssl/certs/` or a list of their own (checked with `curl`, `git`, `node`, `python3`, `gh`, and `claude`)

## AD-99 – the proxy image holds the Squid rules and the default hosts

Changed by [AD-104](#ad-104--an-enabled-credential-file-opens-its-hosts-and-nothing-else-is-open): there are no default hosts any more.

Context:
- To allow one more host, a user had to copy `sbx-base/squid.conf` and edit Squid rules
- The new `squid.conf` depends on the scripts of the image (AD-95), and a file that is fetched on its own can be of another version
- An earlier plan fetched only `squid.conf` from raw GitHub, with a format number in the file; it needed an HTTP client with TLS in the binary

Decision:
- `/config/squid.conf` and `/config/allowed-hosts` are part of the image from 2.2.1 on (2.2.0 cannot start: its folder `/config` is not readable for Squid); without a mount except the CA at `/ca/ca-key.pem`, the image is a complete setup. `IMAGES.lock` pins them together with Squid
- `sbxctr` fetches neither; it mounts a file over them, read-only, only when the user changes something:
  - `allowed_hosts` in `[proxy]` replaces the list of the image, and `allowed_hosts_file` takes it from a file; `sbxctr` writes `sbx-local/allowed-hosts`
  - `squid_file` replaces `squid.conf`; the user is responsible for its rules. The proxy gets a copy, `sbx-local/squid-in-use.conf`: a restart reads a mounted file again, and would use an edit that nobody checked
- A wrong value of these keys, or one of them in the wrong section, stops `up`, as the list of the image can be wider than what the user wrote. An empty list is a value, and allows no host
- The agent must not be able to write the user's files, also not through a symlink on the way, and also not the agent of another project
- Before the running proxy changes, Squid reads the new files in a container without network. The hash of the container covers their contents, so a changed host makes a new proxy
- A file to mount over holds only names, never Squid rules: a rule at the wrong place can open the sandbox. Who needs other rules replaces the whole `squid.conf`
- Another path or format of these files needs a new major version of the image: a mount that misses its place would leave the default hosts in use without a message
- `squid.conf` ends the TLS connection of the agent and opens a new one that is checked with the public CAs. It refuses, in this order: ports other than 443, requests without TLS, hosts that are not in the list, and private addresses, also for an allowed name. A comment marks the place for the token rules
- `sbxctr` checks each host and always writes the file for Squid itself: Squid accepts a URL without a message and never matches it, and it stops on a host that another entry covers (`.a.org` and `a.org`)
- WebSocket connections to allowed hosts work (`http_upgrade_request_protocols`); by default, Squid drops their `Upgrade` header. The rules apply to the request that opens one; the log has this request, not what follows. An allowed host can get any data over HTTPS anyway, so blocking them would protect little
- The log has time, client, status, size, method, and URL without the query string; no headers. Connections without a request, such as the health check, are left out
- The log folder `/tmp/log` gets a file system of its own in memory, with 16 MB. When it is full, Squid drops new lines there, the lines on stdout go on, and `/tmp` keeps its space for certificates

Rejected:
- The fetch from raw GitHub: another trust path, and an HTTP client with TLS in the binary, for a file that must fit the version of the image
- An include for own Squid rules: their effect depends on the place, and `squid.conf` as a whole can be replaced

Consequences:
- `update` shows a new version of the image, not the changed rules; `CHANGELOG.md` names a change of the rules or of the default hosts
- A project without its own list gets the default hosts of its image, so a new image can change them
- Tools that accept only the certificate of their vendor, or that need HTTP/2, fail, as the proxy decrypts every connection
- A host in the LAN, or an open proxy, needs an own `squid.conf`; the examples for both in `sbx-base/squid.conf` are gone with that file
- `tests/live/squid-conf.bats` checks the rules with stub servers
- An image without these files, such as 2.1.0 in an old `IMAGES.lock`, stops `up` with the hint to update the images

## AD-100 – an internal network connects each agent to its proxy

Context:
- A Unix socket on a volume, as until version 10, does not work with a microVM; a network works with a container, gVisor, and krun
- Agents on one network reach each other
- Without a fixed address, a restarted container can get another one
- **Any container of the host reaches the proxy over a normal network** (tested 2026-12-31), and would later use its tokens

Decision:
- `src/network.rs` makes two networks per project: `<name>.agent` with `--internal --disable-dns`, and `<name>.proxy` with `isolate=strict` as the way out of the proxy
- Both containers have a fixed address in `<name>.agent`, the second and the third of the subnet, so none takes that of the other
- The proxy also has a fixed hardware address there, `02:42` and the four bytes of its IP address (2027-01-01). A new proxy got another one before, and by chance a running agent kept that of the old proxy: it could not connect for 20 seconds and longer (found with a live test, in about one of four tries under load). In gVisor this happened each time
- Podman chooses the subnets; `sbxctr` reads them back, and has no setting for them
- `podman network inspect` must show these settings before a container uses a network, as with the containers (IV-07)
- The health check asks the name of the proxy, which stands for its addresses in the networks, never for the loopback address

Rejected:
- `isolate=true`: a network without this option still reaches the proxy (tested)
- Squid listens only on the internal address: its file would need the address of each project

Consequences:
- Podman avoids its own networks and the interfaces of the host, but not a network behind a route, such as a VPN. Squid denies private addresses, so this matters only for a host in `acl lan`
- When the host changes its network, all containers must be stopped and started: [TD-26](tech-debt.md#td-26--containers-can-lose-the-internet-when-the-host-changes-its-network)
- The listener of the broker on port 3129 stays in `squid.conf` until the new file of AD-99

## AD-101 – the TOML library reads the whole config file

Context:
- `sbxctr` gave `toml_edit` one line at a time and refused a part of TOML: dotted and quoted keys, inline tables, and strings of several lines. That was the subset that the Bash script could read (AD-20)
- One wrong line was a warning, and the command went on with the default of its key. For a key such as `allowed_hosts`, the default can be wider than what the user wrote

Decision:
- `toml_edit` reads the file as a whole, and everything that TOML allows is accepted
- A file that is not valid TOML stops each command that reads it, with file, line, and the reason of the library
- An unknown section or key, and a value of a wrong type, stay a warning, and the other settings stay (AD-08)

Consequences:
- `down`, `stop`, and `ps` also need a valid file, as the project name comes from it
- A section or key that appears twice is an error, no longer a warning
- `config validate` reports only the first syntax error of a file, and skips the project checks for a broken `sbxctr.toml`
- Replaces the subset of AD-20, and amends AD-08 for malformed lines

## AD-102 – the proxy gets the credentials of the user, and files say where they go

Changed by [AD-104](#ad-104--an-enabled-credential-file-opens-its-hosts-and-nothing-else-is-open): an enabled file also opens its hosts.

Context:
- The proxy image can add a login to a request (AD-95), but nothing gave it one
- Which host needs which header differs per provider and per tool: GitHub takes `Basic` for `git` and `Bearer` for its API
- Some tools need more than a login in the proxy: a dummy in a variable, often with the right prefix, or a setting. Claude Code asks for a login at its first start, although `CLAUDE_CODE_OAUTH_TOKEN` is set, until `~/.claude.json` has `hasCompletedOnboarding`
- There can be 20 to 30 of them, so a list in the config is hard to manage
- Docker Sandboxes and nono have one definition per service, with a header and a format; the kits of Docker also run scripts in the sandbox

Decision:
- A credential is an optional user and a secret; the word "token" is not used, as a password is one too
- One file per form of login says which hosts get which header; it holds no secret and can be shared. `sbxctr` knows no provider itself: the repository has the files in `credentials/` (`credentials-config/` until AD-108)
- Links in `credentials.enabled/` switch files of `credentials.available/` on, as in `sites-enabled` of Apache; the config has no list
- The secrets are in one `age` file. `cred set` writes it; `age` asks for the passphrase or key itself, on the terminal
- A credential file has a format string, no Squid rule: a shared file could open the sandbox with one (AD-99). It never allows a host. `format = 1` lets an older `sbxctr` refuse a newer file
- `podman update` sets the dummy variables: new sessions see them at once, and the agent container stays (tested). They are not in `podman secret`, as they are none
- What a variable cannot do, a script does. It comes through the pipe of one `podman exec`, which also removes it: `podman cp` leaves it behind when `sbxctr` is interrupted, and cannot write to a folder in memory in gVisor
- The volume of the proxy gets a second file, `source`, with a hash of the `age` file and the credential files. `sbxctr` reads it back with `podman volume export`: so a second `up` asks nothing, and credentials that did not arrive are found. It disappears with them
- The volume has the options `uid=13,gid=13`: without them, the proxy cannot read a credential that is sent after a stop and a start (tested)
- The helper compares three names: the host of the request, that of `CONNECT`, and that in TLS. Squid sends a request to the server of its tunnel, also when `Host` names another host, so the credential reached another allowed host with `CONNECT` for that one (found and tested 2026-12-31)
- Squid refuses a second `CONNECT` inside a tunnel: it passed on what followed without a look, also a login of the agent (found and tested 2026-12-31)
- Squid refuses `TRACE`: a server can answer it with all headers of the request, also the login
- `age` asks before a container changes: a wrong passphrase must not take the credentials from a running agent
- Without a credential, Squid answers 403 with a page that names `sbxctr up`
- Proxy image 2.3.0 renames the parts of AD-95: `proxy-credential`, `/run/credentials/credentials`

Rejected:
- `podman secret`: not encrypted on the disk. `podman exec` for the secrets: not possible with krun
- A list of the enabled credentials in the config, and definitions inside the binary: the first plan, dropped by the user
- One dummy value for all: tools check the prefix of a token
- A question at each `up`, and a file on the host that remembers what was sent: the first is tiresome, the second can be wrong

Consequences:
- `age` is needed again on the host, but only with an enabled credential
- A login inside the agent never works, for no host and no tool, also without credentials; a credential file can bring it back for a tool with a fixed login
- The agent can use a credential for all that it allows
- All projects share the enabled credentials, unless a project has its own proxy (AD-103)
- An own `squid_file` needs the credential rules of the image; `up` checks only that it reads `/config/credential-hosts`
- A script needs `podman exec`, so krun does not support scripts
- The key `hasCompletedOnboarding` is not in the documentation of Claude Code that was checked; a new version can need another script
- Without a secret for an enabled credential, `up` stops; a proxy that lost it refuses the whole host, also requests that need no login
- Users copy the credential files by hand until `cred install` exists (issue #111)
- `tests/live/credentials.bats` and `tests/live/squid-conf.bats` check the way of a credential with real programs

## AD-103 – all projects share one proxy

Context:
- The proxy holds the credentials of the user (AD-102); with a proxy per project, each `up` would ask for the passphrase
- Agents on one network reach each other, so each agent keeps a network of its own (AD-100)

Decision:
- `mode` in `[proxy]` is `shared` (default) or `dedicated`, in both config files; the project wins
- The container and its way out are `sbxctr.shared.proxy`; no project can have this name, because of the dot. The proxy joins the network of each agent, at the address that this agent knows
- Its settings come only from the user file. A project or a variable of the environment that sets one is an error that names `mode = "dedicated"`; else the projects would change the proxy in turns, and one could open it for all. It cannot be built
- `up` and `start` start it or connect it. `stop` and `down` stop it when no agent that is connected runs any more, so the credentials leave the memory; `down` removes it when no project is connected any more. Podman knows both, so `sbxctr` keeps no list
- A lock over all projects (`flock` on `~/.config/sbxctr/proxy/`) protects the container, its networks, and its files. `up` and `start` hold it until the agent runs, so that no other command stops the proxy in between. It comes after the lock of the project, and is never held during a question or a pull
- The networks of the agents are not in the hash of the settings, so a new project never makes the proxy new
- Other settings, or another image, need a new container. While agents of other projects run, `up` asks first; without a terminal, or with "no", the old proxy stays, with a warning. `proxy-restart` does it without a question
- No `IMAGES.lock` pins its image, as this file belongs to one project. The image on this machine applies; `update`, and an `up` that starts the proxy, look for a newer one with the same tag and ask before they pull it
- The proxy does not forward packets between its networks: `net.ipv4.ip_forward=0` is set, not assumed
- Credentials: the shared proxy has those of the user (AD-102). `up` asks for the passphrase before it takes the lock; when the proxy has them already, the next project is not asked. A new secret goes into the running proxy at once, but other hosts with a credential are another setting, so they need a new container and the question
- A project with its own proxy has its own credentials: `sbx-local/credentials/` and `sbx-local/credentials.age`. It gets those of the user only when its own `sbxctr.toml` or the environment names their `folder` and `age_file`; these keys in the user file do not count for it, as they stand for the shared proxy
- `start` stops when `mode` has changed since the containers were made: the credentials follow the settings, and must not reach the other proxy

Rejected:
- An image lock for the shared proxy: a second file with its own rules, for an image that changes only after a question
- To make the proxy new without a question: `up` in one project would end the requests of the others
- A list of the projects that use the proxy: after a crash it would be wrong

Consequences:
- Two projects come and go without an effect on the open connections of a third (tested with a running download)
- Making the proxy new takes up to 20 seconds, as Squid waits 15 seconds for open connections; the agents keep running, and use the same address afterwards
- After "no", a host that was removed from the list stays reachable until `proxy-restart`
- All agents of the shared proxy can use the same hosts and the same credentials; who needs others takes `mode = "dedicated"`
- They also share its speed, and its log, which only you can read
- The limit of TD-26 affects all projects together
- `tests/live/shared-proxy.bats` checks this with real containers; only a build with `test-hooks` can use another name for the proxy, so that a test never touches yours

## AD-104 – an enabled credential file opens its hosts, and nothing else is open

Context:
- The proxy image had about 20 default hosts, and a credential file could not allow one (AD-102). A list of the user replaced the default as a whole
- `gh` sends the files of a release to `uploads.github.com`, which was not in the default list: one more host meant a copy of all others
- With 20 credentials of two hosts each, a user would keep 40 hosts in the config by hand. An enabled credential whose host is blocked has no use
- A disabled credential left its hosts open

Decision of the user (2027-01-01):
- No host is open by default. The list in the proxy image is empty (2.4.0), so a mount that misses its place blocks everything. `sbxctr` always mounts its own list, also an empty one: an older image in `IMAGES.lock` still has the old default
- An enabled credential file opens its hosts, and a disabled one closes them with the next `up`; its secret stays in the `age` file
- The open hosts are `allowed_hosts`, or `allowed_hosts_file`, together with the hosts of the enabled files. `sbxctr` computes them each time and writes them into no config file, so nobody has to remove them there
- A file with `[allow]` instead of `[inject]` opens hosts without a login: for downloads, npm, or VS Code. Such a file is named `<name>-no-cred` by custom; it can have domains with all their subdomains, and needs no `age`
- Each file has exactly one of the two sections. Else a login that lost its section would open its hosts without one and without a message
- The same host with and without a login is no conflict: it gets the login
- `cred enable` shows the hosts that the file opens

The first files:
- `github-git` and `github-api` have a secret each, so that both can be tokens with different rights. `git` needs `Basic` with the user `x-access-token`, the API `Bearer`
- `github-no-cred` has the hosts of downloads. GitHub answers with a link to them that is signed already; with the login, the token would go to two more hosts, and a storage server can refuse a request that has both
- `claude-api-key` has a script: Claude Code asks whether to use `ANTHROPIC_API_KEY` and suggests no, until `~/.claude.json` has the last 20 characters of the key in `customApiKeyResponses.approved` (tested with 2.1.358)
- No file for Copilot: the proxy removes its login (AD-102). No file for the logs and artifacts of GitHub Actions: they are on changing hosts below `.blob.core.windows.net`, which would open the storage of everybody at Azure
- The agent image 2.0.0 has no client of the former broker, no wrapper for `gh`, and no credential helper of the system any more. It does not install `socat`, which the base image has anyway

Rejected:
- A second list of hosts inside of a file with a login: one file would then do two things, and npm or VS Code would still need another way
- Default hosts that a disabled credential blocks: a list of blocked hosts that overrides `allowed_hosts` is hard to follow

Consequences:
- Replaces the default hosts of AD-99, and of AD-102 the rule that a credential file never allows a host
- A new sandbox reaches nothing until you enable a file or set `allowed_hosts`; the files of `config gen` show hosts of common tools as a comment
- A credential file of somebody else can open a host and send it your secret. `cred enable` is the barrier: read the file before, and the hosts that it shows
- `gh release download` needs two files, `github-api` and `github-no-cred`
- `sbxctr test` skips the checks of an open host (AT-01, AT-16) when `api.github.com` is not open
- `cred enable` and `cred disable` take several names and ask once (issue #120): with one question per file, 20 files are 20 questions
- `cred disable` makes the running proxy new at once, as a login that is taken away must not work any more; an enabled one can wait for `up`. It asks first, because that ends the open connections of all agents of the proxy
- The credentials go with the old container, so `sbxctr` reads them from its volume before, drops those of the disabled files, and sends the rest to the new one: a passphrase for taking something away would be a reason not to do it. They keep the mark of what they were made from when they were not up to date, so that the next `up` asks `age`. The volume also holds the name of the file for each login: two files can have a login for the same host, such as `claude` and `claude-api-key`

## AD-105 – `gh-test` runs chosen tests, and macOS in two cells

Context:
- On 2026-12-31, a full run took 14 min because of macOS, and 10 of 23 runs failed; after each fix, all tests ran again
- The 4 runs with a real failure in the code or its tests showed it in the Linux unit cell too
- `gh-test` recorded no time per test, so nobody knew the slow ones

Decision:
- The input `tests` chooses files of `tests/` and `tests/live/`, and the end-to-end test. Such a partial run has its own comment and the status `gh-test-partial`
- A full run on the final state, with macOS, stays the condition for a merge (`CLAUDE.md`)
- A full run leaves out `broker`, `ci-scripts`, and `gh-test` when the PR changes nothing that they check
- macOS runs in two cells, which share out the files by their number of tests
- `bats --timing` records the time of each test, and the report shows the slowest

Rejected:
- A map from source files to test files, for an automatic choice: a wrong entry skips tests without notice; decided again with the measured times ([#72](https://github.com/bugrasan/sandbox-container/issues/72))
- A cache of the crates: most of the build time is `sbxctr` itself

Consequences:
- A side effect on a file that nobody chose shows up only in the full run before the merge
- A problem of macOS shows up late, and can cost another run
- Two macOS cells install and build twice, for about 2 more minutes of runner time

## AD-106 – gVisor as a choice for agent and proxy

Context:
- A normal container shares the kernel of the host, so a bug in this kernel is a way out of the sandbox
- All points below were tested on 2027-01-01 with `runsc` release-20261230.0 and rootless Podman 6.2.1

Decision:
- `isolation` in `[agent]` and `[proxy]` is `container` (default) or `gvisor`; each pair of them works
- `sbxctr` never falls back to a normal container: it checks the runtime before any change, compares it in `podman inspect`, and looks at the program of the main process after each start
- `sbxctr` passes `ignore-cgroups` and `overlay2=none` to `runsc` at each start. Without the first one, rootless `runsc` does not start; without the second one, a stop deletes all changes of the agent outside its mounts
- A shared proxy in gVisor is made new for a new agent, with all networks. `podman network connect` reports success and shows the address, but the running proxy has no such interface. `up` asks before it interrupts other agents, and stops with "no" or without a terminal, as this agent would have no way out
- `up` has one option per question: `--allow-proxy-restart` and `--allow-proxy-pull`. They allow something, and order nothing
- The variables of credentials are set when the agent is made, and `keep` needs a stopped agent

Rejected:
- One `--yes` for both questions of `up`: who wants a new image does not always want to interrupt others. `apt` replaced its `--force-yes` with single `--allow-…` options too
- A wrapper around `runsc` and an entry in `containers.conf`: restarts after a crash would work, but each user must set up the host first
- `--cgroups=disabled` instead of `ignore-cgroups`: Podman then passes an option to `runsc` that only `crun` knows
- The annotation `dev.gvisor.spec.rootfs.overlay` instead of `overlay2=none`: it needs the path of the root file system, which is not known yet
- `tar` inside a running agent for `keep`: the host would unpack an archive that the agent made

Consequences:
- After a crash, a container in gVisor stays stopped until `up` or `start`; `podman start` by hand fails
- Changed variables of a credential make the agent new; this and `keep` are to be looked at again ([#125](https://github.com/bugrasan/sandbox-container/issues/125))
- `stop` and `start` keep the connection to the shared proxy, `down` ends it
- `tests/live/isolation.bats` checks the three pairs with gVisor; on GitHub only the amd64 cell runs it, as only this one installs `runsc`

## AD-107 – a microVM as a choice for agent and proxy

Context:
- gVisor (AD-106) still runs on functions of the host kernel. A virtual machine has a Linux of its own, and only KVM is between
- `crun` with libkrun starts one from a normal image, and Podman drives it like a container. Tested on 2027-01-01 with `crun` 1.32, libkrun 1.19.8, and rootless Podman 6.2.1

Decision:
- `isolation = "microvm"` for agent and proxy, in each pair with the other two; the checks against a fall back are those of AD-106. The proof is the open virtual machine of the main process, as there is no `exec` to ask inside
- `crun` has no `exec` for a microVM ([crun #2090](https://github.com/containers/crun/issues/2090)). The main process of the agent is a login shell; the new command `attach` connects to it, and `exec` is an error that names it
- A short start script sets the Git identity and relative worktrees before the shell, as `up` cannot do it later
- `crun` 1.31 is the minimum. Older versions ignore the size or `passt`, give the VM a way to the host, or open files that the agent can write (from the list of changes of `crun`)
- Both use `passt`. Without it, a server on a random port of `127.0.0.1` is not reachable inside the VM: Squid cannot start its helper, and many development tools in the agent fail. The network stays closed with it
- The agent stops with KILL. TERM, HUP, and QUIT do not arrive, and INT is only a Ctrl-C in its shell. All files that were written were complete in the tests. The shells of a normal agent get a KILL at a stop, too
- The proxy has `keep-id`, as only the host user can open `/dev/kvm`; so its credentials belong to user 0 of Podman, in a volume with another name
- `up` asks the proxy from a small container whether it is ready. It waits for an answer, because `passt` opens the port before Squid runs

Rejected:
- A shell behind a port with `socat`: rejected by the user. `exec` over SSH comes as a pull request of its own ([#91](https://github.com/bugrasan/sandbox-container/issues/91))
- `podman cp` of a Git config into the VM: the host would edit a file of the agent
- The sizes of `krun` as the default: 1 GiB is too little for an agent

Consequences:
- One terminal per agent, which `herdr` can divide; `exit` in it starts the VM again
- Another Git identity, or another variable of a credential, makes the agent new
- Scripts of credential files and `sbxctr test` need `exec`, so they do not work with an agent in a microVM
- A proxy in a microVM has its requests only in `/tmp/log/access.log`, not in `podman logs`, and a full folder ends this log ([TD-27](tech-debt.md#td-27--the-log-of-a-proxy-in-a-microvm-ends-when-its-folder-is-full))
- The `crun` of Homebrew, which the runners of GitHub use, is built without libkrun, so `tests/live/isolation.bats` checks the five pairs with a microVM on the development host only
- Linux only

## AD-108 – `cred install` takes credential files from a Git repository

Context:
- Users copied the credential files by hand, and then ran `cred enable` and `cred set` for each
- Other people will offer files for more providers. Such a file opens hosts, sends a secret there, and can run a script in the agent

Decision of the user (2027-01-01):
- `cred install <name>` fetches the file from `credentials/`, shows its hosts and its script, asks, asks for the secret, and enables it last. Without a name it lists the files. `cred remove` takes the login out of the proxy, and deletes the secret and the files
- Files of the community are in `credentials-contrib/`, and only `--contrib` installs them: who types it knows that nobody of the project checks them. Git and PostgreSQL have such a folder in the same repository, too, and Homebrew asks for trust in a repository of somebody else
- On the computer, a file of the community has the ending `-contrib`. Else one with the name of an installed file would replace it, and get its stored secret for its own hosts
- The folders were `credentials-config/` before; the shorter name fits to `cred` and `credentials.available/`. Their README says that they hold no secrets
- `repo` and `branch` are keys of the user file only, as `credentials.available/` is for all projects. The default branch is `main`, which has no such folder until version 11 is merged; the error names the key

How:
- The fetch is that of `sbx-base/` (SY-03): `git` with a depth of 1, into a temporary folder. It needs no HTTP library
- Nothing remembers where a file came from: the ending says it, and a new version shows its differences before it replaces the file, also your own changes

Rejected:
- An update of installed files by `update`: a new host or a new script needs a look at it
- A separate repository for the community: more to look after, and `repo` makes it possible later

Consequences:
- A stored secret stays when a new version names other hosts; the differences show them before the question
- `cred remove` needs the passphrase, as `age` encrypts the rest again. `sbxctr` has no list of the projects, so it cannot say which ones with their own proxy use the files
