# Agent sandbox

Runs a coding agent in a container whose only way out is a Squid proxy sidecar, which allows only the hostnames that you open.
`sbxctr` creates the project layout, and makes the containers from published images with rootless Podman.

**This branch is on the way to version 11.0.0:** the token broker, the base files with their shadows, and the local builds of images are gone. The proxy adds your credentials for Claude and GitHub instead, and no host is open by default.

| File | Purpose |
|---|---|
| `src/`, `Cargo.toml` | Sandbox control `sbxctr`, one Rust binary (needs Podman 6.2 or later and Git); each release carries it for Linux (x86-64, arm64) and macOS (Apple silicon), and `./sbxctr install` installs it as the command `sbxctr`: `init` creates a project folder (`init --here` uses the current one); `update` looks for newer images, asks, and applies them; `exec` runs a command in a container (`--service agent\|proxy`); `keep` copies files of a container to the project; `cred` manages your credentials; `pm` (`podman`) runs the containers with rootless Podman; `dk` (`docker`) is not implemented yet; `config` (`cf`) shows, writes, and checks the config files and manages mounts; `completion` prints or installs shell completion; `doctor` checks the host tools; `install` copies the binary to `~/.local/bin/sbxctr`, links your aliases to it, and installs shell completion (a tagged version such as `7-my_tag` needs `--force`); `up`, `ps`, `stop`, `start`, `down`, and `proxy-restart` run the group of the default runtime; see `sbxctr help` and `sbxctr help <group>` |
| `images/agent/` | `Dockerfile` and `VERSION` of `sbx-agent`: `ghcr.io/bugrasan/devcontainer-base-ai/base:latest` (build argument `BASE_IMAGE`) plus `dnsutils`, `iproute2`, and `xxd`; `sudo` removed |
| `images/proxy/` | `Dockerfile` and `VERSION` of `sbx-proxy`: `docker.io/library/debian:trixie-slim` plus `squid-openssl`; runs as UID 13, with the start script `proxy-start`; with the helper `proxy-credential` (AD-95, AD-102), and the rules of the proxy in `squid.conf` (AD-99); its list `allowed-hosts` is empty (AD-104) |
| `.github/workflows/` | `gh-test.yaml` (PR test matrix), `rust.yaml` (format, lints, unit tests, and crate checks), `release.yaml` (release of a tag such as `10.0.0`), and `images.yaml` (builds and publishes the images to GitHub Container Registry, GHCR) |
| `.github/scripts/` | `image-checks.sh` (checks the image `VERSION` bumps) and the `gh-test-*.sh` scripts |
| `docs/` | `spec-layout-v2.md` (project folder, containers, and images), `spec-cli.md`, `spec-toml-config.md`, `spec-gh-test.md`, `threat-model.md`, `dev-faq.md`, `arch-decisions.md`, `tech-debt.md` |
| `CHANGELOG.md` | Changes per version of `sbxctr`; add each change under `[Unreleased]` in the same commit |
| `tests/sbxctr*.bats` | Tests of `sbxctr` with stubbed container tools, and its specification; no container engine needed |
| `tests/live/` | Tests with real containers; `acceptance.sh` has AT-01 to AT-23 and AT-L1 to AT-L6 against a running project |

## Layout

`sbxctr init` creates one project folder per sandbox; `init --here` turns the current folder into one.
The file `sbxctr.toml` marks the project root, and its key `[project] name` is the project name `<name>`.
The folder name does not have to match it, so you can move or rename the folder.
`<code dir>` is `~/code` unless you set `code_dir` (file or `SBXCTR_CODE_DIR`) or pass `--code-dir`.

