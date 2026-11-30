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

Decision:
- All variables use the prefix `SBXCTR_`: `SBXCTR_NAME`, `SBXCTR_MOUNT_TARGETS`, `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, and `SBXCTR_COMPLETE_NAMES`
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
- The structure, messages, and sourcing guard follow `pm.sh`
- Names: `sbxctr.sh`, `sbxctr`, and the valid names in `SBXCTR_COMPLETE_NAMES`
  - amended by AD-13 to AD-16: it also completes the aliases, the top-level commands, `install`, `uc`, and `init --code-dir`; `sbxctr` is the name of the installed copy (AD-14)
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
- `install` refuses to replace an existing target without `--force`, and warns when `<dir>` is not on `PATH`

Consequences:
- Compose files, templates, and tests always come from the project's `sandbox/`; the command logic comes from the installed copy, so the copies can differ
  - the version warning reports this; `install --force` from the project copy updates the installed one
- The installed copy cannot detect a project outside the current folder; run it inside the project
- Nested project folders resolve to the nearest `_<name>` above the current folder
  - superseded by AD-19: the nearest `.sbxctr` wins
- The installed copy is a plain copy, not a link: it does not follow `git pull` in `sandbox/`

## AD-15 – one config key table, read by all commands, and `uc`

Context:
- Settings were few, so the script had no single list of keys, defaults, and explanations
- `pm` and `cf` did not read the config file (AD-01, AD-08), but the default runtime (AD-13) and the install folder (AD-14) are settings that `pm` and the top-level commands need

Decision:
- The script holds one table of keys, each with a default and a one-line explanation; the parser, `uc gen`, and `uc keys` use it
- Keys: `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, `SBXCTR_COMPLETE_NAMES`, `SBXCTR_RUNTIME`, and `SBXCTR_INSTALL_DIR`
- `pm`, `cf`, `init`, `install`, the top-level commands, and the completion commands read the file; the file is still parsed, never sourced (AD-08), and the precedence is unchanged
- `uc gen [--force]` writes the config file with every key commented out, its default, and an explanation; it fails if the file exists, and `--force` keeps a backup `<file>.bak-<UTC time>`
- `uc keys` prints the keys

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
- The network and the volume keep the compose names (`<name>_default`, `<name>_egress`)
- `socket-owner` uses `docker.io/library/debian:trixie-slim`; the `agent` service builds `Dockerfile.agent` (`AGENT_UID` and `AGENT_GID` build arguments)
- The hardening of `socket-owner` stays: only `CHOWN`, no network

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
  - the walk always starts at the current folder, never at the script's own folder, so any script copy can work on any project
  - the old guess is removed; there is no fallback
- The name is the root folder name without one leading `_`; it must match `^[a-z][a-z0-9-]{0,39}$` and not be reserved
- `<root>/sandbox` must exist and hold `sbxctr.sh` and `local/`; the version warning of AD-14 stays
- Without a marker the command stops with `no project root found: no .sbxctr in <folder> or above; run 'mark' ...`
- `.sbxctr` is also the project config file
  - the same parser as the user config file reads it (parsed, never sourced); a key filter allows only `SBXCTR_RUNTIME` for now
  - other known keys print `'<key>' is a user setting; put it in <user config file>` and are skipped
  - precedence: command-line option, environment variable, `.sbxctr`, user config file, default
- `init` writes `.sbxctr`; `init --dir` accepts a last component with or without `_`; `--name` still creates `<code dir>/_<name>`
- `mark [<dir>] [--force]` writes the marker into an existing project folder; it never overwrites a marker and asks for confirmation on a terminal
- `init` and `mark` generate the file from one template function; the key explanations come from the config key table of AD-15

Consequences:
- Projects made before this change need one `sbxctr mark` in the project folder (upgrade step in `INSTRUCTIONS.md`)
- Project folders need no `_` prefix; the marker, not the name, makes a folder a project
- The nearest `.sbxctr` wins: a stray one between the current folder and the real root hides the root and stops with a `sandbox missing` error; one above the real root is ignored
- Tests run the script from inside the project folder instead of relying on its location

## AD-20 – one proxy listener and one allowlist per client

Context:
- The token broker needs `api.github.com`; the agent needs a wider list
- One shared allowlist would give the broker every host of the agent, and the agent the broker's access
- The original sandbox design (DEC-11) asks for one socket and one Squid port per client, so logs and allowlists stay apart

Decision:
- `egress-proxy` gets a second listener, `http_port 127.0.0.1:3129 name=broker`, next to the agent listener on port 3128
- The broker connects through its own socket `/run/egress-broker/http.sock`, which `socat` in `egress-proxy` forwards to port 3129
- `templates/squid.conf` (version 3) puts the broker rules first: `acl from_broker myportname broker`, deny all but CONNECT to port 443 for `api.github.com`, deny `private`, then allow
- The agent rules stay as before; a new `github` group (`github.com`, `api.github.com`, `codeload.github.com`) joins the agent allowlist so `git` and `gh` work
- With the broker on, `pm up` refuses to start when `local/squid.conf` has no line `http_port 127.0.0.1:3129 name=broker`

