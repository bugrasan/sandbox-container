# Agent sandbox, phase 1

Runs a coding agent in a container with no network, next to a Squid proxy sidecar that allows only a reviewed list of hostnames.
This is phase 1 of the handover (DEC-10, CFG-01-compose): the agent container and the proxy only.
Service containers, agent sockets, CFG-01-devc, and CFG-01-gha are later steps (S-03, S-04, S-09).
`sbxctr` creates the project layout, fetches the base files, and runs compose for you.

| File | Purpose |
|---|---|
| `sbxctr.sh` | Sandbox control (version 9-dev, the development build of version 9; needs Podman 6.2 or later, util-linux `getopt`, Git, `sha256sum`, and `jq`); each release carries it as its only asset, and `./sbxctr.sh install` installs it as the command `sbxctr`: `init` creates a project folder (`init --here` uses the current one); `update` shows new versions of the base and the images, asks, and applies them; `shadow` copies a base file to `sbx-local/` to edit it; `diff` shows a 3-way diff of a shadow; `exec` runs a command in a container (`--service agent\|proxy\|broker`); `pm` (`podman`) runs compose on rootless Podman; `dk` (`docker`) is not implemented yet; `config` (`cf`) shows, writes, and checks the config files and manages mounts; `completion` prints or installs shell completion; `doctor` checks the host tools; `install` copies the script to `~/.local/bin/sbxctr.sh`, links `sbxctr` and your aliases to it, and installs shell completion (a tagged version such as `7-my_tag` needs `--force`); `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, and `test` run the group of the default runtime; see `sbxctr help` and `sbxctr help <group>` |
| `sbx-base/` | Base files; `init` and `update` fetch them with Git from `[project] base_repo` at `base_ref` into the project's `sbx-base/` and write a `MANIFEST` |
| `sbx-base/compose.yaml` | Compose project: `socket` (one-shot, image `docker.io/library/debian:trixie-slim`, only `chown`), `proxy` and `agent` (published images `ghcr.io/bugrasan/sbx-proxy:1` and `ghcr.io/bugrasan/sbx-agent:1`); containers are named `<name>.socket`, `<name>.proxy`, and `<name>.agent` |
| `sbx-base/compose.podman.yaml` | Override for rootless Podman: maps UID 1000 to the host user |
| `sbx-base/compose.broker.yaml` | Override for the token broker (`[broker] enabled = "on"`): adds the `broker` service (`<name>.broker`, no network, image `ghcr.io/bugrasan/sbx-broker:1`), its socket volumes, the agent's read-only mount of the token socket, and the health checks of the broker and (in this file only) the proxy; untested on a container engine |
| `sbx-base/compose.mounts.yaml` | Home mounts of the agent, as commented examples; `config mounts` writes the project's shadow `sbx-local/compose.mounts.yaml` |
| `sbx-base/squid.conf` | Egress allowlist (CFG-00-squid), with a comment above every directive, the `github` group, the broker listener on port 3129, `shutdown_lifetime 15 seconds`, and commented examples to open up the proxy |
| `sbx-base/acceptance.sh` | AT-01 to AT-06, AT-09, AT-10, AT-16, AT-20, and AT-L1 to AT-L6 against a running project; AT-B01 to AT-B08 with the broker on; `sbxctr test` runs it |
| `images/agent/` | `Dockerfile` and `VERSION` of `sbx-agent`: `ghcr.io/bugrasan/devcontainer-base-ai/base:latest` (build argument `BASE_IMAGE`) plus `socat`, `dnsutils`, `iproute2`, `xxd`, and `gh-token-client` (with a `gh` shim and a system Git credential helper for the broker); `sudo` removed |
| `images/proxy/` | `Dockerfile` and `VERSION` of `sbx-proxy`: `docker.io/library/debian:trixie-slim` plus `squid` and `socat`; runs as UID 13 |
| `images/broker/` | `Dockerfile` and `VERSION` of `sbx-broker`: `docker.io/library/debian:trixie-slim` plus `bash`, `openssl`, `curl`, `jq`, `socat`; runs as UID 10015; also the broker scripts: `gh-app-token` (mints and refreshes tokens), `broker-entrypoint`, `broker-load-key` (key over stdin into a FIFO), `broker-health` (health check), and `gh-token-client` (agent side: git credential helper, `gh` shim, and `check` for `broker-check`) |
| `.github/workflows/` | `gh-test.yaml` (PR test matrix), `release.yaml` (release of a tag `v<n>`), and `images.yaml` (builds and publishes the images to GitHub Container Registry, GHCR) |
| `.github/scripts/` | `image-checks.sh` (checks the image `VERSION` bumps) and the `gh-test-*.sh` scripts |
| `docs/` | `spec-layout-v2.md` (project layout of version 8), `spec-cli.md`, `spec-toml-config.md`, `github-app-setup.md` (one-time GitHub App setup for the broker), `spec-gh-token-broker.md`, `spec-gh-test.md`, `dev-faq.md`, `arch-decisions.md`, `tech-debt.md` |
| `CHANGELOG.md` | Changes per version of `sbxctr.sh`; add each change under `[Unreleased]` in the same commit |
| `tests/sbxctr*.bats` | Tests of `sbxctr.sh` with stubbed container tools; no container engine needed |
| `tests/broker.bats`, `tests/mock-github-api.py` | Tests of the broker scripts against a mock GitHub API; no container engine needed |

## Layout

`sbxctr init` creates one project folder per sandbox; `init --here` turns the current folder into one.
The file `sbxctr.toml` marks the project root, and its key `[project] name` is the project name `<name>`.
The folder name does not have to match it, so you can move or rename the folder.
`<code dir>` is `~/code` unless you set `code_dir` (file or `SBXCTR_CODE_DIR`) or pass `--code-dir`.

```text
<code dir>/<name>/             # project folder; the folder with sbxctr.toml is the project root
├── sbxctr.toml                # root marker and project config (TOML)
├── .hidden                    # mnt-home, sbx-base, sbx-keep, sbx-local
├── mnt-home/                  # entries mounted at /home/vscode/<target>
├── mnt-workspaces/            # mounted read-write at /workspaces
│   ├── <repo>/                # clone of a repo; [agent] working_dir may point into one of them
│   └── worktrees/<repo>/<branch>/
├── sbx-base/                  # read-only base snapshot; replaced by update
│   ├── MANIFEST               # version, source, ref, commit, and sha256 of each file
│   ├── acceptance.sh
│   ├── compose.yaml
│   ├── compose.podman.yaml
│   ├── compose.broker.yaml
│   ├── compose.mounts.yaml
│   ├── squid.conf
│   └── images/<image>/        # build trees of the repo's images/
├── sbx-keep/                  # copies of keep; created by the first keep
└── sbx-local/                 # your changes
    ├── SHADOWS                # one record per shadowed base file
    ├── IMAGES.lock            # image digests
    ├── .ancestor/<f>          # the base file at shadow time, one per shadow
    ├── images/<image>/        # optional custom Dockerfile
    └── <f>                    # shadows and extra files
