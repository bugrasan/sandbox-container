# Run the agent sandbox: step by step

Run all commands as your normal user, never with `sudo`.
`sbxctr.sh` needs Bash 4 or newer, Git, util-linux `getopt`, and `docker-compose`; Podman runs through its user API socket.
Linux has `getopt` in the `util-linux` package.
On macOS, run `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH`; the formula is keg-only, so Homebrew does not link it (see `docs/arch-decisions.md`, AD-27).
Without it, `sbxctr.sh` stops with `util-linux getopt not found`.
Run `./sbxctr.sh help` for all commands, and `./sbxctr.sh help <group>` or `./sbxctr.sh <group> -h` for one group.
Run `sbxctr.sh` as a command; it refuses to be sourced.
Examples use `./sbxctr.sh` in the sandbox folder; the `sbxctr` link made by `install` (section 7) runs it from any folder inside the project.
Every command that needs a project finds it from the current folder: the first folder at or above it that holds a file `sbxctr.toml` (section 7).

## Open up the proxy

By default the proxy allows only the hosts of the allowlist in `local/squid.conf`.
Pick one of three ways, then restart the proxy:
- Allow more hosts: uncomment `acl project` and its lines as described in section 9
- Allow all hosts except a deny list: enable example (a), "Open up the proxy (a)"
- Disable filtering: enable example (b), "Open up the proxy (b)"; use either (a) or (b), not both

Steps:
1. Run `./sbxctr.sh config policy --diff`.
   A local `squid.conf` with template version 1 has no examples; merge them from `templates/squid.conf` (see "Upgrade a v4 project folder"), or run `./sbxctr.sh config policy --force`.
2. Open `local/squid.conf` and follow the comment above the example: comment out `http_access deny !allowlist` and `http_access allow allowlist`, then uncomment the lines of the example.
3. Run `./sbxctr.sh pm proxy-restart`; it parses the file first and restarts nothing on an error.

- Both examples keep `http_access deny private`, so private, loopback, and link-local ranges stay blocked
- Only CONNECT to port 443 stays allowed; a comment below example (b) names the two lines to comment out for other ports and plain HTTP
- A deny list of host names does not block a CONNECT to the IP address of that host
- Security impact: with an open proxy the agent can send data to any public host, so a prompt injection can leak code and secrets

## 1. Set defaults (optional)

Two TOML files hold settings:
- User file: `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`; an empty `XDG_CONFIG_HOME` counts as unset
- Project file: `<project root>/sbxctr.toml`; it is also the project root marker (sections 2 and 7)

Every command that needs a setting reads the files that may hold it (see "Keys"): `init`, `pm`, `config`, `install`, the top-level commands, and the completion commands.
`config gen --user` writes the user file, and `config keys` lists the keys.
Without a file, every key has its default.
A leftover `.sbxctr` or `sbxctr.conf` is ignored; nothing reads, warns about, or converts it.

### Sections

| Section | Meaning |
|---|---|
| `[general]` | Settings for the whole tool |
| `[container]` | Applies to every `[container.<name>]` |
| `[container.agent]` | The `agent` container |
| `[container.proxy]` | The `proxy` container |
| `[container.broker]` | The token broker container (not on `main` yet) |

- Both files may hold every section; the file scope of a key (see "Keys") decides which file may hold it
- A key allowed in several sections applies to its section; see precedence below
- An unknown section prints a warning and skips every key until the next valid header
- A key before the first section header prints a warning and is skipped
- A section that appears twice in one file prints a warning; its keys are still read

### Keys

Keys are lowercase, separated by `_`, and have no `SBXCTR_` prefix.
A key in a section that does not allow it prints a warning and is skipped; so does an unknown key.

| Key | Files | Sections | Default | Use |
|---|---|---|---|---|
| `code_dir` | user | `general` | `~/code` | Folder that holds the project folders |
| `sandbox_url` | user | `general` | `https://github.com/bugrasan/sandbox-container` | Sandbox repository that `init` clones |
| `aliases` | user | `general` | empty | Extra command names for `install` and `completion`, comma-separated |
| `install_dir` | user | `general` | `~/.local/bin` | Folder that `install` copies `sbxctr.sh` to |
| `runtime` | user, project | `general` | `podman` | Runtime of the top-level commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, and `test`: `podman` or `docker` |

File scope:
- A user-only key reads from the user file only; `runtime` reads from both files
- A user-only key in `sbxctr.toml` prints `<file>:<n>: '<key>' is a user setting; put it in <user file>` and is skipped; `config validate` reports the same text as an error
- The checks run in this order, and only the first failed one warns: unknown key, file scope, section
- An environment variable `SBXCTR_<KEY>` still overrides every key; the file scope limits only the files
- `aliases` replaces `complete_names`: `complete_names` is an unknown key, and `SBXCTR_COMPLETE_NAMES` is no longer read
- A list value such as `aliases` is one string with comma-separated items: `aliases = "sc,sbx"`

Example user file:

```toml
[general]
code_dir = "~/code"
sandbox_url = "/path/to/sandbox"
aliases = "sc,sbx"
install_dir = "~/.local/bin"

runtime = "podman"
```

Example project file:

```toml
[general]
runtime = "docker"
```

### TOML subset

- Blank lines and full-line `#` comments; a trailing `# comment` after a value, outside quotes
- Headers `[name]` and `[name.sub]`, with optional spaces inside the brackets
- `key = value` with optional spaces around `=`; bare keys `[a-z][a-z0-9_]*`
- Basic strings `"..."` with the escapes `\\`, `\"`, `\t`, `\n`, and `\r`
- Literal strings `'...'`, no escapes
- Integers and the booleans `true` and `false`; they are stored as their text
- Not supported, with a warning `<file>:<n>: <reason>`: arrays (`arrays are not supported yet`), inline tables, multiline strings, dotted or quoted keys, unquoted strings (`value must be quoted`, for example `runtime = podman`), and unterminated strings
- A key repeated in the same section of the same file keeps the first value and prints a warning
- A value of `code_dir`, `install_dir`, `gh_apps_key_file`, or `age_identity` that starts with `~/` (or is exactly `~`) starts at your home folder
- `sbxctr.sh` parses the files and never sources them; `$`, backticks, and other shell syntax stay literal
- A missing file is fine

### Show, write, and check the files (`config`)

`config` (alias `cf`) manages both files.
Read commands default to both scopes; `gen` needs `--user` or `--project`.
Flags come after the command.

