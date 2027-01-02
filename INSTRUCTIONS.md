# Run the agent sandbox: step by step

Run all commands as your normal user, never with `sudo`.
`sbxctr` is one static binary; it runs Podman 6.2 or newer and Git, and `age` when the proxy gets credentials (section 8).

**This branch is on the way to version 11.0.0:** the token broker, the base files in `sbx-base/`, and the builds of images are gone. The proxy adds your credentials for Claude and GitHub (section 8), and no host is open by default.

Install the command `sbxctr` once from the latest release (details and the assets of other platforms in section 7, "Install a copy and run it from any folder"):

```bash
curl -fsSL -o sbxctr https://github.com/bugrasan/sandbox-container/releases/latest/download/sbxctr-x86_64-unknown-linux-musl
chmod +x sbxctr
./sbxctr install
```

Run `sbxctr help` for all commands, and `sbxctr help <group>` or `sbxctr <group> -h` for one group.
Examples use `sbxctr`, the link that `install` makes; it runs from any folder inside the project.
Every command that needs a project finds it from the current folder: the first folder at or above it that holds a file `sbxctr.toml` (section 7).

## Open the first hosts

**By default the agent reaches no host at all.** Two things open one:
- an enabled credential file, such as `claude`, `github-git`, or `npm-no-cred`: `sbxctr cred install <name>` (section 8)
- the list `allowed_hosts` in `[proxy]` of the user file; for one project, use `sbxctr.toml` with `mode = "dedicated"` (section 9)

Then run `sbxctr up`.

All public hosts at once, for now or for good: section 9, "Open all hosts".
With an open proxy the agent can send data to any public host, so a prompt injection can leak code and secrets.

## 1. Set defaults (optional)

Two TOML files hold settings:
- User file: `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`; an empty `XDG_CONFIG_HOME` counts as unset
- Project file: `<project root>/sbxctr.toml`; it is also the project root marker (sections 2 and 7)

Every command that needs a setting reads the files that may hold it (see "Keys"): `init`, `pm`, `config`, `install`, the top-level commands, and the completion commands.
`config gen --user` writes the user file, and `config keys` lists the keys.
Without a file, every key has its default.
A leftover `.sbxctr` or `sbxctr.conf` is ignored; nothing reads, warns about, or converts it.

### Sections

The section of a key says its scope (`docs/spec-toml-config.md`, S13):

| Section | Files | Holds |
|---|---|---|
| `[user]` | user only | Personal settings of the tool |
| `[project]` | both | Settings of a project; the user file holds defaults, and the project file overrides them |
| `[agent]` | both, as `[project]` | The `agent` service |
| `[proxy]` | both, as `[project]`; for the shared proxy only the user file (section 7, "One proxy for all projects") | The `proxy` service |

- Every key belongs to exactly one section; a key in another section prints `<file>:<n>: '<key>' is not a key of [<this section>]`, with the right section in the hint, and is skipped
- `[user]` in the project file prints `<file>:<n>: [user] is allowed in the user file only` once, and its keys are skipped
- An unknown section prints a warning and skips every key until the next valid header; several in one file share one warning, and so do unknown keys; the sections of version 6 are unknown, and `CHANGELOG.md` lists where their keys moved
- A key before the first section header prints a warning and is skipped
- A section or key that appears twice in one file is a syntax error

### Keys

Keys are lowercase, separated by `_`, and have no `SBXCTR_` prefix.
An unknown key prints a warning and is skipped; keys removed in version 7 count as unknown.

| Key | Section | Files | Default | Use |
|---|---|---|---|---|
| `code_dir` | `user` | user | `~/code` | Folder that holds the project folders |
| `install_dir` | `user` | user | `~/.local/bin` | Folder that `install` copies `sbxctr` to |
| `aliases` | `user` | user | empty | Extra command names for `install` and `completion`, comma-separated |
| `hints` | `user` | user | `on` | Print a `hint:` line after each error and warning: `on` or `off` (see "Hints") |
| `hint_alias` | `user` | user | `on` | Hints and help name an alias that `sbxctr` was called with: `on` or `off` (see "Hints") |
| `name` | `project` | project | none, required | Project name, used for the containers (section 2, "Project name") |
| `runtime` | `project` | user, project | `podman` | Runtime of the top-level commands `up`, `ps`, `stop`, `start`, `down`, and `proxy-restart`: `podman` or `docker` |
| `relative_worktrees` | `project` | user, project | `on` | `up` sets `worktree.useRelativePaths` in the repos of `mnt-workspaces/`: `on` or `off` (section 2, "Relative worktrees") |
| `down_now_timeout` | `project` | user, project | `3` | Seconds per container for `stop --now` and `down --now`, 1 to 3600 (section 7) |
| `working_dir` | `agent` | project | empty | The agent's working directory, inside `/workspaces`; empty means the image default (section 2, "Working directory") |
| `mounts` | `agent` | project | empty | List of the entries of `mnt-home/` that the agent gets (section 5) |
| `git_author` | `agent` | user, project | `none` | Git identity in the agent: `none`, `host`, or `app` (section 2, "Git identity of the agent") |
| `git_app_name`, `git_app_email` | `agent` | user, project | empty | Name and email for `git_author = "app"` |
| `image`, `pull_policy` | `agent`, `proxy` | user, project | see section 7 | Image name and pull policy of the service (section 7, "Images") |
| `isolation` | `agent`, `proxy` | user, project | `container` | What separates the service from the host: `container`, `gvisor`, or `microvm` (section 7, "Isolation") |
| `vm_memory` | `agent`, `proxy` | user, project | agent `4096`, proxy `512` | Memory of a microVM in MiB, 256 to 1048576 |
| `vm_cpus` | `agent`, `proxy` | user, project | agent `2`, proxy `1` | CPUs of a microVM, 1 to 64 |
| `mode` | `proxy` | user, project | `shared` | `shared`: one proxy for all projects; `dedicated`: one for this project (section 7, "One proxy for all projects") |
| `proxy_timeout` | `proxy` | user, project | `60` | Seconds `up` and `start` wait for a healthy proxy, 10 to 600 |
| `allowed_hosts` | `proxy` | user, project | empty | List of the hosts that the agent may reach, besides those of the enabled credential files (section 9) |
| `allowed_hosts_file` | `proxy` | user, project | empty | File with the allowed hosts, instead of `allowed_hosts` (section 9) |
| `allow_all_hosts` | `proxy` | user, project | `false` | `true` opens all public hosts on all ports, HTTPS only (section 9, "Open all hosts") |
| `squid_file` | `proxy` | user, project | empty | Own `squid.conf` instead of the one of the proxy image (section 9) |
| `folder` | `proxy.credentials` | user, project | `~/.config/sbxctr/credentials.enabled` | Folder with the enabled credential files; `sbx-local/credentials/` for a project with its own proxy (section 8) |
| `age_file` | `proxy.credentials` | user, project | `~/.config/sbxctr/credentials.age` | `age` file with the credentials; `sbx-local/credentials.age` for a project with its own proxy (section 8) |
| `age_identity` | `proxy.credentials` | user, project | empty | File with your `age` key; empty means a passphrase (section 8) |
| `repo` | `proxy.credentials` | user | `bugrasan/sandbox-container` | Git repository of `cred install`: `<owner>/<name>` on GitHub, an `https://` or `ssh://` URL, `git@<host>:<path>`, or a local absolute or `~/` path (section 8) |
| `branch` | `proxy.credentials` | user | `main` | Branch, tag, or full commit hash of `repo` |

File scope:
- A `[user]` key reads from the user file only
- `[project] name`, `[agent] working_dir`, and `[agent] mounts` read only from `sbxctr.toml`
- Every other key reads from both files
- A project-only key in the user file prints `<file>:<n>: '<key>' is a project setting; put it in the sbxctr.toml of the project` and is skipped
- An environment variable overrides a key in both files; `name`, `mounts`, `allowed_hosts`, and `allow_all_hosts` have none
- `aliases` replaces `complete_names`: `complete_names` is an unknown key, and `SBXCTR_COMPLETE_NAMES` is no longer read
- `aliases` is one string with comma-separated items: `aliases = "sc,sbx"`; `mounts` and `allowed_hosts` are TOML lists

Example user file:

```toml
[user]
code_dir = "~/code"
aliases = "sc,sbx"
install_dir = "~/.local/bin"

[project]
runtime = "podman"
```

Example project file:

```toml
[project]
name = "demo"
runtime = "docker"

[agent]
working_dir = "/workspaces/api"
mounts = [
  ".claude:/home/vscode/.claude",
]
```

### TOML syntax