```text
<code dir>/<name>/             # project folder; the folder with sbxctr.toml is the project root
├── sbxctr.toml                # root marker and project config (TOML)
├── .hidden                    # mnt-home, sbx-keep, sbx-local
├── mnt-home/                  # entries mounted at /home/vscode/<target>
├── mnt-workspaces/            # mounted read-write at /workspaces
│   ├── <repo>/                # clone of a repo; [agent] working_dir may point into one of them
│   └── worktrees/<repo>/<branch>/
├── sbx-keep/                  # copies of keep; created by the first keep
└── sbx-local/                 # files of sbxctr, never mounted into the agent
    ├── IMAGES.lock            # image digests
    ├── allowed-hosts          # made from allowed_hosts for the proxy
    ├── squid-in-use.conf      # copy of squid_file for the proxy
    ├── mode.conf              # only for an open proxy (allow_all_hosts)
    ├── credential-hosts       # made from the enabled credentials for the proxy
    └── credentials/, credentials.age   # of a project with mode = "dedicated"
```

The repository holds the sources of `sbxctr` and the images:

```text
sandbox-container/
├── src/, Cargo.toml           # the command sbxctr; a release carries one binary per target
├── credentials/               # credential files for 'sbxctr cred install'
├── credentials-contrib/       # the same, from the community
├── images/
│   ├── agent/                 # Dockerfile, VERSION
│   └── proxy/                 # Dockerfile, VERSION, rules of Squid
├── .github/
│   ├── workflows/             # gh-test.yaml, rust.yaml, release.yaml, images.yaml
│   └── scripts/               # image-checks.sh, gh-test-*.sh
├── docs/
└── tests/
```

| Host path | Container path |
|---|---|
| `<project folder>/mnt-workspaces/` | `/workspaces`, read-write; the working directory is `[agent] working_dir`, or the image default `/home/vscode` when it is unset |
| `<project folder>/mnt-home/<source>` | `/home/vscode/<target>`, as listed in `[agent] mounts` |
| `sbx-local/allowed-hosts`, the open hosts; for the shared proxy in `~/.config/sbxctr/proxy/`, as the next one | `/config/allowed-hosts` in `proxy`, read-only |
| `sbx-local/squid-in-use.conf`, a copy of `[proxy] squid_file`, if set | `/config/squid.conf` in `proxy`, read-only |
| `sbx-local/mode.conf`, for an open proxy | `/config/mode.conf` in `proxy`, read-only |
| `sbx-local/credential-hosts`, only with an enabled credential | `/config/credential-hosts` in `proxy`, read-only |
| the volume `<name>.proxy.credentials`, in memory, only with an enabled credential | `/run/credentials` in `proxy`, read-only |

The project folder, `sbxctr.toml`, `sbx-local/`, `sbx-keep/`, and `.hidden` are not mounted into the agent.
The agent therefore cannot rewrite its own policy; `up` refuses a `mnt-home/` or `mnt-workspaces/` that leads to one of them.

## Run

Rootless Podman, after the one-time setup in `INSTRUCTIONS.md`.
`sbxctr` is one static binary; `sbxctr doctor` checks the tools it runs.

Install `sbxctr` from the latest release, then create the project folder; on arm64 use the asset `sbxctr-aarch64-unknown-linux-musl`, on a Mac `sbxctr-aarch64-apple-darwin`:

```bash
curl -fsSL -o sbxctr https://github.com/bugrasan/sandbox-container/releases/latest/download/sbxctr-x86_64-unknown-linux-musl
chmod +x sbxctr
./sbxctr install
sbxctr init --repo <git URL or path>
cd ~/code/<name>
```