```

A file `sbx-local/<f>` with a record in `SHADOWS` replaces `sbx-base/<f>` as a whole; this is the effective file.
The repository holds the sources of the base files and the images:

```text
sandbox-container/
├── sbxctr.sh                  # the command; the only release asset
├── sbx-base/                  # base files, without MANIFEST
├── images/
│   ├── agent/                 # Dockerfile, VERSION
│   ├── proxy/                 # Dockerfile, VERSION
│   └── broker/                # Dockerfile, VERSION, broker scripts
├── .github/
│   ├── workflows/             # gh-test.yaml, release.yaml, images.yaml
│   └── scripts/               # image-checks.sh, gh-test-*.sh
├── docs/
└── tests/
```

| Host path | Container path |
|---|---|
| `<project folder>/mnt-workspaces/` | `/workspaces`, read-write; the working directory is `[agent] working_dir`, or the image default `/home/vscode` when it is unset |
| `<project folder>/mnt-home/<source>` | `/home/vscode/<target>`, as listed in the effective `compose.mounts.yaml` |
| effective `squid.conf` (`sbx-local/` or `sbx-base/`) | `/config/squid.conf` in `proxy`, read-only |

The project folder, `sbxctr.toml`, `sbx-base/`, `sbx-local/`, `sbx-keep/`, and `.hidden` are not mounted into the agent.
The agent therefore cannot rewrite its own policy (handover 0.4); `up` refuses a compose config that mounts `sbx-base/` or `sbx-local/` into the agent.
With the broker on, the agent also mounts the volume `broker-sock` at `/run/broker`, read-only; it holds only the token socket.

## Run

Rootless Podman, after the one-time setup in `INSTRUCTIONS.md`.
`sbxctr` needs util-linux `getopt`: Linux has it; on macOS run `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH` (the formula is keg-only).

Install `sbxctr` from the latest release, then create the project folder:

```bash
curl -fsSL https://raw.githubusercontent.com/bugrasan/sandbox-container/main/install.sh | sh
sbxctr init --repo <git URL or path>
cd ~/code/<name>
```

`install.sh` downloads the program for your computer (Linux on x86-64 or arm64, macOS on Apple silicon), checks it with `SHA256SUMS`, and runs `sbxctr install`:

```bash
S=https://raw.githubusercontent.com/bugrasan/sandbox-container/main/install.sh
curl -fsSL $S | sh -s -- --dev                          # the newest release, also a dev version
curl -fsSL $S | sh -s -- --release 10.0.0               # a certain release
curl -fsSL $S | sh -s -- --aliases sb --no-completion   # with options of 'sbxctr install'
```

- `--force` replaces an installed version; a dev version always gets it
- `v7` and `v8` are a Bash script without `SHA256SUMS`; they are installed with a warning. Older releases have no file to download
- The version from 10.0.0 on is a Rust program from the branch `feat/rust-port`, whose `README.md` describes it; this branch has the Bash script

- `init` asks nothing; add `--interactive` for prompts and a confirmation
- `init` clones the repo into `mnt-workspaces/<repo>/`, writes `sbxctr.toml`, and fetches `sbx-base/` with Git from `[project] base_repo` at `base_ref`
- `base_repo` (option `--base-repo`, default `bugrasan/sandbox-container`) takes `<owner>/<name>` on GitHub, an `https://` or `ssh://` URL, `git@<host>:<path>`, or a local absolute or `~/` path
- `base_ref` (option `--base-ref`, default `v<VERSION>`, the tag of the running `sbxctr.sh`) takes a branch, a tag, a full 40-hex commit hash, or a full ref such as `refs/pull/123/head`
- The fetch is shallow and takes the repo folders `sbx-base/` and `images/`; `images/` lands in `sbx-base/images/`
- Until the release of a version exists, a dev build needs `base_ref`, for example `--base-ref <branch>`
- `init --here` in an existing folder keeps what exists and needs no `--repo`; see `INSTRUCTIONS.md`, "Use the current folder"
- `init` always writes `[project] name`: lowercase letters, digits, `-`, and `_`, starting with a letter or digit, at most 31 characters
- Without `--name`, the name comes from the repo URL, for example `my-app` for `My.App.git`; with `--here` or `--dir`, it is the folder name
- Project names must be unique on a machine: `sbxctr` stops when the containers of the name belong to another folder that still exists, so give a copied project folder its own name
- `--code-dir <path>` sets the folder that holds the project folders for one run; it beats `SBXCTR_CODE_DIR` and the file key `code_dir`, and excludes `--dir` and `--here`
- `up` sets `worktree.useRelativePaths` inside the agent for each repo in `mnt-workspaces/`; `init --no-relative-worktrees` writes `relative_worktrees = "off"` to turn that off
- Version 7 has no migration: a project of version 6 or older is created again with `init`
- This repository started as `.agent-policy/` of `bugrasan/devcontainer-base-ai` (see `docs/dev-faq.md`, "Where does this repository come from?")

