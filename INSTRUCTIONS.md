# Run the agent sandbox: step by step

Run all commands as your normal user, never with `sudo`.
`sbxctr.sh` needs Bash, Git, and `docker-compose`; Podman runs through its user API socket.
Run `./sbxctr.sh -h` for all commands and `./sbxctr.sh <group> -h` for one group.
Run `sbxctr.sh` as a command; it refuses to be sourced.

## 1. Set defaults (optional)

`init` and the completion commands read `${XDG_CONFIG_HOME:-~/.config}/sbxctr/sbxctr.conf`.
`pm` and `cf` never read it; they derive everything from the folder of the script.

```ini
# KEY=value, one per line; lines starting with # are comments
SBXCTR_CODE_DIR=~/code
SBXCTR_SANDBOX_URL=/path/to/sandbox
SBXCTR_COMPLETE_NAMES="sbx"
```

| Key | Default | Use |
|---|---|---|
| `SBXCTR_CODE_DIR` | `~/code` | Folder that holds the project folders |
| `SBXCTR_SANDBOX_URL` | `https://github.com/bugrasan/sandbox` | Sandbox repository that `init` clones |
| `SBXCTR_COMPLETE_NAMES` | empty | Extra command names for shell completion, separated by spaces |

- Each key is also an environment variable with the same name
- Precedence: command-line option, then environment variable (set and not empty), then the file, then the default
- `sbxctr.sh` parses the file and never sources it; `$`, backticks, and other shell syntax stay literal
- Spaces around key and value are trimmed, and one pair of matching quotes around the value is removed
- A value that starts with `~/` (or is exactly `~`) starts at your home folder
- An unknown key or a malformed line prints `sbxctr.sh: warning: <file>:<n>: <reason>`; the line is skipped
- A missing file is fine

The default sandbox URL returns 404 today.
Until the repository exists, set `SBXCTR_SANDBOX_URL` or pass `--sandbox-url`.
One option is a clone of `git subtree split --prefix=.agent-policy` from `bugrasan/devcontainer-base-ai` (untested):

```bash
git -C <devcontainer-base-ai clone> subtree split --prefix=.agent-policy -b sandbox
git clone -b sandbox <devcontainer-base-ai clone> ~/src/sandbox
```

## 2. Create a project folder (`init`)

Run `sbxctr.sh init` from any clone of the sandbox; it does not need a project folder.

```bash
./sbxctr.sh init --name <name> --repo <git URL or path>
./sbxctr.sh init --dir ~/work/_<name> --repo <git URL or path> --sandbox-url <URL or path>
./sbxctr.sh init --interactive
```

| Option | Effect |
|---|---|
| `--name <name>` | Project folder `<code dir>/_<name>`; creates `<code dir>` if it is missing |
| `--dir <path>` | Project folder at `<path>`; its last component must be `_<name>`, and its parent folder must exist; ignores `SBXCTR_CODE_DIR` |
| `--repo <url>` | Git URL or path of the project repository; required |
| `--sandbox-url <url>` | Sandbox repository to clone; beats `SBXCTR_SANDBOX_URL` and the config file |
| `--no-relative-worktrees` | Do not set `worktree.useRelativePaths` in the repo clone |
| `--interactive` | Ask for a missing name or repo, show the summary, and continue only on `y` or `yes` |

- Pass each option at most once, in any order
- `--name` and `--dir` exclude each other
- Without `--interactive`, `init` asks nothing; a missing or empty name, folder, or repo is a usage error (exit code 2)
- `<name>`: lowercase letters, digits, and `-`; starts with a letter; at most 40 characters
  - reserved, because they collide with the layout: `sandbox`, `worktrees`, `mounts`, and `sandbox-local`

`init` stops if the project folder exists.
Otherwise it prints a summary and then creates:
- the project folder with `mounts/`, `worktrees/`, and `.hidden` (single line `mounts`)
- `<name>/`: a clone of your repository, with `worktree.useRelativePaths` set to `true`
- `sandbox/`: a clone of the sandbox repository
- `sandbox/local/squid.conf` and `sandbox/local/compose.mounts.yaml`, copied from `sandbox/templates/`
- the symlink `sandbox-local -> sandbox/local/`

A failed step prints a red error with the manual command; `init` continues and exits with code 1.
It prints the next steps at the end.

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

Run all later commands from the sandbox folder:

```bash
cd <project folder>/sandbox
```

`sbxctr.sh` derives the name and all paths from the parent folder `_<name>`; there is no `.env` file.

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

Line 1 of each template holds its version, for example `# sbxctr-template: 1`.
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
| `./sbxctr.sh pm down` | Stop and remove everything, including the socket volume (`down -v`) |
| `./sbxctr.sh pm proxy-restart` | Check `local/squid.conf`, then restart only the proxy |
| `./sbxctr.sh pm test` | Run `tests/acceptance.sh`; expect no `FAIL` lines; `SKIP`, `WARN`, and the `AT-20` note are informational |

- Every `pm` command needs `local/squid.conf` and `local/compose.mounts.yaml`
- `pm up` fails if `<project folder>/<name>/` or `<project folder>/worktrees/` is missing
- After the start, `pm up` runs `git --version` in the agent and warns below 2.48; the warnings never change its exit code