| Command | Effect |
|---|---|
| `./sbxctr.sh config show [--user\|--project]` | Print the effective values with their origin (`env`, `project`, `user`, or `default`); the header lists the file paths and, in a project, the policy files with `[missing]` or `[outdated]` |
| `./sbxctr.sh config path [--user\|--project]` | Print the path of each file, labeled; with a flag, only the bare path |
| `./sbxctr.sh config keys` | Print every key once with its env name, files, allowed sections, default, and explanation |
| `./sbxctr.sh config gen --user` | Write the user file with every section and every key commented out, its default, and a one-line explanation; fails if the file exists |
| `./sbxctr.sh config gen --project` | Same for the project file, with only the keys that the project file may hold; needs a project, which always has one, so add `--dry-run`, `--diff`, or `--force` |
| `./sbxctr.sh config gen --user --dry-run` | Print the template to stdout; write nothing |
| `./sbxctr.sh config gen --user --diff` | Show the file against the template as a diff (file to template); write nothing |
| `./sbxctr.sh config gen --user --force` | Replace an existing file; keep the old one as `<file>.bak-<UTC time>` |
| `./sbxctr.sh config validate [--user\|--project]` | Check the TOML files of the scope; with the project scope also the policy files and the mounts (section 6) |

`config gen` creates the folder `${XDG_CONFIG_HOME:-~/.config}/sbxctr/` if it is missing.
`init` writes the project file with the same content as `config gen --project`.
The two bodies differ: the user body holds every key, and the project body holds only the keys whose file scope includes the project file (today `runtime`).
`--dry-run`, `--diff`, and `--force` exclude each other.

### Environment variables

- The env name of a key is `SBXCTR_` plus the key in uppercase, for example `code_dir` is `SBXCTR_CODE_DIR`; the section is dropped
- Note: an environment variable overrides its key for every section and every container; it cannot target one container; this may change in a future version
- `SBXI_` is the prefix of internal compose variables (`SBXI_NAME`, `SBXI_MOUNT_TARGETS`, and with the broker on `SBXI_BROKER*`, `SBXI_GH_APPS_*`, `SBXI_GIT_NAME`, and `SBXI_GIT_EMAIL`); they are not config keys

### Precedence

For a key `k` and a container `c` (or no container), the first value that is set wins:
1. Command-line option, where one exists (`--code-dir`, `--sandbox-url`, `--install-dir`)
2. Environment variable `SBXCTR_<K>`
3. Project file: `[container.<c>]`, `[container]`, `[general]`; only for keys whose file scope includes the project file
4. User file: `[container.<c>]`, `[container]`, `[general]`
5. Default

- The file decides first, then the section
- An empty value counts as unset at every level
- A lookup without a container skips the two container sections
- `runtime`, `broker`, `git_author`, `git_app_name`, and `git_app_email` are allowed in more than one section (section 12)

If `init` reports a missing `local/` or `templates/`, the URL points to a repository without the sandbox files; pass `--sandbox-url` with one that has them.

## 2. Create a project folder (`init`)

Run `sbxctr.sh init` from any clone of the sandbox; it does not need a project folder.

```bash
./sbxctr.sh init --repo <git URL or path>
./sbxctr.sh init --here [--repo <git URL or path>]
./sbxctr.sh init --name <name> --repo <git URL or path>
./sbxctr.sh init --dir ~/work/<name> --repo <git URL or path> --sandbox-url <URL or path>
./sbxctr.sh init --code-dir ~/work --repo <git URL or path>
./sbxctr.sh init --interactive
```

| Option | Effect |
|---|---|
| `--here` | Use the current folder as the project folder; the name is its folder name without a leading `_`; excludes `--name`, `--dir`, and `--code-dir`; see "Use the current folder" |
| `--name <name>` | Project folder `<code dir>/_<name>`; creates `<code dir>` if it is missing; optional, see "Derived name" |
| `--dir <path>` | Project folder at `<path>`; its last component is `_<name>` or `<name>`, and its parent folder must exist; ignores `code_dir` |
| `--code-dir <path>` | `<code dir>` for this run; beats `SBXCTR_CODE_DIR` and `code_dir` in the files; excludes `--dir` |
| `--repo <url>` | Git URL or path of the project repository; required without `--here` and without `--interactive` |
| `--sandbox-url <url>` | Sandbox repository to clone; beats `SBXCTR_SANDBOX_URL` and `sandbox_url` in the files |
| `--no-relative-worktrees` | Do not set `worktree.useRelativePaths` in the repo clone |
| `--interactive` | Ask for a missing repo and name, show the summary, and continue only on `y` or `yes` |

- Pass each option at most once, in any order
- `--name` and `--dir` exclude each other, and so do `--code-dir` and `--dir`; `--here` excludes all three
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
├── sbxctr.toml      # project root marker and project config
├── <name>/
├── worktrees/
├── mounts/
└── sandbox/         # holds sbxctr.sh
```

`init` writes `<project folder>/sbxctr.toml`, the project root marker, and lists it in its summary.
A failed step prints a red error with the manual command; `init` continues and exits with code 1.
It prints the next steps at the end.

### Use the current folder (`init --here`)

`init --here` turns the current folder into a project folder, for example one that already holds the repo clone:

```bash
cd <project folder>
./sbxctr.sh init --here [--repo <git URL or path>]
```

- The name is the folder name without one leading `_`; it must be valid and not reserved (see `init`)
- `init --here` refuses when `sbxctr.toml` exists, and changes nothing; a leftover `.sbxctr` or `sbxctr.conf` does not count
- It creates only what is missing and keeps the rest: `mounts/`, `worktrees/`, `.hidden`, `sbxctr.toml`, the clone `<name>/` (only with `--repo`), `sandbox/`, `sandbox/local/` files, and the symlink `sandbox-local`
- It prints the plan first, with `create`, `keep`, or `skip` per item
- Without `--repo` and without `<name>/`, it prints the `git clone` and `git config worktree.useRelativePaths true` commands to run later
- `--sandbox-url`, `--no-relative-worktrees`, and `--interactive` work as for a new folder; `--interactive` asks `Proceed? [y/N]` after the plan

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

`sbxctr.sh` derives the name and all paths from the project folder, which holds the file `sbxctr.toml`; there is no `.env` file.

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
`pm` fails if a local file is missing and names `./sbxctr.sh config policy`.

Line 1 of each template holds its version, for example `# sbxctr-template: 3`; `templates/squid.conf` is at version 3 and `templates/compose.mounts.yaml` at version 1.
A local file is outdated when its version is lower than the template's, or when the line is missing.
`config validate`, `pm up`, and `config policy` then warn:

