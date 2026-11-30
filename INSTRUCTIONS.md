# Run the agent sandbox: step by step

Run all commands as your normal user, never with `sudo`.
`sbxctr.sh` needs Bash, Git, and `docker-compose`; Podman runs through its user API socket.
Run `./sbxctr.sh -h` for all commands and `./sbxctr.sh <group> -h` for one group.
Run `sbxctr.sh` as a command; it refuses to be sourced.
Examples use `./sbxctr.sh` in the sandbox folder; a copy made by `install` (section 7) runs as `sbxctr` from any folder inside the project.
Every command that needs a project finds it from the current folder: the first folder at or above it that holds a file `.sbxctr` (section 7).

## Open up the proxy

By default the proxy allows only the hosts of the allowlist in `local/squid.conf`.
Pick one of three ways, then restart the proxy:
- Allow more hosts: uncomment `acl project` and its lines as described in section 9
- Allow all hosts except a deny list: enable example (a), "Open up the proxy (a)"
- Disable filtering: enable example (b), "Open up the proxy (b)"; use either (a) or (b), not both

Steps:
1. Run `./sbxctr.sh cf local --diff`.
   A local `squid.conf` with template version 1 has no examples; merge them from `templates/squid.conf` (see "Upgrade a v4 project folder"), or run `./sbxctr.sh cf local --force`.
2. Open `local/squid.conf` and follow the comment above the example: comment out `http_access deny !allowlist` and `http_access allow allowlist`, then uncomment the lines of the example.
3. Run `./sbxctr.sh pm proxy-restart`; it parses the file first and restarts nothing on an error.

- Both examples keep `http_access deny private`, so private, loopback, and link-local ranges stay blocked
- Only CONNECT to port 443 stays allowed; a comment below example (b) names the two lines to comment out for other ports and plain HTTP
- A deny list of host names does not block a CONNECT to the IP address of that host
- Security impact: with an open proxy the agent can send data to any public host, so a prompt injection can leak code and secrets

## 1. Set defaults (optional)

Every command that needs a setting reads `${XDG_CONFIG_HOME:-~/.config}/sbxctr/sbxctr.conf`: `init`, `pm`, `cf`, `install`, the top-level commands, and the completion commands.
`uc gen` writes the file, and `uc keys` lists the keys.
Without a config file, every key has its default.

```ini
# KEY=value, one per line; lines starting with # are comments
SBXCTR_CODE_DIR=~/code
SBXCTR_SANDBOX_URL=/path/to/sandbox
SBXCTR_COMPLETE_NAMES="sbx"
SBXCTR_RUNTIME=podman
SBXCTR_INSTALL_DIR=~/.local/bin
```

| Key | Default | Use |
|---|---|---|
| `SBXCTR_CODE_DIR` | `~/code` | Folder that holds the project folders |
| `SBXCTR_SANDBOX_URL` | `https://github.com/bugrasan/sandbox-container` | Sandbox repository that `init` clones |
| `SBXCTR_COMPLETE_NAMES` | empty | Extra command names for shell completion, separated by spaces |
| `SBXCTR_RUNTIME` | `podman` | Runtime of the top-level commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, and `test`: `podman` or `docker` |
| `SBXCTR_INSTALL_DIR` | `~/.local/bin` | Folder that `install` copies `sbxctr` to |

Write a config file with all keys:

| Command | Effect |
|---|---|
| `./sbxctr.sh uc gen` | Write the config file with every key commented out, its default, and a one-line explanation; fails if the file exists |
| `./sbxctr.sh uc gen --force` | Same, and replace an existing file; keep the old one as `<file>.bak-<UTC time>` |
| `./sbxctr.sh uc keys` | Print the config keys, one per line |

`uc gen` creates the folder `${XDG_CONFIG_HOME:-~/.config}/sbxctr/` if it is missing.
`uc` is the short form of `user-config`.

- Each key is also an environment variable with the same name
- Precedence: command-line option, then environment variable, then the `.sbxctr` file of the project, then this file, then the default
- An empty value counts as unset in every layer
- `sbxctr.sh` parses the file and never sources it; `$`, backticks, and other shell syntax stay literal
- Spaces around key and value are trimmed, and one pair of matching quotes around the value is removed
- A value that starts with `~/` (or is exactly `~`) starts at your home folder
- An unknown key or a malformed line prints `sbxctr.sh: warning: <file>:<n>: <reason>`; the line is skipped
- A missing file is fine

The project root marker `.sbxctr` (sections 2 and 7) is also a project config file with the same syntax, parsed by the same code and never sourced:
- It accepts `SBXCTR_RUNTIME` and the project keys of section 12; the other keys are user settings
- A user setting in `.sbxctr` prints `sbxctr.sh: warning: <file>:<n>: '<key>' is a user setting; put it in <user config file>`; the line is skipped
- An unknown key or a malformed line prints the same warning as in the user config file
- `.sbxctr` beats the user config file for `SBXCTR_RUNTIME` and the project keys; the environment beats `.sbxctr`
- Each file loads at most once per run

If `init` reports a missing `local/` or `templates/`, the URL points to a repository without the sandbox files; pass `--sandbox-url` with one that has them.

## 2. Create a project folder (`init`)

Run `sbxctr.sh init` from any clone of the sandbox; it does not need a project folder.

```bash
./sbxctr.sh init --repo <git URL or path>
./sbxctr.sh init --name <name> --repo <git URL or path>
./sbxctr.sh init --dir ~/work/<name> --repo <git URL or path> --sandbox-url <URL or path>
./sbxctr.sh init --code-dir ~/work --repo <git URL or path>
./sbxctr.sh init --interactive
```

| Option | Effect |
|---|---|
| `--name <name>` | Project folder `<code dir>/_<name>`; creates `<code dir>` if it is missing; optional, see "Derived name" |
| `--dir <path>` | Project folder at `<path>`; its last component is `_<name>` or `<name>`, and its parent folder must exist; ignores `SBXCTR_CODE_DIR` |
| `--code-dir <path>` | `<code dir>` for this run; beats `SBXCTR_CODE_DIR` (environment and config file); excludes `--dir` |
| `--repo <url>` | Git URL or path of the project repository; required without `--interactive` |
| `--sandbox-url <url>` | Sandbox repository to clone; beats `SBXCTR_SANDBOX_URL` and the config file |
| `--no-relative-worktrees` | Do not set `worktree.useRelativePaths` in the repo clone |
| `--interactive` | Ask for a missing repo and name, show the summary, and continue only on `y` or `yes` |