`init` prints the project folder and name, then one status line per step when the step ends, then the next steps.
A status line holds a glyph, the object, a status word, and details, as in Docker Compose: `✔` done, `-` skipped, `!` warning, `✘` error.
A failed clone or fetch prints an `Error` line and continues; `init` then exits with code 1.
For example, `sbxctr init --repo https://github.com/acme/demo.git` in `~/code`:

```text
Project folder: /home/u/code/demo
Project name:   demo
 ✔ mnt-home/                  Created
 ✔ mnt-workspaces/worktrees/  Created
 ✔ sbx-local/SHADOWS          Created
 ✔ .hidden                    Created
 ✔ mnt-workspaces/demo/       Cloned    https://github.com/acme/demo.git
 ✔ sbxctr.toml                Created
 ✔ sbx-base/                  Fetched   v8

Next steps:
  cd /home/u/code/demo
  # put home mount sources in mnt-home/, then:
  sbxctr config mounts
  sbxctr up
```

Every command that changes or checks files prints such status lines.
On a terminal they have glyphs and aligned columns; in a pipe or a file they are plain lines such as `sbx-base/ Fetched v8`.
`--console auto|tty|plain` or `SBXCTR_CONSOLE` picks the form; the terminal form cuts long cells to the width of the terminal (80 to 120 columns), and `plain` shows them in full; see `INSTRUCTIONS.md`, "Output".
Command blocks hold commands as they are and text as `# ` comments, so you can paste them into a shell.
The `cd` line appears only when you are not in the project folder already.