```text
local/<file> is older than templates/<file>; see 'sbxctr.sh config policy --diff'
```

| Command | Effect |
|---|---|
| `./sbxctr.sh config policy` | Copy each template whose local file is missing; keep existing files and warn if they are outdated |
| `./sbxctr.sh config policy --force` | Overwrite every local file; save the old one first as `local/<file>.bak-<UTC time>` |
| `./sbxctr.sh config policy --diff` | Show `local/<file>` against `templates/<file>` as a diff; write nothing |

In every diff of `sbxctr.sh`, `-` lines come from your local or current file and `+` lines from the template or new result.
So `-` lines are what the template removes from your file, and `+` lines are what it adds.
A diff of `config policy` or `update` applies to `local/<file>` with `patch -p1` from `sandbox/`.
A missing local file compares as empty, so the whole template shows as `+` lines.
`sbxctr.sh` colors diff lines only when its output is a terminal and `NO_COLOR` is unset; a pipe, a file, or an empty `NO_COLOR=` gives plain `diff -u` output.

To update a local file after a template change:
1. Run `./sbxctr.sh config policy --diff` and read the changes, or run `./sbxctr.sh update` after a pull of the sandbox repo (see "Update the sandbox").
2. Merge them into your file by hand, and set line 1 to the template's version.
   Or run `./sbxctr.sh config policy --force` and copy your changes back from the backup it reports.
   A backup is named `local/<file>.bak-<UTC time>`, for example `local/squid.conf.bak-20260101T120000Z`; a second backup in the same second gets `-1`, and no backup is overwritten.
3. Run `./sbxctr.sh config validate`.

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

Maintain the list with `config mounts`.
Its candidates are the top-level entries of `mounts/`, files and folders, dotfiles included.
It skips symlinks and names with `:`, `"`, `\`, or a line break, with a warning.

| Command | Effect |
|---|---|
| `./sbxctr.sh config mounts` | Same as `--update` |
| `./sbxctr.sh config mounts --update` | Keep your lines, comments, and order; disable entries whose source is gone; enable or add new candidates; fails if the file is missing |
| `./sbxctr.sh config mounts --force` | Write the file again from the template plus all candidates; save the old one as `local/compose.mounts.yaml.bak-<UTC time>` |
| `./sbxctr.sh config mounts --diff` | Show the change as a diff; write nothing; combine with `--force` or `--update` |

For each candidate, `--force` uncomment a commented entry line with the same source, else they append a new line.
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

## 6. Check the configuration (`config validate`, `config show`)

`./sbxctr.sh config validate`:
- checks the TOML files (`config.toml` and, in a project, `sbxctr.toml`) and prints each problem with file and line
- checks that both local files exist
- warns about outdated local files
- checks every mount entry and collects all errors
- prints `sbxctr.sh: local files OK (<n> mounts)`, or exits with code 1 on errors
- `--user` or `--project` limits it to one scope; `--user` needs no project and reads no policy files; with `--project` it also reads `broker` from the user file
- warns once when the broker is on and a mount target is `.config`, `.config/gh`, or below it (personal `gh` credentials would bypass the broker)

`pm up` runs the same checks and starts nothing on errors.

`./sbxctr.sh config show` prints the paths of both TOML files, in a project the two local files with `[missing]` or `[outdated]`, and a table of every key with its effective value and origin (`env`, `project`, `user`, or `default`).
`--user` or `--project` lists only the keys set in that file.
For a key that allows container sections, `config show` reads the most specific section first: `[container.<c>]`, then `[container]`, then `[general]`.
Without a flag it reads the project file first, then the user file, then the default; with a flag, only that file (then the default).
It writes nothing.

## 7. Run on Podman (`pm`)

| Command | Effect |
|---|---|
| `./sbxctr.sh pm build` | Build the images |
| `./sbxctr.sh pm up` | Run the `config validate` checks, start all services, then check Git in the agent; builds missing images only |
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
- `SBXI_NAME=<name>`
- `COMPOSE_FILE`: `cfg-01-compose.yaml`, `cfg-01-compose-podman.yaml`, and `local/compose.mounts.yaml`, as absolute paths joined by `:`; with the broker on, `cfg-02-broker.yaml` comes before the mounts file
- With the broker on: `SBXI_GH_APPS_CLIENT_ID`, `SBXI_GH_APPS_INSTALLATION_ID`, `SBXI_GH_APPS_TOKEN_REPOS`, `SBXI_GH_APPS_TOKEN_PERMS_JSON`, `SBXI_BROKER_REFRESH`, `SBXI_BROKER_MAX_RUNTIME`, `SBXI_BROKER_KEY_TIMEOUT`, `SBXI_GIT_NAME`, and `SBXI_GIT_EMAIL` (section 12)
- `AGENT_UID=1000` and `AGENT_GID=1000`
- `DOCKER_HOST` for the Podman socket
- `SBXI_MOUNT_TARGETS` for `pm test`: the container targets of the mount entries, one per line
- it unsets `COMPOSE_PROJECT_NAME`, which would override the project name

### Group names, aliases, and top-level commands

Each group has a long and a short name; both run the same code:

| Group | Alias | Use |
|---|---|---|
| `podman` | `pm` | Compose on rootless Podman |
| `docker` | `dk` | Compose on Docker; not implemented yet, planned after `pm` is stable |
| `config` | `cf` | Show, write, and check config and policy files; manage mounts |

The commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, and `test` also work without a group.
`doctor` is a top-level command with no group; it checks the host tools and needs no project (section 12).
`./sbxctr.sh up --build` runs the command of the default runtime: the key `runtime` (`SBXCTR_RUNTIME`, `sbxctr.toml`, `config.toml`; default `podman`).
Today `podman` runs `pm`, and `docker` stops with `dk (Docker) is not implemented yet`; any other value stops with `runtime is '<value>'; use podman or docker`.
No `pm` command has the name of a group, so a name never means two things.

### Install a copy and run it from any folder

`install` puts the script, the command links, and shell completion in place, so `sbxctr` runs from any folder:

```bash
./sbxctr.sh install                                  # ~/.local/bin/sbxctr.sh, the link ~/.local/bin/sbxctr, and completion for $SHELL
./sbxctr.sh install --install-dir ~/bin              # the same in ~/bin
./sbxctr.sh install --aliases sc,sbx                 # also the links sc and sbx, and completion for them
./sbxctr.sh install --completion bash,zsh            # completion for both shells
./sbxctr.sh install --no-completion                  # no completion
./sbxctr.sh install --force                          # replace existing targets
```

Example, with `HOME=/home/u` and `PROG` `sbxctr`:

```text
$ sbxctr install --install-dir /home/u/bin --aliases=sc --completion=bash,zsh
sbxctr: installed /home/u/bin/sbxctr.sh
sbxctr: linked /home/u/bin/sbxctr
sbxctr: linked /home/u/bin/sc
sbxctr: wrote /home/u/.local/share/bash-completion/completions/sbxctr.sh
sbxctr: linked /home/u/.local/share/bash-completion/completions/sbxctr
sbxctr: linked /home/u/.local/share/bash-completion/completions/sc
sbxctr: wrote /home/u/.local/share/zsh/site-functions/_sbxctr
add this line to ~/.zshrc before compinit:
  fpath=(/home/u/.local/share/zsh/site-functions $fpath)