`sbxctr.sh pm` exports these variables for compose:
- `SBXCTR_NAME=<name>`
- `COMPOSE_FILE`: `cfg-01-compose.yaml`, `cfg-01-compose-podman.yaml`, and `local/compose.mounts.yaml`, as absolute paths joined by `:`
- `AGENT_UID=1000` and `AGENT_GID=1000`
- `DOCKER_HOST` for the Podman socket
- `SBXCTR_MOUNT_TARGETS` for `pm test`: the container targets of the mount entries, one per line
- it unsets `COMPOSE_PROJECT_NAME`, which would override the project name

## 8. Open a shell or an agent session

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

- `sh-file` writes `${BASH_COMPLETION_USER_DIR%%:*}/completions/sbxctr.sh`, or `${XDG_DATA_HOME:-~/.local/share}/bash-completion/completions/sbxctr.sh`
  - bash-completion loads these files by command name, so each other name gets a symlink in the same folder
- `zsh-file` writes `${XDG_DATA_HOME:-~/.local/share}/zsh/site-functions/_sbxctr`; add the printed `fpath=(...)` line to `~/.zshrc` before `compinit`
- Both refuse to overwrite an existing file without `--force`
- `sh-file` also refuses to replace a file at a symlink path that is not a symlink, unless you add `--force`
- Rerun the command after you change `SBXCTR_COMPLETE_NAMES`
- The generated code runs no commands; it completes fixed words, and folders after `init --dir`
- A path such as `./sbxctr.sh` or `/abs/path/sbxctr.sh` completes too: bash falls back to the name after the last `/`, and zsh does the same (tested in an interactive bash 5.2 and zsh 5.9, `tests/sbxctr-completion.bats`)

`eval "$(sbxctr.sh sh)"` needs `sbxctr.sh` on your `PATH`.
`sbxctr.sh` follows symlinks to find its folder, so a link on `PATH` runs `pm` and `cf` for the project it points to.
Run `./sbxctr.sh` in the sandbox folder for `pm` and `cf`.

## 11. Docker

The `dk` group of `sbxctr.sh` is not implemented yet.
The manual path is untested.

1. Export the variables that `sbxctr.sh` would set:
   ```bash
   unset COMPOSE_PROJECT_NAME   # it would override the project name
   export SBXCTR_NAME=<name> AGENT_UID=$(id -u) AGENT_GID=$(id -g)
   ```
2. Check the local files:
   ```bash
   ./sbxctr.sh cf check
   ```
3. Build and start; pass the files with `-f`, since `docker compose` looks only for `compose.yaml` or `docker-compose.yaml` by default ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/)):
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml up -d --build
   ```

`AGENT_UID` and `AGENT_GID` are build arguments as well: the agent image remaps its `vscode` user to your IDs, so files in the repo belong to you.
Files outside `/home/vscode` in the image keep UID 1000 (see `docs/tech-debt.md`, TD-01).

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

## Troubleshooting

- `run the copy in _<name>/sandbox/, not <folder>`: you ran a copy of `sbxctr.sh` outside the sandbox folder, for example in `_<name>/<name>/`; run `<project folder>/sandbox/sbxctr.sh` instead
- The parent folder is not named `_<name>`: run `sbxctr.sh` from `<project folder>/sandbox`, or create the layout with `sbxctr.sh init`
- `'<name>' is reserved`: choose another name; `sandbox`, `worktrees`, `mounts`, and `sandbox-local` collide with the layout
- `<path> exists; choose another name or remove it`: `init` never reuses a project folder
- `local/` missing: it is part of the sandbox repository; restore it with `git -C <project folder>/sandbox checkout -- local`
- A local file is missing: run `./sbxctr.sh cf local`
- `local/<file> is older than templates/<file>`: see "Local files and templates"
- `init` reports that the sandbox clone has no `local/` or `templates/`: the sandbox URL points to a version before v4 or to another repository; fix the URL, then run `cd <project folder>/sandbox && ./sbxctr.sh cf local` and `ln -s sandbox/local/ sandbox-local` in the project folder
- `init` fails to clone the sandbox: the default URL returns 404 today; pass `--sandbox-url` or set `SBXCTR_SANDBOX_URL`
- `init` warns that worktrees will use absolute paths: Git on this machine is older than 2.48; update it, then set `worktree.useRelativePaths` as shown in "Relative worktrees"
- `pm up` warns about Git in the agent below 2.48: relative worktrees fail in the container; rebuild the image on a newer base
- `warning: could not check Git in the agent`: the agent did not answer `git --version`; check it with `./sbxctr.sh pm ps`
- `sbxctr.sh: warning: <file>:<n>: <reason>`: fix or remove that line of the config file
- Source missing in mounts: create the entry under `mounts/`, or disable its line in `local/compose.mounts.yaml` (`./sbxctr.sh cf mounts --update` does it)
- `pm proxy-restart` fails with `ERROR: ACL not found: <acl>` and `FATAL: Bungled ...`: a line names an ACL whose `acl` line is commented out; see "Change the allowlist"
- A site is blocked (403): add its hostname to `local/squid.conf` as described in "Change the allowlist"
- Files in the repo have the wrong owner: on Podman start through `./sbxctr.sh pm`, which adds `cfg-01-compose-podman.yaml`; on Docker rebuild with `AGENT_UID` and `AGENT_GID` set
- `do not source it`: run `sbxctr.sh` as a command; load completion with `eval "$(sbxctr.sh sh)"`