Every error that exits with code 1, every warning, and every `!` or `✘` line has a line `hint: <next step>` below it; lines in a row with the same hint share one.
Set `hints = "off"` in `[user]`, or `SBXCTR_HINTS=off`, to drop all these lines.

Set defaults once in `~/.config/sbxctr/config.toml` (or `$XDG_CONFIG_HOME/sbxctr/config.toml`).
The file is TOML with sections; `sbxctr` parses it and never sources it, so shell syntax stays literal.
A command-line option beats an environment variable, which beats the project `sbxctr.toml`, which beats this file:

```toml
[user]
code_dir = "~/code"
aliases = "sc,sbx"
install_dir = "~/.local/bin"

[project]
runtime = "podman"
base_repo = "bugrasan/sandbox-container"
```

A project file `sbxctr.toml` overrides the defaults for one project:

```toml
[project]
name = "demo"
base_ref = "v8"

[agent]
working_dir = "/workspaces/api"
git_author = "host"

[broker]
enabled = "on"
gh_apps_token_repos = "api"
```

The section of a key says its scope:
- `[user]` holds `code_dir`, `install_dir`, `aliases`, and `hints`; only the user file may hold it
- `[project]`, `[agent]`, `[proxy]`, and `[broker]` hold defaults in the user file and overrides in `sbxctr.toml`
- Only `sbxctr.toml` may hold `[project] name`, `[agent] working_dir`, and `[broker] gh_apps_token_repos`
- `[agent] working_dir` is the agent's working directory; without it, the agent starts in the image default `/home/vscode`
- `[agent] git_author` (`none`, `host`, or `app`; default `none`) sets the Git identity of the agent, with or without the broker (`INSTRUCTIONS.md`, "Git identity of the agent")
- Every key lives in exactly one section; `[general]` and the container sections of version 6 are unknown, and `CHANGELOG.md` lists where their keys moved
- The env name is `SBXCTR_<KEY>`, for example `SBXCTR_BASE_REF`; a key in several sections, and `enabled` and `working_dir`, add the section, for example `SBXCTR_AGENT_BUILD`, `SBXCTR_BROKER_ENABLED`, and `SBXCTR_AGENT_WORKING_DIR`; `name` and `gh_apps_token_repos` have none
- `runtime` (`podman` or `docker`, default `podman`) picks the runtime of the top-level commands; `docker` is not implemented yet