```

- Targets, in this order: the copy `<dir>/sbxctr.sh` (mode 755), the symlink `<dir>/sbxctr` with the value `sbxctr.sh`, one symlink per alias, then the completion files of each shell (section 10)
- `<dir>` comes from `--install-dir`, then `SBXCTR_INSTALL_DIR`, then `install_dir` in the user file, then `~/.local/bin`; the project file is never read for it
- Aliases come from `--aliases`, even when empty, else from `SBXCTR_ALIASES`, then `aliases` in the user file; the list is comma-separated
  - an alias holds letters, digits, `.`, `_`, `+`, and `-`, and does not start with `.` or `-`; `sbxctr.sh` and `sbxctr` are reserved
  - a bad item in `--aliases` is a usage error (exit 2); a bad item in the key or the environment is skipped with a warning
- Completion shells: `--completion` lists them; `--no-completion` installs none; without both, `install` reads the basename of `$SHELL`
  - `bash` and `zsh` install that shell; any other value or an unset `SHELL` installs no completion and prints `SHELL is '<value>', not bash or zsh; no completion installed (use --completion)`
- `install` checks every target before it writes any, and the first failed check stops it with nothing written:
  1. A tagged version such as `5-toml_conf` is refused: `install: version <VERSION> is a tagged build; tagged builds are not installable`
  2. A target that is a folder, or a link to a folder, fails with `<target> is a folder; remove it first`, also with `--force`
  3. A copy target that is the source script fails with `<target> and <src> are the same file`, also with `--force`
  4. A target that exists, also as a dangling symlink or a link with the wanted value, fails with `<target> exists; use --force to replace it`
- It creates missing folders, writes each target through a temporary entry and `mv -f`, and keeps no backup with `--force`
- It warns `<dir> is not on PATH` when `<dir>` is not a `PATH` entry; add it to `PATH` yourself
- It never removes or edits other files: a dropped alias keeps its old link, a plain file `<dir>/sbxctr` from an older install needs `--force`, and `~/.bashrc` and `~/.zshrc` are never edited
- A link reports its own name in messages and in `-v`: through `sbxctr` it is `sbxctr`, through `sc` it is `sc`
- To test `install` from a tagged build, patch `VERSION` in a copy of the script (`docs/dev-faq.md`, "How do I test `install` or another guard that a tagged build refuses?")

Every copy of the script finds its project from the current folder, never from its own location:
1. It walks up from the current folder (`pwd -P`) to the first folder that holds a regular file `sbxctr.toml`; that folder is the project root
2. The name is the folder name without one leading `_`; it must match the rules of `init` and not be reserved
3. It works on `<root>/sandbox`, which must hold `sbxctr.sh` and `local/`; a missing `sandbox/` stops it with the path
4. It stops with `no project root found: no sbxctr.toml in <folder> or above; run '<command> init --here' in the project folder, or create a project with 'init'` when there is no marker; `init`, `install`, `completion`, `help`, `-h`, `--help`, `-v`, and `--version` need no project
5. There is no fallback to the folder of the script, so any copy, newer or older, can work on any project; `init --here` adds the marker to a project folder that has none

- The installed copy warns when its version is lower than the version of `sandbox/sbxctr.sh` in the project; run `<project folder>/sandbox/sbxctr.sh install --force` to update it
- The compose files, templates, and `tests/` come from the project's `sandbox/`; the logic of the commands comes from the installed copy
- The warning checks the `VERSION` line of the project copy; it never runs that copy
- Nested projects: the nearest `sbxctr.toml` above the current folder wins
- `runtime` in `[general]` of `sbxctr.toml` sets the runtime of the top-level commands for that project (section 1)

## 8. Open a shell or an agent session

The services are `socket-owner`, `proxy`, and `agent`.
Their containers are named `<name>.socket-owner`, `<name>.proxy`, and `<name>.agent` (`container_name` in `cfg-01-compose.yaml`).
The network and the volume keep the compose names `<name>_default` and `<name>_egress`.
`podman exec -it <name>.agent claude` should therefore work as well (untested).

`exec` runs a command in a running container of the project, from any folder inside it:

```bash
./sbxctr.sh exec                              # bash in the agent
./sbxctr.sh exec claude                       # an agent session
./sbxctr.sh exec --service proxy              # bash in the proxy (read-only root, runs as UID 13)
./sbxctr.sh exec --service broker             # a command in the broker (needs broker = "on")
./sbxctr.sh exec --service agent -- ls -l     # -- ends the options
```

- `--service` is `agent` (default), `proxy`, or `broker`; `broker` needs `broker = "on"`; the command defaults to `bash`
- Options end at the first operand or at `--`, so `--service` after the command belongs to the command
- `exec` runs `podman exec -i[t] <name>.<service> <command>`; it adds `-t` only when stdin and stdout are terminals
- It always uses `podman`, whatever `runtime` says, and needs no compose file or mounts file
- The exit status is the one of the command; a container that is not running gives the Podman error

Read the proxy log with `podman logs <name>.proxy` (untested).

## Update the sandbox

`./sbxctr.sh update [--dry-run]` pulls the sandbox repo and shows what changed in the templates:

- It refuses when `sandbox/` has uncommitted changes (`local/` does not count), has no upstream branch, or cannot fast-forward
- It runs `git fetch` and `git pull --ff-only` in `sandbox/`; `--dry-run` fetches but pulls nothing
- It lists the changed files of `templates/` and prints a diff of each from its copy in `local/` to the new template (colored like `config policy --diff`)
- It never edits `local/`; merge the changes by hand, or use `config policy --diff` and `--force` (section 4)
- Restart or rebuild yourself afterwards, for example `./sbxctr.sh pm up --build`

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
`install` also writes it (section 7).
It completes the names `sbxctr.sh`, `sbxctr`, and then each alias in list order.
The aliases come from `--aliases` when given, even when empty, else from `SBXCTR_ALIASES`, then `aliases` in the user file; with the option, the key is not read.
Item rules and errors are those of `install` (section 7): a bad item in `--aliases` is a usage error, and a bad item in the key or the environment is skipped with a warning.

| Command | Effect |
|---|---|
| `./sbxctr.sh completion bash [--aliases <list>]` | Print bash completion; load it with `eval "$(sbxctr.sh completion bash)"` |
| `./sbxctr.sh completion zsh [--aliases <list>]` | Print zsh completion; load it after `compinit` with `eval "$(sbxctr.sh completion zsh)"` |
| `./sbxctr.sh completion bash --write [--force]` | Write the bash completion file and a symlink for `sbxctr` and each alias |
| `./sbxctr.sh completion zsh --write [--force]` | Write the zsh completion file `_sbxctr` and print the `fpath` line to add |

Completed words:

| Position | Words |
|---|---|
| Top level | `init`, `update`, `exec`, `completion`, `config`, `cf`, `pm`, `podman`, `dk`, `docker`, `install`, `help`, `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `test`, `-h`, `--help`, `-v`, `--version` |
| `init` | its options; `--code-dir` and `--dir` complete folders; `--here` hides `--name`, `--dir`, and `--code-dir` |
| `config`, `cf` | `show`, `path`, `gen`, `keys`, `validate`, `policy`, `mounts`, then the options of each command |
| `exec` | `--service` with the values `agent`, `proxy`, and `broker` |
| `completion` | `bash`, `zsh`, then `--aliases`, `--write`; `--force` only after `--write`; no words after `--aliases` |
| `install` | `--install-dir` (completes folders), `--aliases`, `--completion` (then `bash`, `zsh`), `--no-completion`, `--force`; `--completion` and `--no-completion` hide each other; no words after `--aliases` |