- `init` asks nothing; add `--interactive` for prompts and a confirmation
- `init` clones the repo into `mnt-workspaces/<repo>/`, writes `sbxctr.toml`, and pins the images in `sbx-local/IMAGES.lock`
- `init --here` in an existing folder keeps what exists and needs no `--repo`; see `INSTRUCTIONS.md`, "Use the current folder"
- `init` always writes `[project] name`: lowercase letters, digits, `-`, and `_`, starting with a letter or digit, at most 31 characters
- Without `--name`, the name comes from the repo URL, for example `my-app` for `My.App.git`; with `--here` or `--dir`, it is the folder name
- Project names must be unique on a machine: `sbxctr` stops when the containers of the name belong to another folder that still exists, so give a copied project folder its own name
- `--code-dir <path>` sets the folder that holds the project folders for one run; it beats `SBXCTR_CODE_DIR` and the file key `code_dir`, and excludes `--dir` and `--here`
- `up` sets `worktree.useRelativePaths` inside the agent for each repo in `mnt-workspaces/`; `init --no-relative-worktrees` writes `relative_worktrees = "off"` to turn that off
- A project of version 10 works on; see "Projects of version 10"
- This repository started as `.agent-policy/` of `bugrasan/devcontainer-base-ai` (see `docs/dev-faq.md`, "Where does this repository come from?")

`init` prints the project folder and name, then one status line per step when the step ends, then the next steps.
A status line holds a glyph, the object, a status word, and details, as in Docker Compose: `✔` done, `-` skipped, `!` warning, `✘` error.
A failed clone or image check prints an `Error` line and continues; `init` then exits with code 1.
For example, `sbxctr init --repo https://github.com/acme/demo.git` in `~/code`:

```text
Project folder: /home/u/code/demo
Project name:   demo
 ✔ mnt-home/                  Created
 ✔ mnt-workspaces/worktrees/  Created
 ✔ sbx-local/                 Created
 ✔ .hidden                    Created
 ✔ mnt-workspaces/demo/       Cloned    https://github.com/acme/demo.git
 ✔ sbxctr.toml                Created
 ✔ sbx-local/IMAGES.lock      Created

Next steps:
  cd /home/u/code/demo
  # put home mount sources in mnt-home/, then:
  sbxctr config mounts
  sbxctr up
```

Every command that changes or checks files prints such status lines.
On a terminal they have glyphs and aligned columns; in a pipe or a file they are plain lines such as `sbxctr.toml Created`.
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
```

A project file `sbxctr.toml` overrides the defaults for one project:

```toml
[project]
name = "demo"

[agent]
working_dir = "/workspaces/api"
git_author = "host"
mounts = [
  ".claude:/home/vscode/.claude",
  ".config/gh:/home/vscode/.config/gh:ro",
]
```

The section of a key says its scope:
- `[user]` holds `code_dir`, `install_dir`, `aliases`, `hints`, and `hint_alias`; only the user file may hold it
- `[project]`, `[agent]`, and `[proxy]` hold defaults in the user file and overrides in `sbxctr.toml`
- Only `sbxctr.toml` may hold `[project] name`, `[agent] working_dir`, and `[agent] mounts`
- `[agent] working_dir` is the agent's working directory; without it, the agent starts in the image default `/home/vscode`
- `[agent] mounts` is a list of `"<source>:<target>[:<mode>]"`: a path in `mnt-home/`, a path below `/home/vscode`, and optionally `ro`, `z`, or `Z`
- `[agent] git_author` (`none`, `host`, or `app`; default `none`) sets the Git identity of the agent (`INSTRUCTIONS.md`, "Git identity of the agent")
- Every key lives in exactly one section; an unknown key or section is a warning, and it is skipped
- The env name is `SBXCTR_<KEY>`, for example `SBXCTR_RUNTIME`; a key in several sections, and `working_dir`, add the section, for example `SBXCTR_AGENT_PULL_POLICY` and `SBXCTR_AGENT_WORKING_DIR`; `name`, `mounts`, `allowed_hosts`, and `allow_all_hosts` have none
- `runtime` (`podman` or `docker`, default `podman`) picks the runtime of the top-level commands; `docker` is not implemented yet

`sbxctr config gen --user` writes the user file with every section and key commented out, its default, and a one-line explanation; add `--dry-run` to print it, `--diff` to compare, or `--force` to replace an existing file and keep a backup `<file>.bak-<UTC time>`.
`sbxctr config gen --project` does the same for `sbxctr.toml`.
`sbxctr config keys` lists each key with its env name, files, section, default, and explanation.
`sbxctr config show` prints the effective value of every key as `<section>.<key>` and where it comes from, after the paths of the files; `config validate` checks the files.
Sections, keys, and the TOML syntax: `INSTRUCTIONS.md`, section 1.

Open hosts for the agent; without that, it reaches none:
- Credential files open hosts, with or without a login: `sbxctr cred install` lists them, and, for example, `sbxctr cred install npm-no-cred` and `sbxctr up` open npm. `--contrib` has those of the community
- For other hosts, set `allowed_hosts = ["example.com", ".example.org"]` in `[proxy]` of `~/.config/sbxctr/config.toml`, then run `sbxctr up`; it applies to all projects
- For a list of one project, set it in `sbxctr.toml` together with `mode = "dedicated"`; the project then gets a proxy of its own
- For all public hosts, with HTTPS only: `sbxctr proxy-restart --allow-all-hosts` for now, or `allow_all_hosts = true` in `[proxy]`. The agent can then send data to any host
- For own Squid rules, set `squid_file` to a `squid.conf` of your own
- Details: `INSTRUCTIONS.md`, sections 8 and 9

Use your logins without giving the agent the credentials:
- Claude subscription: on the host, run `claude setup-token`, then `sbxctr cred install claude` and `sbxctr up`; never log in inside the agent
- GitHub: the same with `github-git` for `git` and `github-api` for `gh`, each with a fine-grained token of its own
- GitHub Copilot CLI: `github-copilot`, with a token that can be of another account. OpenRouter: `openrouter`
- Details, the rights of these tokens, and the API key of Claude: `INSTRUCTIONS.md`, section 8

Start and stop:

```bash
sbxctr config mounts         # optional: add the entries of mnt-home/ to [agent] mounts in sbxctr.toml;
                             # of .config and .cache it takes only .config/gh and .cache/uv