`sbxctr config gen --user` writes the user file with every section and key commented out, its default, and a one-line explanation; add `--dry-run` to print it, `--diff` to compare, or `--force` to replace an existing file and keep a backup `<file>.bak-<UTC time>`.
`sbxctr config gen --project` does the same for `sbxctr.toml`.
`sbxctr config keys` lists each key with its env name, files, section, default, and explanation.
`sbxctr config show` prints the effective value of every key as `<section>.<key>` and where it comes from; `config path` prints the file paths; `config validate` checks the files.
Sections, keys, and the TOML subset: `INSTRUCTIONS.md`, section 1.

Change a base file with a shadow:
- `sbx-base/` is a read-only snapshot; never edit it
- `sbxctr shadow <file>` copies `sbx-base/<file>` to `sbx-local/<file>`, which then replaces the base file; edit the copy
- After `sbxctr update`, a shadow is stale when its base file changed; `up` refuses to start until you merge (`sbxctr diff <file>`, edit, then `sbxctr shadow --ack <file>`), unless `[project] stale_shadow = "warn"`
- Details: `INSTRUCTIONS.md`, section 4 and "Update the sandbox"

Edit the egress allowlist:
- Run `sbxctr shadow squid.conf` once, then edit `sbx-local/squid.conf`
- Add your project hosts: uncomment `acl project`, comment out the short `acl allowlist` line, and uncomment the long one below it
- Remove `lan` from the long line unless you also uncomment `acl lan` and `http_access allow lan`; Squid stops on a name it cannot find (`ACL not found: lan`)
- After a change, run `sbxctr proxy-restart`; it checks the file and restarts only the proxy
- To allow all hosts except a deny list, or to disable filtering, enable an "Open up the proxy" example in `sbx-local/squid.conf` (see `INSTRUCTIONS.md`, "Open up the proxy"); the agent can then reach any public host

Start and stop:

```bash
sbxctr config mounts         # optional: enable or add the entries of mnt-home/ in sbx-local/compose.mounts.yaml;
                             # for .config and .cache it enables only the base lines .config/gh and .cache/uv
sbxctr config validate       # check the config files, the base snapshot, the shadows, the mounts, and the broker settings
sbxctr pm up                 # pulls the published images on first use
sbxctr pm test               # acceptance tests
sbxctr pm stop               # stop the containers; keep them and the socket volume
sbxctr pm start              # start them again
sbxctr pm down               # stop and remove everything, including the socket volume
sbxctr pm down --now         # same, with a short per-container stop timeout (`down_now_timeout`, default 3 s); can skip token revocation
```

Aliases: `pm` = `podman`, `dk` = `docker`, `cf` = `config`.
The commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, and `test` also work without a group, for example `sbxctr up`; they run the group of the default runtime (`runtime`, default `podman`).

Images:
- By default, `up` uses the images that CI publishes to GHCR: `ghcr.io/bugrasan/sbx-agent:1`, `sbx-proxy:1`, and `sbx-broker:1`
- `[agent]`, `[proxy]`, and `[broker]` take Compose's `image`, `build`, and `pull_policy` (default `missing`) for their service
- `build` names a folder with a `Dockerfile`: `build = "sbx-base/images/agent"` builds the fetched agent image, and `build = "sbx-local/images/agent"` a custom one
- `sbxctr build` builds every service with `build` (`--pull` pulls newer base images), and `sbxctr up --build` builds first; without `image`, the tag is `localhost/sbx-<image>:<name>-<version>`
- `init` pins the other images to their digests in `sbx-local/IMAGES.lock`; `sbxctr update` shows newer versions and rebuilds, asks, and changes the lock
- Details: `INSTRUCTIONS.md`, section 7