- `--write` for bash writes `${BASH_COMPLETION_USER_DIR%%:*}/completions/sbxctr.sh`, or `${XDG_DATA_HOME:-~/.local/share}/bash-completion/completions/sbxctr.sh`
  - bash-completion loads these files by command name, so `sbxctr` and each alias get a symlink with the value `sbxctr.sh` in the same folder
- `--write` for zsh writes `${XDG_DATA_HOME:-~/.local/share}/zsh/site-functions/_sbxctr`; add the printed `fpath=(...)` line to `~/.zshrc` before `compinit`
- `--write` uses the same checks as `install` and runs them on the file and on each bash symlink before it writes anything
  - a tagged version is refused with `completion: version <VERSION> is a tagged build; tagged builds are not installable`
  - an existing target, also a dangling symlink or a link that already points to `sbxctr.sh`, needs `--force`
  - a folder target is refused, also with `--force`
  - `--force` without `--write` is a usage error
- After you change `aliases`, rerun the command with `--force`, because the targets already exist
- The generated code runs no commands; it completes fixed words, and folders after `init --dir`, `init --code-dir`, and `install --install-dir`
- A path such as `./sbxctr.sh` or `/abs/path/sbxctr.sh` completes too: bash falls back to the name after the last `/`, and zsh does the same (tested in an interactive bash 5.2 and zsh 5.9, `tests/sbxctr-completion.bats`)

`eval "$(sbxctr.sh completion bash)"` needs `sbxctr.sh` on your `PATH`.
A link on `PATH`, like a copy made by `install`, runs `pm` and `config` for the project of the current folder (section 7).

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
   export SBXI_NAME=<name> AGENT_UID=$(id -u) AGENT_GID=$(id -g)
   ```
2. Check the local files; `config validate` needs no container engine:
   ```bash
   ./sbxctr.sh config validate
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
   `tests/acceptance.sh` takes no arguments; it needs `SBXI_NAME` (step 1) and `COMPOSE_FILE`, and it reads the compose command from `COMPOSE` (default `docker-compose`):
   ```bash
   COMPOSE="docker compose" \
   COMPOSE_FILE=$PWD/cfg-01-compose.yaml:$PWD/local/compose.mounts.yaml \
     tests/acceptance.sh
   ```
   Without `SBXI_MOUNT_TARGETS` it skips the home-mount checks (AT-L4); set it to the container targets, one per line, to run them.
6. Start an agent session:
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml exec agent claude
   ```
   Open a shell in the proxy (read-only root, runs as UID 13):
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml exec proxy bash
   ```
7. Read the proxy log:
   ```bash
   docker compose -f cfg-01-compose.yaml -f local/compose.mounts.yaml logs proxy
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
   export SBXI_NAME=<name> AGENT_UID=1000 AGENT_GID=1000
   ```
3. Check the local files:
   ```bash
   ./sbxctr.sh config validate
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
   docker-compose -f cfg-01-compose.yaml -f cfg-01-compose-podman.yaml -f local/compose.mounts.yaml exec proxy bash
   ```
   Read the proxy log with `logs proxy` in place of `exec ...`.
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
2. Restart only the proxy, with the `-f` options of your engine and `restart proxy` in place of `up -d --build`.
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
3. Put the GitHub App keys into `[container.broker]` of the user file (section 1)
4. Run `./sbxctr.sh doctor` (see "Check the host with `doctor`")

### Enable it for a project

The keys live in the TOML files of section 1: the user file `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml` and the project file `<project root>/sbxctr.toml`.
Every key below is allowed in both files (files `user,project`); precedence is in section 1.
`./sbxctr.sh config keys` lists all keys with their files and sections, and `config show` prints the effective values.