sbxctr config validate       # check the config files and the mounts
sbxctr pm up                 # pulls the published images on first use
sbxctr pm stop               # stop the containers and keep them
sbxctr pm stop --now         # same, with a short stop timeout per container (`down_now_timeout`, default 3 s)
sbxctr pm start              # start them again
sbxctr pm down               # stop and remove the containers and their networks
sbxctr pm down --now         # same, with a short per-container stop timeout (`down_now_timeout`, default 3 s)
```

Aliases: `pm` = `podman`, `dk` = `docker`, `cf` = `config`.
The commands `up`, `ps`, `stop`, `start`, `down`, and `proxy-restart` also work without a group, for example `sbxctr up`; they run the group of the default runtime (`runtime`, default `podman`).

Images:
- By default, `up` uses the images that CI publishes to GHCR: `ghcr.io/bugrasan/sbx-agent:2` and `sbx-proxy:2`
- `[agent]` and `[proxy]` take `image` and `pull_policy` (default `missing`) for their container
- `sbxctr` builds no images: build an own one as you like, for example with `podman build -t localhost/my-agent:1 .`, and name it with `image = "localhost/my-agent:1"`
- `init` pins the images to their digests in `sbx-local/IMAGES.lock`; `sbxctr update` looks for newer ones, asks, and changes the lock
- Details: `INSTRUCTIONS.md`, section 7

Install options:

```bash
./sbxctr install [--install-dir <dir>] [--aliases <list>] [--completion <list>|--no-completion] [--force]
```

- It writes `<dir>/sbxctr` (default `~/.local/bin`), one symlink per alias, and completion for the shell in `$SHELL` (`bash` or `zsh`)
- `--aliases sc,sbx` adds the names `sc` and `sbx`; `--completion bash,zsh` picks the shells; `--no-completion` skips completion
- It checks every target first and writes nothing when one fails; `--force` replaces only the existing targets selected for this run (by `<dir>`, the aliases, and the completion shells), without a backup
- A tagged version such as `7-my_tag` is refused with `install: version <VERSION> is a tagged build; use --force to continue`; `--force` allows it
- `completion bash|zsh --write` follows the same rules for the completion files of that shell
- To update `sbxctr`, download the asset of the new release, and run `./sbxctr install --force`
- Run `./sbxctr install -h` for the options
- To build it yourself: `cargo build --release --locked`, then `target/release/sbxctr install --force`

`sbxctr` walks up from the current folder to the first folder that holds a file `sbxctr.toml`, and works on that project.
It never looks at its own location; a project holds no copy of `sbxctr`.
Without a marker it stops with `no project root found`; add one to an existing project folder with `sbxctr init --here`.
`sbxctr.toml` also holds project settings and beats the user config file (see `INSTRUCTIONS.md`, section 1).

The agent runs in the container `<name>.agent`, in a network of the same name without a way out.
All projects share the proxy `sbxctr.shared.proxy`, unless `[proxy] mode = "dedicated"` gives a project its own, `<name>.proxy`. Agents do not reach each other, but all agents of the shared proxy can use the same hosts and credentials.
`up` keeps a container whose settings and image did not change, and makes any other one new; files that are only inside the old agent are lost then (`sbxctr keep` copies them out).
The first `pm up` pulls the images and can take minutes (see `INSTRUCTIONS.md`, "Troubleshooting").

`sbxctr config show` prints the config file paths and the effective value of every key.
Open a shell or start an agent session in a running container from any folder of the project:

```bash
sbxctr exec                    # bash in the agent
sbxctr exec claude             # an agent session
sbxctr exec --service proxy    # bash in the proxy
sbxctr keep .copilot           # copy files of the agent to sbx-keep/
```

Shell completion for `sbxctr` and your aliases; `install` does this for you (default paths; see `INSTRUCTIONS.md`, "Shell completion"):

```bash
sbxctr completion bash --write   # bash: writes ~/.local/share/bash-completion/completions/sbxctr and a link per alias
sbxctr completion zsh --write    # zsh: writes ~/.local/share/zsh/site-functions/_sbxctr; add the printed fpath line to ~/.zshrc
```

Docker: the `dk` group of `sbxctr` is not implemented; version 11 is for Podman only.

## Projects of version 10

`./sbxctr install --force` of version 11 replaces the command `sbxctr`, which was a link to the file `sbxctr.sh`.
It leaves that file and its completion, so delete both by hand:

```bash
rm ~/.local/bin/sbxctr.sh ~/.local/share/bash-completion/completions/sbxctr.sh
```

Version 11 works in an existing project folder, but it reads less of it:
- Delete what nothing reads any more: `sbx-base/`, `sbx-local/SHADOWS`, `sbx-local/.ancestor/`, and the shadows in `sbx-local/`, such as `squid.conf` and `compose.mounts.yaml`
- Remove the keys `base_repo`, `base_ref`, `stale_shadow`, `build`, `base_image`, and the section `[broker]`, as each of them is a warning now
- Set the mounts in `[agent] mounts` (`sbxctr config mounts`), and the open hosts in `allowed_hosts` or with credential files
- An own image: build it without `sbxctr`, and name it with `image`
- Run `sbxctr update`, which locks the new images, and then `sbxctr up`

## Status

- `sbxctr` is tested with stubbed tools (`bats tests`) and with real containers on Linux with rootless Podman (`bats tests/live`)
- The containers of version 11 have not run on macOS yet

## Todo

- Version 11: the steps of the isolation design are the GitHub issues "[Isolation 01]" to "[Isolation 14]"
- Later (optional): hide the host username and home path that `mount` shows inside rootless Podman containers
  - Cause: the overlay mount options (`lowerdir`, `upperdir`, `workdir`) list the host's Podman storage path under `~/.local/share/containers/storage`
  - Option: set `graphroot` in `~/.config/containers/storage.conf` to a neutral path, or run the sandbox under a dedicated host user (untested)
  - See [`docs/dev-faq.md`](docs/dev-faq.md)

## License

MIT; see `LICENSE`.