Install options:

```bash
./sbxctr.sh install [--install-dir <dir>] [--aliases <list>] [--completion <list>|--no-completion] [--force]
```

- It writes `<dir>/sbxctr.sh` (default `~/.local/bin`), the symlink `<dir>/sbxctr`, one symlink per alias, and completion for the shell in `$SHELL` (`bash` or `zsh`)
- `--aliases sc,sbx` adds the names `sc` and `sbx`; `--completion bash,zsh` picks the shells; `--no-completion` skips completion
- It checks every target first and writes nothing when one fails; `--force` replaces only the existing targets selected for this run (by `<dir>`, the aliases, and the completion shells), without a backup
- A tagged version such as `7-my_tag` is refused with `install: version <VERSION> is a tagged build; use --force to continue`; `--force` allows it
- `completion bash|zsh --write` follows the same rules for the completion files of that shell
- To update `sbxctr`, download the asset of the new release, run `./sbxctr.sh install --force`, and then `sbxctr update` in each project; `up` and `config validate` warn when `sbx-base/` is from another release
- Run `./sbxctr.sh install -h` for the options

`sbxctr` walks up from the current folder to the first folder that holds a file `sbxctr.toml`, and works on that project.
It never looks at its own location; a project holds no copy of `sbxctr.sh`.
Without a marker it stops with `no project root found`; add one to an existing project folder with `sbxctr init --here`.
`sbxctr.toml` also holds project settings and beats the user config file (see `INSTRUCTIONS.md`, section 1).

The containers are named `<name>.agent`, `<name>.proxy`, and `<name>.socket`.
The network and the volume keep the compose names (`<name>_default`, `<name>_egress`).
`socket` runs `docker.io/library/debian:trixie-slim` and only changes an owner.
The first `pm up` pulls the images and can take minutes (see `INSTRUCTIONS.md`, "Troubleshooting").

`sbxctr config show` prints the config file paths, the effective file of each base file, the base version, and the effective value of every key.
Open a shell or start an agent session in a running container from any folder of the project:

```bash
sbxctr exec                    # bash in the agent
sbxctr exec claude             # an agent session
sbxctr exec --service proxy    # bash in the proxy
sbxctr exec --service broker   # a command in the broker ([broker] enabled)
sbxctr keep .copilot           # copy files of the agent to sbx-keep/
```

Shell completion for `sbxctr.sh`, `sbxctr`, and your aliases; `install` does this for you (default paths; see `INSTRUCTIONS.md`, "Shell completion"):

```bash
sbxctr completion bash --write   # bash: writes ~/.local/share/bash-completion/completions/sbxctr.sh and a link per name
sbxctr completion zsh --write    # zsh: writes ~/.local/share/zsh/site-functions/_sbxctr; add the printed fpath line to ~/.zshrc
```

GitHub token broker (optional, off by default): short-lived GitHub App tokens for `git` and `gh` in the agent, with the app key outside the agent container.

```bash
sbxctr doctor                # check the host tools
sbxctr pm up                 # with [broker] enabled = "on": asks for the key on the host terminal
sbxctr pm broker-restart     # recreate the broker and load the key again (alias: broker-restart)
sbxctr broker-restart --max-runtime=2h --revoke-grace=800   # restart with a new run time and grace, this run only
sbxctr broker-check          # report the broker state and test the token and gh in the agent; changes nothing
```