- Pass each option at most once, in any order
- `--name` and `--dir` exclude each other, and so do `--code-dir` and `--dir`
- Without `--interactive`, `init` asks nothing; a missing or empty repo is a usage error (exit code 2)
- With `--interactive`, `init` asks for the repo first, then offers the derived name as an editable default
  - a name given with `--name` or `--dir` is not asked again
- `<name>`: lowercase letters, digits, and `-`; starts with a letter; at most 40 characters
  - the project name is the name of the project folder without one leading `_`: `_foo` and `foo` both give `foo`
  - reserved, because they collide with the layout: `sandbox`, `worktrees`, `mounts`, and `sandbox-local`

### Derived name

Without `--name` and `--dir`, `init` derives `<name>` from the repo URL or path:
1. Remove trailing `/` and a trailing `.git`
2. Keep the last part, after the last `/` or `:`
3. Lowercase it, replace every character other than letters, digits, and `-` with `-`, and merge repeated `-`
4. Remove leading characters that are not letters, then trailing `-`
5. Cut it to 40 characters

| Repo | Name |
|---|---|
| `https://github.com/Foo/My_Repo.git` | `my-repo` |
| `git@github.com:acme/9lives-App.git` | `lives-app` |
| `/tmp/some/Repo/` | `repo` |

If no valid name remains, for example for `https://x/123`, or if the name is reserved, `init` exits with a usage error and asks for `--name`.
In interactive mode, the name prompt then has an empty default, and an empty answer is an error.

`init` stops if the project folder exists.
Otherwise it prints a summary and then creates:
- the project folder with `mounts/`, `worktrees/`, and `.hidden` (single line `mounts`)
- `<name>/`: a clone of your repository, with `worktree.useRelativePaths` set to `true`
- `sandbox/`: a clone of the sandbox repository
- `sandbox/local/squid.conf` and `sandbox/local/compose.mounts.yaml`, copied from `sandbox/templates/`
- the symlink `sandbox-local -> sandbox/local/`

The project folder looks like this (the full tree is in `README.md`):

```text
<project folder>/
├── .sbxctr          # project root marker and project config
├── <name>/
├── worktrees/
├── mounts/
└── sandbox/         # holds sbxctr.sh
```

`init` writes `<project folder>/.sbxctr`, the project root marker, and lists it in its summary.
A failed step prints a red error with the manual command; `init` continues and exits with code 1.
It prints the next steps at the end.

### Mark an existing project folder (`mark`)

`mark` writes the `.sbxctr` marker into a folder that has none, for example a project made by v4:

```bash
./sbxctr.sh mark                  # current folder
./sbxctr.sh mark <dir>            # another folder
./sbxctr.sh mark [<dir>] --force  # no question
```

- `<dir>` must exist and hold `sandbox/`; its name without one leading `_` must be a valid, not reserved project name (see `init`)
- `mark` never overwrites an existing `.sbxctr`; it exits with code 1 instead
- It prints `root: <dir>` and `name: <name>`, then asks `Create <dir>/.sbxctr? [y/N]`; only `y` or `yes` writes the file
- `--force` skips the question; without a terminal on stdin and without `--force`, `mark` stops with `stdin is not a terminal; use --force`
- The file holds a short comment and the commented project key `SBXCTR_RUNTIME`; edit it to set a project default

### Relative worktrees

`init` sets `worktree.useRelativePaths`, so Git links worktrees with relative paths ([git-worktree](https://git-scm.com/docs/git-worktree)).
Relative links resolve on the host and in the container, because `<name>/` and `worktrees/` are siblings on both sides.
With absolute links, the host paths do not exist in the container:
- Git fails inside a worktree in the container
- Git in the container sees the host worktrees as deleted, so `git worktree prune` or automatic cleanup there removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))

Relative links need Git 2.48 or later on the host and in the container image.
`init` prints the Git version of the machine it runs on and warns below 2.48.
`pm up` checks the Git version in the agent image.
`--no-relative-worktrees` skips the setting; set it later with:

```bash
git -C <project folder>/<name> config worktree.useRelativePaths true
```

Run all later commands from any folder inside the project (section 7); the sandbox folder is a good start:

```bash
cd <project folder>/sandbox
```

`sbxctr.sh` derives the name and all paths from the project folder, which holds the file `.sbxctr`; there is no `.env` file.

## 3. Podman: one-time setup (rootless)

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

## 4. Local files and templates

`sandbox/templates/` holds the committed baselines with commented examples.
`sandbox/local/` holds your copies; Git ignores them, so `git pull` in `sandbox/` never touches them.
`sandbox-local/` in the project folder points to the same files.

| Local file | Use |
|---|---|
| `local/squid.conf` | Egress allowlist of the proxy, mounted read-only |
| `local/compose.mounts.yaml` | Home mounts of the agent container |

Edit the files in `local/`, never in `templates/`.
`pm` fails if a local file is missing and names `./sbxctr.sh cf local`.

Line 1 of each template holds its version, for example `# sbxctr-template: 3`; `templates/squid.conf` is at version 3 and `templates/compose.mounts.yaml` at version 1.
A local file is outdated when its version is lower than the template's, or when the line is missing.
`cf check`, `pm up`, and `cf local` then warn:

```text
local/<file> is older than templates/<file>; see 'sbxctr.sh cf local --diff'
```

| Command | Effect |
|---|---|
| `./sbxctr.sh cf local` | Copy each template whose local file is missing; keep existing files and warn if they are outdated |
| `./sbxctr.sh cf local --force` | Overwrite every local file; save the old one first as `local/<file>.bak-<UTC time>` |
| `./sbxctr.sh cf local --diff` | Show `templates/<file>` against `local/<file>` as a diff; write nothing |

To update a local file after a template change:
1. Run `./sbxctr.sh cf local --diff` and read the changes.
2. Merge them into your file by hand, and set line 1 to the template's version.
   Or run `./sbxctr.sh cf local --force` and copy your changes back from the backup it reports.
   A backup is named `local/<file>.bak-<UTC time>`, for example `local/squid.conf.bak-20260101T120000Z`; a second backup in the same second gets `-1`, and no backup is overwritten.
3. Run `./sbxctr.sh cf check`.

## 5. Home mounts

Files and folders in `<project folder>/mounts/` survive container rebuilds, for example agent sessions and caches.
`mounts/` starts empty; create or copy each entry you need, for example `mounts/.claude/` and `mounts/.claude.json`.
Only entries listed in `local/compose.mounts.yaml` are mounted.
The template lists common entries as comments; uncomment a line to mount it, after you create its source.
Some lines mount only a deeper path, for example `.config/gh` and `.cache/uv`, so the rest of `~/.config` and `~/.cache` stays in the container.