| Key | Files | Sections | Default | Use |
|---|---|---|---|---|
| `broker` | `user,project` | `[general]` | `off` | `"on"` turns the broker on |
| `gh_apps_token_repos` | `user,project` | `[container.broker]` | repo name of `origin` | Repos the token may reach, comma-separated names with no owner |
| `gh_apps_token_perms` | `user,project` | `[container.broker]` | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | Comma-separated `name:level`; level `read`, `write`, or `admin` |
| `broker_refresh` | `user,project` | `[container.broker]` | `2700` | Seconds between new tokens; 300 to 3300 |
| `broker_max_runtime` | `user,project` | `[container.broker]` | `4h` | Maximum broker run time; number with optional `s`, `m`, `h`, or `d` |
| `gh_apps_client_id` | `user,project` | `[container.broker]` | – | Client ID of the app |
| `gh_apps_installation_id` | `user,project` | `[container.broker]` | – | Installation ID (digits) |
| `gh_apps_key_file` | `user,project` | `[container.broker]` | `~/.config/sbxctr/gh-app.pem.age` | Encrypted key file; see the path rule below |
| `age_identity` | `user,project` | `[container.broker]` | empty | `age` identity file for a YubiKey; empty means passphrase; see the path rule below |
| `broker_key_timeout` | `user,project` | `[container.broker]` | `120` | Seconds the broker waits for the key; 10 to 600 |
| `git_author` | `user,project` | `[general]`, `[container]`, `[container.agent]` | `host` | `host` uses your Git `user.name` and `user.email`; `app` uses the two app keys below |
| `git_app_name` | `user,project` | same as `git_author` | – | Commit name when `git_author = "app"` |
| `git_app_email` | `user,project` | same as `git_author` | – | Commit email when `git_author = "app"` |

Example user file, with the app keys for all projects:

```toml
[container.broker]
gh_apps_client_id = "Iv1.xxxxxxxxxxxx"
gh_apps_installation_id = 12345678
```

Example project file `sbxctr.toml`:

```toml
[general]
broker = "on"

[container.broker]
gh_apps_token_repos = "my-repo"
```

- `gh_apps_key_file` and `age_identity` take a path: `~` or `~/` expands to your home folder, an absolute path stays as is, and a relative path resolves against `~/` when it comes from the user file and against the project root (the folder with `sbxctr.toml`) when it comes from the project file
- The default repo is the last part of the `origin` URL of `<name>/`, without `.git`; set `gh_apps_token_repos` when it differs
- With the broker on, the agent needs a Git identity; `host` reads it from `git -C <name> config user.name` and `user.email`, and the command stops with a hint when one is empty
- Permissions are per category (for example `contents`), not per API call
- A key in a section that does not allow it prints `<file>:<n>: key '<key>' is not allowed in [<section>]; allowed: ...` and is skipped
- The environment names are `SBXCTR_<KEY>`, for example `SBXCTR_BROKER=on`; they override the key in both files

### Update the proxy file once

The broker needs the template version 3 of `templates/squid.conf`: the `github` agent group, and the listener `http_port 127.0.0.1:3129 name=broker` with its rules.
With the broker on, `pm up` stops when `local/squid.conf` lacks the listener line.
Run `./sbxctr.sh config policy --diff`, merge the change by hand, set line 1 to `# sbxctr-template: 3`, then run `pm proxy-restart`; or run `./sbxctr.sh config policy --force` and copy your hosts back from the backup.
The new `github` group in the allowlist lets the agent reach `github.com`, `api.github.com`, and `codeload.github.com`.

### Start, stop, and restart

`pm up [--build]` with the broker on:
1. Checks the settings, the key file, `age` on `PATH`, and `local/squid.conf`
2. Starts the broker (and the proxy)
3. Decrypts the key on the host and pipes it into the broker; **it prompts on the host terminal**: the passphrase, or the YubiKey PIN and touch
4. Starts the agent after the broker is healthy

- If the broker already runs, `pm up` and `pm start` do not load the key again and do not prompt
- If the key load fails, the broker stops; `pm up` and `pm start` print `key load failed; the agent was not started`, and `pm broker-restart` prints `key load failed; the broker was stopped`
- The key never enters a file, an environment variable, a command line, `podman inspect`, or the Podman secret store; it passes through the host `age`, `docker-compose`, and Podman service processes into the broker's memory (the stdin path is untested)
- `pm start` starts the proxy and the broker, loads the key again, then starts the rest
- `pm stop` and `pm down` stop the agent first, then the broker (which revokes its token), then the proxy
- After you switch `broker` off, `pm stop` and `pm down` still stop (`down`: remove) an existing broker container
- Every broker start needs the key again; a stopped broker means no token (`restart: "no"`)
- `./sbxctr.sh pm broker-restart` recreates only the broker and loads the key again; the agent keeps running and reconnects on the next request
  - Use it after a change of `gh_apps_token_repos`, `gh_apps_token_perms`, or the client or installation ID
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
- Info only: swap encryption; the key sits in memory, and swap can write memory to disk (TD-07 in `docs/tech-debt.md`)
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
- `config validate` warns when a mount target is `.config`, `.config/gh`, or below it: personal `gh` credentials in the agent would bypass the broker
- Not tested on a container engine; the tests of the scripts run against a mock GitHub API
- Phase B and later (Azure Key Vault, YubiKey signing, broker opt-out) are listed in the README todo

## Upgrade to version 5-toml_conf

Version `5-toml_conf` is a hard break: there is no migration, no alias for a removed command, and no support for the old formats or file names.
Create a new project folder with `init`, or upgrade an existing one by hand:
- Config files are TOML (section 1); `KEY=value` lines are not read, and a value without quotes is a warning
- The user file is `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`, and the project file and root marker is `<project folder>/sbxctr.toml`; `sbxctr.conf` and `.sbxctr` are ignored
  - run `./sbxctr.sh init --here` in the project folder to create `sbxctr.toml`; it keeps what exists and refuses when `sbxctr.toml` exists
  - run `./sbxctr.sh config gen --user` to write a new user file, and copy your values from the old file by hand