- The files are [TOML](https://toml.io); everything that TOML allows is accepted, for example `agent.image = "..."` instead of a line below `[agent]`
- A file that is not valid TOML stops every command that reads it, also `down`: `<file>:<n>: invalid TOML: <reason>`. The most common cause is text without quotes, such as `runtime = podman`
- Only `mounts` and `allowed_hosts` take a list of strings; any other key with a list gives the warning `value must not be a list`
- Whole numbers and the booleans `true` and `false` are stored as their text; a value of another type gives a warning, and the key is skipped
- A value of `code_dir` or `install_dir` that starts with `~/` (or is exactly `~`) starts at your home folder, in a config file and in the environment
- `sbxctr` parses the files and never sources them; `$`, backticks, and other shell syntax stay literal
- A missing file is fine

### Show, write, and check the files (`config`)

`config` (alias `cf`) manages both files.
Read commands default to both scopes; `gen` needs `--user` or `--project`.
Flags come after the command.

| Command | Effect |
|---|---|
| `sbxctr config show [--user\|--project]` | Print the effective values with their origin (`env`, `project`, `user`, or `default`); each key reads `<section>.<key>`, for example `project.runtime`; the header lists the file paths (section 6) |
| `sbxctr config keys` | Print every key once per section with its env name, files, section, default, and explanation |
| `sbxctr config gen --user` | Write the user file with every section and every key commented out, its default, and a one-line explanation; a key line starts with `#` without a blank (`#hints = "on"`), an explanation with `# `; fails if the file exists |
| `sbxctr config gen --project` | Same for the project file, with only the keys that the project file may hold; needs a project, which always has one, so add `--dry-run`, `--diff`, or `--force` |
| `sbxctr config gen --user --dry-run` | Print the template to stdout; write nothing |
| `sbxctr config gen --user --diff` | Show the file against the template as a diff (file to template); write nothing |
| `sbxctr config gen --user --force` | Replace an existing file; keep the old one as `<file>.bak-<UTC time>` |
| `sbxctr config ca` | Make the CA of the proxy if it is missing, and show its file and the days left; `--replace` makes a new one and restarts the running proxies; programs that already run in an agent, such as `claude`, must start again. `up` makes a missing CA; with 30 days or less left, `up` and `start` ask for a new one. Never add this CA to the trust store of the host or of a browser: whoever has its key could read that traffic |
| `sbxctr config validate [--user\|--project]` | Check the TOML files of the scope; with the project scope also the settings and the mounts (section 6) |

`config gen` creates the folder `${XDG_CONFIG_HOME:-~/.config}/sbxctr/` if it is missing.
It prints the status line `<file>  Written`; with `--force`, the line `<file>.bak-<UTC time>  Saved  backup of <file>` comes first.
`init` writes the project file with the same content as `config gen --project`.
The two bodies differ: the user body holds `[user]` and the other three sections, without the three keys that only the project file may hold.
The project body has no `[user]` section, and its line `name = "<name>"` is active.
`config gen --project` keeps the current valid name there, also with `--force`; without one, it suggests a name from the folder name.
`--dry-run`, `--diff`, and `--force` exclude each other.

### Environment variables

- The env name of a key is `SBXCTR_` plus the key in uppercase, for example `code_dir` is `SBXCTR_CODE_DIR` and `down_now_timeout` is `SBXCTR_DOWN_NOW_TIMEOUT`
- A key that exists in more than one section, and the key `working_dir`, add the section: `SBXCTR_AGENT_PULL_POLICY`, `SBXCTR_PROXY_PULL_POLICY`, and `SBXCTR_AGENT_WORKING_DIR`; the keys of `[proxy.credentials]` have `SBXCTR_CREDENTIALS_FOLDER`, `SBXCTR_CREDENTIALS_AGE_FILE`, and `SBXCTR_CREDENTIALS_AGE_IDENTITY`
- `image` has no `SBXCTR_` name; its variable is `SBX_AGENT_IMAGE` or `SBX_PROXY_IMAGE` (section 7, "Images")
- `[project] name` and `[agent] mounts` have no env name, because an exported variable would apply to every project
- `config keys` prints the env name of each key, or `none`

### Precedence

For a key, the first value that is set wins:
1. Command-line option, where one exists (`--code-dir`, `--install-dir`, `--aliases`)
2. Environment variable (see above)
3. Project file, in the section of the key; only for keys whose file scope includes the project file
4. User file, in the section of the key
5. Default

- There is no section fallback: each file is read in the one section of the key
- An empty value counts as unset at every level

### Output

Commands that change or check files print one status line per object on stdout, when its step ends, in the form of Docker Compose.
These commands are `init`, `update`, `keep`, `config mounts`, `config gen`, `config validate`, `install`, `completion --write`, and `doctor`; `up` prints a status line for relative worktrees and for the Git identity.
On a terminal, a status line holds a glyph, the object, a status word, and optional details:

```text
 ✔ /home/u/code/demo/sbxctr.toml  OK
 ! mnt-workspaces/demo/           Missing  worktree.useRelativePaths is not true
                                           hint: run 'sbxctr up', which sets it
```

| Glyph | Meaning | Color |
|---|---|---|
| `✔` | Done | Green |
| `-` | Skipped | None |
| `!` | Warning | Yellow |
| `✘` | Error | Red |

- The status word is a capitalized past tense or state, for example `Created`, `Exists`, `Skipped`, `Cloned`, `Up to date`, `Written`, `OK`, `Missing`, or `Error`
- The objects and the status words of one command line up in columns
- A slow step (a clone, a look at the registry, an image pull) first shows a working line such as ` … mnt-workspaces/demo/  Cloning  <repo>`; the status line replaces it
- Colors follow the rule of diffs: only in the terminal form, on a terminal, and with `NO_COLOR` unset
- Lines are only appended; the terminal form rewrites only the working line of the current step

In a pipe or a file, the plain form prints the same lines with single spaces, no glyph, no color, and the working line as a line of its own:

```text
/home/u/code/demo/sbxctr.toml OK
mnt-workspaces/demo/ Missing worktree.useRelativePaths is not true
hint: run 'sbxctr up', which sets it
```

`--console <form>` or `SBXCTR_CONSOLE` picks the form of all output, also of errors, warnings, and hints:
- `tty`: the terminal form, also in a pipe
- `plain`: the plain form, also on a terminal
- `auto` (default) picks one of the two: the terminal form when the stream is a terminal and `TERM` is not `dumb`, else the plain form; stdout and stderr pick for themselves
- Every command takes the option, except `help`, `dk`, and `exec`; `completion` takes it only with `--write`; the environment variable works for all commands
- The option beats the environment variable; an invalid option value is a usage error (exit code 2), and an invalid `SBXCTR_CONSOLE` warns `SBXCTR_CONSOLE is '<v>'; using auto`
- Output of other tools, such as `podman` and `git diff`, passes through unchanged

The terminal form is as wide as the terminal, at least 80 and at most 120 columns; the plain form has no limit:
- A cell of the status lines, `config show`, or `config keys` that does not fit is cut and marked with `...`; a path is cut at its start, as in `.../completions/sbxctr`, other text at its end
- After a table with a cut cell, one line `hint: use '--console plain' to see the full content` follows
- The details of `!` and `✘` lines, errors, warnings, and hints wrap at blanks instead; in hints and on stderr, text in single quotes, such as a command, stays in one line
- Label lines, command blocks, diffs, generated files, and help are never cut or wrapped

Label lines such as `Project folder:` and `Project name:` align their values after the colon, as `git log` does.
Errors, warnings, and their hints stay on stderr with the prefix `sbxctr: error:`, `sbxctr: warning:`, or `hint:`; status lines never carry the `sbxctr:` prefix.
Scripts that parse the output should use `--console plain`.

### Hints

Every error and every warning prints a second line `hint: <next step>` on stderr.
The first line says what is wrong, and the hint says what to do next.
The hint of a `!` or `✘` status line, such as those of `config validate` and `doctor`, follows it on stdout: on a terminal below its details, in the plain form as a line `hint: <next step>`.
Messages in a row with the same hint share one hint line, below the last of them.
A hint with more than one step continues on lines indented by two spaces: commands as they are, text as `# ` comments, so you can paste the block into a shell.
An error without a specific next step gets the hint `run 'sbxctr config validate' to check the project, or 'sbxctr help <command>' for the command`.
The hint of most usage errors (exit code 2) is `see 'sbxctr help ...'`.
`hints = "off"` in `[user]` of the user file, or `SBXCTR_HINTS=off`, drops every hint line on stdout and stderr; the other lines and the exit code stay.
When you call `sbxctr` through an alias or a link, hints, next steps, and help name it, so you can paste their commands; `hint_alias = "off"` in `[user]`, or `SBXCTR_HINT_ALIAS=off`, makes them say `sbxctr`.
Error lines are red, warnings are orange, and hints are cyan when their stream is a terminal and `NO_COLOR` is unset.

## 2. Create a project folder (`init`)

Run `sbxctr init` from any folder; it does not need a project folder.
Version 7 has no migration: a project folder of version 6 or older is created again with `init`.

```bash
sbxctr init --repo <git URL or path>
sbxctr init --here [--name <name>] [--repo <git URL or path>]
sbxctr init --name <name> --repo <git URL or path>
sbxctr init --dir ~/work/<folder> [--name <name>] --repo <git URL or path>
sbxctr init --code-dir ~/work --repo <git URL or path>
sbxctr init --interactive
```

| Option | Effect |
|---|---|
| `--here` | Use the current folder as the project folder; the name is `--name`, else the folder name; see "Use the current folder" |
| `--dir <path>` | New project folder at `<path>`; its parent folder must exist; the name is `--name`, else the folder name; ignores `code_dir` |
| `--name <name>` | Project name; optional, see "Derived name"; without `--here` and `--dir`, the project folder is `<code dir>/<name>` |
| `--code-dir <path>` | `<code dir>` for this run, created if missing; beats `SBXCTR_CODE_DIR` and `code_dir` in the user file |
| `--repo <url>` | Git URL or path of a repo; `init` clones it into `mnt-workspaces/<repo>/`; required without `--here` and without `--interactive` |
| `--no-relative-worktrees` | Write `relative_worktrees = "off"` into `[project]` of `sbxctr.toml`, so `up` does not set `worktree.useRelativePaths` (see "Relative worktrees") |
| `--interactive` | Ask for a missing repo and name, show the inputs, and continue only on `y` or `yes` |

- Pass each option at most once, in any order
- `--here`, `--dir`, and `--code-dir` exclude each other; `--name` goes with each of them
- Without `--interactive`, `init` asks nothing; a missing or empty repo is a usage error (exit code 2)
- With `--interactive`, `init` asks for the repo first, then offers the derived name as an editable default
  - it does not ask for a name with `--name`, `--dir`, or `--here`
  - then it prints the inputs as label lines and asks `Proceed? [y/N]`; nothing changes before the answer, and any answer other than `y` or `yes` stops `init` with `aborted` (exit code 1)
  - `Clone:` names the repo and its folder, or reads `none (no --repo)` with `--here` and no repo

```text
Project folder: /home/u/code/demo
Project name:   demo
Clone:          https://github.com/acme/demo.git into mnt-workspaces/demo/
Proceed? [y/N]
```

### Derived name

Without `--name`, `init` derives the name from the folder name with `--here` or `--dir`, and from the repo URL otherwise.
With `--here` and `--dir`, the folder name must be a valid project name as it is (see "Project name").
An invalid one, such as `_foo`, stops `init` before any change, and the hint suggests a valid name for `--name`.

From a repo URL or path, `init` derives two names:
- `<repo>`, the folder in `mnt-workspaces/`: the last part after `/` or `:`, without a trailing `/` and `.git`, in its original case
- `<name>`, the project name: `<repo>` in lowercase, with other characters than letters, digits, `-`, and `_` replaced by `-`, at most 31 characters

| Repo | `<repo>` | `<name>` |
|---|---|---|
| `https://github.com/Foo/My_Repo.git` | `My_Repo` | `my_repo` |
| `git@github.com:acme/My.App.git` | `My.App` | `my-app` |
| `/tmp/some/9lives/` | `9lives` | `9lives` |

- Repeated `-`, leading characters that are no letter or digit, and a trailing `-` are dropped
- If nothing remains, `init` stops with `no name can be derived from '<url>'` (exit code 2); pass `--name`
- The repo folder cannot be `worktrees`, because `mnt-workspaces/worktrees/` holds the Git worktrees
- The project name and `<repo>` are independent, so `--name` changes only the project name

### What `init` creates

Without `--here`, `init` stops when the project folder exists: `<dir> exists`.
Otherwise it works in this order:
1. `mnt-home/` for the home mount sources (section 5), `mnt-workspaces/worktrees/` for Git worktrees, and `sbx-local/` for the files of `sbxctr`, such as `IMAGES.lock` (section 7)
2. `.hidden` with the lines `mnt-home`, `sbx-keep`, and `sbx-local`
3. `mnt-workspaces/<repo>/`: the clone of `--repo`
4. `sbxctr.toml`, the project root marker and project config, with `[project] name`.
   After a successful clone, or when the repo folder exists already, it also sets `[agent] working_dir` to `/workspaces/<repo>`.
5. `sbx-local/IMAGES.lock`: the digests of the published images (section 7, "Images"); `init` downloads no image

An interrupted clone leaves no `sbxctr.toml`, so you can continue with `sbxctr init --here --repo <url>` in the project folder.

`init` prints the project folder and name first, then one status line per step when the step ends (section 1, "Output").
An item that exists already gets `Exists`; without `--repo`, `mnt-workspaces/` gets `Skipped`.
The clone and the look at the registry show a working line first (`Cloning`, `Checking`):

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

When the lookup of the digests fails, the line of `IMAGES.lock` reads `Error`, `init` ends with exit code 1, and the hint names `sbxctr update`, which repeats this step.

The `cd` line appears only when the current folder is not the project folder, so never with `--here`.

With a host Git older than 2.48, a warning line follows the label lines:

```text
 ! git                        Outdated  2.43.0 is older than 2.48; 'up' cannot set worktree.useRelativePaths
                                        hint: install Git 2.48 or later on the host
```

The project folder looks like this (the full tree is in `README.md`):

```text
<project folder>/
├── sbxctr.toml      # project root marker and project config
├── mnt-home/        # home mount sources
├── mnt-workspaces/  # mounted at /workspaces
│   ├── <repo>/      # your repo
│   └── worktrees/
└── sbx-local/       # IMAGES.lock, and the credentials of an own proxy
```

A failed step that creates a folder, `.hidden`, or `sbxctr.toml` prints an `Error` line and stops `init` with exit code 1, because the later steps need its result.
A failed clone prints an `Error` line, then the last 5 lines of Git's output and a hint on stderr.
`init` continues and exits with code 1.
Git's own output stays hidden while the step works.

`Next steps:` is the only command block of `init`, and it names every step that is left.
You can paste it into a shell: commands are as they are, and text lines are `# ` comments.
Replace placeholders such as `<repo-url>` first.
For example, `sbxctr init --here` without `--repo`:

```text
Project folder: /home/u/code/demo
Project name:   demo
 ✔ mnt-home/                  Created
 ✔ mnt-workspaces/worktrees/  Created
 ✔ sbx-local/                 Created
 ✔ .hidden                    Created
 - mnt-workspaces/            Skipped   no --repo
 ✔ sbxctr.toml                Created
 ✔ sbx-local/IMAGES.lock      Created

Next steps:
  # clone your repos into mnt-workspaces/, for example:
  git clone -- <repo-url> mnt-workspaces/<repo>
  # optional: set the working directory of the agent container in sbxctr.toml:
  #   [agent]
  #   working_dir = "/workspaces/<repo>"
  # put home mount sources in mnt-home/, then:
  sbxctr config mounts
  sbxctr up
```

- The clone and `working_dir` lines appear only without `--repo` or after a failed clone; after a failed clone they hold the real URL and folder

### Project name

`[project] name` in `sbxctr.toml` is the project name.
It names the containers, for example `<name>.agent`, and the networks.

- It has at most 31 characters: lowercase letters, digits, `-`, and `_`; the first one is a letter or a digit
- `init` always writes it; a missing or invalid name is an error
- It does not depend on the folder name, so a moved, renamed, or published project keeps its name
- It has no environment variable. A variable left over in a shell would point `up` or `down` in every project at the containers of one.
- Run `sbxctr down` before you change the name; otherwise the old containers keep running under the old name

### Project names must be unique on a machine

The containers of a project are found by its name.
If two folders used the same name, `up` in one would replace the containers of the other.
Before `sbxctr` acts on containers, it checks the folder they were started from, which is a label on each container.

- Same folder: `sbxctr` continues
- Another folder that still exists: `sbxctr` stops, and you choose another `[project] name`
- A folder that no longer exists, because you moved or renamed the project: `sbxctr` continues

A copied project folder keeps the name of the original, so give the copy its own `[project] name`.
TD-22 in `docs/tech-debt.md` lists rare cases that the check does not cover.

### Use the current folder (`init --here`)

`init --here` turns the current folder into a project folder:

```bash
cd <project folder>
sbxctr init --here [--name <name>] [--repo <git URL or path>]
```

- The name is `--name`, else the folder name (see "Derived name")
- `init --here` refuses when `sbxctr.toml` exists, and changes nothing; a leftover `.sbxctr` or `sbxctr.conf` does not count
- It creates only what is missing and keeps the rest: `mnt-home/`, `mnt-workspaces/worktrees/`, `sbx-local/`, `.hidden`, the clone `mnt-workspaces/<repo>/` (only with `--repo`), `sbxctr.toml`, and `sbx-local/IMAGES.lock`
- It stops before any change when `mnt-home`, `mnt-workspaces`, `mnt-workspaces/worktrees`, or `sbx-local` exists but is not a folder: `<dir>/<item> exists and is not a folder`
- It prints a status line per item: `Created` for a new item, `Exists` for a kept one, and `mnt-workspaces/  Skipped  no --repo` without `--repo`
- Without `--repo`, its next steps show how to clone a repo and set `[agent] working_dir`
- `--no-relative-worktrees` and `--interactive` work as for a new folder; `--interactive` shows `Clone:` with `none (no --repo)` without `--repo` and asks `Proceed? [y/N]` before any change
- Its next steps have no `cd` line, since you are in the project folder already

### Relative worktrees

With `worktree.useRelativePaths` set to `true`, Git links worktrees with relative paths ([git-worktree](https://git-scm.com/docs/git-worktree)).
Relative links resolve on the host and in the container, because `mnt-workspaces/` is mounted as a whole at `/workspaces`: the repos and `worktrees/` keep their places on both sides.
With absolute links, the host paths do not exist in the container:
- Git fails inside a worktree in the container
- Git in the container sees the host worktrees as deleted, so `git worktree prune` or automatic cleanup there removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))

`up` sets the value for you, inside the agent, after the agent has started.
It does so for each folder `mnt-workspaces/<repo>/` (except `worktrees`) that holds `.git` and lacks the setting, and prints the status line `✔ mnt-workspaces/<repo>/  Set  worktree.useRelativePaths`.
So a repo that you clone into `mnt-workspaces/` later gets it at the next `up`; it appears at `/workspaces/<repo>` without any change.
`init` never sets the value itself.

Relative links need Git 2.48 or later on the host and in the agent image, because older Git refuses a repo with the setting.
`init` checks the Git version of the machine it runs on and prints the warning line `! git  Outdated  <version> is older than 2.48; ...` below 2.48.
With a host Git older than 2.48, `up` sets nothing and warns once: `warning: host git <v> is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container`.
`pm up` also checks the Git version in the agent image.
A `git config` in the agent that fails, or that takes more than 60 seconds, is a warning; no warning changes the exit code.

`relative_worktrees = "off"` in `[project]` turns this off; `init --no-relative-worktrees` writes that line.
Set the value by hand then:

```bash
git -C <project folder>/mnt-workspaces/<repo> config worktree.useRelativePaths true
```

`config validate` warns for each repo without the setting, unless `relative_worktrees` is `off`:

```text
 ! mnt-workspaces/<repo>/  Missing  worktree.useRelativePaths is not true
                                    hint: run 'sbxctr up', which sets it
```

Put worktrees in `mnt-workspaces/worktrees/<repo>/<branch>/`; `sbxctr` does not create them.
For example, from the project folder:

```bash
git -C mnt-workspaces/<repo> worktree add ../worktrees/<repo>/<branch> <branch>
```

### Working directory

The agent starts in `[agent] working_dir`, a path inside the container.
The key is optional: without it, the container keeps the working directory of its image, `/home/vscode` for the published agent image.
`init --repo` sets it to `/workspaces/<repo>` after a successful clone.
The value matches `/workspaces/<repo>[/<path>]` with no `.` or `..` component; a worktree such as `/workspaces/worktrees/demo/feat` works too.
`sbxctr` maps it to the host folder `mnt-workspaces/<path after /workspaces/>`.
When the key is set, `up`, `start`, and `config validate` need that folder; without it they report `mnt-workspaces/<path> missing` and the fix `clone the repo there, or set [agent] working_dir in sbxctr.toml`.
The key belongs to `sbxctr.toml` only; in the user file it warns and is skipped.

```toml
[agent]
working_dir = "/workspaces/api"
```

### Git identity of the agent

`[agent] git_author` says which `user.name` and `user.email` the agent uses for commits:

- `host` or `app`: `up` runs `git config --global` in the agent. `host` takes the values of your global Git config on the host, and `app` takes `git_app_name` and `git_app_email`.
- You mount your own Git config: `sbxctr` leaves it alone and prints `Skipped`, because that file is then the place for your identity
- `none` (default): `sbxctr` does not touch the agent's Git config. Switching to `none` takes effect after `down` and `up`.

An identity in a repo's own `.git/config` wins over the one that `up` sets.
A missing value is a warning, and `up` goes on without it.
With `none`, the agent cannot commit until a repo or a mounted Git config has an identity.

```toml
[agent]
git_author = "host"
```

### Later commands

Run all later commands from any folder inside the project (section 7); the project folder is a good start:

```bash
cd <project folder>
```

`sbxctr` reads the name from `sbxctr.toml` and derives all paths from the project folder; there is no `.env` file.

## 3. Podman: one-time setup (rootless)

1. Install Podman 6.2 or later.
   Many distributions ship an older Podman (Ubuntu 26.04 has 5.7.0); Homebrew has a newer one.
   `sbxctr doctor` checks the version.
   `init` and `update` start Podman's API socket (`systemctl --user start podman.socket`) to look up image digests; nothing else needs it.

Host setup notes:
- Debian's `podman` package only recommends `uidmap`, so `apt-get install --no-install-recommends podman` skips it and rootless Podman fails with `newuidmap: executable file not found`; install `uidmap` as well
- Without a user D-Bus session, `podman build` fails at the first `RUN` with `sd-bus call: Interactive authentication required`. To fix it, install `dbus-user-session`, run `systemctl --user enable --now dbus.socket`, and set `DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/<uid>/bus`.

## 4. Diffs and backups

`config gen --diff` and `config mounts --diff` print a unified diff: `-` lines come from your current file and `+` lines from the new result.
A missing file compares as empty, so the whole result shows as `+` lines.
`sbxctr` colors diff lines only when its output is a terminal and `NO_COLOR` is unset; a pipe, a file, or an empty `NO_COLOR=` gives plain `diff -u` output.
A backup that `--force` writes is named `<file>.bak-<UTC time>`, for example `sbxctr.toml.bak-20260101T120000Z`; a second backup in the same second gets `-1`, and no backup is overwritten.

## 5. Home mounts

Files and folders in `<project folder>/mnt-home/` survive new containers, for example agent sessions and caches.
Other files in `~/` of the container survive `stop` and `start`, but not `down`; `keep` saves a copy of them (see "Keep files of a container").
`mnt-home/` starts empty; create or copy each entry you need, for example `mnt-home/.claude/` and `mnt-home/.claude.json`.
Only the entries of the list `[agent] mounts` in `sbxctr.toml` are mounted.

```toml
[agent]
mounts = [
  ".claude:/home/vscode/.claude",
  ".cache/uv:/home/vscode/.cache/uv",
  ".config/gh:/home/vscode/.config/gh:ro",
]
```

An entry is `<source>:<target>` with an optional `:<mode>`:
- The source is a path in `mnt-home/`, the target a path below `/home/vscode/`; the two can differ
- The mode is `ro`, `rw`, `z`, or `Z`, comma-separated, for example `ro,z`
- A deeper entry mounts only part of a folder: `.cache/uv` mounts `~/.cache/uv`, and the rest of `~/.cache` stays in the container
- The source must exist, and it and the folders above it in `mnt-home/` must not be symlinks
- Sources and targets must not contain `.` or `..` components or `\`, repeat, or nest in each other
- `~/` itself is never a mount
- A wrong entry is an error in `up` and `config validate`; no container changes then

Write the list by hand, or let `config mounts` do it.
Its candidates are the top-level entries of `mnt-home/`, files and folders, dotfiles included.
It skips symlinks and names with `:`, `\`, or a control character, with a warning.

| Command | Effect |
|---|---|
| `sbxctr config mounts` | Same as `--update` |
| `sbxctr config mounts --update` | Add new candidates (`<source>  Added`), remove entries whose source is gone (`<source>  Removed`), and keep everything else in the file, also comments |
| `sbxctr config mounts --force` | Make the list new from all candidates; save the old file as `sbxctr.toml.bak-<UTC time>` |
| `sbxctr config mounts --diff` | Show the change as a diff; write nothing; combine with `--force` or `--update` |

- Of `.config` and `.cache`, it adds only `.config/gh` and `.cache/uv` when they exist, because the whole folder would hide files of the image
- A candidate that equals, contains, or lies inside the source of an entry is not added: with `.cache/uv` in the list, `.cache` is not
- Last, it prints `sbxctr.toml  Written  <n> mounts`
- `sbxctr up` applies the new list; it makes the agent container new

Warnings:
- Mounting `.local` or `.config` hides the files of the image in that folder, for example herdr and `hc` in `~/.local/bin` and `~/.config/herdr/config.toml` (see `.devcontainer/base/devcontainer.json` in `bugrasan/devcontainer-base-ai`); mount a deeper path instead
- Entries may hold credentials or tokens; protecting them is your responsibility. For Claude, use `sbxctr cred` (section 8) and put no `.claude/.credentials.json` here: the agent could read it

### Keep files of a container (`keep`)

Files that no mount covers are lost with `down`, and with an `up` that makes the container new.
`keep` copies such files and folders to a new folder in `sbx-keep/` of the project, under their path in the container:

```bash
sbxctr keep ~/.copilot .config/foo       # the agent's /home/vscode/.copilot and /home/vscode/.config/foo
sbxctr keep /opt/tool                    # an absolute path in the agent
sbxctr keep --service proxy /tmp/log     # a file of the proxy
```

The copy of the first path is `sbx-keep/agent.<yyyymmdd-hhmmss>/home/vscode/.copilot`; all paths of one run share the folder.

- `~/<p>` and `<p>` mean `/home/vscode/<p>` in the agent, never a file on the host or in the current folder; `proxy` takes only absolute paths
- `--service` works as in `exec` (section 8)
- `--force` is needed for `~`, `.config`, `.local`, `.local/bin`, and `.cache`, because they also hold files of the image; better name a deeper path
- A path that is mounted, lies in a mount, or contains one is refused, also with `--force`: the files of a mounted host folder are on the host already
- A symlink that you name is copied as the content of its target; symlinks inside a folder stay symlinks
- When one copy fails, the command keeps none of them
- It never stops, starts, or changes a container, `mnt-home/`, or `sbxctr.toml`, and it needs Podman

For a consistent copy, stop the containers first; `keep` works with a stopped container and only warns about a running one:

```bash
sbxctr stop
sbxctr keep ~/.copilot
sbxctr start
```

Do not stop the containers for a file in `/tmp` of `proxy`: stopping deletes it.
An agent in gVisor must be stopped first (section 7, "Isolation").

To mount a copy, follow the next steps that `keep` prints for paths in the agent's home folder:
1. Copy it from `sbx-keep/` to the same path in `mnt-home/`.
   When something exists there, or a folder above it is a symlink, `keep` prints a comment instead of the `cp` command: move that away first, because `cp` could write through a symlink that the agent planted.
2. For a path with more than one component, such as `.config/foo` or `.local/share/foo`, add the printed line to `mounts` in `[agent]` of `sbxctr.toml` by hand.
   Do this before you run `config mounts`, which would add all of `.local` and hide files of the image, and which adds no line for `.config/foo`.
3. For a top-level entry, such as `.copilot`, run `sbxctr config mounts`.
4. Run `sbxctr up`; it recreates the agent with the new mounts.

Add `:ro` to an entry that the agent must not change.

A copy can hold credentials, for example the login of an agent.
`sbx-keep/` has mode `0700` and is never mounted; `sbxctr` never deletes a copy, so delete the ones you no longer need.

## 6. Check the configuration (`config validate`, `config show`)

`sbxctr config validate` checks, in this order, and prints status lines (section 1, "Output"): one line with `✘` for each error and one with `!` for each warning.
When no error is found, the config files and the local files (settings and mounts) each print one `OK` line:
- the TOML files (`config.toml` and, in a project, `sbxctr.toml`): `<file>  OK`, `<file>  Skipped  not found`, or one `<file>:<line>  Error  <text>` line per problem; several unknown sections or keys are one line `<file>  Error  <text>`
- the key `[project] name`, the image keys, `sbx-local/IMAGES.lock`, `[agent] working_dir` with its host folder in `mnt-workspaces/`, and `git_author`
- a missing name or email for `git_author`, as a warning (`git identity  Warning`), unless you mount your own Git config
- every entry of `[agent] mounts` and the sources in `mnt-home/`, then the relative worktree setting of each repo in `mnt-workspaces/` (`Missing`, a warning)
- then it prints `local files  OK  <n> mounts` when these checks pass
- the key `[proxy] mode`, and that the project does not set a key of the shared proxy
- last, `proxy_timeout`, the allowed hosts and the own Squid file (section 9), and that `mnt-home/` and `mnt-workspaces/` do not lead to the config of the sandbox (section 7, "Walls")
- it exits with code 1 when it printed an `Error` line; warnings never change the exit code
- a hint with the fix follows each `✘` and `!` line (section 1, "Hints")
- `--user` or `--project` limits it to one scope; `--user` needs no project and reads no project files

The subject of an error line names the step: a TOML file, `settings`, or `mounts`.
For example, with no user file and a missing working folder (exit code 1):

```text
 - /home/u/.config/sbxctr/config.toml  Skipped  not found
 ✔ /home/u/code/demo/sbxctr.toml       OK
 ✘ settings                            Error    mnt-workspaces/demo missing
                                                hint: clone the repo there, or set [agent] working_dir in sbxctr.toml
```

`pm up` runs the same checks and starts nothing on errors.

`sbxctr config show` prints the paths of both TOML files.
Then it prints a table of every key as `<section>.<key>`, for example `agent.working_dir`, with its effective value and origin (`env`, `project`, `user`, or `default`).
`--user` or `--project` lists only the keys set in that file.
Without a flag it reads the project file first, then the user file, then the default; with a flag, only that file (then the default).
It writes nothing.

## 7. Run on Podman (`pm`)

| Command | Effect |
|---|---|
| `sbxctr pm up` | Run the `config validate` checks, get the images by their `pull_policy`, start the proxy, wait until it is healthy, start the agent, then set relative worktrees and the Git identity in it and check its Git |
| `sbxctr pm up --allow-proxy-restart` | Make the shared proxy new without the question, although agents of other projects use it; only when that is needed |
| `sbxctr pm up --allow-proxy-pull` | Pull a newer image for the shared proxy without the question, if there is one |
| `sbxctr pm ps` | List the containers; IMAGE shows at most 36 characters, `podman ps -a` shows all |
| `sbxctr pm stop` | Stop the agent, then the proxy, unless other projects use it; keep the containers and the networks |
| `sbxctr pm stop --now` | Like `pm stop`, as fast as `pm down --now` |
| `sbxctr pm start` | Start the stopped containers again; no mount checks |
| `sbxctr pm down` | Stop and remove the containers and their networks; the shared proxy goes with the last project |
| `sbxctr pm down --now` | Like `pm down`, with `down_now_timeout` seconds per container (default 3, not a total limit) instead of the stop times, so a container can be killed before it finishes |
| `sbxctr pm proxy-restart` | Check the Squid files in the proxy image, then make only the proxy new; the shared one for all projects at once |
| `sbxctr pm proxy-restart --allow-all-hosts` | The same, and open all public hosts until the next `proxy-restart` or until the proxy stops (section 9, "Open all hosts") |

- `sbxctr` runs the program `podman` and finds the containers of a project by their label `sbxctr.project`
- `up` keeps a container whose settings and image did not change, also when it is stopped; it makes any other one new, and the files that are only inside it are lost (`keep` copies them out first)
- Every `pm` command needs a valid `[project] name`, and all except `pm ps` stop when another folder uses that name (section 2, "Project names must be unique on a machine")
- `pm up` and `pm start` stop when `[agent] working_dir` is set and its host folder is missing (section 2, "Working directory")
- After the start, `pm up` sets `worktree.useRelativePaths` in the repos of `mnt-workspaces/` (section 2, "Relative worktrees") and the Git identity (section 2, "Git identity of the agent")
- It also runs `git --version` in the agent, and warns below 2.48; the warnings never change its exit code
- `pm start` starts existing containers only; after `pm down`, or after a change of the settings, run `pm up`
- `squid.conf` sets `shutdown_lifetime 15 seconds` (Squid's default is 30), so `pm stop` and `pm down` take about 16 seconds; the proxy gets 45 seconds to stop, longer than that
- `pm up`, `pm start`, `pm stop`, `pm down`, and `pm proxy-restart` take one lock per project; a second one of these commands fails with a message while the first runs
- Commands of different projects that change the shared proxy wait for each other

The first `pm up` pulls the images and can take minutes; see "Troubleshooting".

### One proxy for all projects

All your projects share one proxy, the container `sbxctr.shared.proxy`.
The first `up` starts it, the others only connect to it, and it stops with the last agent; so projects come and go without an effect on each other.

- Its settings are those of `[proxy]` in the user file. A project that sets one of them gets an error, and so does a variable such as `SBX_PROXY_IMAGE`
- Each agent has a network of its own, so the agents do not reach each other
- **All agents that use it reach the same hosts and can use the same credentials** (section 8)
- After a change of its settings or its image, the proxy must be made new. That interrupts the connections of all its agents, for up to 20 seconds; the agents keep running
  - `up` asks first when agents of other projects run. Without a terminal, or with "no", the old proxy stays, and `up` warns
  - `up --allow-proxy-restart` answers the question, for example in a script; `proxy-restart` always makes the proxy new, without a question
  - Until then the old settings apply: a host that you removed from the list is still reachable, and a credential that you enabled does not work yet

A project with its own hosts, credentials, Squid file, or proxy image needs its own proxy, `<name>.proxy`:

```toml
[proxy]
mode = "dedicated"
allowed_hosts = ["github.com"]
```

In the user file, `mode = "dedicated"` gives every project its own proxy; the other keys there are then the defaults of all projects.
`up` applies a change of `mode`, and the agent stays.

### Walls

`sbxctr` makes each container with these settings; no file or key changes them:

| | Agent | Proxy |
|---|---|---|
| User | 1000, which is you on the host | 13, an unprivileged user on the host |
| Linux capabilities, new privileges | none | none |
| Network | `<name>.agent`, which has no way out and resolves no names | the networks of the agents that use it, and its way out, `sbxctr.shared.proxy` or `<name>.proxy`; other containers of the host do not reach it |
| Root file system | writable | read-only; `/tmp` and `/dev/shm` are in memory |
| Mounts | `mnt-workspaces/` and the entries of `[agent] mounts` | the list of the open hosts, and if set, that of the hosts with a login and a copy of `squid_file`, read-only |

After it makes a container and before it starts it, `sbxctr` reads the settings back with `podman inspect`.
When one differs, for example through `containers.conf`, it removes the container and stops with `podman made <container> without the settings of the sandbox`.

The agent finds the proxy through `HTTPS_PROXY` and the related variables; the proxy keeps its address in `<name>.agent` until `pm down`.
Podman chooses free subnets for all networks. It does not know networks that the host reaches only through a route, such as a VPN; that matters only for a host that you allow with `acl lan` in `squid.conf`.

The agent never sees `sbx-local/`, `sbxctr.toml`, or the user config folder: `up` and `config validate` refuse a `mnt-home/` or `mnt-workspaces/` that is a symlink to one of them or to a folder that holds them.

### Isolation

A normal container shares the kernel of the host, so a bug in this kernel can be a way out. Two other kinds of `isolation` put a second kernel in between; both need Linux:

| | `container` | `gvisor` | `microvm` |
|---|---|---|---|
| Kernel | that of the host | [gVisor](https://gvisor.dev), a process without rights | a Linux of its own in a small virtual machine |
| Needs | – | `runsc` | `krun`, KVM, and `passt` |
| `exec` | yes | yes | **only with `sshd` in the image**; else one terminal, with `sbxctr attach` |
| `keep` from a running agent | yes | no, `stop` first | yes |
| Shared proxy and a new agent | joins at once | the proxy must be made new | joins at once |
| Scripts of credential files | yes | yes | only with `sshd` in the image |
| Changed variables of credential files | at once | the agent is made new | the agent is made new |
| After a crash | starts again | stays stopped | starts again |

```toml
# in the user file, for all projects; [agent] also works in sbxctr.toml
[agent]
isolation = "gvisor"

[proxy]
isolation = "gvisor"
```

Agent and proxy choose on their own; each combination works. The agent runs code that you do not control, so it gains the most.

`sbxctr` never starts a normal container instead: `up` stops before any change when something is missing, and a container that does not really have the isolation is stopped. `sbxctr doctor` checks what your settings need.
One short helper is always a normal container: it asks a proxy in a microVM whether it is ready, and gets no credential.

#### gVisor

It needs the program `runsc`. Follow the [installation guide](https://gvisor.dev/docs/user_guide/install/), and put `runsc` and the folder `gvisor-bin/` of the release into `/usr/local/bin/`. No setting of Podman is needed.

What is different in gVisor:

- **The shared proxy cannot join the network of a new agent while it runs.** The first `up` of a project, and the first one after a `down`, therefore makes the proxy new, which interrupts the agents of other projects for up to 20 seconds. `up` asks first; without a terminal, or with "no", it stops with an error. `--allow-proxy-restart` allows it. `stop` and `start` keep the connection, so use them instead of `down` and `up` when other agents run
- **Variables of a credential file** are set when the agent is made. When they change, the next `up` makes the agent new, and the files that are only inside it are lost
- **`keep` needs a stopped agent:** run `sbxctr stop`, then `keep`, then `sbxctr start`. Files in `/tmp` can be gone after the stop; copy them to `/workspaces` in the agent instead. For a proxy, `podman logs` shows what it did; its files in `/tmp` are gone after a stop
- After a crash, or a reboot, the container stays stopped until `up` or `start`: Podman does not know the options that gVisor needs. For the same reason, `podman start` by hand fails
- Programs that need special features of the kernel can fail, and programs that open many files are slower

The limits for variables and `keep` are to be looked at again ([issue #125](https://github.com/bugrasan/sandbox-container/issues/125)).

#### microVM

```toml
[agent]
isolation = "microvm"
vm_memory = "4096"    # MiB, the default
vm_cpus = "2"
```

It needs:

- `crun` 1.31 or later built with libkrun, under the name `krun`, for example in `/usr/local/bin/`. Fedora has the package `crun-krun`; the `crun` of Homebrew and that of Debian 13 are built without libkrun
- `/dev/kvm`, which belongs to your user, for example through the udev rule `KERNEL=="kvm", OWNER="<you>"` in `/etc/udev/rules.d/`. The group `kvm` is not enough, as a container gets none of your groups, and a permission set with `setfacl` is lost again
- `/usr/bin/passt`

**An agent in a microVM has one terminal**, a login shell that runs from the start:

```bash
sbxctr up
sbxctr attach      # Ctrl-P, then Ctrl-Q leaves it; the shell and its programs go on
```

- `herdr` opens more windows in it. Start it from the shell
- `exit` ends the shell and with it the VM, which then starts again with a new shell
- `exec` and `cred provision` stop with an error, as `crun` has no `exec` for a microVM, and scripts of credential files do not run. With an image that has `sshd`, all of them work, see below
- The Git identity and relative worktrees are set when the VM starts. For a repo that you clone later, `up` prints the command to run on the host, or use `stop` and `start`
- Another identity, or another variable of a credential file, makes the agent new: the files that are only inside it are lost
- `stop` and `down` end the VM at once, like switching off a computer. Save your work before
- Nothing of the terminal is in `podman logs`

**`exec` over SSH:** when the agent image has `sshd`, `sbxctr exec` opens as many shells as you want, with pipes and exit codes, as in a container. Nothing else changes for you: `up` makes a key for the project in `sbx-local/.ssh/`, and no port is opened on your host.
The published images have no `sshd` yet ([issue #131](https://github.com/bugrasan/sandbox-container/issues/131)). An own image needs:

- `openssh-server`, with `/usr/sbin/sshd` and `ssh-keygen`, but **no host key**: the package makes some in `/etc/ssh/`, which every container of the image would share. Delete them in the same build step. Each container makes its own at the first start
- no line for the group `tty` in `/etc/group`: without rights, `sshd` cannot use it, and a shell with a terminal ends at once
- the user `vscode` with the ID 1000, and `bash`
- `LABEL sbxctr.sshd=1`

One difference to a container: a program that a command leaves in the background keeps `exec` waiting until it closes its output, so redirect it: `sbxctr exec sh -c 'npm run dev >/tmp/log 2>&1 &'`.

Do not start `sshd` in the image: `sbxctr` does that, and only in a microVM. On the host, it needs `ssh`, `ssh-keygen`, and `nsenter`.

A proxy in a microVM writes its requests only to a file. Copy it with `sbxctr keep --service proxy /tmp/log`. The folder holds 16 MB; when it is full, later requests are missing until the proxy starts again.

### Images

By default, the sandbox runs the images that CI builds from `images/<image>/` and publishes to GitHub Container Registry (GHCR):

| Variable | Service | Default |
|---|---|---|
| `SBX_AGENT_IMAGE` | `agent` | `ghcr.io/bugrasan/sbx-agent:2` |
| `SBX_PROXY_IMAGE` | `proxy` | `ghcr.io/bugrasan/sbx-proxy:2` |

- Each image has its own version `X.Y.Z` in `images/<image>/VERSION`; `sbxctr` names only the major tag, such as `:1`
- CI publishes `:X.Y.Z`, `:X.Y`, `:X`, and an immutable dated tag `:X.Y.Z-<yyyymmdd>.<run number>.<run attempt>`, and rebuilds every image once a week, so a major tag moves

Each of the sections `[agent]` and `[proxy]` takes two keys, named as in the [Compose spec](https://github.com/compose-spec/compose-spec/blob/main/spec.md):

| Key | Value | Default |
|---|---|---|
| `image` | The image name, remote (`ghcr.io/...`) or local (`localhost/...`) | The published image above |
| `pull_policy` | `always`, `never`, `missing`, `daily`, `weekly`, or `every_<duration>` | `missing` |

- An invalid `pull_policy` stops the command: `[<section>] pull_policy '<v>' is invalid; use always, never, missing, daily, weekly, or every_<duration>`
- `always` pulls at every `up`; `missing` pulls an image that is not there; `never` pulls nothing; the values with a time pull when Podman has not pulled the image for that time, or does not know
- The env names are `SBXCTR_AGENT_PULL_POLICY` and `SBXCTR_PROXY_PULL_POLICY`; `image` has the variable of the table above

For example, a fork's proxy image, pulled once a day:

```toml
# in the user file, or with mode = "dedicated"
[proxy]
image = "ghcr.io/<owner>/sbx-proxy:2"
pull_policy = "daily"
```

Such a `pull_policy` follows a moving tag, so the image lock does not hold this service (see "Image lock").

For each service, the first match wins:
1. The variable of the table above, set in the environment of `sbxctr` and not empty; it ignores the lock
2. `image`, else the published default; a matching record of `sbx-local/IMAGES.lock` replaces it with the pinned digest

#### Image lock

`sbx-local/IMAGES.lock` pins the images to their digests, so a moved tag does not change the project.
`init` writes it, and `sbxctr update` changes it after a question (section "Update the sandbox").

- One record per image: `<variable><TAB><reference><TAB><repo>@sha256:<digest>`
- For the published images, `<reference>` names the major version, for example `ghcr.io/bugrasan/sbx-proxy:2`; with the `image` key, it is that image
- Not locked: a `localhost/` image, an `image` that already has a digest, an image from a `SBX_<IMAGE>_IMAGE` variable, a service with the `pull_policy` `always`, `daily`, `weekly`, or `every_<duration>`
- `up` uses the locked digest, downloads it only when it is missing, and recreates a service only when its image or its configuration changed
- With `mode = "shared"`, the lock holds no record of the proxy: the shared proxy uses the image on this machine. `sbxctr update`, and an `up` that starts the proxy, look for a newer image of the same major version and ask before they pull it
- After a new `sbxctr` with another major version of an image, `up` warns and still uses the locked image until you run `sbxctr update`
- When you change the `image` key, `up` warns `IMAGES.lock pins <old reference>, not <reference>` and uses the new image without a digest until you run `sbxctr update`
- A line that is not a comment, not empty, and not three tab-separated fields of this form is an error in `up` and `config validate`: `sbx-local/IMAGES.lock:<n>: malformed record`
- A project without a lock, for example one from version 8, uses the major tag such as `:1` until you accept the question of `sbxctr update`; `up` then does not notice newer images, because `pull_policy` is `missing`
- Only the newest version of each image gets the weekly rebuild; a lock on an older version gets no more security updates until you run `sbxctr update`

A new image, for example one that a fork publishes to `ghcr.io/<owner>/sbx-<image>` for the first time, is not public until the owner of the package sets it.
After its first CI run, the owner opens the package settings in GHCR and sets the visibility to public; until then, `init`, `update`, and `up` cannot read it without a login.

### Your own image

`sbxctr` builds no images.
Build one with Podman, and name it with the key `image`:
1. Write a `Dockerfile` in a folder outside `mnt-workspaces/` and `mnt-home/`, which the agent can write.
   Build on top of the published image, for example:
   ```dockerfile
   FROM ghcr.io/bugrasan/sbx-agent:2
   USER root
   RUN apt-get update \
       && apt-get install -y --no-install-recommends <package> \
       && rm -rf /var/lib/apt/lists/*
   USER vscode
   ```
2. Run `podman build -t localhost/my-agent:1 <folder>`.
3. Set `image = "localhost/my-agent:1"` in `[agent]` of `sbxctr.toml`, and run `sbxctr up`.

After a new build under the same name, the next `up` makes the container new.
For another base image, build `images/agent` of this repository: `podman build --build-arg BASE_IMAGE=<image> -t <tag> images/agent`.

### Group names, aliases, and top-level commands

Each group has a long and a short name; both run the same code:

| Group | Alias | Use |
|---|---|---|
| `podman` | `pm` | The containers on rootless Podman |
| `docker` | `dk` | Not implemented; version 11 is for Podman only |
| `config` | `cf` | Show, write, and check the config files; manage mounts |

The commands `up`, `ps`, `stop`, `start`, `down`, and `proxy-restart` also work without a group.
`init`, `update`, `exec`, `keep`, and `doctor` are top-level commands with no group; `doctor` checks the host tools and needs no project (section 11).
`sbxctr up` runs the command of the default runtime: the key `runtime` (`SBXCTR_RUNTIME`, `sbxctr.toml`, `config.toml`; default `podman`).
Today `podman` runs `pm`, and `docker` stops with `dk (Docker) is not implemented yet`; any other value stops with `runtime is '<value>'; use podman or docker`.
No `pm` command has the name of a group, so a name never means two things.

### Install a copy and run it from any folder

Each release carries one binary per platform:

| Platform | Asset |
|---|---|
| Linux on x86-64 | `sbxctr-x86_64-unknown-linux-musl` |
| Linux on arm64 | `sbxctr-aarch64-unknown-linux-musl` |
| macOS on Apple silicon | `sbxctr-aarch64-apple-darwin` |
| all | `SHA256SUMS`, the checksums of the binaries |

Download it, and run `install` to put the binary, the command links, and shell completion in place, so `sbxctr` runs from any folder:

```bash
curl -fsSL -o sbxctr https://github.com/bugrasan/sandbox-container/releases/latest/download/sbxctr-x86_64-unknown-linux-musl
chmod +x sbxctr
./sbxctr install                                  # ~/.local/bin/sbxctr, and completion for $SHELL
./sbxctr install --install-dir ~/bin              # the same in ~/bin
./sbxctr install --aliases sc,sbx                 # also the links sc and sbx, and completion for them
./sbxctr install --completion bash,zsh            # completion for both shells
./sbxctr install --no-completion                  # no completion
./sbxctr install --force                          # replace existing targets; also allows a tagged build
```

To update `sbxctr`, download the asset of the new release and run `./sbxctr install --force`.
Then run `sbxctr update` in each project, which looks for newer images.
From a checkout of this repository, run `cargo build --release --locked` and then `target/release/sbxctr install`; [rustup](https://rustup.rs) installs the toolchain that `rust-toolchain.toml` names.

Example, with `HOME=/home/u` and `PROG` `sbxctr`:

```text
$ sbxctr install --install-dir /home/u/bin --aliases=sc --completion=bash,zsh
 ✔ /home/u/bin/sbxctr                                       Installed
 ✔ /home/u/bin/sc                                           Linked
 ✔ /home/u/.local/share/bash-completion/completions/sbxctr  Written
 ✔ /home/u/.local/share/bash-completion/completions/sc      Linked
 ✔ /home/u/.local/share/zsh/site-functions/_sbxctr          Written
add this line to ~/.zshrc before compinit:
  fpath=(/home/u/.local/share/zsh/site-functions $fpath)
```

- It prints one status line per target: `Installed` for the copy, `Linked` for a symlink, and `Written` for a completion file
- Targets, in this order: the copy `<dir>/sbxctr` (mode 755), one symlink per alias with the value `sbxctr`, then the completion files of each shell (section 10)
- `<dir>` comes from `--install-dir`, then `SBXCTR_INSTALL_DIR`, then `install_dir` in the user file, then `~/.local/bin`; the project file is never read for it
- Aliases come from `--aliases`, even when empty, else from `SBXCTR_ALIASES`, then `aliases` in the user file; the list is comma-separated
  - an alias holds letters, digits, `.`, `_`, `+`, and `-`, and does not start with `.` or `-`; `sbxctr` is reserved
  - a bad item in `--aliases` is a usage error (exit 2); a bad item in the key or the environment is skipped with a warning
- Completion shells: `--completion` lists them; `--no-completion` installs none; without both, `install` reads the basename of `$SHELL`
  - `bash` and `zsh` install that shell; any other value or an unset `SHELL` installs no completion and prints `SHELL is '<value>', not bash or zsh; no completion installed (use --completion)`
- `install` checks every target before it writes any, and the first failed check stops it with nothing written:
  1. A tagged version such as `5-toml_conf` is refused without `--force`: `install: version <VERSION> is a tagged build; use --force to continue`
  2. A target that is a folder, or a link to a folder, fails with `<target> is a folder`, also with `--force`
  3. A copy target that is the running program fails with `<target> and <src> are the same file`, also with `--force`
  4. Without `--force`, a target that exists, also as a dangling symlink or a link with the wanted value, fails with `<target> exists; use --force to replace it`
- `--force` skips checks 1 and 4 only: it allows a tagged build and replaces existing targets; checks 2 and 3 and all other validation still apply
- A tagged build installs only with `--force`, so existing targets selected for the run, such as an installed release copy and selected links, are replaced without a backup
- It creates missing folders, writes each target through a temporary entry and `mv -f`, and keeps no backup with `--force`
- It warns `<dir> is not on PATH` when `<dir>` is not a `PATH` entry; add it to `PATH` yourself
- It never removes or edits other files: a dropped alias keeps its old link, the file `sbxctr.sh` of version 10 stays (`README.md`, "Projects of version 10"), and `~/.bashrc` and `~/.zshrc` are never edited
- Called through an alias such as `sc`, hints and help name `sc`; errors, warnings, and `-v` always name `sbxctr` (section 1, "Hints")
- To test the tagged-build check of `install`, use a test build with another version (`docs/dev-faq.md`, "How do I test `install` and `completion --write` with a plain or a tagged version?")

Every copy of `sbxctr` finds its project from the current folder, never from its own location:
1. It walks up from the current folder (`pwd -P`) to the first folder that holds a regular file `sbxctr.toml`; that folder is the project root
2. The name is `[project] name` of that file (section 2, "Project name"); `update`, `config show`, `config gen`, and `config keys` work without it, and `config validate` reports a missing one
3. It runs from the project root
4. It stops with `no project root found: no sbxctr.toml in <folder> or above` when there is no marker; `init`, `install`, `completion`, `help`, `-h`, `--help`, `-v`, and `--version` need no project
5. There is no fallback to the folder of the program, so any copy can work on any project; `init --here` adds the marker to a project folder that has none

- A project holds no copy of `sbxctr`; all projects use the installed one
- Hints in messages name the command as you called it, for example `run 'sbxctr update'`
- Nested projects: the nearest `sbxctr.toml` above the current folder wins
- `runtime` in `[project]` of `sbxctr.toml` sets the runtime of the top-level commands for that project (section 1)

## 8. Open a shell or an agent session

The services are `proxy` and `agent`; their containers are named `sbxctr.shared.proxy`, or `<name>.proxy` with `mode = "dedicated"`, and `<name>.agent`.

`exec` runs a command in a running container of the project, from any folder inside it:

```bash
sbxctr exec                              # bash in the agent
sbxctr exec claude                       # an agent session
sbxctr exec --service proxy              # bash in the proxy (read-only root, runs as UID 13)
sbxctr exec --service agent -- ls -l     # -- ends the options
```

- `--service` is `agent` (default) or `proxy`; the command defaults to `bash`
- Options end at the first operand or at `--`, so `--service` after the command belongs to the command
- `exec` runs `podman exec -i[t] <container> <command>`; it adds `-t` only when stdin and stdout are terminals
- It always uses `podman`, whatever `runtime` says
- An agent in a microVM has no `exec` unless its image has `sshd`: `sbxctr attach` opens its one terminal (section 7, "Isolation")
- It stops when the containers belong to another project folder with the same name (section 2, "Project names must be unique on a machine")
- The exit status is the one of the command; a container that is not running gives the Podman error

Read the proxy log with `podman logs sbxctr.shared.proxy`; it shows the requests of all projects, each with the address of its agent.

### Get the credential files

A credential file opens hosts for the agent, most of them with a login.
The agent never gets the secret: it sees a dummy at most, and the proxy puts the real login into each request.
The proxy also removes every login that the agent sends itself, for all hosts; an open proxy does so only for the hosts with a credential (section 9, "Open all hosts").

`sbxctr cred install` fetches them from the folder `credentials/` of this repository with `git`.
Until version 11 is on the branch `main`, name the branch first, in `~/.config/sbxctr/config.toml`:

```toml
[proxy.credentials]
branch = "feat/rust-port"
```

```bash
sbxctr cred install                          # list the files
sbxctr cred install npm-no-cred claude       # show both, ask, and install and enable them
sbxctr up
```

The command shows each file and its script, and asks once. The comments in a file say which secret it needs.
Then it asks for the secrets of those with a login, which `age` encrypts.
Run it again to get a new version of a file: it shows the changes, replaces your own ones too, and keeps the secret.

| File | For | Opens | Secret |
|---|---|---|---|
| `claude` | Claude Code with a subscription | `api.anthropic.com` | token of `claude setup-token` |
| `claude-api-key` | Claude Code with an API key, instead of `claude` | `api.anthropic.com` | API key of the Claude Console |
| `github-git` | `git` over HTTPS | `github.com` | fine-grained token |
| `github-api` | `gh`, and the API of GitHub | `api.github.com`, `uploads.github.com` | fine-grained token |
| `github-copilot` | GitHub Copilot CLI | `api.githubcopilot.com`, and the same below `individual`, `business`, and `enterprise` | fine-grained token |
| `openrouter` | OpenRouter, for agents such as pi or Hermes | `openrouter.ai` | API key |
| `github-no-cred` | downloads of releases and source archives | `release-assets.githubusercontent.com`, `codeload.github.com` | none |
| `claude-no-cred` | updates of Claude Code | `downloads.claude.ai` | none |
| `npm-no-cred` | packages of npm | `registry.npmjs.org` | none |
| `vscode-no-cred` | extensions of VS Code | `marketplace.visualstudio.com` and three more | none |

A file without a login needs no `age`.

#### Files of the community

The folder `credentials-contrib/` holds files of other people, who look after them themselves.
**Nobody of this project checks what they do:** look at the hosts, the variables, and the script that `install` shows.

```bash
sbxctr cred install --contrib                # list them
sbxctr cred install --contrib <name>
sbxctr cred install --all                    # list the files of both folders
```

On your computer, such a file is named `<name>-contrib`, and has a secret of its own.
So it never gets the secret of a file from `credentials/` with the same name.

To use another repository, for example one of your company, set `repo` next to `branch`.

### Use your Claude subscription in the agent

You need `age` on the host ([installation](https://github.com/FiloSottile/age#installation)) and a Claude subscription.

1. On the host, never in the agent, create a token. It is valid for one year:

   ```bash
   claude setup-token
   ```

2. Install the credential file. `sbxctr` asks for the token without showing it, then `age` asks twice for a new passphrase, and encrypts the token in `~/.config/sbxctr/credentials.age`:

   ```bash
   sbxctr cred install claude
   ```

3. Start the sandbox. `age` asks for the passphrase first, then `sbxctr` starts the proxy and sends it the credential:

   ```bash
   sbxctr up
   sbxctr exec claude
   ```

| When | What happens |
|---|---|
| `up` again, also in another project, or a restart of the proxy | No question: the shared proxy still has the credential |
| After the last agent has stopped, after a reboot, and with `proxy-restart` | `age` asks again: the credential is only in memory |
| The token expires, or you want another one | Repeat step 1, then run `sbxctr cred set claude` and `sbxctr up`; nothing restarts |
| The proxy has no credential | `claude` shows `The proxy of the sandbox has no credential for api.anthropic.com`; run `sbxctr up` |

- **Do not log in inside the agent** (`/login`): the proxy removes that login, and its token would be in a file that the agent can read
- The agent cannot read the credential, but it can use it for everything that it allows

With an API key instead of a subscription, take the file `claude-api-key`, and the key of the [Claude Console](https://platform.claude.com/settings/keys) in place of the token.
Only one of the two can be enabled: run `sbxctr cred disable claude` first.
`/status` in `claude` shows which one is in use.

### Use GitHub in the agent

`git` and `gh` have a file and a token each, so you can give them different rights.

1. Create two [fine-grained personal access tokens](https://github.com/settings/personal-access-tokens): a short expiration, `Only select repositories`, and these repository permissions. GitHub adds `Metadata: read` itself:

   | File | Permissions |
   |---|---|
   | `github-git` | `Contents`: read for clone and fetch, write for push |
   | `github-api` | `Pull requests`: write, or read to only list them. `Contents`: read for downloads; write only for releases and `gh pr merge`. If you need them: `Issues`: write, `Actions`: read |

   - Leave `Workflows` out if you can: with it, `git` can push changes below `.github/workflows/`, which then run with the rights of the repository
   - The agent can do with a token all that it allows. Protect your main branch on GitHub, so that a push cannot change it without a review

2. Install the files. `sbxctr` asks for both tokens, and for the user of `github-git`; press Enter for the default:

   ```bash
   sbxctr cred install github-git github-api github-no-cred
   sbxctr up
   ```

3. Use `git` with HTTPS addresses, and `gh` as usual:

   ```bash
   sbxctr exec git clone https://github.com/<owner>/<repo>.git
   sbxctr exec gh pr list --repo <owner>/<repo>
   ```

- `git` over SSH does not work through the proxy
- `gh pr create` and `gh repo clone` run `git`, so they need `github-git` too. `gh release download` needs `github-no-cred`
- `gh auth token` prints only the dummy `sbxctr-dummy`; `gh auth login` in the agent has no effect
- Fine-grained tokens have no permission for checks, so `gh pr checks`, and `gh pr view` of some private repositories, fail with `Resource not accessible by personal access token`; `gh run list` works with `Actions: read`
- `gh run download` and `gh run view --log` load from changing hosts below `.blob.core.windows.net`. No file opens them: that domain has the storage of everybody at Azure, so the agent could send data there
- With an expired token, GitHub refuses public repositories too: create a new one, and run `sbxctr cred set github-git` and `sbxctr up`

### Use GitHub Copilot in the agent

The Copilot CLI has a file and a token of its own, so Copilot can be on another GitHub account than `git` and `gh`.
All three files can be enabled at the same time.

1. Log in to GitHub with the account that has Copilot, and create a [fine-grained personal access token](https://github.com/settings/personal-access-tokens/new): a short expiration, `Public repositories`, and under `Account permissions` only `Copilot Requests`.
   An account has this permission only for itself: with `Resource owner`, name the account, not an organization
2. Install the file, and start the CLI:

   ```bash
   sbxctr cred install github-copilot
   sbxctr up
   sbxctr exec copilot
   ```

- Do not use `/login` in the agent: the proxy removes that login
- The CLI sends its requests to `api.githubcopilot.com`. If GitHub refuses them for your plan, set `COPILOT_API_URL` in `~/.config/sbxctr/credentials.available/github-copilot.toml` to another host of the file, such as `https://api.business.githubcopilot.com`, and run `sbxctr up`. `cred install` replaces this change
- The CLI also asks `api.github.com` for your plan and for the settings of your organization. It gets no answer there, or with `github-api` the one for the account of `gh`; it works all the same, sometimes with a warning
- The GitHub tools of the CLI use the token of Copilot, which has no rights for your repositories; the agent can use `gh` for them

### Use OpenRouter in the agent

Create a key on [openrouter.ai](https://openrouter.ai/settings/keys), with a credit limit: the agent can use the key for all that it allows.

```bash
sbxctr cred install openrouter
sbxctr up
```

Agents such as pi or Hermes read the variable `OPENROUTER_API_KEY`, which has only a dummy.
The file changes nothing for Claude Code.

### Manage credentials (`cred`)

| Command | Effect |
|---|---|
| `sbxctr cred list` | Show all credential files, whether they are enabled, and their hosts; `--check` decrypts the age file and also shows what is stored |
| `sbxctr cred install [--contrib] <credential>...` | Fetch files from the repository, show them, ask, store their secrets, and enable them; without a name, list them |
| `sbxctr cred remove <credential>...` | Ask, take the logins out of the running proxy at once, and delete the secrets and the files. `age` asks for the passphrase, as it encrypts the rest again. The files are for all projects: another one with its own proxy that uses them stops at its next `up`, until you run `cred disable` there |
| `sbxctr cred set <credential>` | Ask for the secret, and for the user where the login needs one, and store both encrypted |
| `sbxctr cred unset <credential>` | Remove them from the age file |
| `sbxctr cred enable <credential>...` | Show the hosts that the files open, ask, and add a link for each; the next `up` applies it, and asks first when that interrupts other projects (section 7) |
| `sbxctr cred disable <credential>...` | Remove the links, and make the running proxy new at once, without these logins and their hosts. It asks first, as that interrupts the agents for a short time, and needs no passphrase. The secrets stay in the age file |
| `sbxctr cred cleanup` | Remove links that lead to nothing, and secrets whose credential file is gone. It lists them and asks once; `--force` skips the question. When the running proxy still has such a login, it is made new, as with `disable`. The secrets of disabled files stay. It does not see files of yours in the folder of another project that uses the same age file |
| `sbxctr cred provision [<credential>]` | Set the variables of the running agent again, and run the scripts |

| Path in `~/.config/sbxctr/` | Content |
|---|---|
| `credentials.available/` | All credential files, with their scripts |
| `credentials.enabled/` | Links to those in use, for all projects that share the proxy |
| `credentials.age` | The secrets, encrypted |

A project with its own proxy (`mode = "dedicated"`, section 7) has its own credentials: `cred` works there on `sbx-local/credentials/` and `sbx-local/credentials.age` of the project.
It never gets those of `~/.config/sbxctr/` by itself; to share them, name both in its `sbxctr.toml`, as below. The keys `folder` and `age_file` of the user file do not count for such a project.
The files in `credentials.available/` are for all projects, as they hold no secret.

Settings, all optional, in the user file, or in `sbxctr.toml` next to `mode = "dedicated"`:

```toml
[proxy.credentials]
folder = "my-credentials"              # instead of credentials.enabled
age_file = "my-credentials/my.age"     # instead of credentials.age
age_identity = "~/.config/sbxctr/key.txt"
```

- With `age_identity`, `cred set` encrypts for your `age` key instead of a passphrase; it asks for an old passphrase once. A key of a YubiKey needs `age-plugin-yubikey`
- To edit the age file by hand, keep the plain text in memory: `age -d ~/.config/sbxctr/credentials.age >"$XDG_RUNTIME_DIR/c"`, edit it, `age -p -o ~/.config/sbxctr/credentials.age "$XDG_RUNTIME_DIR/c"`, and remove it. Each credential is a section such as `[claude]` with `secret = "..."`, and `user = "..."` where it needs one
- An enabled credential without a secret stops `up`
- `install`, `remove`, `enable`, and `disable` take `--yes` to go on without the question, for scripts; `cleanup` takes `--force`. Without a terminal and this option, they change nothing; only `disable` removes the links, but leaves the running proxy as it is, with a warning
- A variable of a disabled credential, such as `GH_TOKEN`, stays in the agent until the next `up`; it is only a dummy

### Credential files

A credential file says which hosts are open, and which login they get.
It holds no secret, so you can share it.
**Look at the hosts of a file from somebody else before you enable it:** the agent can send data there, and a file with a login sends your secret there.
Example `~/.config/sbxctr/credentials.available/registry.toml`; the name of the file is the name of the credential:

```toml
format = 1                       # version of this file format

[env]                            # optional
REGISTRY_TOKEN = "dummy"

[inject]
hosts = ["registry.example.org", "cdn.example.org"]
header = "Authorization"         # or X-Api-Key
format = "Bearer {secret}"
```

| Part | Meaning |
|---|---|
| `hosts` | The hosts that get the login, and that are open while the file is enabled. Exact names, without subdomains |
| `format` in `[inject]` | The value of the header. `{secret}` is the token or password; `{basic}` is the Base64 text of `<user>:<secret>`, for `format = "Basic {basic}"` |
| `user = "<name>"`, before the first section | The user for `{basic}`, if `cred set` got none |
| `[env]` | Variables of the agent, for programs that do not start without a login. Never write a real secret here: the agent can read them |
| `provision = true`, before the first section | The script or program `registry`, next to the file and without an ending, runs in the agent after each `up` and `start` |

- A provider that needs several forms of login gets several files, for example one for `git` and one for its API; each has its own secret
- Two enabled files must not give a login to the same host, or set the same variable

A file that only opens hosts has `[allow]` instead of `[inject]`, and no other part; its name ends with `-no-cred` by custom:

```toml
format = 1

[allow]
hosts = ["registry.npmjs.org", ".vscode-cdn.net"]   # a leading dot: with all subdomains
```

If a host is in such a file, or in `allowed_hosts`, and also in a file with a login, it gets the login.

About scripts:
- Use one only when a variable is not enough. `claude` needs it, for example: without the key `hasCompletedOnboarding` in `~/.claude.json`, it asks for a login at its first start
- It runs only in the agent, as its user, after the variables are set, and never gets the secret. `sbxctr` refuses one that is executable on the host: run `chmod a-x <file>`
- It must work when it runs again, and print a reason when it fails; `up` then only warns
- **Read a script of somebody else before you use it:** it can read and change your files in the agent
- Agents in a microVM (krun) do not support scripts

## Update the sandbox

`sbxctr update` looks for newer images in the registry, shows all changes, and asks once before it applies them.
It changes `sbx-local/IMAGES.lock` and pulls the image of the shared proxy; the next `sbxctr up` changes the containers.

| Option | Effect |
|---|---|
| `--dry-run` | Show the changes and end, exit code 0; every line starts with `DRY-RUN MODE - ` |
| `--yes`, `-y` | Apply without the question |

```text
 ✔ agent  Up to date  2
 ! proxy  Outdated    2; shared by all projects

The next 'sbxctr up' makes the shared proxy new; while agents of other projects run, it asks first
Apply? [y/N] y
 ✔ proxy  Pulled      ghcr.io/bugrasan/sbx-proxy:2
```

- Without changes, there is no question
- `n`, an empty answer, and the end of input change nothing, exit code 0
- Without a terminal, for example in a script, it shows the changes, changes nothing, and ends with exit code 1; use `--yes` there
- Until you answer, the project is locked: `up` and `down` in another terminal stop with an error
- `update` reads the digests from the registry; it needs Podman 6.2 or later and its API socket
- `Outdated` is another build or another version, and `Not locked` is an image without a record in `IMAGES.lock`
- The date in parentheses is the build date; an image without one shows the start of its digest
- The first lock recreates every service at the next `up`, also when the image stays the same
- When the registry cannot be read, nothing changes and the exit code is 1

The program itself does not change: a new `sbxctr` comes from a release (section 7, "Install a copy and run it from any folder").

## 9. Change the allowed hosts

### The list

```toml
[proxy]
allowed_hosts = [
  "api.anthropic.com",
  "github.com",
  "api.github.com",
  ".example.org",     # example.org and all its subdomains
]
```

- The agent reaches these hosts and those of the enabled credential files (section 8), and no others
- `sbxctr config gen --user --dry-run` prints hosts of common tools as a comment, ready to copy
- In the user file, the list applies to all projects. In `sbxctr.toml` it needs `mode = "dedicated"` next to it (section 7, "One proxy for all projects"); that project does not get the hosts of the user file
- An entry is only the name of a host: no `https://`, path, port, `*`, or IP address
- `allowed_hosts_file = "<file>"` takes the list from a file instead, with one host per line and `#` comments; if one config file has both keys, the file wins

Apply a change with `sbxctr up`, which makes only the proxy new; the agents keep running, and their connections end for a moment. While agents of other projects use the proxy, `up` asks first.
`sbxctr` first checks each entry, then lets Squid check its files in a container without network; on an error, the running proxy stays as it is.

What the proxy refuses, also for an allowed host:
- ports other than 443 (an open proxy allows them), and requests without TLS
- private, loopback, and link-local addresses, so the agent does not reach your computer or your LAN; for a host in the LAN you need an own Squid file

The proxy decrypts the traffic with the CA of `sbxctr`.
A tool that accepts only the certificate of its vendor, or that needs HTTP/2, fails.

### Open all hosts

```bash
sbxctr proxy-restart --allow-all-hosts   # for now
sbxctr proxy-restart                     # close it again
```

For good, set `allow_all_hosts = true` in `[proxy]`, in the same files as `allowed_hosts`, then run `sbxctr up`. A project with a proxy and a list of its own ignores the key of the user file.

**With an open proxy, the agent can send data to any public host.** A prompt injection, for example on a web page that it reads, can leak your code and your secrets.

- Open are all public hosts on all ports, but only with HTTPS. Plain HTTP, SSH, and other protocols without TLS do not work
- Private addresses stay closed, and so your computer, your LAN, and the other agents. But a computer with a public address, such as a rented server, counts as a public host there
- The shared proxy is open for the agents of **all** projects
- `up`, `start`, `ps`, and `proxy-restart` warn each time while the proxy is open. The log still has every request (`podman logs sbxctr.shared.proxy`)
- The option lasts until the next `proxy-restart` without it, or until the proxy stops: with `stop`, `down`, the last agent, or a reboot. An `up` keeps it, also that of another project. After a `stop`, `start` does not work; run `sbxctr up`
- A login that the agent makes itself, in the headers `Authorization` and `X-Api-Key`, works then. The hosts of your enabled credentials still get your login only, and only on port 443
- It needs the proxy image 2.5.0 or later, and does not work with `squid_file`

### Own Squid file

`squid_file = "<file>"` in `[proxy]` replaces the whole `squid.conf` of the image.
You are then responsible for the rules; `sbxctr` only checks that Squid can read the file.

```bash
podman run --rm ghcr.io/bugrasan/sbx-proxy:2 cat /config/squid.conf >my-squid.conf   # start from the file of the image
sbxctr up          # after squid_file = "<folder>/my-squid.conf" in the user file
```

- The file can read the allowed hosts from `/config/allowed-hosts`, as the one of the image does; without such a rule, neither `allowed_hosts` nor a credential file opens a host, and `up` warns
- With an enabled credential, start again from the file of the image 2.3.0 or later, and make your changes there. The rules for credentials are in several places, and a missing one lets a login of the agent pass, or refuses every credential. `up` stops only when the file does not read `/config/credential-hosts`
- It must listen on `0.0.0.0:3128`, and use the CA at `/ca/ca-key.pem` to decrypt
- A new proxy image can bring new rules; compare your file with it after an `update`

A relative path starts at the folder of the config file.
Both files must be outside of every `mnt-home/` and `mnt-workspaces/`, because an agent can write there.
`up` and `proxy-restart` check your files and give the proxy a copy, in `~/.config/sbxctr/proxy/` or, with `mode = "dedicated"`, in `sbx-local/`, so an edit has no effect before the next `up`.

## 10. Shell completion

`sbxctr` prints its own completion code for bash and zsh.
`install` also writes it (section 7).
It completes the name `sbxctr`, and then each alias in list order.
The aliases come from `--aliases` when given, even when empty, else from `SBXCTR_ALIASES`, then `aliases` in the user file; with the option, the key is not read.
Item rules and errors are those of `install` (section 7): a bad item in `--aliases` is a usage error, and a bad item in the key or the environment is skipped with a warning.

| Command | Effect |
|---|---|
| `sbxctr completion bash [--aliases <list>]` | Print bash completion; load it with `eval "$(sbxctr completion bash)"` |
| `sbxctr completion zsh [--aliases <list>]` | Print zsh completion; load it after `compinit` with `eval "$(sbxctr completion zsh)"` |
| `sbxctr completion bash --write [--force]` | Write the bash completion file and a symlink for `sbxctr` and each alias |
| `sbxctr completion zsh --write [--force]` | Write the zsh completion file `_sbxctr` and print the `fpath` line to add |

Completed words:

| Position | Words |
|---|---|
| Top level | `init`, `update`, `exec`, `keep`, `completion`, `config`, `cf`, `pm`, `podman`, `dk`, `docker`, `install`, `help`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `doctor`, `-h`, `--help`, `-v`, `--version` |
| `init` | its options; `--code-dir` and `--dir` complete folders; `--here`, `--dir`, and `--code-dir` hide each other |
| `update` | `--dry-run`, `--yes`, `-y`, `--console`, `--help`; `--yes` and `--dry-run` hide each other |
| `config`, `cf` | `show`, `gen`, `keys`, `validate`, `mounts`, then the options of each command |
| `pm`, `podman` | `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `--help` |
| `start`, `pm start` | `--help` |
| `exec` | `--service` with the values `agent` and `proxy` |
| `keep` | `--service` with the values `agent` and `proxy`; `--force` and `--console`; no paths |
| `completion` | `bash`, `zsh`, then `--aliases`, `--write`; `--force` only after `--write`; no words after `--aliases` |
| `install` | `--install-dir` (completes folders), `--aliases`, `--completion` (then `bash`, `zsh`), `--no-completion`, `--force`; `--completion` and `--no-completion` hide each other; no words after `--aliases` |

- The commands that take `--console` (section 1, "Output") also complete it, and after it `auto`, `tty`, and `plain`
- `--write` for bash writes `${BASH_COMPLETION_USER_DIR%%:*}/completions/sbxctr`, or `${XDG_DATA_HOME:-~/.local/share}/bash-completion/completions/sbxctr`
  - bash-completion loads these files by command name, so each alias gets a symlink with the value `sbxctr` in the same folder
- `--write` for zsh writes `${XDG_DATA_HOME:-~/.local/share}/zsh/site-functions/_sbxctr`; add the printed `fpath=(...)` line to `~/.zshrc` before `compinit`
- `--write` uses the same checks as `install` and runs them on the file and on each bash symlink before it writes anything
  - a tagged version is refused without `--force`: `completion: version <VERSION> is a tagged build; use --force to continue`
  - an existing target, also a dangling symlink or a link that already points to `sbxctr`, needs `--force`
  - a folder target is refused, also with `--force`
  - `--force` allows a tagged build and replaces the file and every symlink; no backup is kept
  - printing without `--write` works on any build; `--force` without `--write` is a usage error
- After you change `aliases`, rerun the command with `--force`, because the targets already exist
- The generated code runs no commands; it completes fixed words, and folders after `init --dir`, `init --code-dir`, and `install --install-dir`
- A path such as `./sbxctr` or `/abs/path/sbxctr` completes too: bash falls back to the name after the last `/`, and zsh does the same (tested in an interactive bash 5.2 and zsh 5.9, `tests/sbxctr-completion.bats`)

`eval "$(sbxctr completion bash)"` needs `sbxctr` on your `PATH`.
A link on `PATH`, like a copy made by `install`, runs `pm` and `config` for the project of the current folder (section 7).

## 11. The host

### Check the host with `doctor`

`sbxctr doctor` needs no project and starts nothing.
It prints one status line per check under the headings `required`, `optional`, and `info`, and exits 1 if a required check fails:
- `<tool>  OK  <version>` when the check passes
- `<tool>  Missing` with `✘` when a required tool is missing
- `<tool>  Outdated  <version>` with `✘` when Podman is too old
- `<tool>  Skipped  optional, not found` with `-` when an optional tool is missing
- `git  Outdated  <version>` with `!` for a Git older than 2.48
- Below each `!` and `✘` line, a hint says what to do, such as `install git with the package manager of your system`

```text
sbxctr version 8
required
 ✔ podman              OK       6.2.1 (needs 6.2 or later)
 ✔ git                 OK       2.49.0 (2.48 or later for relative worktrees)
 ✔ systemctl           OK
 ✔ XDG_RUNTIME_DIR     OK
optional
 ✔ shellcheck          OK       0.9.0
 ✔ bats                OK       1.11.0
 ✔ timeout             OK       (GNU coreutils) 9.4
info
swap: no swap
```

- Required: `podman` and `git`
- `podman` needs 6.2 or later, because `init` and `update` read image digests through its API; `up` and the other commands still run with an older one
  - On macOS, the version of the Podman machine counts
  - With `runtime = "docker"`, `podman` is optional
- `git` older than 2.48 gives a warning, not a failure: relative worktrees need 2.48 or later
- Required on Linux: `systemctl` and `XDG_RUNTIME_DIR`
- Required with `isolation = "gvisor"`: `runsc`, where Podman finds it
- Required with `isolation = "microvm"`: `krun` with libkrun, where Podman finds it, `/dev/kvm`, and `/usr/bin/passt`
- Required on macOS: a running Podman machine
- Optional: `shellcheck`, `bats`, and `timeout` (GNU coreutils 9), all for the tests of this repository
- Info only: swap encryption; swap can write memory to disk
  - `doctor` reports `encryption unknown` for a device-mapper swap that is not dm-crypt, and for swap files and other devices
- Only Git 2.48 and Podman 6.2 are verified minimums; other tools show their version with no minimum

### Change of the network (laptops)

**Known upstream limit:** when a Linux host changes its network, for example from cable to Wi-Fi, running containers can lose the internet until they are stopped and started again.
The cause is not in `sbxctr`: rootless Podman connects all containers of a user through one `pasta` process, which copies the address of the host only when it starts ([report on the passt list](https://archives.passt.top/passt-dev/ama4jkMCI5z4tUNV@zatzit/)).

To repair it, stop **all** running containers that use a Podman network, also those of other projects and tools, then start them again. With the shared proxy, this affects all projects at once:

```bash
sbxctr pm stop     # in each running project
podman ps          # stop what still runs here with 'podman stop'
sbxctr pm start    # in each project
```

- `podman restart`, `pm proxy-restart`, and `pm up` do not help: `pasta` ends only when no such container runs any more
- The containers and their files stay; nothing has to be made new

### macOS (Podman machine)

Only Apple silicon (arm64) is supported.
No container of `sbxctr` has been tested on macOS: GitHub's macOS runners cannot run a Podman machine (`docs/spec-gh-test.md`, G9).

- `sbxctr` needs no GNU tools
- Start the machine first: `podman machine start`; `sbxctr` reads the socket path from `podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}'` and stops with `podman machine is not running; run: podman machine start` otherwise ([podman machine inspect](https://docs.podman.io/en/latest/markdown/podman-machine-inspect.1.html))
- Bind mounts work only for folders shared into the machine; `podman machine init` mounts `$HOME:$HOME` by default, so `~/code` works; use `-v` to share other folders ([podman machine init](https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html))

## Testing a pull request on GitHub

Comment `/gh-test <cells>` on a pull request, or start the workflow `gh-test` in the Actions tab with the inputs `pr`, `cells`, and `tests`.
The words in `<cells>` combine as a union:
- empty or `default` – `linux-amd64:unit` (bats), `linux-amd64:podman`, and `linux-arm64:podman` (the live tests in `tests/live/`)
- `all` – all seven cells, including docker and macOS
- `unit` – the bats cells: `linux-amd64:unit`, `macos:1`, and `macos:2`
- `linux`, `linux-amd64`, `linux-arm64`, `macos` – the cells of that platform
- `podman`, `docker` – the cells of that runtime
- a cell id such as `linux-arm64:podman`

`tests` is `all`, or some files of `tests/` without `.bats`, such as `sbxctr-init live/keep`; such a partial run is no result for the merge.

Only an owner, member, or collaborator can start a run, and fork PRs are not supported.
The bot reports the result in one comment on the PR.
Details are in `docs/spec-gh-test.md`.

## Backup

Your data lives in five places of the project folder:
- `sbxctr.toml`: the project settings
- `sbx-local/`: `IMAGES.lock`, and the credentials of a project with its own proxy
- `mnt-home/`: the home mount sources, which may hold credentials
- `mnt-workspaces/`: your repos and worktrees
- `sbx-keep/`: the copies of `keep`, which may hold credentials; it exists only after the first `keep`

`sbxctr` never deletes these folders; `pm down` removes only the containers and their networks.

## Troubleshooting

Each error and warning prints a `hint:` line with the next step (section 1, "Hints"); the entries below explain the common ones.

- `no project root found: no sbxctr.toml in <folder> or above`: no folder at or above the current one holds the marker; `cd` into the project, run `init --here` in the project folder (existing projects), or create a project with `init`
- `[project] name is not set in <root>/sbxctr.toml`: add the line `name = "<name>"` under `[project]`; the hint suggests a name
- `[project] name '<v>' is invalid` or `invalid project name '<n>'`: use lowercase letters, digits, `-`, and `_`, start with a letter or a digit, and use at most 31 characters (section 2, "Project name")
- `the name '<name>' is in use by <other folder>`: the containers of this name belong to another project folder, for example the original of a copied project; set another `[project] name` in `sbxctr.toml` (section 2, "Project names must be unique on a machine")
- `cannot list the containers of '<name>'`: Podman did not answer, so `sbxctr` cannot check the name; check it with `podman ps -a`
- `<dir>/sbxctr.toml exists`: `init --here` never overwrites a project; use another folder for a new project, or edit the file by hand to change this one
- `<target> exists; use --force to replace it`: `install` and `completion --write` keep an existing target; add `--force`
- `<cmd>: version <VERSION> is a tagged build; use --force to continue`: `install` and `completion --write` refuse a tagged build without `--force`; `--force` allows it and also replaces existing targets, with no backup
- `<dir> is not on PATH`: `install` wrote its targets, but your shell does not search `<dir>`; add it to `PATH`
- `<file> exists; use --force to replace it (a backup is kept)`: `config gen` keeps an existing config file; add `--force`, or `--diff` to compare first
- `runtime is '<value>'; use podman or docker`: fix `runtime` in `config.toml` or `sbxctr.toml`, or `SBXCTR_RUNTIME` in the environment
- `dk (Docker) is not implemented yet`: `runtime = "docker"`, `dk`, or `docker` has no commands yet; use `pm`
- `no name can be derived from '<url>'`: the last part of the repo URL holds no letter or digit; pass `--name`
- `'<repo>' cannot be a folder in mnt-workspaces/`: the last part of the repo URL is `worktrees` or no valid folder name; run `init --here` without `--repo`, and clone the repo by hand into a folder with another name
- Slow first `pm up`: it pulls the published images and can take minutes
  - `--userns=keep-id` does not explain it; `podman create` with and without `--userns=keep-id` took about 0.15 s on a warm image (measured)
  - The creation of the agent container took about 100 s; the cause is under investigation (unverified)
- `<dir> exists`: `init` never reuses a project folder; choose another name with `--name` or another folder with `--dir`.
  After an interrupted `init`, run `sbxctr init --here --repo <url>` in that folder to continue.
- `podman made <container> without the settings of the sandbox`: something on the host, such as `containers.conf`, changes the containers of Podman; fix it, then run `up` again (section 7, "Walls")
- `the network <name>.<role> is not one of the sandbox`: a network with this name exists with other settings; `pm down` removes it when `sbxctr` made it, else use `podman network rm` or another `[project] name`
- No container reaches the internet after the host changed its network, for example from cable to Wi-Fi: a limit of Podman's network program `pasta` (section 11, "Change of the network")
- `invalid mount '<entry>'`: write it as `"<path in mnt-home/>:/home/vscode/<path>"` (section 5)
- `[<section>] pull_policy '<v>' is invalid`: use `always`, `never`, `missing`, `daily`, `weekly`, or `every_<duration>`
- `sbx-local/IMAGES.lock:<n>: malformed record`: each record needs three tab-separated fields; fix the line, or run `sbxctr update`, which writes the file again
- `IMAGES.lock pins <old reference>, not <reference>`: the `image` key changed since the lock, or a new `sbxctr` uses another version; run `sbxctr update`
- `cannot check the images: <reason>`: the registry was not reachable, the tag does not exist, or the image needs a login; fix it, and run `sbxctr update` again
- `podman <version> cannot look up image digests; 6.2 or later is needed`: install a newer Podman; on macOS, also update the Podman machine
- `mnt-workspaces/<path> missing`: the host folder of `[agent] working_dir` does not exist; clone the repo there, or set `[agent] working_dir` to an existing folder (section 2, "Working directory")
- `git user.name is not set in your global Git config` (or `user.email`): `git_author = "host"` found no value; run `git config --global user.name "<name>"` on the host, then `sbxctr up` again.
  Git does not follow `[include]` lines with `--global`, so a value in an included file does not count.
- `git_author is app, but git_app_name is not set` (or `git_app_email`): set the key in `[agent]`, then run `sbxctr up` again
- `git identity  Skipped  <source> is mounted`: you mount your own Git config into the agent; set `user.name` and `user.email` there
- `[agent] working_dir '<v>' is invalid`: use `/workspaces/<repo>` or `/workspaces/<repo>/<path>`
- Pulling an image fails with an authorization error: the package in GHCR is not public yet; its owner sets the visibility (section 7, "Images")
- `init` or `up` warns that the host Git is older than 2.48: `up` sets no relative worktrees, so worktrees fail in the container; install Git 2.48 or later on the host and run `sbxctr up` again (section 2, "Relative worktrees")
- `pm up` warns about Git in the agent below 2.48: relative worktrees fail in the container; use a newer agent image
- `warning: could not check Git in the agent`: the agent did not answer `git --version`; check it with `sbxctr pm ps`
- `'git ...' did not end in the agent within 60s`, at the end of a warning of `up`: something in the agent holds up `git`, for example a `~/.gitconfig` that is a pipe. `up` goes on without this command; look at the file with `sbxctr exec ls -l /home/vscode/.gitconfig`
- `sbxctr: warning: <file>:<n>: <reason>` (in `config validate` the line `<file>:<n>  Error  <reason>`): fix or remove that line of the config file; a key outside its section (`config keys` lists it), a section of version 6, or a value that is not quoted prints such a warning; `CHANGELOG.md` lists where the keys of version 6 moved
- Source missing in mounts: create the entry under `mnt-home/`, or remove the entry of `[agent] mounts` (`sbxctr config mounts` does it)
- `up` or `proxy-restart` fails with `FATAL: Bungled ...`: Squid cannot use your `squid_file`; the lines above name the reason (section 9)
- A site is blocked (403): enable the credential file that opens its host (section 8), or add the host to `allowed_hosts` (section 9)
- The proxy is not healthy (`pm up` or `pm start` stops before the agent): read `podman logs sbxctr.shared.proxy`, or `<name>.proxy` with `mode = "dedicated"`; with an own `squid_file`, check that it listens on `0.0.0.0:3128`
- A command fails because another one holds the project lock: wait for the other command; when none runs, follow the hint of the message
- `sbxctr doctor` shows `Missing`: install the named tool; on macOS, also start the Podman machine