`local/compose.mounts.yaml` is a compose override file.
Each mount is one line in short syntax:

```yaml
services:
  agent:
    volumes:
      - "../mounts/.claude:/home/vscode/.claude"
      # - "../mounts/.copilot:/home/vscode/.copilot"
      - "../mounts/.cache/uv:/home/vscode/.cache/uv"
```

Maintain the list with `cf mounts`.
Its candidates are the top-level entries of `mounts/`, files and folders, dotfiles included.
It skips symlinks and names with `:`, `"`, `\`, or a line break, with a warning.

| Command | Effect |
|---|---|
| `./sbxctr.sh cf mounts` | Write the file from the template plus all candidates; fails if the file exists, which is the case after `init` |
| `./sbxctr.sh cf mounts --force` | Same, and overwrite the file; save the old one as `local/compose.mounts.yaml.bak-<UTC time>` |
| `./sbxctr.sh cf mounts --update` | Keep your lines, comments, and order; disable entries whose source is gone; enable or add new candidates |
| `./sbxctr.sh cf mounts --diff` | Show the change as a diff; write nothing; combine with `--force` or `--update` |

For each candidate, `cf mounts` and `--force` uncomment a commented entry line with the same source, else they append a new line.
If the commented lines list only deeper paths of a candidate, for example `.config/gh` for `.config`, they enable each such line whose source exists and add no line for the candidate.
If none of these sources exists, they warn `skipping <candidate>` and add nothing; create one of them in `mounts/` or add a line by hand.
`--update` works line by line:
- An active entry whose source is gone becomes a comment (`disabled: <source>`)
- A candidate with a commented entry line is uncommented (`enabled: <source>`); deeper commented lines such as `.config/gh` work as described above
- Another new candidate gets a new line after the last entry line (`added: <source>`)
- A candidate counts as listed when it equals, contains, or lies inside the source of an active entry: `--update` does not add `.cache` when `.cache/uv` is listed
- `--force` and `--update` exclude each other

Rules for entry lines:
- Paths are relative to the sandbox folder; `../mounts` is the project's `mounts/` folder
- A deeper entry mounts only part of a folder: `.cache/uv` mounts `~/.cache/uv`, and the rest of `~/.cache` stays in the container
- An optional mode suffix is allowed: `ro`, `rw`, `z`, or `Z`, comma-separated, for example `:ro` or `:ro,z`
- A trailing comment is allowed, for example `- "../mounts/.cache:/home/vscode/.cache"  # build caches`
- The source must exist; otherwise the engine would create an empty folder
- Sources and the folders above them under `mounts/` must not be symlinks
- Sources and targets must not be empty or absolute, contain `..` or `\`, repeat, or nest in each other
- `sbxctr.sh` checks only one-line entries of this form; it warns about other lines ("line not checked"), and compose applies them unchecked
- In other lines, for example long syntax, `sbxctr.sh` still finds `../mounts/<path>` and `/home/vscode/<path>`: `--update` adds no duplicate of such a source, and a target that repeats or nests with another target is an error

Warnings:
- Mounting `.local` or `.config` hides the files of the image in that folder, for example herdr and `hc` in `~/.local/bin` and `~/.config/herdr/config.toml` (see `.devcontainer/base/devcontainer.json` in `bugrasan/devcontainer-base-ai`); mount a deeper path instead
- Entries may hold credentials or tokens; protecting them is your responsibility

## 6. Check the configuration (`cf check`, `cf show`)

`./sbxctr.sh cf check`:
- checks that both local files exist
- warns about outdated local files
- checks every mount entry and collects all errors
- prints `sbxctr.sh: local files OK (<n> mounts)`, or exits with code 1 on errors

`pm up` runs the same checks and starts nothing on errors.

`./sbxctr.sh cf show` prints the name, the project, repo, and worktrees folders, both local files with `[missing]` or `[outdated]`, and the parsed mounts.
It writes nothing.

## 7. Run on Podman (`pm`)

| Command | Effect |
|---|---|
| `./sbxctr.sh pm build` | Build the images |
| `./sbxctr.sh pm up` | Run the `cf check` checks, start all services, then check Git in the agent; builds missing images only |
| `./sbxctr.sh pm up --build` | Build the images, then start |
| `./sbxctr.sh pm ps` | List all services; `socket-owner` exits with code 0 |
| `./sbxctr.sh pm stop` | Stop the containers; keep them, the network, and the socket volume (`compose stop`) |
| `./sbxctr.sh pm start` | Start the stopped containers again (`compose start`); no mount checks, no build |
| `./sbxctr.sh pm down` | Stop and remove everything, including the socket volume (`down -v`) |
| `./sbxctr.sh pm proxy-restart` | Check `local/squid.conf`, then restart only the proxy |
| `./sbxctr.sh pm broker-restart` | Only with the broker on: recreate the token broker and load the key again (section 12) |
| `./sbxctr.sh pm test` | Run `tests/acceptance.sh`; expect no `FAIL` lines; `SKIP`, `WARN`, and the `AT-20` note are informational |

- Every `pm` command needs `local/squid.conf` and `local/compose.mounts.yaml`
- `pm up` fails if `<project folder>/<name>/` or `<project folder>/worktrees/` is missing
- After the start, `pm up` runs `git --version` in the agent and warns below 2.48; the warnings never change its exit code
- `pm stop` and `pm start` suit a pause: the containers, their writable layers, and the `egress` volume stay
- `pm start` starts existing containers only; after `pm down`, or after a change of a compose file or a local file that needs new containers, run `pm up`
- `pm down` deletes the containers and the volume; the next `pm up` creates them again

With the broker on (section 12), `pm up` and `pm start` also start the token broker and ask for its key on the host terminal.

The first `pm up` can take minutes; see "Troubleshooting".

`sbxctr.sh pm` exports these variables for compose:
- `SBXCTR_NAME=<name>`
- `COMPOSE_FILE`: `cfg-01-compose.yaml`, `cfg-01-compose-podman.yaml`, and `local/compose.mounts.yaml`, as absolute paths joined by `:`
- `AGENT_UID=1000` and `AGENT_GID=1000`
- `DOCKER_HOST` for the Podman socket
- `SBXCTR_MOUNT_TARGETS` for `pm test`: the container targets of the mount entries, one per line
- it unsets `COMPOSE_PROJECT_NAME`, which would override the project name

### Group names, aliases, and top-level commands

Each group has a long and a short name; both run the same code:

| Group | Alias | Use |
|---|---|---|
| `podman` | `pm` | Compose on rootless Podman |
| `docker` | `dk` | Compose on Docker; not implemented yet, planned after `pm` is stable |
| `config` | `cf` | Check and seed local files, manage mounts |
| `user-config` | `uc` | Write the config file, list its keys |

The commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, and `test` also work without a group.
`doctor` is a top-level command with no group; it checks the host tools and needs no project (section 12).
`./sbxctr.sh up --build` runs the command of the default runtime: `SBXCTR_RUNTIME=podman|docker` (environment, config file; default `podman`).
Today `podman` runs `pm`, and `docker` stops with `dk (Docker) is not implemented yet`; any other value stops with `SBXCTR_RUNTIME is '<value>'; use podman or docker`.
No `pm` command has the name of a group, so a name never means two things.

### Install a copy and run it from any folder

`install` copies the script, so `sbxctr` runs from any folder:

```bash
./sbxctr.sh install                          # ~/.local/bin/sbxctr
./sbxctr.sh install --install-dir ~/bin      # ~/bin/sbxctr
./sbxctr.sh install --force                  # replace an existing copy
```

- The target is `<dir>/sbxctr`; `<dir>` comes from `--install-dir`, then `SBXCTR_INSTALL_DIR` (environment, config file), then `~/.local/bin`
- `install` creates `<dir>` if it is missing and writes the copy with mode 755
- It fails if the target exists, unless you pass `--force`, and if the target is a folder or the script itself
- It warns `<dir> is not on PATH` when `<dir>` is not a `PATH` entry; add it to `PATH` yourself

Every copy of the script finds its project from the current folder, never from its own location:
1. It walks up from the current folder (`pwd -P`) to the first folder that holds a regular file `.sbxctr`; that folder is the project root
2. The name is the folder name without one leading `_`; it must match the rules of `init` and not be reserved
3. It works on `<root>/sandbox`, which must hold `sbxctr.sh` and `local/`; a missing `sandbox/` stops it with the path
4. It stops with `no project root found: no .sbxctr in <folder> or above; run '<command> mark' in the project folder, or create a project with 'init'` when there is no marker; `init`, `mark`, `install`, `uc`, `sh`, `zsh`, `-h`, and `-v` need no project
5. There is no fallback to the folder of the script, so any copy, newer or older, can work on any project; `mark` adds the marker to a project that has none

- The installed copy warns when its version is lower than the version of `sandbox/sbxctr.sh` in the project; run `<project folder>/sandbox/sbxctr.sh install --force` to update it
- The compose files, templates, and `tests/` come from the project's `sandbox/`; the logic of the commands comes from the installed copy
- The warning checks the `VERSION` line of the project copy; it never runs that copy
- Nested projects: the nearest `.sbxctr` above the current folder wins
- `SBXCTR_RUNTIME` in `.sbxctr` sets the runtime of the top-level commands for that project (section 1)

## 8. Open a shell or an agent session

The services are `socket-owner`, `egress-proxy`, and `agent`.
Their containers are named `<name>.socket-owner`, `<name>.egress-proxy`, and `<name>.agent` (`container_name` in `cfg-01-compose.yaml`).
The network and the volume keep the compose names `<name>_default` and `<name>_egress`.
`podman exec -it <name>.agent claude` should therefore work as well (untested).

`sbxctr.sh` has no `exec` command.
Run from the sandbox folder; `exec` needs only the project name and the service:

```bash
export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
SBXCTR_NAME=<name> docker-compose -p <name> -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml exec agent claude
```

Open a shell in the proxy (read-only root, runs as UID 13):

```bash
SBXCTR_NAME=<name> docker-compose -p <name> -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml exec egress-proxy bash
```

Read the proxy log with `logs egress-proxy` in place of `exec ...`.

## 9. Change the allowlist (`local/squid.conf`)

The proxy always reads `local/squid.conf`, mounted read-only at `/config/squid.conf`.
Edit it on the host, in `local/` or `sandbox-local/`; no rebuild is needed.
Every directive has a one-line comment above it (template version 3 adds the broker listener and the `github` group).
For an open proxy, see "Open up the proxy" at the top.

The template keeps the project-specific ACLs as commented examples:
- `acl project`: your project hosts; a leading `.` matches the domain and all subdomains
- `acl lan`: LAN hosts the agent may reach; they bypass the deny rule for private ranges
- `http_access allow lan`: uncomment it together with `acl lan`
- Only port 443 and `CONNECT` are allowed

Steps:
1. Edit `local/squid.conf`.
   To add project hosts, uncomment `acl project`, comment out the short `acl allowlist` line, and uncomment the long one below it.
   Remove `lan` from the long line if you do not use `acl lan`.
2. Check and restart the proxy:
   ```bash
   ./sbxctr.sh pm proxy-restart
   ```
   It parses the file in a temporary container first and restarts nothing on a broken file.
   Squid is not PID 1 here, so `kill -HUP 1` does not reload it.
   Egress stops for a moment; the agent container keeps running.
3. Check the new rule, for example with `./sbxctr.sh pm test`.

Squid stops on a line that names an ACL without an active `acl` line.
Uncomment or comment out an ACL together with every line that names it.

## 10. Shell completion

`sbxctr.sh` prints its own completion code for bash and zsh.
It completes the names `sbxctr.sh` and `sbxctr`, plus the names in `SBXCTR_COMPLETE_NAMES` (environment, then config file).
Extra names are separated by spaces and never glob-expanded.
A name may hold letters, digits, `.`, `_`, `+`, and `-`, and must not start with `.` or `-`; other names print a warning and are skipped.

| Command | Effect |
|---|---|
| `./sbxctr.sh sh` | Print bash completion; load it with `eval "$(sbxctr.sh sh)"` |
| `./sbxctr.sh zsh` | Print zsh completion; load it after `compinit` with `eval "$(sbxctr.sh zsh)"` |
| `./sbxctr.sh sh-file [--force]` | Write the bash completion file and a symlink for each other name |
| `./sbxctr.sh zsh-file [--force]` | Write the zsh completion file `_sbxctr` and print the `fpath` line to add |

Completed words:

| Position | Words |
|---|---|
| Top level | `init`, `pm`, `podman`, `dk`, `docker`, `cf`, `config`, `uc`, `user-config`, `install`, `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `test`, `sh`, `zsh`, `sh-file`, `zsh-file` |
| `init` | options including `--code-dir` (completes folders) |
| `install` | `--install-dir` (completes folders), `--force` |
| `uc` | `gen`, `keys`; `gen` takes `--force` |