Consequences:
- The broker can reach one host; a compromised broker cannot use the agent's allowlist
- The agent's allowlist grows by three GitHub hosts, even though the broker token is the only credential it holds for them
- Local copies of `squid.conf` with version 1 or 2 need a manual merge (TD-03); `cf local --diff` shows it
- Each client adds a socket, a volume, and a listener; this scales by hand, not by configuration

## AD-21 – the token broker runs without a network

Context:
- The broker holds the app's private key in memory and must call the GitHub API
- A broker with a normal network could send the key or tokens to any host

Decision:
- `token-broker` uses `network_mode: none`, like the agent, and reaches the proxy only through its own socket (AD-20)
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

## AD-22 – the key travels over stdin into broker memory (T1)

Context:
- The app's private key must reach the broker without a file, an environment variable, or a command line in the container
- Decrypting needs a person at the host (passphrase, or YubiKey PIN and touch)

Decision:
- The key sits on the host as an `age`-encrypted file; `sbxctr.sh` runs `age -d [-i <identity>] <file> | docker-compose exec -T token-broker broker-load-key`
- `broker-entrypoint` creates a FIFO `/tmp/key/key.fifo` (mode 0600, folder 0700); `gh-app-token` reads it once into the unexported shell variable `APP_KEY`, then removes the FIFO
- `gh-app-token` signs with `openssl dgst -sha256 -sign <(printf '%s\n' "$APP_KEY") -binary`; the key passes through a `/dev/fd` pipe, never a file
- Every broker start repeats the load: `pm up`, `pm start`, and `pm broker-restart`
- Host mode stays: without `GH_APP_KEY_FIFO`, `gh-app-token` reads the file named by `GH_APP_KEY`

Rejected options:
- Podman secrets: the key would sit in the secret store Reasoning (unverified): the store is on disk, outside the encrypted file; KEY-09 forbids it
- A tmpfs file in the broker: the key would exist as a file for the life of the container, which KEY-09 forbids; the FIFO holds no data on the filesystem
- A host signer (a process on the host that signs for the broker): the key never enters the container, but the broker needs a channel to the host Reasoning (unverified): this weakens the no-network isolation; kept open as T2 (FUT-03)

Consequences:
- No key in a host file, a container file, an environment variable, a command line, `podman inspect`, or the Podman secret store; the stream passes through the host `age`, `docker-compose`, and Podman service processes (untested, FUT-07)
- Memory can be swapped to disk on the host and in the container; `doctor` reports swap encryption (TD-06 in `tech-debt.md`)
- A process running as UID 10015 in the broker may read the memory of `gh-app-token` (unverified under `no-new-privileges`)
- Every start needs a person at the terminal; unattended starts do not work
- Whether `exec -T` passes stdin on Podman through `docker-compose` is untested (FUT-07)

## AD-23 – flat `KEY=value` config, no YAML for now

Context:
- The broker adds 13 keys, some per project and some per user
- A YAML config would group them better, but needs a parser; the host has no YAML parser that `sbxctr.sh` can rely on (see `dev-faq.md`), and AD-08 parses config files line by line, never sourcing them

Decision:
- The new keys are flat `SBXCTR_GH_*` and `SBXCTR_GIT_*` keys in the existing format
- Project keys (`SBXCTR_GH_BROKER`, `SBXCTR_GH_REPOS`, `SBXCTR_GH_PERMS`, `SBXCTR_GH_REFRESH`, `SBXCTR_GH_MAX_RUNTIME`, `SBXCTR_GIT_AUTHOR`) go into the key filter of `.sbxctr`; user keys stay in the user config file (AD-19 rules)
- Every key has a check that runs before any compose command; precedence stays: option, environment, `.sbxctr`, user config file, default
- The permissions are written as `name:level,...` and converted to JSON with `jq` for the broker

Consequences:
- No new parser and no new dependency in the config path
- Per-project choices of repos and permissions stay one line each; long lists get hard to read
- A move to YAML would change the format for all keys; it is a todo in the README (FUT-06)

## AD-24 – a version label next to the numeric `VERSION`

Context:
- `VERSION` is a number that the install check and the version warning compare (AD-14)
- The broker is a large change that needs a name, but the number must stay comparable

Decision:
- `readonly VERSION=5` stays numeric; `readonly VERSION_LABEL=5-broker` is new
- `-v`, `--version`, `usage`, and `doctor` print the label; the install check and the version warning keep reading `VERSION`
- `script_version` reads only a line of the form `readonly VERSION=<digits>`, so the label line does not confuse it

Consequences:
- Copies with the same `VERSION` but different labels do not trigger a version warning
- Release names such as `[Unreleased] – v5-broker` in `CHANGELOG.md` use the label; Git tags still use the number (`v<n>`)

## AD-25 – macOS runs through Homebrew GNU tools and a Podman machine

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
- All macOS behavior is untested; the tests stub `uname`, `brew`, and `podman` (TD-08)
