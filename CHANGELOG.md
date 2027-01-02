# Changelog

All notable changes to `sbxctr` (`sbxctr.sh` until version 8) and the sandbox files are listed in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versions follow [Semantic Versioning](https://semver.org/) from 10.0.0 on, with the version as the Git tag; version 9 was skipped.
Versions until 8 are whole numbers with a Git tag `v<n>`; v1 to v3 have none.
Version 7 has no upgrade path from older project folders: create the project again with `sbxctr init` (AD-61 in `docs/arch-decisions.md`).

## [Unreleased]

Version 11.0.0 is in work: **the token broker is gone, the proxy adds your credentials instead, and no host is open by default.** `sbxctr` runs published images and builds none, and a project has no `sbx-base/` any more. There is no migration from version 10; `README.md`, "Projects of version 10", lists what to change by hand.

### Added

- `[agent] mounts` in `sbxctr.toml`: a list of `"<source>:/home/vscode/<target>[:<mode>]"` that replaces `sbx-local/compose.mounts.yaml`; `config mounts` maintains it (AD-97)
- All projects share one proxy, `sbxctr.shared.proxy`; `[proxy] mode = "dedicated"`, in the user file or in `sbxctr.toml`, gives a project its own (AD-103)
  - The settings of the shared proxy come only from the user file; a project that sets one gets an error
  - `up` asks before it makes the shared proxy new while agents of other projects run; `proxy-restart` does it at once
  - It ends with the last agent; `IMAGES.lock` does not pin it, and `update` and `up` ask before they pull a newer image
  - All agents that use it reach the same hosts and can use the same credentials
  - A project with its own proxy has its own credentials, in `sbx-local/credentials/` and `sbx-local/credentials.age`, also for `cred`
- `isolation = "gvisor"` in `[agent]` and `[proxy]` runs them in [gVisor](https://gvisor.dev) instead of a normal container (AD-106)
  - It needs `runsc` on a Linux host; `doctor` checks it, and `up` never starts a normal container instead
  - A shared proxy in gVisor must be made new for each new agent; `up` asks before it interrupts the others
  - `keep` needs a stopped agent, and changed variables of a credential make the agent new
- `isolation = "microvm"` in `[agent]` and `[proxy]` runs them in a small virtual machine, with `krun` (AD-107)
  - It needs `crun` with libkrun, KVM, and `passt`; `doctor` checks them
  - `vm_memory` and `vm_cpus` set its size
  - An agent in a microVM has no `exec`, but one terminal: the new command `attach` opens it, Ctrl-P Ctrl-Q leaves it, and the agent goes on
  - Another Git identity or variable makes the agent new
  - With an agent image that has `sshd`, `exec` and the scripts of credential files work too, over SSH, without a port on the host (AD-110); no published image has it yet
- `up --allow-proxy-restart` and `up --allow-proxy-pull` answer the two questions about the shared proxy in advance, for example in scripts (AD-106)
- `[proxy] allowed_hosts` opens hosts for the agent; `allowed_hosts_file` takes them from a file, and `squid_file` replaces the whole `squid.conf` (AD-99)
- The proxy can be opened for all public hosts, on all ports and with HTTPS only (AD-112, proxy image 2.5.0): `proxy-restart --allow-all-hosts` until the next `proxy-restart` or until the proxy stops, `allow_all_hosts = true` in `[proxy]` for good
  - Private addresses, and so the host and the LAN, stay closed; `up`, `start`, `ps`, and `proxy-restart` warn while it is open
  - A login that the agent makes itself passes then, except to the hosts of your credentials
- The proxy adds your credentials to the requests of the agent, which has only dummies; there are files for a Claude subscription, a Claude API key, `git` with GitHub, and `gh` (AD-102, AD-104)
  - `cred enable claude` switches it on for all projects, and `cred set claude` stores the secret in a file that `age` encrypts, with a passphrase or your key; `list`, `unset`, `disable`, and `provision` manage the rest
  - `up`, `start`, and `proxy-restart` ask for the passphrase and send the credentials to the proxy, where they are only in memory
  - Credential files are small TOML files with hosts, header, dummy variables, and optionally a script that runs in the agent; `cred install <name>` fetches them from `credentials/` of the repository, shows their hosts and scripts, and asks for the secrets; `cred remove` takes everything away again (AD-108)
  - `cred install --contrib` takes files of the community from `credentials-contrib/`; they get a name and a secret of their own
  - An enabled file also opens its hosts, and a disabled one closes them. `cred enable` and `cred disable` take several files and ask once; `disable` makes the running proxy new at once, without the passphrase. Files with `[allow]` open hosts without a login, such as `npm-no-cred` and `vscode-no-cred`
  - `cred cleanup` removes dead links, and secrets whose credential file is gone, also from the running proxy; it asks once, and `--force` skips the question (AD-113)
  - `git` and `gh` have a token each, so they can have different rights
  - `github-copilot` is for the GitHub Copilot CLI, with a token that can be of another account than that of `git` and `gh`; `openrouter` is for agents that use OpenRouter (AD-114)
  - `[proxy.credentials]` in the config can name another folder, another age file, and your `age` key
- `hint_alias = "off"` in `[user]` makes hints and help say `sbxctr`, also when you call it through an alias ([issue #14](https://github.com/bugrasan/sandbox-container/issues/14), AD-116)
- `stop --now` stops as fast as `down --now`, with `down_now_timeout` seconds per container ([issue #34](https://github.com/bugrasan/sandbox-container/issues/34))
- `up` checks with `podman inspect` that a new container has the settings of the sandbox, before it starts
- `config ca` makes and shows the CA with which the proxy of the coming isolation design decrypts HTTPS, in `~/.config/sbxctr/ca/`; it is valid for 100 days, and `config ca --replace` makes a new one (AD-98)
  - `up` makes it and mounts the key into the proxy and the certificate into the agent; from 30 days left on, `up` and `start` ask for a new one

### Changed

- **No host is open by default** (AD-104): the agent reaches only those of `allowed_hosts` and of the enabled credential files. Proxy image 2.4.0 has an empty list
  - The files of `config gen` show hosts of common tools as a comment
- Agent image 2.0.0: `git` and `gh` are those of the base image, without the client of the token broker and its credential helper; the default of `[agent] image` names `sbx-agent:2`
- `sbxctr` makes the containers itself with Podman; `docker-compose` is no longer needed, and `age` only for credentials (AD-97)
  - The networks are `<name>.agent` and `<name>.proxy`; the container `<name>.socket` and the volume `<name>_egress` are gone
  - `up` makes a container new only when its settings or its image changed
- The agent reaches the proxy over an internal network of its own instead of a Unix socket and `socat`; the variables such as `HTTPS_PROXY` name the address of the proxy (AD-100)
  - An own `squid.conf` that listens only on `127.0.0.1` makes `up` fail
  - No other container of the host reaches the proxy
  - Known limit of Podman: after a change of the host's network, stop and start the containers of all projects (INSTRUCTIONS.md, section 11)
- Proxy image 2.3.0 removes the headers `Authorization` and `X-Api-Key` of the agent for all hosts, so a login inside the agent has no effect
  - It gives a credential only when `CONNECT`, the name in TLS, and the request agree on the host, and refuses a second `CONNECT` inside a tunnel
- The image digests for `IMAGES.lock` come from Podman directly
- `init` and `update` look for the newest image of a major version, such as `sbx-agent:2`, and `IMAGES.lock` pins its digest (AD-109)
- `update` looks only for newer images; its options are `--dry-run` and `--yes`
- **The installed file is `sbxctr`**, no longer `sbxctr.sh` with a link `sbxctr`, and the aliases link to it (AD-111)
  - After `./sbxctr install --force`, delete the old file and its completion by hand: `rm ~/.local/bin/sbxctr.sh ~/.local/share/bash-completion/completions/sbxctr.sh`
  - Aliases that are not in your list any more still point to the old file
- `git` in the agent cannot hold up `up` any more: after 60 seconds, `up` warns with the name of the command and goes on, as for the scripts of credential files ([issue #117](https://github.com/bugrasan/sandbox-container/issues/117)); a warning about a failed `git` in the agent names the reason
- `doctor` no longer checks Bash and the GNU tools, which only `sbxctr test` needed
- Errors, warnings, and `-v` always name `sbxctr`, also through an alias or a link; hints and help still name the alias (AD-116)
- Config files can hold a list of strings, for the key `mounts`
- Config files can use everything that TOML allows, for example `agent.image = "..."`, inline tables, and strings of several lines; a file that is not valid TOML now stops the command with its line, instead of a warning (AD-101)
- Proxy image 2.1.0 has the package `squid-openssl` instead of `squid`, which accepted forged server certificates when it checked them itself; the default of `[proxy] image` names `sbx-proxy:2` (AD-95)
  - A project keeps its image until `sbxctr update`
  - The image also brings a start script and a token helper for the coming isolation design, and no `socat`
- The proxy decrypts the traffic of the agent, with the rules of its image from 2.2.1 on (AD-99)
  - Tools that accept only the certificate of their vendor, or that need HTTP/2, fail
  - The log shows each request without headers and query string, and takes at most 16 MB of memory

### Removed

- The GitHub token broker with `[broker]`, `broker-restart`, `broker-check`, `--max-runtime`, and `--revoke-grace`; the proxy adds credentials instead
- The base file `squid.conf`, with its examples for LAN hosts and an open proxy: set `allowed_hosts`, or `squid_file` for own rules; a shadow `sbx-local/squid.conf` has no effect any more
- The base files `compose*.yaml`, and `up --unsafe`, which skipped the check of these files

- The base files: the folder `sbx-base/` with its `MANIFEST`, the keys `base_repo` and `base_ref`, `init --base-repo` and `--base-ref`, and `update --base` and `--images` (AD-109)
- `shadow`, `diff`, the key `stale_shadow`, `sbx-local/SHADOWS`, and `sbx-local/.ancestor/`
- The builds of images: `build`, `up --build`, `update --rebuild`, the keys `build` and `base_image`, and `pull_policy = "build"`; build your own image with `podman build`, and name it with the key `image`
- `config path` and `cf path`; the first lines of `config show` have the paths ([issue #21](https://github.com/bugrasan/sandbox-container/issues/21))
- `sbxctr test`; its checks are now part of the tests of this repository, in `tests/live/acceptance.sh`
- The Bash script `sbxctr.sh` in the repository, the reference for the Rust program; the tag `10.0.0` has it

### Security

- `sbxctr` runs no script of a project on the host any more; `sbxctr test` ran `acceptance.sh`

## [10.0.0] - 2026-12-30

Version 10.0.0: a static binary instead of a Bash script, one option for the output form, a maximum width, a hint for every warning, `update` with a question, and an image lock by default; the decisions are AD-82 to AD-94 in `docs/arch-decisions.md`.

### Added

- Option `--console auto|tty|plain` and env `SBXCTR_CONSOLE` for every command except `help`, `dk`, `exec`, and `diff` (AD-82); `auto` picks `tty` on a terminal, unless `TERM` is `dumb`, else `plain`
- Every warning, and every warning and error line of `config validate`, `doctor`, and other commands, has a `hint:` line directly below it (AD-83)
- `init` locks the published images to their digests in `sbx-local/IMAGES.lock` (AD-85)
- `update` also checks the images for new versions and rebuilds, without a download; `--base` and `--images` pick one part, and `--yes` skips the question
- `keep <path>...` copies files and folders of a container to `sbx-keep/<service>.<time>/`, before `down` or `up` removes them ([issue #65](https://github.com/bugrasan/sandbox-container/issues/65)); it changes no mount and prints the steps to mount a copy (AD-87)
- `init` lists `sbx-keep` in `.hidden`; add the line by hand in existing projects

### Changed

- `sbxctr` is a Rust binary with the same commands, files, and exit codes (AD-88); a release carries `sbxctr-<target>` for Linux on x86-64 and arm64 and for macOS on Apple silicon, with `SHA256SUMS`, instead of `sbxctr.sh` (AD-91)
  - To update, download the binary for your platform and run `./sbxctr install --force`; it replaces `~/.local/bin/sbxctr.sh`, so links, aliases, and completion stay
- Versions and release tags are `<major>.<minor>.<patch>` without a `v`, and `--version` also prints the commit of the build (AD-94)
- An argument that is not valid UTF-8 is a usage error, except in the command words of `exec`, and `config mounts` refuses such a mounts file (AD-92)
- A project in `mnt-workspaces/` or `mnt-home/` of another project is refused, because its agent can write it (AD-93)
- Messages and status lines print `?` for a control character, so that a repo name of the agent cannot send escape sequences to the terminal
- `doctor` lists `bash` as optional: only the command `test` needs it, version 4 or later
- The GitHub App key goes from `age` to the broker through a pipe, without a temporary folder (AD-89)
- `update` shows all changes and asks before it applies them; without a terminal it needs `--yes`, else it changes nothing and exits 1 (AD-85)
- Podman 6.2 or later is required; `doctor` reports an older one as `Outdated`, `init` and `update` need it to look up images, and `up` still runs without it
- `up --build` and `build` without a `build` key say that the images are published ones
- Error lines are red on a terminal, and usage errors end with a `hint:` line, which `hints = "off"` drops (AD-86)
- Errors that had their step in the error text now have it in the hint; the errors about an old Bash, a missing `getopt`, and a sourced script have a hint too
- On a terminal, output is at most as wide as the terminal, between 80 and 120 columns ([issue #23](https://github.com/bugrasan/sandbox-container/issues/23)): table cells that do not fit are cut and marked with `...`, a path at its start, and messages wrap; `--console plain` and output into a pipe or a file have no limit
- `ps` shows a narrower table: without the column COMMAND, and with at most 36 characters of the image, so a locked image shows a short digest
- `hints = "off"` also drops the fix texts of `config validate` and `doctor`, which are hint lines now
- Unknown sections of a config file are one warning with their line numbers, and so are unknown keys
- Generated config files write a key as `#key = "..."` and an explanation as `# text`, so the two are easy to tell apart (AD-84)
- `enabled` and the keys that you must set come first in `[broker]` of generated files, `config show`, and `config keys` ([issue #15](https://github.com/bugrasan/sandbox-container/issues/15))
- Proxy image 1.1.0 builds from `debian:trixie-slim` instead of the Microsoft dev container image ([issue #25](https://github.com/bugrasan/sandbox-container/issues/25)); it is smaller and no longer has tools such as `curl`, `git`, and `ps`

### Removed

- The need for Bash 4.3, util-linux `getopt`, `jq`, and `sha256sum` on the host, and for the GNU tools and `gnu-getopt` on macOS (AD-88)
- Commands `images lock` and `images update`; `init` and `update` write the lock (AD-85)
- Option `--progress` and env `SBXCTR_PROGRESS`; use `--console` and `SBXCTR_CONSOLE`
- The cleanup of containers with the names from before version 6, `<name>.socket-owner` and `<name>.token-broker` ([issue #30](https://github.com/bugrasan/sandbox-container/issues/30)); if you still have them, run `podman stop --time 60 <container>` and `podman rm <container>`

### Fixed

- A failed read or write during the fetch of `init` ends the fetch; before, `MANIFEST` could hold a wrong hash or miss records (TD-19, TD-20)
- New versions and rebuilds of the published images reach a machine that already has an older image: run `sbxctr update`, then `sbxctr up`; before, nothing reported them, and `up` kept the old image
- `install`, `completion --write`, and `init` print and use folder paths without double slashes, for example with `--install-dir ~/bin/`
- A leading `~` in the environment value of a path key, such as `SBXCTR_CODE_DIR='~/code'`, and in `--dir` and `--code-dir` of `init` means the home folder; before, `init` created a folder named `~`
- A config file that your user cannot read gives an error with a hint; before, commands stopped with a raw Bash error, and `config validate --project` without any message
- Broker image 1.0.1: stopping the broker no longer hangs when the refresh loop misses the stop signal; before, it could wait until the container was killed, and its tokens then stayed valid until they expired
- Broker image 1.0.2: up to 64 connections to the broker socket can wait while it is busy, before 5

## [8] - 2026-12-24

Version 8: one output style, a project name of its own, and a Git identity you choose; the decisions are AD-77 to AD-81 in `docs/arch-decisions.md`.

### Update a version 7 project

1. Add `name = "<name>"` under `[project]` in `sbxctr.toml`; use the old name (the folder name without a leading `_`), so the project keeps its containers and images
2. With the broker on, set `gh_apps_token_repos` under `[broker]` in `sbxctr.toml`; a value in the user file or in `SBXCTR_GH_APPS_TOKEN_REPOS` no longer counts
3. Run `sbxctr update`, so `sbx-base/` matches the new `sbxctr`; `stop` and `down` need this too
4. Optional, under `[agent]`: `git_author = "host"` and `working_dir = "/workspaces/<repo>"`; both were defaults in version 7
5. Run `sbxctr config validate`; it names what is still missing and how to fix it

### Added

- Key `[project] name` (project file only, required, no environment variable): the project name, with lowercase letters, digits, `-`, and `_`, at most 31 characters (AD-78)
  - `init` always writes it, from `--name`, the repo URL, or with `--here` and `--dir` the folder name
- `sbxctr` checks the project name before it acts on containers: it stops when they were started from another folder that still exists, for example the original of a copied project
- Value `none` of `[agent] git_author` (AD-79)
- `up` and `config validate` warn when the release tag of `sbx-base/` differs from the version of `sbxctr` (`Outdated`), and show Compose's own message when `docker-compose config` fails (AD-81)
- Option `--progress auto|plain|tty` and env `SBXCTR_PROGRESS` pick the terminal form (glyphs, columns, color only on a terminal) or the plain form of the status lines; `auto` picks by stdout

### Changed

- One output convention for all commands, after Docker Compose (AD-77, OUT-01 to OUT-10 in `docs/spec-cli.md`): each command prints one status line per object when its step ends, with a glyph (`✔`, `-`, `!`, `✘`), the object, a status word such as `Created` or `Updated`, and details
  - a slow step shows a working line (`Cloning`, `Fetching`, `Pulling`) that its status line replaces
  - status lines replace the messages `sbxctr: wrote ...`, `installed`, `linked`, `shadowed`, `acknowledged`, `locked`, `set worktree.useRelativePaths`, `would update`, `changed:`, `stale shadows:`, `added:`, `enabled:`, and `disabled:`, and the `ok` and `failed` words of `doctor`; scripts that parse the old lines must change, and should use `--progress plain`
  - `update --dry-run` prefixes every status line with `DRY-RUN MODE - `
  - every error line starts with `sbxctr: error:`, like the warnings with `sbxctr: warning:`
- `doctor` and `config validate` report each check as a status line, for example `OK`, `Missing`, `Stale`, or `Error`; each error line of `config validate` ends with its fix, so there are no `hint:` lines
- `init` prints a status line per step instead of a plan and a `Result:` block, and ends with one block, `Next steps:`
  - the project folder is `<code dir>/<name>`, without a leading `_`, and `--name` works with `--here` and `--dir`
  - the repo is cloned into `mnt-workspaces/<repo>/`, and `working_dir` is set to it after a successful clone
  - `--interactive` shows the `Clone:` and `Base:` lines and asks before any change
- `[agent] working_dir` has no default; without it, the agent starts in the working directory of its image, `/home/vscode` for the published image
- The Git identity of the agent comes from `git config --global` in the agent, with or without the broker, instead of `GIT_AUTHOR_*` and `GIT_COMMITTER_*` variables
  - the default of `git_author` is `none` (was `host`)
  - an identity in a repo's own `.git/config` now wins, and a mounted Git config is left alone
  - `host` reads the global Git config of the host, not the one of the repo; a missing value is a warning
- With the broker on, `gh_apps_token_repos` is required and allowed only in `sbxctr.toml`; it no longer defaults to the repo of `origin` (AD-80)
- `test`: `AT-20` checks the file owner and deletes its file itself, and `AT-L1` is `SKIP` without `[agent] working_dir`
- `VERSION` is `8`

### Removed

- The environment variable `SBXCTR_GH_APPS_TOKEN_REPOS`

### Fixed

- Repos whose name starts with a dot, such as `.github`, get relative worktrees

## [7] - 2026-12-23

Version 7: project layout v2 ([issue #48](https://github.com/bugrasan/sandbox-container/issues/48)); the rules are in `docs/spec-layout-v2.md`, and the decisions are AD-53 to AD-75 in `docs/arch-decisions.md`.
There is no migration: a v6 project is created again with `init`, and a v6 `config.toml` needs the key moves below.

### Added

- Project layout v2: `mnt-home/`, `mnt-workspaces/`, `sbx-base/`, and `sbx-local/` in the project root
- `sbx-base/`: a read-only base snapshot with a `MANIFEST` of the version, source, ref, commit, and sha256 of each file; it is never mounted into the agent
- Keys `[project] base_repo` and `base_ref`, and the `init` options `--base-repo` and `--base-ref`, select the base
  - `base_repo` (default `bugrasan/sandbox-container`) takes `<owner>/<name>` on GitHub, an `https://` or `ssh://` URL, `git@<host>:<path>`, or a local absolute or `~/` path
  - a local `base_repo` inside, equal to, or containing `mnt-workspaces/` or `mnt-home/` of the project is refused, because the agent can write there
  - `base_ref` (default `v<VERSION>`, the tag of the running `sbxctr.sh`) takes a branch, a tag, a full 40-hex commit hash, or a full ref such as `refs/pull/123/head`; a partial hash is refused
  - until a version is tagged, a dev build of `sbxctr.sh` needs `base_ref`, for example the branch
- The fetch resolves `base_ref` with `git ls-remote`, fetches that commit with `git fetch --depth 1`, and takes the repo folders `sbx-base/` and `images/`; `images/` lands in `sbx-base/images/`
- `shadow <file>`: copies a base file to `sbx-local/` with its ancestor; a shadow replaces the base file
- `shadow --ack <file>`: accepts the current base file as the new ancestor
- `diff <file>`: 3-way merge of a shadow, its ancestor, and the base file with `git merge-file`
- Key `[project] stale_shadow`: `up` refuses (default) or warns when the base changed under a shadow
- `mnt-workspaces/` is one bind mount at `/workspaces`; a new repo there needs no compose change
- Key `[agent] working_dir` (project file only, default `/workspaces/<name>`): the agent's working directory, a path inside `/workspaces`; a worktree path works too
- `up` sets `worktree.useRelativePaths` inside the agent for each repo in `mnt-workspaces/` that lacks it; with a host Git older than 2.48 it sets nothing and warns
- Key `[project] relative_worktrees` (`on` by default) and `init --no-relative-worktrees`, which writes `off`, turn that off; `config validate` warns about repos without the setting
- `up` and `config validate` check the merged compose config: agent `network_mode: none`, `cap_drop` with `ALL`, an empty `cap_add`, and no bind mount of `sbx-base/`, `sbx-local/`, `sbxctr.toml`, or the user config
- `up --unsafe` starts despite failed invariant checks
- Keys `image`, `build`, and `pull_policy` in `[agent]`, `[proxy]`, and `[broker]`, with the values of Compose; `sbxctr` passes them to Compose in a generated override, the last file of `COMPOSE_FILE`
  - `build` names a folder with a `Dockerfile`, for example `sbx-base/images/agent` for the fetched image or `sbx-local/images/agent` for a custom one
  - without `image`, a built service is tagged `localhost/sbx-<image>:<project>-<version>`
  - `pull_policy` takes `always`, `never`, `missing` (default), `build`, `daily`, `weekly`, or `every_<duration>`
- `build --pull` pulls newer base images; `up --build` builds the services with `build` first
- With Podman, `sbxctr` exports `DOCKER_BUILDKIT=0`, so builds use the classic builder and see Podman's local images
- `images lock` and `images update`: image digests in `sbx-local/IMAGES.lock`, one record `<VAR><TAB><reference><TAB><repo>@sha256:<hex>` per image
  - `up` uses a record only while its reference is current, and never for a service with `build`
  - a malformed record is an error in `up`, `images update`, and `config validate`
- Key `[agent] base_image`: base image for an agent build
- A `hint: <next step>` line after every error that exits 1; key `[user] hints` (`on` by default) and env `SBXCTR_HINTS` turn it off
- `init` prints a `Result:` block with `[ok]`, `[keep]`, `[skip]`, or `[fail]` per plan item, colored only on a terminal
- `doctor` requires `sha256sum` and `jq`

### Changed

- Config sections by scope: `[user]` (user file only), `[project]`, `[agent]`, `[proxy]`, and `[broker]` (a default in the user file, an override in the project file); every key lives in exactly one section, with no section fallback
- A key in another section warns `'<key>' belongs in [<section>]`; `[user]` in the project file warns and is skipped
- `[general]`, `[container]`, and `[container.<name>]` are unknown sections: they warn, and their keys are skipped
- Env names stay `SBXCTR_<KEY>` for unique keys; a key in more than one section, and `enabled` and `working_dir`, add the section, for example `SBXCTR_AGENT_BUILD` and `SBXCTR_BROKER_ENABLED`
- `config show` prints each key as `<section>.<key>`; `config keys` prints a `section:` line per key
- `init` creates the v2 layout, clones the repo into `mnt-workspaces/<name>/`, and fetches `sbx-base/`; it no longer sets `worktree.useRelativePaths` on the host
- Every block of `init` and of a hint that you may copy holds commands as they are and text as `# ` comments
- `update` fetches the base snapshot again, lists the changed base files and the stale shadows; it never edits `sbx-local/`
- `update --dry-run` fetches and compares, and writes nothing
- Compose files are the effective files of `sbx-base/` and `sbx-local/` in `COMPOSE_FILE`
- `config mounts` writes `sbx-local/compose.mounts.yaml`, a shadow; mount sources live in `mnt-home/`; `--force` also refreshes the ancestor, so the result is never stale
- `config validate` checks `MANIFEST`, shadows, the new keys, `IMAGES.lock`, mounts, and the merged compose config
- `config show` lists each base file with the file that applies, and the base version
- `build` runs `docker-compose build` for the services with a `build` key
- `test` runs the effective `acceptance.sh`, now a base file
- `proxy-restart` checks the effective `squid.conf` in the proxy image
- The broker repo default and the git author come from the host folder of `[agent] working_dir`
- `doctor` only warns about Git older than 2.48, and no longer needs `curl` or `tar`
- Hints name the program as called, never `./sbxctr.sh`, since a project holds no copy of the script
- The release carries `sbxctr.sh` as its only asset; projects fetch the base files from Git
- `VERSION` is `7`

### Config key moves

Move each key of a v6 config file by hand; `sbxctr` warns once per old section.

- `[general] code_dir` → `[user] code_dir`; env `SBXCTR_CODE_DIR` (unchanged)
- `[general] aliases` → `[user] aliases`; env `SBXCTR_ALIASES` (unchanged)
- `[general] install_dir` → `[user] install_dir`; env `SBXCTR_INSTALL_DIR` (unchanged)
- `[general] runtime` → `[project] runtime`; env `SBXCTR_RUNTIME` (unchanged)
- `[general] down_now_timeout` → `[project] down_now_timeout`; env `SBXCTR_DOWN_NOW_TIMEOUT` (unchanged)
- `[general] broker` → `[broker] enabled`; env `SBXCTR_BROKER` → `SBXCTR_BROKER_ENABLED`
- `git_author`, `git_app_name`, and `git_app_email` in `[general]`, `[container]`, or `[container.agent]` → `[agent]`; env `SBXCTR_GIT_AUTHOR`, `SBXCTR_GIT_APP_NAME`, and `SBXCTR_GIT_APP_EMAIL` (unchanged)
- `proxy_timeout` in `[general]`, `[container]`, or `[container.proxy]` → `[proxy] proxy_timeout`; env `SBXCTR_PROXY_TIMEOUT` (unchanged)
- `broker_max_runtime` and `broker_revoke_grace` in `[general]`, `[container]`, or `[container.broker]` → `[broker]`; env `SBXCTR_BROKER_MAX_RUNTIME` and `SBXCTR_BROKER_REVOKE_GRACE` (unchanged)
- `gh_apps_token_repos`, `gh_apps_token_perms`, `broker_refresh`, `gh_apps_client_id`, `gh_apps_installation_id`, `gh_apps_key_file`, `age_identity`, and `broker_key_timeout` in `[container.broker]` → `[broker]`; env `SBXCTR_<KEY>` (unchanged)
- `[general] sandbox_url` → removed; `[project] base_repo` names the repo of the base; env `SBXCTR_SANDBOX_URL` → `SBXCTR_BASE_REPO`

Keys of earlier drafts of version 7 on the PR branch moved as well:
- `base_source` (`tag:`, `git:`, or `file:` sources) → `base_repo` and `base_ref` in `[project]`; `--base-source` → `--base-repo` and `--base-ref`
- `base_repo` in `[general]` of the user file → `base_repo` in `[project]`, allowed in both files
- `primary` → `working_dir` in `[agent]`, now a container path; `SBX_PRIMARY` → `SBX_WORKING_DIR`
- `images = "local"` → `build` in `[agent]`, `[proxy]`, or `[broker]`
- `base_image` in `[container.agent]` → `base_image` in `[agent]`

### Removed

- The `sandbox/` clone, `templates/`, `local/`, and the `sandbox-local` link of a project
- `config policy` and the `# sbxctr-template:` version lines
- `init --sandbox-url` and the key `sandbox_url`
- The sections `[general]`, `[container]`, and `[container.<name>]`
- The image variables `AGENT_IMAGE`, `SQUID_IMAGE`, and `BROKER_IMAGE`; the new ones are `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, and `SBX_BROKER_IMAGE`
- The release asset of the base snapshot and `.github/scripts/base-manifest.sh`
- The warning about an older installed copy than the project copy

## [6] - 2026-12-06

### Added

- `broker_max_runtime = 0` and `--max-runtime=0` turn the broker time limit off; only the exact value `0` does (`0h`, `00`, `0s`, and `0d` stay errors), and starting a broker run without a limit prints a warning
- Warnings print in orange on a terminal on stderr when `NO_COLOR` is not set; redirected output stays plain
- `down --now` (also `pm down --now`, `pm podman down --now`, and the aliases): runs `docker-compose down -v --timeout <n>`; `n` is the new `[general]` key `down_now_timeout` (default 3, 1 to 3600, env `SBXCTR_DOWN_NOW_TIMEOUT`, checked only with `--now`)
- With `--now` and a broker container present, a warning says the broker can stop before it revokes its token; the timeout is per container and replaces all stop grace periods
- The proxy in `cfg-01-compose.yaml` has a healthcheck (socket file and port 3128), and `up` and `start` wait for it with the broker off too ([issue #37](https://github.com/bugrasan/sandbox-container/issues/37)); before, the first request after `up` could fail with `000`
- New key `proxy_timeout` (`[general]`, `[container]`, `[container.proxy]`; default 60, 10 to 600, env `SBXCTR_PROXY_TIMEOUT`) bounds that wait; `up`, `start`, and `config validate` check it

### Changed

- `gh-app-token` reports HTTP errors of GitHub API calls as `gh-app-token: <METHOD> <path>: HTTP <status>: <message>` instead of only `curl: (22)` ([issue #11](https://github.com/bugrasan/sandbox-container/issues/11)); the message comes from the GitHub error body, with tokens, JWTs, and PEM text redacted
- After a failed mint with HTTP 422, `gh-app-token` names each requested permission the installation lacks (`installation <id> lacks permission <name>:<level> (has: <level|none>)`) and reports a suspended installation; exit codes and retries do not change
- `up`, `start`, `broker-restart`, and `config validate` report all broker setting problems in one run, from one shared check, instead of only the first
- The proxy health wait with the broker on is bounded by `proxy_timeout` (was `broker_key_timeout`); the broker waits keep `broker_key_timeout`
- `config validate` reports an invalid `broker` value as an error and goes on with the other checks (was: stop with that message)
- `templates/squid.conf` is at version 4 and sets `shutdown_lifetime 15 seconds` (was Squid's 30 s); an ordinary `down` can take about 16 s for Squid, and active connections can be cut when it ends
- Existing `local/squid.conf` files are not overwritten: merge the line, set `# sbxctr-template: 4`, and run `pm proxy-restart` (`INSTRUCTIONS.md`, "Shorter proxy shutdown")
- The service and container `socket-owner` is `socket` (`<name>.socket`), and `token-broker` is `broker` (`<name>.broker`)
- The default broker image is `localhost/broker:1` (was `localhost/token-broker:1`); remove the old image with `podman rmi localhost/token-broker:1`
- `up`, `start`, `stop`, `down`, and `broker-restart` stop and remove containers with the old names first; the old broker gets 60 s to revoke its token
- `VERSION` is `6`, a plain number (was the tagged `5-toml_conf_broker`), so `install` and `completion bash|zsh --write` work without `--force`; the older-copy warning works again only once the installed copy is plain too, so replace an installed `5-toml_conf_broker` copy with `./sbxctr.sh install --force`; a `sbxctr.sh` on `PATH` that copies or links another checkout still fails with `no such service: token-broker` until replaced (`INSTRUCTIONS.md`, "Upgrade to the renamed socket and broker services")
- `install --force` and `completion bash|zsh --write --force` accept a tagged build ([issue #13](https://github.com/bugrasan/sandbox-container/issues/13)); without `--force` they refuse before config is read and write nothing, and the message now ends `is a tagged build; use --force to continue` (was `is a tagged build; tagged builds are not installable`)
- `--force` still replaces only the existing targets selected for the run (by install directory, aliases, and completion shells), without a backup; the folder and same-file checks and all other validation still apply
- The `--force` help text of `install` and `completion` is `allow tagged builds and replace existing targets` (was `replace an existing target`)

## [5-toml_conf_broker] - 2026-12-01

### Added

- GitHub token broker sidecar, opt-in with `broker = "on"`: service `token-broker` (no network, UID 10015) built from `Dockerfile.broker`, compose override `cfg-02-broker.yaml`, scripts in `broker/`
- Short-lived GitHub App installation tokens for `git` (HTTPS) and `gh` in the agent through `gh-token-client`; tokens refresh before expiry and are revoked on stop and at a maximum runtime
- The app key stays `age`-encrypted on the host and travels over stdin into the broker's memory at `pm up`, `pm start`, and `pm broker-restart`
- `pm broker-restart` and the top-level `broker-restart`, like `proxy-restart`
- `exec --service broker` runs a command in the broker container (needs `broker = "on"`)
- `pm up` and `pm start` do not load the key again (no prompt) when the broker is `serving`; `pm stop` and `pm down` also stop or remove a broker container after `broker` was switched off
- `doctor`: checks host tools and prints swap encryption; no project needed
- Config keys, all with the files `user,project`: `broker` (`[general]`); `gh_apps_token_repos`, `gh_apps_token_perms`, `broker_refresh`, `gh_apps_client_id`, `gh_apps_installation_id`, `gh_apps_key_file`, `age_identity`, `broker_key_timeout` (`[container.broker]`); `broker_max_runtime` and `broker_revoke_grace` (`[general]`, `[container]`, `[container.broker]`); `git_author`, `git_app_name`, `git_app_email` (`[general]`, `[container]`, `[container.agent]`); environment names `SBXCTR_<KEY>`
- A relative `gh_apps_key_file` or `age_identity` resolves against `~/` in the user file and against the project root in the project file; `gh_apps_key_file` defaults to `~/.config/sbxctr/gh-app.pem.age`
- `config validate` warns when a mount target exposes personal `gh` credentials while the broker is on
- Version `5-toml_conf_broker` (tagged; `install` refuses it)
- macOS support through Homebrew GNU tools and a Podman machine; untested
- Tests: `tests/broker.bats`, `tests/mock-github-api.py`, `tests/sbxctr-*.bats`, and acceptance tests AT-B01 to AT-B07; `pm test` exports `SBXI_BROKER=on`
- Broker lifecycle by state: `pm up` and `pm start` read the broker state (`none`, `init`, `waiting`, `minting`, `serving`, `stale`) and load the key only when the broker needs it; the start order is `socket-owner`, healthy proxy, broker, key load, serving broker, agent; every wait is bounded by `broker_key_timeout`; Ctrl-C during the key load stops the broker; `pm broker-restart` always recreates only the broker and loads the key (AD-38, AD-39)
- One lifecycle command at a time per project: `up`, `start`, `broker-restart`, `stop`, and `down` take a lock that is released on exit, `die`, INT, and TERM
- Health checks: the broker (`broker-health`: socket exists and the token file is fresh) and, in `cfg-02-broker.yaml` only, the proxy (both egress sockets and both Squid ports); the broker keeps its state and token file in `/tmp/broker` (tmpfs, UID 10015, mode 0700)
- Fail closed: when no refresh succeeds before the token expires, the broker stops, attempts to revoke, and exits 1; at `broker_max_runtime` it exits 124; both print the recovery command, and compose does not restart it
- `broker-check` (top level and `pm`): reports the broker state and runs `gh-token-client check` in the agent through `gh`, so it tests the full path agent, socket, token, agent proxy, Squid, API; it shows the token prefix and length only and changes nothing
- `--max-runtime=<duration>` and `--revoke-grace=<seconds>` on `up`, `start`, and `broker-restart` set the broker run time and the old-token revoke grace for one run; neither is written to a file
- `broker_revoke_grace` (default 600 s; 60 to 3600 − `broker_refresh` − 60): the old token is revoked in the background after the grace, and the refresh period stays `broker_refresh`
- Broker keys are named by subject: `broker_`, `gh_apps_`, `gh_apps_token_`, `age_`, and `git_`; `gh_cli_` is reserved for the `gh` tool; the compose variables follow (`SBXI_BROKER*`, `SBXI_GH_APPS_*`)
- Shell completion for `broker-restart`, `broker-check`, the new options, and `doctor`; `-v` and the usage text show `5-toml_conf_broker`
- `GH_BROKER_TIMEOUT` (default 10 s) sets how long `gh-token-client` waits for the broker
- `doctor` reports `encryption unknown` for a device-mapper swap that is not dm-crypt
- `docs/github-app-setup.md`, `docs/spec-gh-token-broker.md`, `INSTRUCTIONS.md` section 12, AD-32 to AD-39, TD-07 to TD-09, and broker entries in `docs/dev-faq.md`
- Manual PR test matrix on GitHub-hosted runners: `/gh-test [<cells>]` in a PR comment or the `gh-test` workflow in the Actions tab runs bats and end-to-end tests on Linux (amd64, arm64; Podman, Docker) and macOS (bats only), and posts one report comment
- `INSTRUCTIONS.md`: "Testing a pull request on GitHub"; `docs/arch-decisions.md`: AD-26
- Deferred, not in this version: revoking tokens at a maximum age even when the refresh fails ([issue #7](https://github.com/bugrasan/sandbox-container/issues/7)), and broker end-to-end tests in CI against a mock GitHub API ([issue #8](https://github.com/bugrasan/sandbox-container/issues/8)); the broker stays untested on a container engine

### Changed

- `config show` reads a key from the most specific section first (`[container.<c>]`, `[container]`, `[general]`); without a flag it reads the project file, then the user file, then the default
- Built on `5-toml_conf`: the broker keys are TOML keys with sections and file scope (AD-35), compose receives `SBXI_BROKER*`, `SBXI_GH_APPS_*`, `SBXI_GIT_NAME`, and `SBXI_GIT_EMAIL`, and the broker depends on the service `proxy`
- `templates/squid.conf` is version 3: a `github` group in the agent allowlist, a second listener on port 3129 with its own rules for the broker; with the broker on, `pm up` stops when `local/squid.conf` lacks the listener (`config policy --diff` shows the change)
- `cfg-01-compose.yaml`: `proxy` forwards a second socket for the broker when its folder is mounted
- `Dockerfile.agent`: adds `gh-token-client`, a `gh` shim, and a system-level Git credential helper; with the broker off they change nothing
- `templates/squid.conf` version 3 makes `config validate`, `pm up`, and `config policy` warn about an outdated `local/squid.conf` for every user, broker on or off; with the broker off, merging is optional; merging adds the `github` group, which widens the agent allowlist for `github.com`, `api.github.com`, and `codeload.github.com` (see "Upgrade to version 5-toml_conf_broker")
- `sbxctr.sh` prepends the Homebrew GNU tools to `PATH` on macOS
- `sbxctr.sh` needs Bash 4.3 or later and exits with code 2 and a hint when it is older
- `pm up` and `pm start` no longer treat a running broker container as one that holds its key: the state decides (see Added)
- The agent starts only after the broker is `serving`; the broker waits for a healthy proxy (`cfg-02-broker.yaml`)

### Fixed

- `config gen --diff` no longer prints `Broken pipe` when `cmp` exits before it reads the template (seen on the macOS runner)
- `gh-test` install: adds `socat`, `jq`, `openssl`, and `python3` for the broker tests, and fails when a required tool is missing
- `gh-test` macOS cell: the install puts the GNU `gnubin` folders (`coreutils`, `findutils`, `gnu-sed`) first on `PATH`, so tests no longer fail on BSD `sed` and `find`
- Terminal tests (`init` error colors and prompts) run on macOS: the `run_in_tty` test helper uses BSD `script` syntax there

### Removed

- Four bats tests that ran the host `squid -k parse`: `sbxctr.sh` parses `squid.conf` only inside the proxy image, and the Podman end-to-end cells cover that path

## [5-toml_conf] - 2026-12-01

Breaking: a hard break with no migration; removed commands and old file names are unknown or ignored.
See `INSTRUCTIONS.md`, "Upgrade to version 5-toml_conf".

### Added

- Prerequisite: util-linux `getopt` (`getopt -T` must exit 4); the script checks it before every command and stops with an install hint; on macOS run `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH` (keg-only)
- Command-line parsing with long options (`--opt value` or `--opt=value`); the only short options are `-h` (every command) and `-v` (top level); abbreviated long options are errors
- Git-style help: `help`, `help <group>`, `help <command>`, `<group> -h`, and `<command> -h`; errors print one line and a `see 'sbxctr help <group>'` hint, with exit code 2 for usage errors
- `config` (alias `cf`) group with `show` (effective values and their origin: env, project, user, or default), `path`, `gen --user|--project` (with `--dry-run`, `--diff`, and `--force`), `keys`, `validate`, `policy`, and `mounts`
- `init --here`: use the current folder as the project folder; creates what is missing and refuses when `sbxctr.toml` exists; `--repo` is optional with it
- `exec [--service agent|proxy] [--] [<command>...]` runs a command in a project container with `podman exec`; default service `agent`, default command `bash`
- `update [--dry-run]` pulls the sandbox repo with `--ff-only`, lists the changed templates, and diffs them against `local/`; it never edits `local/`
- `completion bash|zsh [--aliases <list>] [--write [--force]]`
- `install [--aliases <list>] [--completion <list>|--no-completion]`: aliases are extra command names (list option: comma-separated, trimmed, no duplicates)
- `gh-test` macOS cell: the install adds `gnu-getopt` and puts its `bin` folder first on `PATH`
- `docs/spec-cli.md` and `docs/spec-toml-config.md`: specifications of the command line and the config files; `docs/arch-decisions.md`: AD-27

### Changed

- Breaking: the user config file is `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`; the project file and root marker is `<project>/sbxctr.toml`; `sbxctr.conf` and `.sbxctr` are ignored
- Breaking: the `[project]` section is gone; `runtime` is allowed in `[general]` only, and a `[project]` header is an unknown section
- Breaking: `cf check` is `config validate`, and `cf local` is `config policy`
- `config mounts` without a flag means `--update`; `--force` writes the file again from the template
- `config show` replaces `cf show`; it prints the config file paths, the local files, and a table of every key; the name, repo, worktrees, and mount list are gone
- `config keys` prints one block per key with env name, files, sections, default, and explanation instead of `<section>.<key>` lines
- `init` writes `sbxctr.toml`; errors and hints name `config policy` and `init --here`
- The program name in messages is the name the script runs as (`sbxctr.sh` or `sbxctr`)
- Version `5-toml_conf`: a tag may hold `_`; `install` still refuses a tagged version
- Breaking: the config key `complete_names` is `aliases`, with comma-separated items; `complete_names` is an unknown key, and `SBXCTR_COMPLETE_NAMES` is no longer read
- Breaking: file scope per key: `code_dir`, `sandbox_url`, `aliases`, and `install_dir` are user-only, and `runtime` is read from both files; a user-only key in `sbxctr.toml` prints a warning (`config validate`: an error) and is skipped
- `config gen --project` and `init` write a project body with only the keys that the project file may hold; `config gen --user` writes every key
- `install` copies the script to `<dir>/sbxctr.sh` (not `<dir>/sbxctr`), links `sbxctr` and each alias to it, and installs shell completion; a plain file `<dir>/sbxctr` from an older install needs `--force`
- `install` and `completion --write` share one install helper: it checks every target before it writes any, refuses a tagged version, a folder target, and an existing target without `--force` (also a dangling symlink), and writes through a temporary entry and `mv -f`; `completion --write` no longer moves a file into a folder of the target name with `--force`, and no longer replaces a dangling symlink without `--force`
- The short help lists `pm` and `dk` as command rows, and the `Sandbox` heading no longer names `podman`
- `config policy --diff` goes from `local/<file>` to `templates/<file>` (it was template to local), like `update`, `config mounts --diff`, and `config gen --diff`
- Diffs of `config policy`, `config mounts`, `config gen`, and `update` are colored only when the output is a terminal and `NO_COLOR` is unset; output to a pipe or file is plain `diff -u`

### Removed

- Breaking: `uc` and `user-config` (use `config gen --user` and `config keys`)
- Breaking: `mark` (use `init --here` in the project folder)
- Breaking: `sh`, `zsh`, `sh-file`, and `zsh-file` (use `completion bash|zsh [--write]`)
- Breaking: `cf check` and `cf local` (see Changed)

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