- `sh-file` writes `${BASH_COMPLETION_USER_DIR%%:*}/completions/sbxctr.sh`, or `${XDG_DATA_HOME:-~/.local/share}/bash-completion/completions/sbxctr.sh`
  - bash-completion loads these files by command name, so each other name gets a symlink in the same folder
- `zsh-file` writes `${XDG_DATA_HOME:-~/.local/share}/zsh/site-functions/_sbxctr`; add the printed `fpath=(...)` line to `~/.zshrc` before `compinit`
- Both refuse to overwrite an existing file without `--force`
- `sh-file` also refuses to replace a file at a symlink path that is not a symlink, unless you add `--force`
- Rerun the command after you change `SBXCTR_COMPLETE_NAMES`
- The generated code runs no commands; it completes fixed words, and folders after `init --dir`, `init --code-dir`, and `install --install-dir`
- A path such as `./sbxctr.sh` or `/abs/path/sbxctr.sh` completes too: bash falls back to the name after the last `/`, and zsh does the same (tested in an interactive bash 5.2 and zsh 5.9, `tests/sbxctr-completion.bats`)

`eval "$(sbxctr.sh sh)"` needs `sbxctr.sh` on your `PATH`.
A link on `PATH`, like a copy made by `install`, runs `pm` and `cf` for the project of the current folder (section 7).