- The `[project]` section is gone: put `runtime` in `[general]`; a `[project]` header is an unknown section
- Config keys have no `SBXCTR_` prefix in files; environment variables keep `SBXCTR_<KEY>`
- Removed commands: `uc` and `user-config` (now `config gen --user` and `config keys`), `mark` (now `init --here`), `cf check` (now `config validate`), `cf local` (now `config policy`), and `sh`, `zsh`, `sh-file`, and `zsh-file` (now `completion bash|zsh [--write]`)
- `cf show` is `config show`; it prints the effective value and the origin of every key
- `cf mounts` is `config mounts`; without a flag it means `--update`, and `--force` writes the file again
- Run `./sbxctr.sh completion bash --write --force` (or `zsh`) again to replace old completion files
- `install` now copies the script to `<dir>/sbxctr.sh`, links `sbxctr` and your aliases to it, and installs completion; a plain file `<dir>/sbxctr` from an older install is replaced by the link only with `--force`
- The key `complete_names` is now `aliases`, with comma-separated items; `complete_names` is an unknown key, and `SBXCTR_COMPLETE_NAMES` is no longer read
- `code_dir`, `sandbox_url`, `aliases`, and `install_dir` are user-only keys; in `sbxctr.toml` they print a warning and are skipped, so move them to `config.toml`
- Diffs of `config policy --diff` now go from `local/<file>` to `templates/<file>`, the reverse of the old order
- The command line needs util-linux `getopt` (see the top of this file); only `-h` and `-v` have a short form, and abbreviated long options are errors
- Compose variables moved from `SBXCTR_NAME` and `SBXCTR_MOUNT_TARGETS` to `SBXI_NAME` and `SBXI_MOUNT_TARGETS`; change your own scripts
- The service and container `egress-proxy` is `proxy` (`<name>.proxy`)

## Upgrade to version 5-toml_conf_broker

Version `5-toml_conf_broker` adds the token broker (section 12) to `5-toml_conf`; with the broker off, the behavior stays the same, except for the new `squid.conf` template.
Your local files, `mounts/`, and the repo stay.

1. Run `git pull` in `sandbox/`; it brings the new script, the compose files, and `templates/squid.conf` (version 3).
2. Run `./sbxctr.sh config policy --diff` and read the change of `squid.conf`: version 3 adds a `github` group to the agent allowlist and the broker listener `http_port 127.0.0.1:3129 name=broker` with its rules.
   Every user gets the outdated-file warning, with the broker on or off; with it off, merging is optional.
   The merge also adds the `github` group to the agent allowlist: it widens the allowlist for `github.com`, `api.github.com`, and `codeload.github.com`; the `copilot` group already allows the first two, so `codeload.github.com` is the new host in a default setup.
   With the broker on, the merge is required.
   Merge it into `local/squid.conf` by hand and set line 1 to `# sbxctr-template: 3`, or run `./sbxctr.sh config policy --force` and copy your hosts back from the backup.
3. Run `./sbxctr.sh pm proxy-restart` to load the merged file.
4. Optional: to use the broker, follow section 12; `./sbxctr.sh config gen --user --force` writes a user file with the new broker keys as commented lines (it keeps a backup), or add them by hand.
5. Run `./sbxctr.sh pm up --build` once; the agent image has new files (`gh-token-client`, a `gh` shim, and a Git credential helper), which change nothing with the broker off.

## Testing a pull request on GitHub

Comment `/gh-test <cells>` on a pull request, or start the workflow `gh-test` in the Actions tab with the inputs `pr` and `cells`.
The words in `<cells>` combine as a union:
- empty or `default` – the four Linux cells
- `all` – the four Linux cells and macOS
- `linux`, `linux-amd64`, `linux-arm64`, `macos` – the cells of that platform
- `podman`, `docker` – the cells of that runtime
- a cell id such as `linux-arm64:podman`

Only an owner, member, or collaborator can start a run, and fork PRs are not supported.
The bot reports the result in one comment on the PR.
Details are in `docs/spec-gh-test.md`.

## Backup

Git ignores the files in `local/`; `git pull` in `sandbox/` keeps them.
Re-cloning `sandbox/` deletes them; the new clone has only `local/.gitkeep`.
Copy `local/compose.mounts.yaml` and `local/squid.conf` before you remove or re-clone `sandbox/`.

## Upgrade a v3 project folder

Version 3 had no `templates/`, read `squid.conf` from the sandbox root when `local/squid.conf` was missing, and mounted every entry of `mounts/` when `local/compose.mounts.yaml` was missing (auto-mount).
Version 4 removes these fallbacks.

1. Run `git pull` in `sandbox/`; it adds `templates/` and `local/.gitkeep` and keeps your ignored files.
2. Run `./sbxctr.sh config policy` to create the missing `local/squid.conf` and `local/compose.mounts.yaml`.
3. Run `./sbxctr.sh config mounts` to list all entries of `mounts/`, as auto-mount did.
4. Delete `local/compose.automounts.yaml`; nothing reads it anymore.
5. Kept files have no version line and count as outdated; compare them with `./sbxctr.sh config policy --diff`.
6. Rename `SBX_NAME` to `SBXCTR_NAME` in your own scripts and aliases; `SBX_SQUID_CONF` is gone.
7. Set relative worktrees if you have not, and convert existing worktrees; `repair` updates links whose type does not match the setting ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc), checked with Git 2.56):
   ```bash
   git -C ../<name> config worktree.useRelativePaths true
   git -C ../<name> worktree repair
   ```

## Upgrade a v4 project folder

Version 5 renames the containers, replaces the image of `socket-owner`, adds a template version, adds a project marker, and adds commands and config keys.
Your local files, `mounts/`, and the repo stay.
The steps below describe version 5; commands, marker, and config file names changed again in `5-toml_conf` (see "Upgrade to version 5-toml_conf"); the template `squid.conf` is at version 3 since `5-toml_conf_broker`.

1. Run `git pull` in `sandbox/`; it brings the new script, the compose file, and `templates/squid.conf` (version 2).
2. Run `./sbxctr.sh config policy --diff` and read the change of `squid.conf`: version 2 adds a comment above every directive and the "Open up the proxy" examples.
   Merge it into `local/squid.conf` by hand and set line 1 to `# sbxctr-template: 2`, or run `./sbxctr.sh config policy --force` and copy your hosts back from the backup.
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
5. Optional: run `./sbxctr.sh config keys` to see the new keys `SBXCTR_RUNTIME` and `SBXCTR_INSTALL_DIR`.
   `./sbxctr.sh config gen --user` writes a config file with all keys if you have none; with `--force` it replaces yours and keeps a backup.
6. Run `./sbxctr.sh init --here` in each existing project folder (the one that holds `sandbox/`); it creates `sbxctr.toml`, and without that file the script stops with `no project root found`.

## Troubleshooting