- With the broker on, `gh_apps_token_repos` in `[broker]` of `sbxctr.toml` is required: the repos that the token may reach, comma-separated
- The other broker keys (`enabled`, `broker_*`, `gh_apps_*`, and `age_identity`) go into `[broker]` of `config.toml` or `sbxctr.toml`; `gh_apps_key_file` and `age_identity` resolve a relative path against `~/` in the user file and against the project root in the project file
- `broker_max_runtime` (default `4h`; `0` for no limit) and `broker_revoke_grace` (default `600` s, range 60 to 3600 − `broker_refresh` − 60) bound a broker run; the options `--max-runtime` and `--revoke-grace` of `up`, `start`, and `broker-restart` beat the keys for one run
- Lifecycle: `pm up` and `pm start` read the broker state (`none`, `init`, `waiting`, `minting`, `serving`, `stale`) and load the key only when the broker needs it; every wait is bounded; one lifecycle command at a time per project
- The broker stops by itself (fail closed) when no refresh succeeds before the token expires, or at `broker_max_runtime`; it prints the recovery command, and `broker-restart` brings it back with a new key load
- One-time setup: [`docs/github-app-setup.md`](docs/github-app-setup.md); settings and troubleshooting: `INSTRUCTIONS.md`, section 12
- Decisions: AD-32 to AD-39 in `docs/arch-decisions.md`; limits: TD-07 to TD-09 in `docs/tech-debt.md`
- Phase A: rootless Podman on Linux and macOS; the key is decrypted on the host by `age` and sent over stdin into the broker's memory

Docker: the `dk` group of `sbxctr` is not implemented yet; planned after `pm` is stable.
The manual path is untested (full steps: `INSTRUCTIONS.md`, section 11):
- Run from the project folder; export `SBXI_NAME=<name>`, `SBX_SQUID_CONF=<absolute path of the effective squid.conf>`, `AGENT_UID=1000`, and `AGENT_GID=1000`; unset `COMPOSE_PROJECT_NAME`, which would override the project name
- Export `COMPOSE_FILE` with the absolute paths of the effective `compose.yaml` and `compose.mounts.yaml`, joined by `:`
- The published agent image runs as UID 1000; with another host UID, see TD-01 in `docs/tech-debt.md`
- Plain `docker compose` without `COMPOSE_FILE` does not find the files: the default file names are `compose.yaml` and `docker-compose.yaml` in the current folder ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/))

## Status

Untested: the handover marks CFG-01-compose as untested (S-02), and this environment had no container engine.
Run AT-01 to AT-26 (handover section 12) and AT-L1 to AT-L6 on Docker and on Podman before relying on it.
Open points that affect this build: IPv6 (OPEN-08) and agent UID without an account (OPEN-15).
The token broker (`5-toml_conf_broker`) and the macOS support are untested on a container engine; the broker scripts and `sbxctr.sh` are tested with a mock GitHub API and stubbed tools (`bats tests/`).
Run AT-B01 to AT-B07 on Linux and macOS, and check `exec -T` stdin on Podman, before relying on it (FUT-07 in `docs/spec-gh-token-broker.md`).
The 2026-12-02 macOS `gh-test` cell ran with failures; a successful run after the planned fixes is unverified.
The lifecycle, health, `broker-check`, and revoke-grace behavior follows the settled spec (`docs/spec-gh-token-broker.md`, v4); no container-engine run has verified it.
The `project` and `lan` ACLs in `sbx-base/squid.conf` are commented examples; shadow the file and add real hosts in `sbx-local/squid.conf`.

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
- Phase 3 or later (optional): hide the host username and home path that `mount` shows inside rootless Podman containers
  - Cause: the overlay mount options (`lowerdir`, `upperdir`, `workdir`) list the host's Podman storage path under `~/.local/share/containers/storage`
  - Option: set `graphroot` in `~/.config/containers/storage.conf` to a neutral path, or run the sandbox under a dedicated host user (untested)
  - See [`docs/dev-faq.md`](docs/dev-faq.md)

## License

MIT; see `LICENSE`.