## 11. Run without `sbxctr.sh` (Docker and rootless Podman)

The `dk` group of `sbxctr.sh` is not implemented yet, and `pm` is only a wrapper around `docker-compose`.
Both manual paths are untested in the current layout; this environment had no container engine.
The paths follow the compose files and `tests/acceptance.sh`, and the older instructions in commit `56b409e`.

Run every command from `<project folder>/sandbox`, as your normal user.
`sbxctr.sh init` must have created the layout, or you must have built it by hand: `../<name>/`, `../worktrees/`, `local/squid.conf`, and `local/compose.mounts.yaml`.
Compose reads `name:` from `cfg-01-compose.yaml`, so you need no `-p` option.

### Docker

1. Export the variables that `sbxctr.sh` would set:
   ```bash
   unset COMPOSE_PROJECT_NAME   # it would override the project name
   export SBXCTR_NAME=<name> AGENT_UID=$(id -u) AGENT_GID=$(id -g)
   ```
2. Check the local files; `cf check` needs no container engine:
   ```bash
   ./sbxctr.sh cf check
   ```
3. Build and start; pass the files with `-f`, since `docker compose` looks only for `compose.yaml` or `docker-compose.yaml` by default ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/)):
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml up -d --build
   ```
4. Check that all services run (`socket-owner` exits with code 0):
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml ps -a
   ```
5. Run the acceptance tests; expect no `FAIL` lines.
   `tests/acceptance.sh` takes no arguments; it needs `SBXCTR_NAME` (step 1) and `COMPOSE_FILE`, and it reads the compose command from `COMPOSE` (default `docker-compose`):
   ```bash
   COMPOSE="docker compose" \
   COMPOSE_FILE=$PWD/cfg-01-compose.yaml:$PWD/local/compose.mounts.yaml \
     tests/acceptance.sh
   ```
   Without `SBXCTR_MOUNT_TARGETS` it skips the home-mount checks (AT-L4); set it to the container targets, one per line, to run them.
6. Start an agent session:
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml exec agent claude
   ```
   Open a shell in the proxy (read-only root, runs as UID 13):
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml exec egress-proxy bash
   ```
7. Read the proxy log:
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml logs egress-proxy
   ```
8. Stop and start again, keeping the containers and the socket volume:
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml stop
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml start
   ```