- `util-linux getopt not found: 'getopt -T' must exit 4`: install util-linux (Linux) or `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH` (macOS); the check runs before every command, also `-h`
- `no project root found: no sbxctr.toml in <folder> or above`: no folder at or above the current one holds the marker; `cd` into the project, run `init --here` in the project folder (existing projects), or create a project with `init`
- `<root>/sandbox missing` or `<root>/sandbox/sbxctr.sh missing`: the folder with `sbxctr.toml` is not a project; remove a stray `sbxctr.toml` in a parent folder or clone the sandbox repo into `sandbox/`
- `invalid project name '<name>' from <folder>`: the name of the folder with `sbxctr.toml`, without one leading `_`, breaks the name rules; rename the folder
- `<dir>/sbxctr.toml exists; init --here never overwrites it`: `init --here` keeps an existing marker; edit the file by hand
- `installed sbxctr.sh version <n> is older than the project copy version <m> in <folder>/sandbox/sbxctr.sh`: the installed copy lags behind the project; run the `install --force` command that the warning prints
- `<target> exists; use --force to replace it`: `install` and `completion --write` keep an existing target; add `--force`
- `<dir> is not on PATH`: `install` wrote its targets, but your shell does not search `<dir>`; add it to `PATH`
- `<file> exists; use --force to replace it (a backup is kept)`: `config gen` keeps an existing config file; add `--force`, or `--diff` to compare first
- `runtime is '<value>'; use podman or docker`: fix `runtime` in `config.toml` or `sbxctr.toml`, or `SBXCTR_RUNTIME` in the environment
- `dk (Docker) is not implemented yet`: `runtime = "docker"`, `dk`, or `docker` has no commands yet; use `pm` or the manual path in section 11
- `no name can be derived from '<repo>'; give --name`: the last part of the repo URL holds no letters or is reserved; pass `--name`
- Slow first `pm up`: it can take minutes
  - `--userns=keep-id` does not explain it; `podman create` with and without `--userns=keep-id` took about 0.15 s on a warm image (measured)
  - `pm up --build` of both images took about 133 s (measured)
  - The creation of the agent container took about 100 s; the cause is under investigation (unverified)
  - After the first build, run `./sbxctr.sh pm up` without `--build`; use `--build` only after a change of a Dockerfile
- `'<name>' is reserved`: choose another name; `sandbox`, `worktrees`, `mounts`, and `sandbox-local` collide with the layout
- `<path> exists; choose another name or remove it`: `init` never reuses a project folder
- `local/` missing: it is part of the sandbox repository; restore it with `git -C <project folder>/sandbox checkout -- local`
- A local file is missing: run `./sbxctr.sh config policy`
- `local/<file> is older than templates/<file>`: see "Local files and templates"
- `init` reports that the sandbox clone has no `local/` or `templates/`: the sandbox URL points to a version before v4, or to another repository without the sandbox files (see section 1); fix the URL, then run `cd <project folder>/sandbox && ./sbxctr.sh config policy` and `ln -s sandbox/local/ sandbox-local` in the project folder
- `init` fails to clone the sandbox: check the URL and your access to it; pass `--sandbox-url` or set `sandbox_url` in a config file
- `init` warns that worktrees will use absolute paths: Git on this machine is older than 2.48; update it, then set `worktree.useRelativePaths` as shown in "Relative worktrees"
- `pm up` warns about Git in the agent below 2.48: relative worktrees fail in the container; rebuild the image on a newer base
- `warning: could not check Git in the agent`: the agent did not answer `git --version`; check it with `./sbxctr.sh pm ps`
- `sbxctr.sh: warning: <file>:<n>: <reason>`: fix or remove that line of the config file; a key outside its allowed sections (`config keys` lists them) or a value that is not quoted prints such a warning
- Source missing in mounts: create the entry under `mounts/`, or disable its line in `local/compose.mounts.yaml` (`./sbxctr.sh config mounts --update` does it)
- `pm proxy-restart` fails with `ERROR: ACL not found: <acl>` and `FATAL: Bungled ...`: a line names an ACL whose `acl` line is commented out; see "Change the allowlist"
- A site is blocked (403): add its hostname to `local/squid.conf` as described in "Change the allowlist"
- Files in the repo have the wrong owner: on Podman start through `./sbxctr.sh pm`, which adds `cfg-01-compose-podman.yaml`; on Docker rebuild with `AGENT_UID` and `AGENT_GID` set
- `do not source it`: run `sbxctr.sh` as a command; load completion with `eval "$(sbxctr.sh completion bash)"`
- A push fails when it changes `.github/workflows/`: the app lacks the Workflows permission; see [Workflows permission](docs/github-app-setup.md#workflows-permission), and add it only for a project that needs it
- `key load failed; the agent was not started`: the host `age` or the broker failed; check the passphrase or the YubiKey (PIN, touch, plugin on `PATH`), `gh_apps_key_file`, and `./sbxctr.sh pm ps`; the broker is stopped, so repeat the command that failed (`pm up`, `pm start`, or `pm broker-restart`)
- `key load failed; the broker was stopped`: the same causes, from `pm broker-restart`; the agent keeps running without a token until you repeat `pm broker-restart`
- `broker-load-key: broker is not waiting for a key`: the broker did not create its key pipe within 30 s, or it already read a key or timed out (`broker_key_timeout`); run `pm broker-restart` and enter the key without delay
- The broker exits right after the start with a key error (exit code 3): the key was missing, empty, invalid, or late; check the encrypted file with `age -d <file> | openssl pkey -noout`
- `local/squid.conf` has no `http_port 127.0.0.1:3129 name=broker` line (the broker is on): the local file predates template version 3; follow "Update the proxy file once" in section 12
- `invalid repo list` or an invalid permission in `gh_apps_token_perms`: repos are comma-separated names without owner or spaces; permissions are `name:level` with `read`, `write`, or `admin`
- `401` from `installations` or in the broker log: wrong client ID or key, or a clock more than 60 s off; sync the clock
- `404` when minting: wrong installation ID
- `422` or `403` when minting: a repo outside the installation's selection, or a permission the app lacks (see [`docs/github-app-setup.md`](docs/github-app-setup.md))
- A `gh` command in the agent uses personal credentials: a mount of `.config/gh` (or `.config`) brings your own `gh` login into the agent, which bypasses the broker; remove that mount (`config validate` warns)
- The agent does not start after `pm up`: it waits for a healthy broker; read the broker log with `podman logs <name>.token-broker` (see `docs/dev-faq.md`)
- `./sbxctr.sh doctor` shows `failed`: install the named tool; on macOS, also start the Podman machine