9. Stop and remove everything, including the socket volume:
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml down -v
   ```

`AGENT_UID` and `AGENT_GID` are build arguments as well: the agent image remaps its `vscode` user to your IDs, so files in the repo belong to you.
Files outside `/home/vscode` in the image keep UID 1000 (see `docs/tech-debt.md`, TD-01).

### Podman (rootless)

1. Do the one-time setup of section 3: install `docker-compose`, start `podman.socket`, and set `http_proxy = false`.
   In each shell, point `docker-compose` at the socket:
   ```bash
   export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
   ```
2. Export the variables that `sbxctr.sh pm` would set; the override maps UID 1000 to your user, so `AGENT_UID` and `AGENT_GID` stay 1000:
   ```bash
   unset COMPOSE_PROJECT_NAME
   export SBXCTR_NAME=<name> AGENT_UID=1000 AGENT_GID=1000
   ```
3. Check the local files:
   ```bash
   ./sbxctr.sh cf check
   ```
4. Build and start with the Podman override:
   ```bash
   docker-compose -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml -f local/compose.mounts.yaml up -d --build
   ```
5. Check the services:
   ```bash
   docker-compose -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml -f local/compose.mounts.yaml ps -a
   ```
6. Run the acceptance tests:
   ```bash
   COMPOSE=docker-compose \
   COMPOSE_FILE=$PWD/cfg-01-compose.yaml:$PWD/cfg-01-compose-podman.yaml:$PWD/local/compose.mounts.yaml \
     tests/acceptance.sh
   ```
7. Start an agent session; this and the next steps need `DOCKER_HOST` from step 1:
   ```bash
   docker-compose -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml -f local/compose.mounts.yaml exec agent claude
   ```
   Open a shell in the proxy (read-only root, runs as UID 13):
   ```bash
   docker-compose -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml -f local/compose.mounts.yaml exec egress-proxy bash
   ```
   Read the proxy log with `logs egress-proxy` in place of `exec ...`.
8. Stop and start again, keeping the containers and the socket volume, with `stop` and `start` in place of `up -d --build`.
9. Stop and remove everything:
   ```bash
   docker-compose -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml -f local/compose.mounts.yaml down -v
   ```

`./sbxctr.sh pm` runs steps 4, 5, 6, 8, and 9, a build-only run, and the proxy restart below.

### Check and restart the proxy by hand

After you edit `local/squid.conf` (section 9):
1. Check the file with a temporary container; a non-zero exit means a broken file.
   Docker:
   ```bash
   docker run --rm --user 13:13 --cap-drop=ALL --security-opt=no-new-privileges \
     -v "$PWD/local/squid.conf":/c.conf:ro localhost/squid:1 squid -k parse -f /c.conf
   ```
   Podman, as `pm proxy-restart` runs it:
   ```bash
   podman run --rm --user 13:13 --cap-drop=ALL --security-opt=no-new-privileges \
     --network=none --http-proxy=false \
     -v "$PWD/local/squid.conf":/c.conf:ro localhost/squid:1 squid -k parse -f /c.conf
   ```
2. Restart only the proxy, with the `-f` options of your engine and `restart egress-proxy` in place of `up -d --build`.
   Squid is not PID 1 here, so `kill -HUP 1` does not reload it.
   Egress stops for a moment; the agent container keeps running.

## 12. GitHub token broker (optional)

The broker gives the agent short-lived GitHub App tokens, limited to named repos and permissions.
The GitHub App's private key never enters the agent container, not even as a path.
Behavior in this section follows `docs/spec-gh-token-broker.md`; it is untested on a container engine (see "Limits and status").

How it works:
- A fourth service, `token-broker` (container `<name>.token-broker`), has no network, like the agent
- It reaches `api.github.com` only through its own listener of the proxy (port 3129) and its own allowlist
- It serves the current token on a socket that the agent mounts read-only
- Inside the agent, `git` (HTTPS) and `gh` ask that socket; no token sits in an environment variable
- The broker refreshes the token before its hour ends, and revokes it on stop and at a maximum runtime (default 4 h)

With the broker off (the default), everything behaves as in version 5.

### Set up once

1. Register and install the GitHub App, and encrypt its key: [`docs/github-app-setup.md`](docs/github-app-setup.md)
2. Install `age` (and `age-plugin-yubikey` for a YubiKey) on the host
3. Put the user keys into the user config file (section 1)
4. Run `./sbxctr.sh doctor` (see "Check the host with `doctor`")

### Enable it for a project

User keys go into `${XDG_CONFIG_HOME:-~/.config}/sbxctr/sbxctr.conf`; project keys go into the project's `.sbxctr` or the environment.
`./sbxctr.sh uc keys` lists all keys.

| Key | Scope | Default | Use |
|---|---|---|---|
| `SBXCTR_GH_BROKER` | project | `off` | `on` turns the broker on |
| `SBXCTR_GH_REPOS` | project | repo name of `origin` | Repos the token may reach, comma-separated names with no owner |
| `SBXCTR_GH_PERMS` | project | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | Comma-separated `name:level`; level `read`, `write`, or `admin` |
| `SBXCTR_GH_REFRESH` | project | `2700` | Seconds between new tokens; 300 to 3300 |
| `SBXCTR_GH_MAX_RUNTIME` | project | `4h` | Maximum broker run time; number with optional `s`, `m`, `h`, or `d` |
| `SBXCTR_GIT_AUTHOR` | project | `host` | `host` uses your Git `user.name` and `user.email`; `app` uses the two app keys below |
| `SBXCTR_GH_CLIENT_ID` | user | – | Client ID of the app |
| `SBXCTR_GH_INSTALLATION_ID` | user | – | Installation ID (digits) |
| `SBXCTR_GH_KEY_FILE` | user | `~/.config/sbxctr/gh-app.pem.age` | Encrypted key file |
| `SBXCTR_GH_AGE_IDENTITY` | user | empty | `age` identity file for a YubiKey; empty means passphrase |
| `SBXCTR_GH_KEY_TIMEOUT` | user | `120` | Seconds the broker waits for the key; 10 to 600 |
| `SBXCTR_GIT_APP_NAME` | user | – | Commit name when `SBXCTR_GIT_AUTHOR=app` |
| `SBXCTR_GIT_APP_EMAIL` | user | – | Commit email when `SBXCTR_GIT_AUTHOR=app` |

Example `.sbxctr` entries:

```ini
SBXCTR_GH_BROKER=on
SBXCTR_GH_REPOS=my-repo
```

- The default repo is the last part of the `origin` URL of `<name>/`, without `.git`; set `SBXCTR_GH_REPOS` when it differs
- With the broker on, the agent needs a Git identity; `host` reads it from `git -C <name> config user.name` and `user.email`, and the command stops with a hint when one is empty
- Permissions are per category (for example `contents`), not per API call
- A `.sbxctr` that holds a user key prints `'<key>' is a user setting; put it in <user config file>`

### Update the proxy file once

The broker needs the template version 3 of `templates/squid.conf`: the `github` agent group, and the listener `http_port 127.0.0.1:3129 name=broker` with its rules.
With the broker on, `pm up` stops when `local/squid.conf` lacks the listener line.
Run `./sbxctr.sh cf local --diff`, merge the change by hand, set line 1 to `# sbxctr-template: 3`, then run `pm proxy-restart`; or run `./sbxctr.sh cf local --force` and copy your hosts back from the backup.
The new `github` group in the allowlist lets the agent reach `github.com`, `api.github.com`, and `codeload.github.com`.

### Start, stop, and restart

`pm up [--build]` with the broker on:
1. Checks the settings, the key file, `age` on `PATH`, and `local/squid.conf`
2. Starts the broker (and the proxy)
3. Decrypts the key on the host and pipes it into the broker; **it prompts on the host terminal**: the passphrase, or the YubiKey PIN and touch
4. Starts the agent after the broker is healthy

- If the key load fails, the broker stops; `pm up` and `pm start` print `key load failed; the agent was not started`, and `pm broker-restart` prints `key load failed; the broker was stopped`
- The key never enters a file, an environment variable, a command line, `podman inspect`, or the Podman secret store; it passes through the host `age`, `docker-compose`, and Podman service processes into the broker's memory (the stdin path is untested)
- `pm start` starts the proxy and the broker, loads the key again, then starts the rest
- `pm stop` and `pm down` stop the agent first, then the broker (which revokes its token), then the proxy
- Every broker start needs the key again; a stopped broker means no token (`restart: "no"`)
- `./sbxctr.sh pm broker-restart` recreates only the broker and loads the key again; the agent keeps running and reconnects on the next request
  - Use it after a change of `SBXCTR_GH_REPOS`, `SBXCTR_GH_PERMS`, or the client or installation ID
  - Without the broker on, it stops with an error
- The top-level `./sbxctr.sh broker-restart` runs the same command for the default runtime

### Use it in the agent

- `git clone https://github.com/<owner>/<repo>.git` and `git push` work with no token in the URL; the system Git config sets a credential helper
- `gh` reads the token on every call through a shim (script-tested only)
- `gh-token-client token` prints the current token
- Without the broker, the helper stays silent and `gh` runs unchanged (script-tested only)
- `gh-token-client` stops waiting for the broker after 10 s; set `GH_BROKER_TIMEOUT` (seconds) in the agent environment to change it
- `~/.gitconfig` and `.git/config` in the agent can add other helpers after the system one; the setup is a convenience, not a control
- Agent tools with their own GitHub sign-in (Copilot, Claude) do not use the broker token

### Check the host with `doctor`

`./sbxctr.sh doctor` needs no project and starts nothing.
It prints one line per check, `ok` or `failed`, and exits 1 if a required check fails.

- Required: `bash` 4.3 or later, `podman`, `docker-compose`, `git` 2.48 or later, `jq`, `age`
- Required on Linux: `systemctl` and `XDG_RUNTIME_DIR`
- Required on macOS: the Homebrew GNU tools on `PATH`, and a running Podman machine
- Optional: `age-plugin-yubikey`, `shellcheck`, `bats`
- Info only: swap encryption; the key sits in memory, and swap can write memory to disk (TD-06 in `docs/tech-debt.md`)
  - `doctor` reports `encryption unknown` for a device-mapper swap that is not dm-crypt, and for swap files and other devices
- Only Git 2.48 and bash 4.3 are verified minimums; other tools show their version with no minimum

### macOS (Podman machine)

All macOS behavior is untested.
- Needs bash 4.3 or later; the macOS default `/bin/bash` is older, so install bash with Homebrew; the script stops with a hint otherwise
- The script prepends the Homebrew GNU folders (`coreutils`, `findutils`, `gnu-sed`) to `PATH` when they exist, because it uses `realpath -m`, `readlink -f`, and `find -printf`
- Install the GNU tools and `age` with Homebrew: `brew install bash coreutils findutils gnu-sed age`
- Start the machine first: `podman machine start`; the script reads the socket path from `podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}'` and stops with `podman machine is not running; run: podman machine start` otherwise ([podman machine inspect](https://docs.podman.io/en/latest/markdown/podman-machine-inspect.1.html))
- Bind mounts work only for folders shared into the machine; `podman machine init` mounts `$HOME:$HOME` by default, so `~/code` works; use `-v` to share other folders ([podman machine init](https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html))

### Limits and status

- Memory of the host pipeline and of the broker can be swapped; `doctor` reports swap encryption
- The agent can read the current token; it is limited in repos, permissions, and lifetime
- After a `SIGKILL`, or when the stop takes more than 60 s, tokens stay valid until their hour ends; a stop during a refresh still revokes the new token
- The token can leave through any host that the agent's allowlist allows
- `cf check` warns when a mount target is `.config`, `.config/gh`, or below it: personal `gh` credentials in the agent would bypass the broker
- Not tested on a container engine; the tests of the scripts run against a mock GitHub API
- Phase B and later (Azure Key Vault, YubiKey signing, broker opt-out) are listed in the README todo

## Backup

Git ignores the files in `local/`; `git pull` in `sandbox/` keeps them.
Re-cloning `sandbox/` deletes them; the new clone has only `local/.gitkeep`.
Copy `local/compose.mounts.yaml` and `local/squid.conf` before you remove or re-clone `sandbox/`.

## Upgrade a v3 project folder

Version 3 had no `templates/`, read `squid.conf` from the sandbox root when `local/squid.conf` was missing, and mounted every entry of `mounts/` when `local/compose.mounts.yaml` was missing (auto-mount).
Version 4 removes these fallbacks.

1. Run `git pull` in `sandbox/`; it adds `templates/` and `local/.gitkeep` and keeps your ignored files.
2. Without `local/compose.mounts.yaml`, run `./sbxctr.sh cf mounts` to list all entries of `mounts/`, as auto-mount did.
3. Run `./sbxctr.sh cf local` to create the missing `local/squid.conf`.
4. Delete `local/compose.automounts.yaml`; nothing reads it anymore.
5. Kept files have no version line and count as outdated; compare them with `./sbxctr.sh cf local --diff`.
6. Rename `SBX_NAME` to `SBXCTR_NAME` in your own scripts and aliases; `SBX_SQUID_CONF` is gone.
7. Set relative worktrees if you have not, and convert existing worktrees; `repair` updates links whose type does not match the setting ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc), checked with Git 2.56):
   ```bash
   git -C ../<name> config worktree.useRelativePaths true
   git -C ../<name> worktree repair
   ```

## Upgrade a v4 project folder

Version 5 renames the containers, replaces the image of `socket-owner`, adds a template version, adds the `.sbxctr` project marker, and adds commands and config keys.
Your local files, `mounts/`, and the repo stay.

1. Run `git pull` in `sandbox/`; it brings the new script, the compose file, and `templates/squid.conf` (version 3).
2. Run `./sbxctr.sh cf local --diff` and read the change of `squid.conf`: version 2 added a comment above every directive and the "Open up the proxy" examples; version 3 adds a `github` group and the broker listener.
   Every user gets the outdated-file warning, with the broker on or off; with it off, merging is optional.
   The merge also adds the `github` group to the agent allowlist: it widens the allowlist for `github.com`, `api.github.com`, and `codeload.github.com`; the `copilot` group already allows the first two, so `codeload.github.com` is the new host in a default setup.
   With the broker on, the merge is required (section 12).
   Merge it into `local/squid.conf` by hand and set line 1 to `# sbxctr-template: 3`, or run `./sbxctr.sh cf local --force` and copy your hosts back from the backup.
   `compose.mounts.yaml` has no new template version.
3. The containers get new names: `<name>.agent`, `<name>.egress-proxy`, and `<name>.socket-owner`.
   Compose finds the old containers through its project labels, so this removes and recreates them (the second command pulls the `debian:trixie-slim` image for `socket-owner` and rebuilds the images):
   ```bash
   ./sbxctr.sh pm down
   ./sbxctr.sh pm up --build
   ```
   `pm down` also deletes the `egress` volume, which `pm up` creates again.
   Scripts that use the old container names must use the new ones.
4. Optional: run `./sbxctr.sh install` to get `sbxctr` on your `PATH` (section 7).
5. Optional: run `./sbxctr.sh uc keys` to see the new keys `SBXCTR_RUNTIME` and `SBXCTR_INSTALL_DIR`.
   `./sbxctr.sh uc gen` writes a config file with all keys if you have none; with `--force` it replaces yours and keeps a backup.
6. Run `./sbxctr.sh mark` in each existing project folder (the one that holds `sandbox/`); version 5 no longer guesses the project from the `_<name>` folder and stops with `no project root found` without the `.sbxctr` marker.

## Troubleshooting

- `no project root found: no .sbxctr in <folder> or above`: no folder at or above the current one holds the marker; `cd` into the project, run `mark` in the project folder (existing projects), or create a project with `init`
- `<root>/sandbox missing` or `<root>/sandbox/sbxctr.sh missing`: the folder with `.sbxctr` is not a project; remove a stray `.sbxctr` in a parent folder or clone the sandbox repo into `sandbox/`
- `invalid project name '<name>' from <folder>`: the name of the folder with `.sbxctr`, without one leading `_`, breaks the name rules; rename the folder
- `<dir>/.sbxctr exists; it is never overwritten`: `mark` keeps an existing marker; edit the file by hand
- `<file>:<n>: '<key>' is a user setting; put it in <user config file>`: `.sbxctr` accepts only project keys; move the line
- `installed sbxctr.sh version <n> is older than the project copy version <m> in <folder>/sandbox/sbxctr.sh`: the installed copy lags behind the project; run the `install --force` command that the warning prints
- `<target> exists; use --force to replace it`: `install` keeps an existing copy; add `--force`
- `<dir> is not on PATH`: `install` wrote the copy, but your shell does not search `<dir>`; add it to `PATH`
- `<file> exists; use --force to replace it (a backup is kept)`: `uc gen` keeps an existing config file; add `--force`
- `SBXCTR_RUNTIME is '<value>'; use podman or docker`: fix the value in the environment or the config file
- `dk (Docker) is not implemented yet`: `SBXCTR_RUNTIME=docker`, `dk`, or `docker` has no commands yet; use `pm` or the manual path in section 11
- `no name can be derived from '<repo>'; give --name`: the last part of the repo URL holds no letters or is reserved; pass `--name`
- Slow first `pm up`: it can take minutes
  - `--userns=keep-id` does not explain it; `podman create` with and without `--userns=keep-id` took about 0.15 s on a warm image (measured)
  - `pm up --build` of both images took about 133 s (measured)
  - The creation of the agent container took about 100 s; the cause is under investigation (unverified)
  - After the first build, run `./sbxctr.sh pm up` without `--build`; use `--build` only after a change of a Dockerfile
- `'<name>' is reserved`: choose another name; `sandbox`, `worktrees`, `mounts`, and `sandbox-local` collide with the layout
- `<path> exists; choose another name or remove it`: `init` never reuses a project folder
- `local/` missing: it is part of the sandbox repository; restore it with `git -C <project folder>/sandbox checkout -- local`
- A local file is missing: run `./sbxctr.sh cf local`
- `local/<file> is older than templates/<file>`: see "Local files and templates"
- `init` reports that the sandbox clone has no `local/` or `templates/`: the sandbox URL points to a version before v4, or to another repository without the sandbox files (see section 1); fix the URL, then run `cd <project folder>/sandbox && ./sbxctr.sh cf local` and `ln -s sandbox/local/ sandbox-local` in the project folder
- `init` fails to clone the sandbox: check the URL and your access to it; pass `--sandbox-url` or set `SBXCTR_SANDBOX_URL`
- `init` warns that worktrees will use absolute paths: Git on this machine is older than 2.48; update it, then set `worktree.useRelativePaths` as shown in "Relative worktrees"
- `pm up` warns about Git in the agent below 2.48: relative worktrees fail in the container; rebuild the image on a newer base
- `warning: could not check Git in the agent`: the agent did not answer `git --version`; check it with `./sbxctr.sh pm ps`
- `sbxctr.sh: warning: <file>:<n>: <reason>`: fix or remove that line of the config file
- Source missing in mounts: create the entry under `mounts/`, or disable its line in `local/compose.mounts.yaml` (`./sbxctr.sh cf mounts --update` does it)
- `pm proxy-restart` fails with `ERROR: ACL not found: <acl>` and `FATAL: Bungled ...`: a line names an ACL whose `acl` line is commented out; see "Change the allowlist"
- A site is blocked (403): add its hostname to `local/squid.conf` as described in "Change the allowlist"
- Files in the repo have the wrong owner: on Podman start through `./sbxctr.sh pm`, which adds `cfg-01-compose-podman.yaml`; on Docker rebuild with `AGENT_UID` and `AGENT_GID` set
- `do not source it`: run `sbxctr.sh` as a command; load completion with `eval "$(sbxctr.sh sh)"`
- A push fails when it changes `.github/workflows/`: the app lacks the Workflows permission; see [Workflows permission](docs/github-app-setup.md#workflows-permission), and add it only for a project that needs it
- `key load failed; the agent was not started`: the host `age` or the broker failed; check the passphrase or the YubiKey (PIN, touch, plugin on `PATH`), `SBXCTR_GH_KEY_FILE`, and `./sbxctr.sh pm ps`; the broker is stopped, so repeat the command that failed (`pm up`, `pm start`, or `pm broker-restart`)
- `key load failed; the broker was stopped`: the same causes, from `pm broker-restart`; the agent keeps running without a token until you repeat `pm broker-restart`
- `broker-load-key: broker is not waiting for a key`: the broker did not create its key pipe within 30 s, or it already read a key or timed out (`SBXCTR_GH_KEY_TIMEOUT`); run `pm broker-restart` and enter the key without delay
- The broker exits right after the start with a key error (exit code 3): the key was missing, empty, invalid, or late; check the encrypted file with `age -d <file> | openssl pkey -noout`
- `local/squid.conf` has no `http_port 127.0.0.1:3129 name=broker` line (the broker is on): the local file predates template version 3; follow "Update the proxy file once" in section 12
- `invalid repo list` or an invalid permission in `SBXCTR_GH_PERMS`: repos are comma-separated names without owner or spaces; permissions are `name:level` with `read`, `write`, or `admin`
- `401` from `installations` or in the broker log: wrong client ID or key, or a clock more than 60 s off; sync the clock
- `404` when minting: wrong installation ID
- `422` or `403` when minting: a repo outside the installation's selection, or a permission the app lacks (see [`docs/github-app-setup.md`](docs/github-app-setup.md))
- A `gh` command in the agent uses personal credentials: a mount of `.config/gh` (or `.config`) brings your own `gh` login into the agent, which bypasses the broker; remove that mount (`cf check` warns)
- The agent does not start after `pm up`: it waits for a healthy broker; read the broker log with `docker-compose logs token-broker` (see `docs/dev-faq.md`)
- `./sbxctr.sh doctor` shows `failed`: install the named tool; on macOS, also start the Podman machine
