# Run the agent sandbox: step by step

Run all commands as your normal user, never with `sudo`.
`sbxctr.sh` needs Bash 4.3 or newer, Podman 6.2 or newer, Git, util-linux `getopt`, `docker-compose`, `sha256sum`, and `jq`; Podman runs through its user API socket.
Linux has `getopt` in the `util-linux` package.
On macOS, run `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH`; the formula is keg-only, so Homebrew does not link it (see `docs/arch-decisions.md`, AD-27).
Without it, `sbxctr.sh` stops with `util-linux getopt not found`.

Install the command `sbxctr` once from the latest release (details in section 7, "Install a copy and run it from any folder"):

```bash
curl -fsSL https://raw.githubusercontent.com/bugrasan/sandbox-container/main/install.sh | sh
```

Run `sbxctr help` for all commands, and `sbxctr help <group>` or `sbxctr <group> -h` for one group.
Run `sbxctr.sh` as a command; it refuses to be sourced.
Examples use `sbxctr`, the link that `install` makes; it runs from any folder inside the project.
Every command that needs a project finds it from the current folder: the first folder at or above it that holds a file `sbxctr.toml` (section 7).

## Open up the proxy

By default the proxy allows only the hosts of the allowlist in the effective `squid.conf` (section 9).
Pick one of three ways, then restart the proxy:
- Allow more hosts: uncomment `acl project` and its lines as described in section 9
- Allow all hosts except a deny list: enable example (a), "Open up the proxy (a)"
- Disable filtering: enable example (b), "Open up the proxy (b)"; use either (a) or (b), not both

Steps:
1. Run `sbxctr shadow squid.conf`, unless `sbx-local/squid.conf` is already a shadow (section 4).
2. Open `sbx-local/squid.conf` and follow the comment above the example: comment out `http_access deny !allowlist` and `http_access allow allowlist`, then uncomment the lines of the example.
3. Run `sbxctr proxy-restart`; it parses the file first and restarts nothing on an error.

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

The section of a key says its scope (`docs/spec-toml-config.md`, S13):

| Section | Files | Holds |
|---|---|---|
| `[user]` | user only | Personal settings of the tool |
| `[project]` | both | Settings of a project; the user file holds defaults, and the project file overrides them |
| `[agent]` | both, as `[project]` | The `agent` service |
| `[proxy]` | both, as `[project]` | The `proxy` service |
| `[broker]` | both, as `[project]` | The token broker service (section 12) |

- Every key belongs to exactly one section; a key in another section prints `<file>:<n>: '<key>' is not a key of [<this section>]`, with the right section in the hint, and is skipped
- `[user]` in the project file prints `<file>:<n>: [user] is allowed in the user file only` once, and its keys are skipped
- An unknown section prints a warning and skips every key until the next valid header; several in one file share one warning, and so do unknown keys; the sections of version 6 are unknown, and `CHANGELOG.md` lists where their keys moved
- A key before the first section header prints a warning and is skipped
- A section that appears twice in one file prints a warning; its keys are still read
- The `socket` service has no section

### Keys

Keys are lowercase, separated by `_`, and have no `SBXCTR_` prefix.
An unknown key prints a warning and is skipped; keys removed in version 7 count as unknown.

| Key | Section | Files | Default | Use |
|---|---|---|---|---|
| `code_dir` | `user` | user | `~/code` | Folder that holds the project folders |
| `install_dir` | `user` | user | `~/.local/bin` | Folder that `install` copies `sbxctr.sh` to |
| `aliases` | `user` | user | empty | Extra command names for `install` and `completion`, comma-separated |
| `hints` | `user` | user | `on` | Print a `hint:` line after each error and warning: `on` or `off` (see "Hints") |
| `name` | `project` | project | none, required | Project name, used for the containers (section 2, "Project name") |
| `runtime` | `project` | user, project | `podman` | Runtime of the top-level commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, and `test`: `podman` or `docker` |
| `base_repo` | `project` | user, project | `bugrasan/sandbox-container` | Git repo of `sbx-base/` (section 2, "Base source") |
| `base_ref` | `project` | user, project | `v<VERSION>` | Branch, tag, full commit hash, or full ref of `base_repo` (section 2, "Base source") |
| `stale_shadow` | `project` | user, project | `refuse` | What `up` does with a stale shadow: `refuse` or `warn` (section 4) |
| `relative_worktrees` | `project` | user, project | `on` | `up` sets `worktree.useRelativePaths` in the repos of `mnt-workspaces/`: `on` or `off` (section 2, "Relative worktrees") |
| `down_now_timeout` | `project` | user, project | `3` | Seconds per container for `down --now`, 1 to 3600 (section 7) |
| `working_dir` | `agent` | project | empty | The agent's working directory, inside `/workspaces`; empty means the image default (section 2, "Working directory") |
| `git_author` | `agent` | user, project | `none` | Git identity in the agent: `none`, `host`, or `app` (section 2, "Git identity of the agent") |
| `git_app_name`, `git_app_email` | `agent` | user, project | empty | Name and email for `git_author = "app"` |
| `base_image` | `agent` | user, project | empty | Base image for an agent build; empty means the Dockerfile default (section 7) |
| `image`, `build`, `pull_policy` | `agent`, `proxy`, `broker` | user, project | see section 7 | Image name, build folder, and pull policy of the service (section 7, "Images") |
| `proxy_timeout` | `proxy` | user, project | `60` | Seconds `up` and `start` wait for a healthy proxy, 10 to 600 |

The broker keys (`[broker]`) are in section 12.

File scope:
- A `[user]` key reads from the user file only
- `[project] name`, `[agent] working_dir`, and `[broker] gh_apps_token_repos` read only from `sbxctr.toml`
- Every other key reads from both files
- A project-only key in the user file prints `<file>:<n>: '<key>' is a project setting; put it in the sbxctr.toml of the project` and is skipped
- An environment variable overrides a key in both files; `name` and `gh_apps_token_repos` have none
- `aliases` replaces `complete_names`: `complete_names` is an unknown key, and `SBXCTR_COMPLETE_NAMES` is no longer read
- A list value such as `aliases` is one string with comma-separated items: `aliases = "sc,sbx"`

Example user file:

```toml
[user]
code_dir = "~/code"
aliases = "sc,sbx"
install_dir = "~/.local/bin"

[project]
runtime = "podman"
base_repo = "bugrasan/sandbox-container"
```

Example project file:

```toml
[project]
name = "demo"
base_ref = "v8"
runtime = "docker"

[agent]
working_dir = "/workspaces/api"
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
- A value of `code_dir`, `install_dir`, `gh_apps_key_file`, or `age_identity` that starts with `~/` (or is exactly `~`) starts at your home folder, in a config file and in the environment
- `sbxctr` parses the files and never sources them; `$`, backticks, and other shell syntax stay literal
- A missing file is fine

### Show, write, and check the files (`config`)

`config` (alias `cf`) manages both files.
Read commands default to both scopes; `gen` needs `--user` or `--project`.
Flags come after the command.

| Command | Effect |
|---|---|
| `sbxctr config show [--user\|--project]` | Print the effective values with their origin (`env`, `project`, `user`, or `default`); each key reads `<section>.<key>`, for example `project.base_ref`; the header lists the file paths and, in a project, the effective file of each base file and the base version (section 6) |
| `sbxctr config path [--user\|--project]` | Print the path of each file, labeled; with a flag, only the bare path |
| `sbxctr config keys` | Print every key once per section with its env name, files, section, default, and explanation |
| `sbxctr config gen --user` | Write the user file with every section and every key commented out, its default, and a one-line explanation; a key line starts with `#` without a blank (`#hints = "on"`), an explanation with `# `; fails if the file exists |
| `sbxctr config gen --project` | Same for the project file, with only the keys that the project file may hold; needs a project, which always has one, so add `--dry-run`, `--diff`, or `--force` |
| `sbxctr config gen --user --dry-run` | Print the template to stdout; write nothing |
| `sbxctr config gen --user --diff` | Show the file against the template as a diff (file to template); write nothing |
| `sbxctr config gen --user --force` | Replace an existing file; keep the old one as `<file>.bak-<UTC time>` |
| `sbxctr config validate [--user\|--project]` | Check the TOML files of the scope; with the project scope also the base snapshot, the shadows, the mounts, and the merged compose config (section 6) |

`config gen` creates the folder `${XDG_CONFIG_HOME:-~/.config}/sbxctr/` if it is missing.
It prints the status line `<file>  Written`; with `--force`, the line `<file>.bak-<UTC time>  Saved  backup of <file>` comes first.
`init` writes the project file with the same content as `config gen --project`.
The two bodies differ: the user body holds `[user]` and the other four sections, without the three keys that only the project file may hold.
The project body has no `[user]` section, and its line `name = "<name>"` is active.
`config gen --project` keeps the current valid name there, also with `--force`; without one, it suggests a name from the folder name.
`--dry-run`, `--diff`, and `--force` exclude each other.

### Environment variables

- The env name of a key is `SBXCTR_` plus the key in uppercase, for example `code_dir` is `SBXCTR_CODE_DIR` and `base_ref` is `SBXCTR_BASE_REF`
- A key that exists in more than one section, and the keys `enabled` and `working_dir`, add the section: `SBXCTR_AGENT_BUILD`, `SBXCTR_PROXY_PULL_POLICY`, `SBXCTR_BROKER_ENABLED`, and `SBXCTR_AGENT_WORKING_DIR`
- `image` has no `SBXCTR_` name; its variable is `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, or `SBX_BROKER_IMAGE` (section 7, "Images")
- `[project] name` and `[broker] gh_apps_token_repos` have no env name, because an exported variable would apply to every project
- `config keys` prints the env name of each key, or `none`
- `SBXI_` is the prefix of internal compose variables (`SBXI_NAME`, `SBXI_MOUNT_TARGETS`, and with the broker on `SBXI_BROKER*` and `SBXI_GH_APPS_*`); they are not config keys
- `SBX_SQUID_CONF` and the three image variables are compose variables too (sections 7 and 11); only the image variables are read from your environment

### Precedence

For a key, the first value that is set wins:
1. Command-line option, where one exists (`--code-dir`, `--base-repo`, `--base-ref`, `--install-dir`, `--aliases`, and for one broker run `--max-runtime` and `--revoke-grace`)
2. Environment variable (see above)
3. Project file, in the section of the key; only for keys whose file scope includes the project file
4. User file, in the section of the key
5. Default

- There is no section fallback: each file is read in the one section of the key
- An empty value counts as unset at every level
- `init` reads `base_repo` and `base_ref` from its options, the environment, the user file, then the default; a project file above the current folder is never read for them

### Output

Commands that change or check files print one status line per object on stdout, when its step ends, in the form of Docker Compose.
These commands are `init`, `update`, `shadow`, `keep`, `config mounts`, `config gen`, `config validate`, `install`, `completion --write`, and `doctor`; `up` prints a status line for relative worktrees and for the Git identity.
On a terminal, a status line holds a glyph, the object, a status word, and optional details:

```text
 ✔ sbx-base/   Updated   v8 -> v9
 ✔ squid.conf  Changed
 ! squid.conf  Stale     base changed since the shadow
                         hint: run 'sbxctr diff squid.conf'
```

| Glyph | Meaning | Color |
|---|---|---|
| `✔` | Done | Green |
| `-` | Skipped | None |
| `!` | Warning | Yellow |
| `✘` | Error | Red |

- The status word is a capitalized past tense or state, for example `Created`, `Exists`, `Skipped`, `Fetched`, `Up to date`, `Written`, `OK`, `Missing`, or `Error`
- The objects and the status words of one command line up in columns
- A slow step (a clone, a fetch, an image pull) first shows a working line such as ` … sbx-base/  Fetching  <repo> at <ref>`; the status line replaces it
- Colors follow the rule of diffs: only in the terminal form, on a terminal, and with `NO_COLOR` unset
- Lines are only appended; the terminal form rewrites only the working line of the current step

In a pipe or a file, the plain form prints the same lines with single spaces, no glyph, no color, and the working line as a line of its own:

```text
sbx-base/ Fetching bugrasan/sandbox-container at v9
sbx-base/ Updated v8 -> v9
squid.conf Changed
squid.conf Stale base changed since the shadow
hint: run 'sbxctr diff squid.conf'
```

`--console <form>` or `SBXCTR_CONSOLE` picks the form of all output, also of errors, warnings, and hints:
- `tty`: the terminal form, also in a pipe
- `plain`: the plain form, also on a terminal
- `auto` (default) picks one of the two: the terminal form when the stream is a terminal and `TERM` is not `dumb`, else the plain form; stdout and stderr pick for themselves
- Every command takes the option, except `help`, `dk`, `exec`, and `diff`; `completion` takes it only with `--write`; the environment variable works for all commands
- The option beats the environment variable; an invalid option value is a usage error (exit code 2), and an invalid `SBXCTR_CONSOLE` warns `SBXCTR_CONSOLE is '<v>'; using auto`
- Output of other tools, such as `docker-compose`, `podman`, and `git diff`, passes through unchanged

The terminal form is as wide as the terminal, at least 80 and at most 120 columns; the plain form has no limit:
- A cell of the status lines, `config show`, `config path`, or `config keys` that does not fit is cut and marked with `...`; a path is cut at its start, as in `.../completions/sbxctr.sh`, other text at its end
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
Only the errors about an old Bash, a missing `getopt`, and a sourced script always show their hint.
Error lines are red, warnings are orange, and hints are cyan when their stream is a terminal and `NO_COLOR` is unset.

## 2. Create a project folder (`init`)

Run `sbxctr init` from any folder; it does not need a project folder.
Version 7 has no migration: a project folder of version 6 or older is created again with `init`.

```bash
sbxctr init --repo <git URL or path>
sbxctr init --here [--name <name>] [--repo <git URL or path>]
sbxctr init --name <name> --repo <git URL or path>
sbxctr init --dir ~/work/<folder> [--name <name>] --repo <git URL or path> --base-ref v8
sbxctr init --code-dir ~/work --repo <git URL or path>
sbxctr init --repo <git URL or path> --base-repo ~/code/sandbox-container --base-ref <branch>
sbxctr init --interactive
```

| Option | Effect |
|---|---|
| `--here` | Use the current folder as the project folder; the name is `--name`, else the folder name; see "Use the current folder" |
| `--dir <path>` | New project folder at `<path>`; its parent folder must exist; the name is `--name`, else the folder name; ignores `code_dir` |
| `--name <name>` | Project name; optional, see "Derived name"; without `--here` and `--dir`, the project folder is `<code dir>/<name>` |
| `--code-dir <path>` | `<code dir>` for this run, created if missing; beats `SBXCTR_CODE_DIR` and `code_dir` in the user file |
| `--repo <url>` | Git URL or path of a repo; `init` clones it into `mnt-workspaces/<repo>/`; required without `--here` and without `--interactive` |
| `--base-repo <repo>` | Git repo of `sbx-base/` (see "Base source"); beats `SBXCTR_BASE_REPO` and `base_repo` in the user file; `init` writes it into `[project]` of `sbxctr.toml` |
| `--base-ref <ref>` | Branch, tag, or commit of `base_repo` (see "Base source"); beats `SBXCTR_BASE_REF` and `base_ref` in the user file; `init` writes it into `[project]` of `sbxctr.toml` |
| `--no-relative-worktrees` | Write `relative_worktrees = "off"` into `[project]` of `sbxctr.toml`, so `up` does not set `worktree.useRelativePaths` (see "Relative worktrees") |
| `--interactive` | Ask for a missing repo and name, show the inputs, and continue only on `y` or `yes` |

- Pass each option at most once, in any order
- `--here`, `--dir`, and `--code-dir` exclude each other; `--name` goes with each of them
- Without `--interactive`, `init` asks nothing; a missing or empty repo is a usage error (exit code 2)
- An invalid `--base-repo` or `--base-ref` is a usage error (exit code 2), checked before any change
- A value of `SBXCTR_BASE_REPO` or `SBXCTR_BASE_REF` that differs from the default is written into `sbxctr.toml` as well, so later commands use the same base
- With `--interactive`, `init` asks for the repo first, then offers the derived name as an editable default
  - it does not ask for a name with `--name`, `--dir`, or `--here`
  - it never asks for `base_repo` or `base_ref`; pass `--base-repo` and `--base-ref` for them
  - then it prints the inputs as label lines and asks `Proceed? [y/N]`; nothing changes before the answer, and any answer other than `y` or `yes` stops `init` with `aborted` (exit code 1)
  - `Clone:` names the repo and its folder, or reads `none (no --repo)` with `--here` and no repo; `Base:` names `base_repo` and `base_ref`

```text
Project folder: /home/u/code/demo
Project name:   demo
Clone:          https://github.com/acme/demo.git into mnt-workspaces/demo/
Base:           bugrasan/sandbox-container at v8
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
1. `mnt-home/` for the home mount sources (section 5), `mnt-workspaces/worktrees/` for Git worktrees, and `sbx-local/` with an empty `SHADOWS` file (section 4)
2. `.hidden` with the lines `mnt-home`, `sbx-base`, `sbx-keep`, and `sbx-local`
3. `mnt-workspaces/<repo>/`: the clone of `--repo`
4. `sbxctr.toml`, the project root marker and project config, with `[project] name`.
   After a successful clone, or when the repo folder exists already, it also sets `[agent] working_dir` to `/workspaces/<repo>`.
5. `sbx-base/`: the base snapshot, fetched with Git from `base_repo` at `base_ref` (see "Base source")

An interrupted clone leaves no `sbxctr.toml`, so you can continue with `sbxctr init --here --repo <url>` in the project folder.

`init` prints the project folder and name first, then one status line per step when the step ends (section 1, "Output").
An item that exists already gets `Exists`; without `--repo`, `mnt-workspaces/` gets `Skipped`.
The clone and the fetch show a working line first (`Cloning`, `Fetching`):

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
 ✔ sbx-local/IMAGES.lock      Created

Next steps:
  cd /home/u/code/demo
  # create the files/folders you want to share in mnt-home/, then:
  sbxctr config mounts
  sbxctr up
```

`init` looks up the digests of the published images right after the fetch and writes `sbx-local/IMAGES.lock` (section 7, "Images"); it downloads no image.
When the lookup fails, the line reads `Error`, `init` ends with exit code 1, and the hint names `sbxctr update --images` to repeat only this step.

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
├── sbx-base/        # read-only base snapshot, with images/
└── sbx-local/       # your shadows and extra files
```

A failed step that creates a folder, `.hidden`, or `sbxctr.toml` prints an `Error` line and stops `init` with exit code 1, because the later steps need its result.
A failed clone or fetch prints an `Error` line, then the last 5 lines of Git's output and a hint on stderr.
`init` continues and exits with code 1.
Git's own output stays hidden while the step works.

`Next steps:` is the only command block of `init`, and it names every step that is left.
You can paste it into a shell: commands are as they are, and text lines are `# ` comments.
Replace placeholders such as `<repo-url>` first.
For example, `sbxctr init --here` without `--repo`, with a failed fetch:

```text
Project folder: /home/u/code/demo
Project name:   demo
 ✔ mnt-home/                  Created
 ✔ mnt-workspaces/worktrees/  Created
 ✔ sbx-local/SHADOWS          Created
 ✔ .hidden                    Created
 - mnt-workspaces/            Skipped   no --repo
 ✔ sbxctr.toml                Created
 ✘ sbx-base/                  Error     ref 'v8' not found in https://github.com/bugrasan/sandbox-container.git
hint: check base_repo and base_ref in /home/u/code/demo/sbxctr.toml (or --base-repo and --base-ref of init), then run 'sbxctr update'
  # a local checkout works as well:
  # base_repo = "/path/to/sandbox-container"
  # base_ref = "<branch>"

Next steps:
  # fix base_repo or base_ref in sbxctr.toml, then:
  sbxctr update
  # clone your repos into mnt-workspaces/, for example:
  git clone -- <repo-url> mnt-workspaces/<repo>
  # optional: set the working directory of the agent container in sbxctr.toml:
  #   [agent]
  #   working_dir = "/workspaces/<repo>"
  # create the files/folders you want to share in mnt-home/, then:
  sbxctr config mounts
  sbxctr up
```

- The `sbxctr update` lines appear only after a failed fetch
- The clone and `working_dir` lines appear only without `--repo` or after a failed clone; after a failed clone they hold the real URL and folder

### Project name

`[project] name` in `sbxctr.toml` is the project name.
It names the containers, for example `<name>.agent`, and the network and the volume.

- It has at most 31 characters: lowercase letters, digits, `-`, and `_`; the first one is a letter or a digit
- `init` always writes it; a missing or invalid name is an error
- It does not depend on the folder name, so a moved, renamed, or published project keeps its name
- It has no environment variable. A variable left over in a shell would point `up` or `down` in every project at the containers of one.
- Run `sbxctr down` before you change the name; otherwise the old containers keep running under the old name

### Project names must be unique on a machine

Compose tells projects apart only by name.
If two folders used the same name, `up` in one would replace the containers of the other.
Before `sbxctr` acts on containers, it checks which folder they were started from.
Compose stores that folder as a label on each container.

- Same folder: `sbxctr` continues
- Another folder that still exists: `sbxctr` stops, and you choose another `[project] name`
- A folder that no longer exists, because you moved or renamed the project: `sbxctr` continues

A copied project folder keeps the name of the original, so give the copy its own `[project] name`.
TD-22 in `docs/tech-debt.md` lists rare cases that the check does not cover.

### Base source

Two keys in `[project]` say where `sbx-base/` comes from (`docs/spec-layout-v2.md`, SY-01 to SY-06):

| Key | Takes | Default |
|---|---|---|
| `base_repo` | `<owner>/<name>` on GitHub, an `https://` or `ssh://` URL, `git@<host>:<path>`, or a local absolute or `~/` path | `bugrasan/sandbox-container` |
| `base_ref` | A branch, a tag, a full 40-hex commit hash, or a full ref such as `refs/pull/123/head` | `v<VERSION>`, the tag of the running `sbxctr.sh` |

For example, a fork at a fixed commit:

```toml
[project]
base_repo = "git@github.com:<owner>/sandbox-container.git"
base_ref = "1ce670857bdbaa1566a59da1db37ea29563c2ca3"
```

A local `base_repo` must be a folder the agent cannot write.
`sbxctr` refuses one whose repo folder, `.git`, gitdir, or commondir lies in `mnt-workspaces/` or `mnt-home/`.
Use a plain clone or `git worktree` outside the project; avoid `git-new-workdir` copies and symlinks inside `.git`.
A full commit hash as `base_ref` keeps the agent from changing what the fetch installs (`docs/threat-model.md`, TD-21 in `docs/tech-debt.md`).

- Both keys are allowed in the user file and in `sbxctr.toml`; `init --base-repo` and `--base-ref` write them into `sbxctr.toml`
- A partial commit hash is refused: `base_ref '<v>' looks like a partial commit hash; use the full 40-character hash`
- `http://`, `git://`, and `file://` URLs are refused
- A local path inside, equal to, or containing the project's `mnt-workspaces/` or `mnt-home/` is refused, because the agent can write there: `base_repo <path> is writable by the agent`
- The fetch resolves `base_ref` with `git ls-remote`: a branch first, then a tag, then a full ref; a 40-hex value is used as the commit
- It fetches that commit with `git fetch --depth 1` and copies the files of the repo folder `sbx-base/` and the tree `images/` into the project's `sbx-base/`
- A local repo counts only its committed content, so commit a change before you fetch it; a local commit is enough
- `sbx-base/MANIFEST` records the base version, the repo URL, `base_ref` as written, the fetched commit, and the sha256 of each file
- The base version is the tag for a tag, `<branch>+<short sha>` for a branch, and `<short sha>` for a commit hash
- `update` resolves a branch again, so it follows the branch; a tag or a commit hash gets the same snapshot again
- Every fetch builds the new snapshot in a temporary folder inside the project and only then replaces `sbx-base/`; an error leaves `sbx-base/` as it was
- A commit without base files fails: `base snapshot check failed: no base files in <repo> at <ref>`
- After a fetch, the files in `sbx-base/` are read-only; change them through shadows (section 4)
- The default `base_ref` names a release tag, so a dev build of `sbxctr.sh` fails with `ref 'v<VERSION>' not found in <url>` until that release exists; set `base_ref`, for example to a branch

Fetch errors name the repo and the ref, and print this hint block:

```text
hint: check base_repo and base_ref in <root>/sbxctr.toml (or --base-repo and --base-ref of init), then run 'sbxctr update'
  # a local checkout works as well:
  # base_repo = "/path/to/sandbox-container"
  # base_ref = "<branch>"
```

### Use the current folder (`init --here`)

`init --here` turns the current folder into a project folder:

```bash
cd <project folder>
sbxctr init --here [--name <name>] [--repo <git URL or path>]
```

- The name is `--name`, else the folder name (see "Derived name")
- `init --here` refuses when `sbxctr.toml` exists, and changes nothing; a leftover `.sbxctr` or `sbxctr.conf` does not count
- It creates only what is missing and keeps the rest: `mnt-home/`, `mnt-workspaces/worktrees/`, `sbx-local/SHADOWS`, `.hidden`, the clone `mnt-workspaces/<repo>/` (only with `--repo`), `sbxctr.toml`, and `sbx-base/` (kept when it holds `MANIFEST`)
- It stops before any change when `mnt-home`, `mnt-workspaces`, `mnt-workspaces/worktrees`, or `sbx-local` exists but is not a folder: `<dir>/<item> exists and is not a folder`
- It stops before any change when `sbx-base` exists without `MANIFEST`: `<dir>/sbx-base exists without MANIFEST; move it away first`
- It prints a status line per item: `Created` for a new item, `Exists` for a kept one, and `mnt-workspaces/  Skipped  no --repo` without `--repo`
- Without `--repo`, its next steps show how to clone a repo and set `[agent] working_dir`
- `--base-repo`, `--base-ref`, `--no-relative-worktrees`, and `--interactive` work as for a new folder; `--interactive` shows `Clone:` with `none (no --repo)` without `--repo` and asks `Proceed? [y/N]` before any change
- Its next steps have no `cd` line, since you are in the project folder already

### Relative worktrees

With `worktree.useRelativePaths` set to `true`, Git links worktrees with relative paths ([git-worktree](https://git-scm.com/docs/git-worktree)).
Relative links resolve on the host and in the container, because `mnt-workspaces/` is mounted as a whole at `/workspaces`: the repos and `worktrees/` keep their places on both sides.
With absolute links, the host paths do not exist in the container:
- Git fails inside a worktree in the container
- Git in the container sees the host worktrees as deleted, so `git worktree prune` or automatic cleanup there removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))

`up` sets the value for you, inside the agent, after the agent has started.
It does so for each folder `mnt-workspaces/<repo>/` (except `worktrees`) that holds `.git` and lacks the setting, and prints the status line `✔ mnt-workspaces/<repo>/  Set  worktree.useRelativePaths`.
So a repo that you clone into `mnt-workspaces/` later gets it at the next `up`; it appears at `/workspaces/<repo>` with no compose change.
`init` never sets the value itself.

Relative links need Git 2.48 or later on the host and in the agent image, because older Git refuses a repo with the setting.
`init` checks the Git version of the machine it runs on and prints the warning line `! git  Outdated  <version> is older than 2.48; ...` below 2.48.
With a host Git older than 2.48, `up` sets nothing and warns once: `warning: host git <v> is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container`.
`pm up` also checks the Git version in the agent image.
A failed `git config` in the agent is a warning; no warning changes the exit code.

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

`[agent] git_author` says which `user.name` and `user.email` the agent uses for commits, with or without the broker:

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

1. Install Podman 6.2 or later and `docker-compose`, and enable Podman's API socket.
   Many distributions ship an older Podman (Ubuntu 26.04 has 5.7.0); Homebrew has a newer one.
   `sbxctr doctor` checks the version.
   ```bash
   systemctl --user start podman.socket
   export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
   ```
   `sbxctr pm` starts the socket and sets `DOCKER_HOST` itself; you need the export only for manual `docker-compose` calls.
2. Stop Podman from copying host proxy variables into containers.
   Add to `~/.config/containers/containers.conf`:
   ```toml
   [containers]
   http_proxy = false
   ```

Host setup notes:
- Debian's `podman` package only recommends `uidmap`, so `apt-get install --no-install-recommends podman` skips it and rootless Podman fails with `newuidmap: executable file not found`; install `uidmap` as well
- Without a user D-Bus session, `podman build` fails at the first `RUN` with `sd-bus call: Interactive authentication required`. To fix it, install `dbus-user-session`, run `systemctl --user enable --now dbus.socket`, and set `DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/<uid>/bus`.

## 4. Base files and shadows

`sbx-base/` holds the base files of the sandbox.
It is a read-only snapshot of the repo folders `sbx-base/` and `images/` at one commit of `base_repo` (section 2, "Base source"), and `update` replaces it as a whole.
`sbx-base/MANIFEST` records the base version, the source, the ref, the commit, and the sha256 of each file.
Never edit a file in `sbx-base/`; `config validate` reports it as `sbx-base/<f> was edited (hash differs from MANIFEST)`.

| Base file | Use |
|---|---|
| `compose.yaml` | The services `socket`, `proxy`, and `agent` |
| `compose.podman.yaml` | Override for rootless Podman: maps UID 1000 to your user |
| `compose.broker.yaml` | Override for the token broker; used only with `[broker] enabled = "on"` (section 12) |
| `compose.mounts.yaml` | Home mounts of the agent (section 5) |
| `squid.conf` | Egress allowlist of the proxy, mounted read-only (section 9) |
| `acceptance.sh` | Acceptance tests that `test` runs |
| `images/<image>/` | Build trees of the images; not a base file, never shadowed (section 7, "Local builds") |

To change a base file, shadow it: a regular file `sbx-local/<f>` replaces `sbx-base/<f>` as a whole, with no merge.
This works like `/etc/` and `/usr/lib/` in systemd (AD-54 in `docs/arch-decisions.md`).
The file that applies is the effective file; `config show` lists it for each base file.

| Command | Effect |
|---|---|
| `sbxctr shadow <f>` | Copy `sbx-base/<f>` to `sbx-local/<f>` and to `sbx-local/.ancestor/<f>`, and add a record to `sbx-local/SHADOWS`; prints the status line `<f>  Shadowed  sbx-local/<f>` and the next steps |
| `sbxctr diff <f>` | Print a 3-way merge of `sbx-local/<f>`, its ancestor, and the current `sbx-base/<f>`; exit code 0 when the merge is clean, 1 when it has conflicts; writes nothing |
| `sbxctr shadow --ack <f>` | Accept the current `sbx-base/<f>` as the new ancestor; `sbx-local/<f>` is not touched; prints the status line `<f>  Acknowledged  <version>` |

- `<f>` is a file name in `sbx-base/`, without a folder; `MANIFEST`, `SHADOWS`, `IMAGES.lock`, `.ancestor`, and `images` are reserved
- `shadow` refuses when `sbx-local/<f>` exists: `sbx-local/<f> exists`; edit that file, or run `sbxctr shadow --ack <f>` after an update
- The ancestor is the base file at the time of the shadow or the last `--ack`; `SHADOWS` records its source, commit, and sha256
- `diff` reads only local files, so it works offline
- `config mounts` shadows `compose.mounts.yaml` itself when needed (section 5)
- Other files and folders in `sbx-local/` are extra files; `sbxctr` ignores them
- A file `sbx-local/<f>` with the name of a base file but no record in `SHADOWS` is an error in `config validate` and `up`, because it could never be reported as stale: `sbx-local/<f> overrides the base without a SHADOWS record; remove it, or move it away, run 'sbxctr shadow <f>', and copy your changes back`
- To drop a shadow, delete `sbx-local/<f>`, its line in `sbx-local/SHADOWS`, and `sbx-local/.ancestor/<f>`; with only the file deleted, the base file applies, and `config validate` prints the warning line `! sbx-local/<f>  Missing  listed in SHADOWS; the base file applies`

### Stale shadows

A shadow is stale when its base file changed since the shadow or the last `--ack`, or when the base no longer has the file.
`update` and `config validate` print a warning line for each stale shadow: `! <f>  Stale  base changed since the shadow`, with the hint `run 'sbxctr diff <f>'`.
The key `[project] stale_shadow` decides what `up` does:

| Value | `up` does |
|---|---|
| `refuse` (default) | Prints `stale shadow: <f> (base changed since the shadow)` for each one with the steps below as its hint, then starts nothing (exit code 1) |
| `warn` | Prints `warning: stale shadow: <f>` for each one, with the hint `run 'sbxctr diff <f>'`, and starts |

`up --unsafe` does not skip this check.

To bring a stale shadow up to date:
1. Run `sbxctr diff <f>` and read the merge.
   A conflict block shows your lines (`sbx-local/<f>`), the ancestor, and the new base (`sbx-base/<f>`), with Git's conflict markers.
   A removed base file compares as an empty file.
2. Merge the changes of the base into `sbx-local/<f>` by hand.
   When `diff` exits with code 0, its output is the merged file: save it to a file outside `sbx-local/` first, check it, then move it over `sbx-local/<f>`.
3. Run `sbxctr shadow --ack <f>`.
   When the base no longer has `<f>`, `--ack` removes the record and the ancestor, and `sbx-local/<f>` stays as an extra file (`! <f>  Extra  no longer in the base`).
4. Run `sbxctr config validate`, then apply the change: `sbxctr proxy-restart` for `squid.conf`, `sbxctr up` for a compose file.

`config gen --diff` and `config mounts --diff` print a unified diff: `-` lines come from your current file and `+` lines from the new result.
A missing file compares as empty, so the whole result shows as `+` lines.
`sbxctr` colors diff lines only when its output is a terminal and `NO_COLOR` is unset; a pipe, a file, or an empty `NO_COLOR=` gives plain `diff -u` output.
A backup that `--force` writes is named `<file>.bak-<UTC time>`, for example `sbx-local/compose.mounts.yaml.bak-20260101T120000Z`; a second backup in the same second gets `-1`, and no backup is overwritten.

## 5. Home mounts

Files and folders in `<project folder>/mnt-home/` survive container rebuilds, for example agent sessions and caches.
Other files in `~/` of the container survive `stop` and `start`, but not `down`; `keep` saves a copy of them (see "Keep files of a container").
`mnt-home/` starts empty; create or copy each entry you need, for example `mnt-home/.claude/` and `mnt-home/.claude.json`.
Only entries listed in the effective `compose.mounts.yaml` are mounted.
`sbx-base/compose.mounts.yaml` lists common entries as comments; `config mounts` shadows it to `sbx-local/compose.mounts.yaml` and enables the lines whose source exists.
The generated `sbxctr.toml` has no `mounts` key; mount entries live in `sbx-local/compose.mounts.yaml`.
Some lines mount only a deeper path, for example `.config/gh` and `.cache/uv`, so the rest of `~/.config` and `~/.cache` stays in the container.

`compose.mounts.yaml` is a compose override file.
Each mount is one line in short syntax:

```yaml
services:
  agent:
    volumes:
      - "../mnt-home/.claude:/home/vscode/.claude"
      # - "../mnt-home/.copilot:/home/vscode/.copilot"
      - "../mnt-home/.cache/uv:/home/vscode/.cache/uv"
```

Maintain the list with `config mounts`; it writes only `sbx-local/compose.mounts.yaml`.
Its candidates are the top-level entries of `mnt-home/`, files and folders, dotfiles included.
It skips symlinks and names with `:`, `"`, `\`, or a line break, with a warning.

| Command | Effect |
|---|---|
| `sbxctr config mounts` | Ask what to do with each top-level source in `mnt-home/`; `a` adds it, `K` keeps its current mount setting, `r` removes its mount entry. `r` never deletes the source. |
| `sbxctr config mounts --update` | Same interactive merge; keep your lines, comments, and order; disable entries whose source is gone; creates the shadow when missing |
| `sbxctr config mounts --add-all` | Add or enable every source in `mnt-home/` without prompting |
| `sbxctr config mounts --remove-all` | Remove all recognized mount entries without deleting sources in `mnt-home/` |
| `sbxctr config mounts --force` | Write the file again from `sbx-base/compose.mounts.yaml` plus selected candidates; save the old one as `sbx-local/compose.mounts.yaml.bak-<UTC time>` |
| `sbxctr config mounts --diff` | Show the change as a diff; write nothing; by default previews selecting all candidates |

`--add-all` and `--remove-all` exclude each other. When candidates exist, a non-terminal run must choose one; `--diff` previews the add-all result unless one of the bulk options is supplied. Combine `--diff` with `--force`, `--update`, `--add-all`, or `--remove-all` to preview that result.
For each selected candidate, `--force` and `--update` uncomment a commented entry line with the same source, else they append a new line.
If the commented lines list only deeper paths of a candidate, for example `.config/gh` for `.config`, they enable each such line whose source exists and add no line for the candidate.
If none of these sources exists, they warn `skipping <candidate>` and add nothing; create one of them in `mnt-home/` or add a line by hand.
`--update` works line by line and prints a status line per changed entry:
- An active entry whose source is gone becomes a comment (`<source>  Disabled`)
- A candidate with a commented entry line is uncommented (`<source>  Enabled`); deeper commented lines such as `.config/gh` work as described above
- Another new candidate gets a new line after the last entry line (`<source>  Added`)
- Last, it prints `compose.mounts.yaml  Written  <n> mounts`; when it shadowed the file first, a `compose.mounts.yaml  Shadowed  sbx-local/compose.mounts.yaml` line comes before the others
- A candidate counts as listed when it equals, contains, or lies inside the source of an active entry: `--update` does not add `.cache` when `.cache/uv` is listed
- `--force` and `--update` exclude each other

`sbx-local/compose.mounts.yaml` is a shadow: when an `update` changes `sbx-base/compose.mounts.yaml`, merge the change as described in section 4, "Stale shadows".

Rules for entry lines:
- Paths are relative to the folder of the first compose file, `sbx-base/` or `sbx-local/`; `../mnt-home` is the project's `mnt-home/` folder in both cases
- A deeper entry mounts only part of a folder: `.cache/uv` mounts `~/.cache/uv`, and the rest of `~/.cache` stays in the container
- An optional mode suffix is allowed: `ro`, `rw`, `z`, or `Z`, comma-separated, for example `:ro` or `:ro,z`
- A trailing comment is allowed, for example `- "../mnt-home/.cache:/home/vscode/.cache"  # build caches`
- The source must exist; otherwise the engine would create an empty folder
- Sources and the folders above them under `mnt-home/` must not be symlinks
- Sources and targets must not be empty or absolute, contain `..` or `\`, repeat, or nest in each other
- `~/` itself is never a mount
- `sbxctr` checks only one-line entries of this form; it warns about other lines ("line not checked"), and compose applies them unchecked
- In other lines, for example long syntax, `sbxctr` still finds `../mnt-home/<path>` and `/home/vscode/<path>`: `--update` adds no duplicate of such a source, and a target that repeats or nests with another target is an error

Warnings:
- Mounting `.local` or `.config` hides the files of the image in that folder, for example herdr and `hc` in `~/.local/bin` and `~/.config/herdr/config.toml` (see `.devcontainer/base/devcontainer.json` in `bugrasan/devcontainer-base-ai`); mount a deeper path instead
- Entries may hold credentials or tokens; protecting them is your responsibility

### Keep files of a container (`keep`)

Files that no mount covers are lost with `down`, and with an `up` that recreates the container.
`keep` copies such files and folders to a new folder in `sbx-keep/` of the project, under their path in the container:

```bash
sbxctr keep ~/.copilot .config/foo       # the agent's /home/vscode/.copilot and /home/vscode/.config/foo
sbxctr keep /opt/tool                    # an absolute path in the agent
sbxctr keep --service proxy /tmp/log     # a file of the proxy
```

The copy of the first path is `sbx-keep/agent.<yyyymmdd-hhmmss>/home/vscode/.copilot`; all paths of one run share the folder.

- `~/<p>` and `<p>` mean `/home/vscode/<p>` in the agent, never a file on the host or in the current folder; `proxy` and `broker` take only absolute paths
- `--service` works as in `exec` (section 8)
- `--force` is needed for `~`, `.config`, `.local`, `.local/bin`, and `.cache`, because they also hold files of the image; better name a deeper path
- A path that is mounted, lies in a mount, or contains one is refused, also with `--force`: the files of a mounted host folder are on the host already
- A symlink that you name is copied as the content of its target; symlinks inside a folder stay symlinks
- When one copy fails, the command keeps none of them
- It never stops, starts, or changes a container, `mnt-home/`, or the mounts file, and it needs Podman

For a consistent copy, stop the containers first; `keep` works with a stopped container and only warns about a running one:

```bash
sbxctr stop
sbxctr keep ~/.copilot
sbxctr start
```

Do not stop the containers for a file in `/tmp` of `proxy` or `broker`: stopping deletes it.

To mount a copy, follow the next steps that `keep` prints for paths in the agent's home folder:
1. Copy it from `sbx-keep/` to the same path in `mnt-home/`.
   When something exists there, or a folder above it is a symlink, `keep` prints a comment instead of the `cp` command: move that away first, because `cp` could write through a symlink that the agent planted.
2. For a path with more than one component, such as `.config/foo` or `.local/share/foo`, add the printed line to `sbx-local/compose.mounts.yaml` by hand.
   Do this before you run `config mounts`, which would add all of `.local` and hide files of the image, and which adds no line for `.config/foo`.
3. For a top-level entry, such as `.copilot`, run `sbxctr config mounts`.
4. Run `sbxctr up`; it recreates the agent with the new mounts.

The prepared line for `.config/gh` in `compose.mounts.yaml` ends in `:ro`, so the agent cannot change that folder; the line that `keep` prints has no `:ro`.

A copy can hold credentials, for example the login of an agent, and a copy of the broker's `/tmp` can hold a live GitHub token.
`sbx-keep/` has mode `0700` and is never mounted; `sbxctr` never deletes a copy, so delete the ones you no longer need.

## 6. Check the configuration (`config validate`, `config show`)

`sbxctr config validate` checks, in this order, and prints status lines (section 1, "Output"): one line with `✘` for each error and one with `!` for each warning.
When no error is found, the config files, the local files (base, shadows, keys, and mounts), and the broker settings each print one `OK` line:
- the TOML files (`config.toml` and, in a project, `sbxctr.toml`): `<file>  OK`, `<file>  Skipped  not found`, or one `<file>:<line>  Error  <text>` line per problem; several unknown sections or keys are one line `<file>  Error  <text>`
- `sbx-base/` against `MANIFEST`: an edited, missing, or unlisted file is an error, and so is a `MANIFEST` format that this `sbxctr.sh` does not support
- the version of `sbx-base/` against the version of `sbxctr` (`Outdated`, a warning; see "Update the sandbox")
- `sbx-local/SHADOWS` against `sbx-local/.ancestor/`, a shadow whose file is missing (`Missing`, a warning), and an override of a base file without a record (an error; section 4)
- stale shadows, as warnings (`Stale`)
- the keys `[project] name`, `base_repo`, `base_ref`, and `stale_shadow`, the image keys, `sbx-local/IMAGES.lock`, `[agent] working_dir` with its host folder in `mnt-workspaces/`, and `git_author`
- a missing name or email for `git_author`, as a warning (`git identity  Warning`), unless you mount your own Git config
- every mount entry of the effective `compose.mounts.yaml` and the sources in `mnt-home/`, then the relative worktree setting of each repo in `mnt-workspaces/` (`Missing`, a warning)
- then it prints `local files  OK  <n> mounts, <k> shadows` when these checks pass
- last, the start checks of `up` (`broker settings  OK` with the broker on) and the invariant checks on the merged compose config (section 7, "Invariant checks")
- it exits with code 1 when it printed an `Error` line; warnings never change the exit code
- a hint with the fix follows each `✘` and `!` line (section 1, "Hints")
- `--user` or `--project` limits it to one scope; `--user` needs no project and reads no project files; with `--project` it also reads `[broker] enabled` from the user file
- it prints a `Warning` line when the broker is on and a mount target is `.config`, `.config/gh`, or below it (personal `gh` credentials would bypass the broker)

The subject of an error line names the step: a TOML file, `sbx-base/`, `sbx-local/`, `settings`, `compose.mounts.yaml`, or `invariants`.
For example, with no user file, a stale shadow, and a missing working folder (exit code 1):

```text
 - /home/u/.config/sbxctr/config.toml  Skipped  not found
 ✔ /home/u/code/demo/sbxctr.toml       OK
 ! squid.conf                          Stale    base changed since the shadow
                                                hint: run 'sbxctr diff squid.conf'
 ✘ settings                            Error    mnt-workspaces/demo missing
                                                hint: clone the repo there, or set [agent] working_dir in sbxctr.toml
```

`pm up` runs the same checks and starts nothing on errors.

`sbxctr config show` prints the paths of both TOML files and, in a project, one line per base file with its effective file, then the base version; for example (shortened):

```text
compose.yaml:        sbx-base/compose.yaml
compose.mounts.yaml: sbx-local/compose.mounts.yaml   [shadow]
squid.conf:          sbx-local/squid.conf   [shadow, stale]
base:                v8 (https://github.com/bugrasan/sandbox-container.git, 1a2b3c4)
```

A file in `sbx-local/` without a record shows as `[override, untracked]`.
Then it prints a table of every key as `<section>.<key>`, for example `agent.working_dir`, with its effective value and origin (`env`, `project`, `user`, or `default`).
`--user` or `--project` lists only the keys set in that file.
Without a flag it reads the project file first, then the user file, then the default; with a flag, only that file (then the default).
It writes nothing.

## 7. Run on Podman (`pm`)

| Command | Effect |
|---|---|
| `sbxctr pm build [--pull]` | Build the services that have a `build` key (see "Local builds"); `--pull` pulls newer base images |
| `sbxctr pm up` | Run the `config validate` checks, the stale shadow check, and the invariant checks, start all services, set relative worktrees and the Git identity in the agent, then check Git in the agent; compose pulls an image by its `pull_policy` |
| `sbxctr pm up --build` | Build the services that have a `build` key, then start; without one it is a usage error |
| `sbxctr pm up --unsafe` | Start despite failed invariant checks (see "Invariant checks") |
| `sbxctr pm up --max-runtime=<duration> --revoke-grace=<seconds>` | With the broker on, set the broker run time or the revoke grace for this run only (section 12); both options are optional |
| `sbxctr pm ps` | List all services; `socket` exits with code 0; IMAGE shows at most 36 characters, `podman ps -a` shows all |
| `sbxctr pm stop` | Stop the containers; keep them, the network, and the socket volume (`compose stop`) |
| `sbxctr pm start` | Start the stopped containers again (`compose start`); no mount checks, no build |
| `sbxctr pm down` | Stop and remove everything, including the socket volume (`down -v`) |
| `sbxctr pm down --now` | Like `pm down`, but `docker-compose down -v --timeout <n>` with `n` = `down_now_timeout` (default 3 s per container, not a total limit); the timeout replaces the stop grace periods, including the broker's, so a container can be killed before it finishes |
| `sbxctr pm proxy-restart` | Check the effective `squid.conf` with Squid in the proxy image, then recreate only the proxy |
| `sbxctr pm broker-restart [--max-runtime=<duration>] [--revoke-grace=<seconds>]` | Only with the broker on: recreate the token broker and load the key again; the options apply to this broker run only (section 12) |
| `sbxctr pm broker-check` | Only with the broker on: report the broker state and test the token and `gh` in the agent; changes nothing (section 12) |
| `sbxctr pm test` | Run the effective `acceptance.sh` with `bash`; expect no `FAIL` lines; `SKIP` and `WARN` are informational |

- Every `pm` command needs `sbx-base/` with `MANIFEST`; without it, the command stops with `<root>/sbx-base missing` and the hint `run 'sbxctr update --base'`
- Every `pm` command needs a valid `[project] name`, and all except `pm ps` stop when another folder uses that name (section 2, "Project names must be unique on a machine")
- `pm up` and `pm start` stop when `[agent] working_dir` is set and its host folder is missing (section 2, "Working directory")
- After the start, `pm up` sets `worktree.useRelativePaths` in the repos of `mnt-workspaces/` (section 2, "Relative worktrees") and the Git identity (section 2, "Git identity of the agent")
- It also runs `git --version` in the agent, and warns below 2.48; the warnings never change its exit code
- `pm test` prints `SKIP AT-L1` when `[agent] working_dir` is not set.
  `AT-20` checks who owns a new file of the agent on the host, and deletes the file itself.
- `pm stop` and `pm start` suit a pause: the containers, their writable layers, and the `egress` volume stay
- `pm start` starts existing containers only; after `pm down`, or after a change of a compose file or a shadow that needs new containers, run `pm up`
- `pm down` deletes the containers and the volume; the next `pm up` creates them again
- `squid.conf` sets `shutdown_lifetime 15 seconds` (Squid's default is 30), so `pm stop` and `pm down` take about 16 seconds for Squid, plus the other services; active connections can be cut when the 15 seconds end, and the proxy `stop_grace_period` (45 s) stays above the lifetime
- With a broker container present, `pm down --now` prints `warning: down --now can stop the broker before it revokes its token` and still runs
- With the broker on, `pm up`, `pm start`, `pm broker-restart`, `pm stop`, and `pm down` take one lock per project; a second one of these commands fails with a message while the first runs (section 12)

With the broker on (section 12), `pm up` and `pm start` also start the token broker, wait until it serves a token, and ask for its key on the host terminal when it needs one; `pm start` and `pm broker-restart` take the same two options as `pm up`.

The first `pm up` pulls the images and can take minutes; see "Troubleshooting".

`sbxctr pm` runs from the project folder and exports these variables for compose:
- `SBXI_NAME=<name>`, the value of `[project] name`
- `COMPOSE_FILE`: the effective `compose.yaml`, `compose.podman.yaml`, `compose.broker.yaml` (only with the broker on), and `compose.mounts.yaml`, then the generated override (see "Images"), in this order, as absolute paths joined by `:`
- `SBX_SQUID_CONF`: the absolute path of the effective `squid.conf`
- `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, and `SBX_BROKER_IMAGE`, as "Images" resolves them
- `DOCKER_BUILDKIT=0`, so builds use the classic builder (see "Local builds")
- With the broker on: `SBXI_GH_APPS_CLIENT_ID`, `SBXI_GH_APPS_INSTALLATION_ID`, `SBXI_GH_APPS_TOKEN_REPOS`, `SBXI_GH_APPS_TOKEN_PERMS_JSON`, `SBXI_BROKER_REFRESH`, `SBXI_BROKER_MAX_RUNTIME`, `SBXI_BROKER_KEY_TIMEOUT`, and `SBXI_BROKER_REVOKE_GRACE` (section 12)
- `AGENT_UID=1000` and `AGENT_GID=1000`
- `DOCKER_HOST` for the Podman socket
- For `pm test`: `SBXI_MOUNT_TARGETS`, the container targets of the mount entries, one per line, and `SBX_WORKING_DIR`, the value of `[agent] working_dir` (empty when unset)
- it unsets `COMPOSE_PROJECT_NAME`, which would override the project name

### Images

By default, the sandbox runs the images that CI builds from `images/<image>/` and publishes to GitHub Container Registry (GHCR):

| Variable | Service | Default in the compose file |
|---|---|---|
| `SBX_AGENT_IMAGE` | `agent` | `ghcr.io/bugrasan/sbx-agent:1` |
| `SBX_PROXY_IMAGE` | `proxy` | `ghcr.io/bugrasan/sbx-proxy:1` |
| `SBX_BROKER_IMAGE` | `broker` | `ghcr.io/bugrasan/sbx-broker:1` |

- Each image has its own version `X.Y.Z` in `images/<image>/VERSION`; the compose files name only the major tag, such as `:1`
- CI publishes `:X.Y.Z`, `:X.Y`, `:X`, and an immutable dated tag `:X.Y.Z-<yyyymmdd>.<run number>.<run attempt>`, and rebuilds every image once a week, so a major tag moves
- The `socket` service always runs `docker.io/library/debian:trixie-slim`; it has no section and no image keys

Each of the sections `[agent]`, `[proxy]`, and `[broker]` takes three fields of the [Compose spec](https://github.com/compose-spec/compose-spec/blob/main/spec.md) for its service:

| Key | Value | Default |
|---|---|---|
| `image` | The image name, remote (`ghcr.io/...`) or local (`localhost/...`) | The published image above |
| `build` | A folder that holds a `Dockerfile`, relative to the project root or absolute; set, the service is built (see "Local builds") | empty |
| `pull_policy` | `always`, `never`, `missing`, `build`, `daily`, `weekly`, or `every_<duration>` | `missing` |

- An invalid `pull_policy` stops the command: `[<section>] pull_policy '<v>' is invalid; use always, never, missing, build, daily, weekly, or every_<duration>`
- The env names are `SBXCTR_AGENT_BUILD`, `SBXCTR_AGENT_PULL_POLICY`, and so on for each section; `image` has the variable of the table above

For example, a fork's proxy image, pulled once a day:

```toml
[proxy]
image = "ghcr.io/<owner>/sbx-proxy:1"
pull_policy = "daily"
```

Such a `pull_policy` follows a moving tag, so the image lock does not hold this service (see "Image lock").

For each service, the first match wins:
1. The variable of the table above, set in the environment of `sbxctr` and not empty; it ignores `build` and the lock
2. With `build` set: `image`, else `localhost/sbx-<image>:<name>-<version>` (see "Local builds"); the lock does not apply
3. Without `build`: `image`, else the published default; a matching record of `sbx-local/IMAGES.lock` replaces it with the pinned digest

`sbxctr` passes the result to Compose in a generated override file, the last file of `COMPOSE_FILE`.
It sets `image` and `pull_policy` of each service, and `build` of each service with a `build` key; the broker is in it only with the broker on.
It also sets the `working_dir` of the agent when `[agent] working_dir` is set.
The file lives in a temporary folder for the run of one command.

#### Image lock

`sbx-local/IMAGES.lock` pins the images to their digests, so a moved tag does not change the project.
`init` writes it, and `sbxctr update` changes it after a question (section "Update the sandbox").

- One record per image: `<variable><TAB><reference><TAB><repo>@sha256:<digest>`
- For the published images, `<reference>` names the version in `sbx-base/images/<image>/VERSION`, for example `ghcr.io/bugrasan/sbx-proxy:1.1.0`; with the `image` key, it is that image
- The broker image is locked also while the broker is off
- Not locked: a service with `build`, a `localhost/` image, an `image` that already has a digest, an image from a `SBX_<IMAGE>_IMAGE` variable, a service with the `pull_policy` `always`, `daily`, `weekly`, or `every_<duration>`, and the `socket` image
- `up` uses the locked digest, downloads it only when it is missing, and recreates a service only when its image or its configuration changed
- When the base names another image version than the lock, `up` warns and still uses the locked image; run `sbxctr update --images`
- When you change the `image` key, `up` warns `IMAGES.lock pins <old reference>, not <reference>` and uses the new image without a digest until you run `sbxctr update --images`
- A line that is not a comment, not empty, and not three tab-separated fields of this form is an error in `up` and `config validate`: `sbx-local/IMAGES.lock:<n>: malformed record`
- A project without a lock, for example one from version 8, uses the major tag such as `:1` until you accept the question of `sbxctr update`; `up` then does not notice newer images, because `pull_policy` is `missing`
- Only the newest version of each image gets the weekly rebuild; a lock on an older version gets no more security updates until you run `sbxctr update`

A new image, for example one that a fork publishes to `ghcr.io/<owner>/sbx-<image>` for the first time, is not public until the owner of the package sets it.
After its first CI run, the owner opens the package settings in GHCR and sets the visibility to public; until then, `init`, `update`, and `up` cannot read it without a login.

### Local builds (`build`)

A service builds when its `build` key is set:

| `build` | Builds |
|---|---|
| `sbx-base/images/<image>` | The image of the fetched base, from the same files as CI |
| `sbx-local/images/<image>` | A custom image (see "Custom images") |

`<image>` is `agent`, `proxy`, or `broker`.

| Command | Effect |
|---|---|
| `sbxctr build` | Run `docker-compose build` for the services with a `build` key |
| `sbxctr build --pull` | The same, and pull newer base images |
| `sbxctr up --build` | Build, then start |

- The Dockerfile is `<build>/Dockerfile`; without it, the command stops with `<build>/Dockerfile missing`
- The build context is the `build` folder; for a folder below `sbx-base/images/` it is `sbx-base/`, because those Dockerfiles copy `images/broker/...`
- Without `image`, the tag is `localhost/sbx-<image>:<name>-<version>`; `<version>` is the first line of `VERSION` in the `build` folder, or `custom` without that file; so two projects with different names never share a local image
- The agent build gets the build arguments `AGENT_UID=1000`, `AGENT_GID=1000`, and `BASE_IMAGE` when `[agent] base_image` is set
- With the Podman runtime, `sbxctr` exports `DOCKER_BUILDKIT=0`: Compose's built-in BuildKit cannot see images in Podman's local storage, while the classic builder uses Podman's build API
- The broker builds only with the broker on
- Without a service with `build`, `build` and `up --build` stop with `nothing to build; the images are published ones` (exit code 2); the hint names `sbxctr update` for newer images

To build the images of the fetched base, for example to test a change of the repo before a release:

```toml
[project]
base_repo = "~/code/sandbox-container"
base_ref = "<branch>"

[agent]
build = "sbx-base/images/agent"

[proxy]
build = "sbx-base/images/proxy"
```

Commit the change in the checkout, then run `sbxctr update` to fetch it, `sbxctr build` to build its images, and `sbxctr up`.
The checkout must not lie inside `mnt-workspaces/` or `mnt-home/` of the project (section 2, "Base source").

### Custom images

A custom image replaces one published image for one project, with no shadowed compose file:
1. Create `sbx-local/images/<image>/Dockerfile`; `<image>` is `agent`, `proxy`, or `broker`.
   The build context is that folder, so a copy of the repo's `images/agent/Dockerfile` does not find `images/broker/gh-token-client`; build on top of the published image instead, for example:
   ```dockerfile
   FROM ghcr.io/bugrasan/sbx-agent:1
   USER root
   RUN apt-get update \
       && apt-get install -y --no-install-recommends <package> \
       && rm -rf /var/lib/apt/lists/*
   USER vscode
   ```
2. Optional: write a version such as `1.0.0` into `sbx-local/images/<image>/VERSION`; the tag is then `localhost/sbx-<image>:<name>-1.0.0`, else `localhost/sbx-<image>:<name>-custom`.
3. Set `build = "sbx-local/images/<image>"` in the section of the image in `sbxctr.toml`, for example `[agent]`.
4. Run `sbxctr build`, then `sbxctr up`.

The key `[agent] base_image` (user or project file) sets the build argument `BASE_IMAGE` of an agent build.
`images/agent/Dockerfile` starts with `ARG BASE_IMAGE=ghcr.io/bugrasan/devcontainer-base-ai/base:latest` and `FROM ${BASE_IMAGE}`, so `base_image` picks another base for `build = "sbx-base/images/agent"`; a custom Dockerfile uses it only if it declares `ARG BASE_IMAGE`.
Only a build reads `base_image`.

### Invariant checks

A shadowed compose file can weaken the isolation of the agent.
`up` and `config validate` therefore run `docker-compose config --format json` on the effective compose files and check with `jq`:
- `agent` has `network_mode: none`
- the `cap_drop` of `agent` contains `ALL`
- the `cap_add` of `agent` is missing or empty
- no bind mount of `agent` has a source inside `sbx-base/` or `sbx-local/`, or a source that contains them or `sbxctr.toml`
- no bind mount of `agent` has a source inside or containing the user config folder `${XDG_CONFIG_HOME:-~/.config}/sbxctr`

When `docker-compose config` itself fails, both commands show the last line of its error output: `docker-compose config failed: <Compose message>`.
The hint is `sbx-base/ may be older than this sbxctr; run 'sbxctr update --base'`; a mistake in a file of `sbx-local/` is the other common cause.

Each failed check prints `invariant: <text>`; then `up` stops with `refusing to start` (exit code 1).
`config validate` prints each failed check as the error line `invariants  Error  <text>`, with the hint `fix the compose files in sbx-local/`.
`up --unsafe` prints the failures as warnings, then `warning: --unsafe: starting despite failed invariant checks`, and starts.
`read_only` is not checked, because the agent keeps a writable root file system.
`--unsafe` skips neither the stale shadow check nor the other checks of `up`.

### Group names, aliases, and top-level commands

Each group has a long and a short name; both run the same code:

| Group | Alias | Use |
|---|---|---|
| `podman` | `pm` | Compose on rootless Podman |
| `docker` | `dk` | Compose on Docker; not implemented yet, planned after `pm` is stable |
| `config` | `cf` | Show, write, and check the config files; manage mounts |

The commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, and `test` also work without a group.
`init`, `update`, `shadow`, `diff`, `exec`, `keep`, and `doctor` are top-level commands with no group; `doctor` checks the host tools and needs no project (section 12).
`sbxctr up` runs the command of the default runtime: the key `runtime` (`SBXCTR_RUNTIME`, `sbxctr.toml`, `config.toml`; default `podman`).
Today `podman` runs `pm`, and `docker` stops with `dk (Docker) is not implemented yet`; any other value stops with `runtime is '<value>'; use podman or docker`.
No `pm` command has the name of a group, so a name never means two things.

### Install a copy and run it from any folder

`install.sh` downloads and checks a release, and runs its `install` (`README.md`, "Run").
The releases `v7` and `v8` carry `sbxctr.sh` as their only asset, those from 10.0.0 on a program per platform; the base files come from Git (section 2, "Base source").
With the script of this repository, `install` puts the script, the command links, and shell completion in place, so `sbxctr` runs from any folder:

```bash
./sbxctr.sh install                                  # ~/.local/bin/sbxctr.sh, the link ~/.local/bin/sbxctr, and completion for $SHELL
./sbxctr.sh install --install-dir ~/bin              # the same in ~/bin
./sbxctr.sh install --aliases sc,sbx                 # also the links sc and sbx, and completion for them
./sbxctr.sh install --completion bash,zsh            # completion for both shells
./sbxctr.sh install --no-completion                  # no completion
./sbxctr.sh install --force                          # replace existing targets; also allows a tagged build
```

To update `sbxctr`, run `install.sh` with `--force`.
Then run `sbxctr update` in each project, so its base files match the new version.
A checkout of this repository works the same way: run `./sbxctr.sh install` in it.

Example, with `HOME=/home/u` and `PROG` `sbxctr`:

```text
$ sbxctr install --install-dir /home/u/bin --aliases=sc --completion=bash,zsh
 ✔ /home/u/bin/sbxctr.sh                                       Installed
 ✔ /home/u/bin/sbxctr                                          Linked
 ✔ /home/u/bin/sc                                              Linked
 ✔ /home/u/.local/share/bash-completion/completions/sbxctr.sh  Written
 ✔ /home/u/.local/share/bash-completion/completions/sbxctr     Linked
 ✔ /home/u/.local/share/bash-completion/completions/sc         Linked
 ✔ /home/u/.local/share/zsh/site-functions/_sbxctr             Written
add this line to ~/.zshrc before compinit:
  fpath=(/home/u/.local/share/zsh/site-functions $fpath)
```

- It prints one status line per target: `Installed` for the copy, `Linked` for a symlink, and `Written` for a completion file
- Targets, in this order: the copy `<dir>/sbxctr.sh` (mode 755), the symlink `<dir>/sbxctr` with the value `sbxctr.sh`, one symlink per alias, then the completion files of each shell (section 10)
- `<dir>` comes from `--install-dir`, then `SBXCTR_INSTALL_DIR`, then `install_dir` in the user file, then `~/.local/bin`; the project file is never read for it
- Aliases come from `--aliases`, even when empty, else from `SBXCTR_ALIASES`, then `aliases` in the user file; the list is comma-separated
  - an alias holds letters, digits, `.`, `_`, `+`, and `-`, and does not start with `.` or `-`; `sbxctr.sh` and `sbxctr` are reserved
  - a bad item in `--aliases` is a usage error (exit 2); a bad item in the key or the environment is skipped with a warning
- Completion shells: `--completion` lists them; `--no-completion` installs none; without both, `install` reads the basename of `$SHELL`
  - `bash` and `zsh` install that shell; any other value or an unset `SHELL` installs no completion and prints `SHELL is '<value>', not bash or zsh; no completion installed (use --completion)`
- `install` checks every target before it writes any, and the first failed check stops it with nothing written:
  1. A tagged version such as `5-toml_conf` is refused without `--force`: `install: version <VERSION> is a tagged build; use --force to continue`
  2. A target that is a folder, or a link to a folder, fails with `<target> is a folder`, also with `--force`
  3. A copy target that is the source script fails with `<target> and <src> are the same file`, also with `--force`
  4. Without `--force`, a target that exists, also as a dangling symlink or a link with the wanted value, fails with `<target> exists; use --force to replace it`
- `--force` skips checks 1 and 4 only: it allows a tagged build and replaces existing targets; checks 2 and 3 and all other validation still apply
- A tagged build installs only with `--force`, so existing targets selected for the run, such as an installed release copy and selected links, are replaced without a backup
- It creates missing folders, writes each target through a temporary entry and `mv -f`, and keeps no backup with `--force`
- It warns `<dir> is not on PATH` when `<dir>` is not a `PATH` entry; add it to `PATH` yourself
- It never removes or edits other files: a dropped alias keeps its old link, a plain file `<dir>/sbxctr` from an older install needs `--force`, and `~/.bashrc` and `~/.zshrc` are never edited
- A link reports its own name in messages and in `-v`: through `sbxctr` it is `sbxctr`, through `sc` it is `sc`
- To test the tagged-build check of `install`, patch `VERSION` to a tagged version such as `7-my_tag` in a copy of the script (`docs/dev-faq.md`, "How do I test `install` and `completion --write` with a plain or a tagged version?")

Every copy of the script finds its project from the current folder, never from its own location:
1. It walks up from the current folder (`pwd -P`) to the first folder that holds a regular file `sbxctr.toml`; that folder is the project root
2. The name is `[project] name` of that file (section 2, "Project name"); `update`, `config show`, `config path`, `config gen`, and `config keys` work without it, and `config validate` reports a missing one
3. It runs from the project root and needs `sbx-base/` with `MANIFEST`; a missing one stops it with `<root>/sbx-base missing` or `<root>/sbx-base/MANIFEST missing`, and the hint `run 'sbxctr update --base'`
4. It stops with `no project root found: no sbxctr.toml in <folder> or above` when there is no marker; `init`, `install`, `completion`, `help`, `-h`, `--help`, `-v`, and `--version` need no project
5. There is no fallback to the folder of the script, so any copy can work on any project; `init --here` adds the marker to a project folder that has none

- A project holds no copy of `sbxctr.sh`: the base files come from the project's `sbx-base/` and `sbx-local/`, and the logic of the commands comes from the installed copy
- Hints in messages name the command as you called it, for example `run 'sbxctr update'`
- `sbxctr.sh` refuses a `MANIFEST` of a newer format: `sbx-base/MANIFEST has format <n>; this sbxctr.sh supports 1; install a newer sbxctr.sh`
- Nested projects: the nearest `sbxctr.toml` above the current folder wins
- `runtime` in `[project]` of `sbxctr.toml` sets the runtime of the top-level commands for that project (section 1)

## 8. Open a shell or an agent session

The services are `socket`, `proxy`, and `agent`.
Their containers are named `<name>.socket`, `<name>.proxy`, and `<name>.agent` (`container_name` in `compose.yaml`).
The network and the volume keep the compose names `<name>_default` and `<name>_egress`.
`podman exec -it <name>.agent claude` should therefore work as well (untested).

`exec` runs a command in a running container of the project, from any folder inside it:

```bash
sbxctr exec                              # bash in the agent
sbxctr exec claude                       # an agent session
sbxctr exec --service proxy              # bash in the proxy (read-only root, runs as UID 13)
sbxctr exec --service broker             # a command in the broker (needs [broker] enabled)
sbxctr exec --service agent -- ls -l     # -- ends the options
```

- `--service` is `agent` (default), `proxy`, or `broker`; `broker` needs `[broker] enabled = "on"`; the command defaults to `bash`
- Options end at the first operand or at `--`, so `--service` after the command belongs to the command
- `exec` runs `podman exec -i[t] <name>.<service> <command>`; it adds `-t` only when stdin and stdout are terminals
- It always uses `podman`, whatever `runtime` says, and needs no compose file or mounts file
- It stops when the containers belong to another project folder with the same name (section 2, "Project names must be unique on a machine")
- The exit status is the one of the command; a container that is not running gives the Podman error

Read the proxy log with `podman logs <name>.proxy` (untested).

## Update the sandbox

`sbxctr update` checks the base files and the images, shows all changes, and asks once before it applies them.
It changes files only; the next `sbxctr up` changes the containers.

| Option | Effect |
|---|---|
| none | Check `sbx-base/` and the images |
| `--base` | Only `sbx-base/`; needs no registry |
| `--images` | Only `sbx-local/IMAGES.lock`, for the installed base |
| `--dry-run` | Show the changes and end, exit code 0; every line starts with `DRY-RUN MODE - ` |
| `--yes`, `-y` | Apply without the question |

```text
 ! sbx-base/     Outdated    v8 -> v9
 ! compose.yaml  Changed
 ! squid.conf    Changed
 ! squid.conf    Stale       base changed since the shadow
                             hint: run 'sbxctr diff squid.conf'
 ✔ agent         Up to date  1.0.0
 ! proxy         Outdated    1.0.0 (2026-12-23) -> 1.1.0 (2026-12-25)
 - broker        Skipped     built locally

The next 'sbxctr up' downloads missing images and recreates: proxy
With the next 'sbxctr up', the agent may be recreated; its files outside the mounts are lost
Apply? [y/N] y
 ✔ sbx-base/     Updated     v8 -> v9
 ✔ IMAGES.lock   Written
```

- Without changes, there is no question
- `n`, an empty answer, and the end of input change nothing, exit code 0
- Without a terminal, for example in a script, it shows the changes, changes nothing, and ends with exit code 1; use `--yes` there
- Until you answer, the project is locked: `up` and `down` in another terminal stop with an error

Base files:
- `update` fetches the snapshot from `base_repo` at `base_ref` and replaces `sbx-base/` as a whole
- A branch resolves to its newest commit at each fetch; a tag or a commit hash gets the same snapshot again, so change `base_ref` in `sbxctr.toml` to move to another one
- A local `base_repo` gives its newest committed state; commit a change before you run `update`
- It warns about each edited, missing, or extra file in `sbx-base/` before the question, because the update drops these changes
- It builds the new snapshot in a temporary folder and only then replaces `sbx-base/`; an error leaves `sbx-base/` as it was
- It never edits your files in `sbx-local/`, and it never refuses for stale shadows; merge them before the next `up` (section 4, "Stale shadows"), or set `[project] stale_shadow = "warn"`
- Apply the new files afterwards: `sbxctr up` for compose files, `sbxctr proxy-restart` for `squid.conf`

Images:
- `update` reads the digests from the registry and downloads no image; it needs Podman 6.2 or later and its API socket
- `Outdated` is another version, `Rebuilt` is a new build of the same version, and `Not locked` is an image without a record in `IMAGES.lock`
- The date in parentheses is the build date; an image without one shows the start of its digest
- The first lock recreates every service at the next `up`, also when the image stays the same
- When the registry cannot be read, nothing changes and the exit code is 1; `sbxctr update --base` updates the base files alone
  - This also happens with a branch as `base_ref` that raises an image version before CI has published it, even for a broker that is off

The script itself does not change: a new `sbxctr.sh` comes from a release (section 7, "Install a copy and run it from any folder").

`sbxctr.sh` and `sbx-base/` are updated separately, so they can differ.
`up` and `config validate` warn when the release tag of `sbx-base/` is not the version of `sbxctr`; the warning never stops them:

```text
 ! sbx-base/  Outdated  v7 is older than sbxctr 8
                        hint: run 'sbxctr update --base'
```

- When `base_ref` names another version, the hint says to set `base_ref = "v9"` or remove it first
- When `sbx-base/` is newer, the hint says to install a newer `sbxctr`
- A snapshot from a branch, a commit hash, or a fork has no comparable version, so there is no warning

## 9. Change the allowlist (`squid.conf`)

The proxy reads the effective `squid.conf`, mounted read-only at `/config/squid.conf`.
`sbx-base/squid.conf` is read-only; shadow it once, then edit your copy on the host; no rebuild is needed:

```bash
sbxctr shadow squid.conf
```

Every directive has a one-line comment above it.
For an open proxy, see "Open up the proxy" at the top.

The base file keeps the project-specific ACLs as commented examples:
- `acl project`: your project hosts; a leading `.` matches the domain and all subdomains
- `acl lan`: LAN hosts the agent may reach; they bypass the deny rule for private ranges
- `http_access allow lan`: uncomment it together with `acl lan`
- Only port 443 and `CONNECT` are allowed

Steps:
1. Edit `sbx-local/squid.conf`.
   To add project hosts, uncomment `acl project`, comment out the short `acl allowlist` line, and uncomment the long one below it.
   Remove `lan` from the long line if you do not use `acl lan`.
2. Check and restart the proxy:
   ```bash
   sbxctr proxy-restart
   ```
   It parses the file in a temporary container of the proxy image first and restarts nothing on a broken file.
   Squid is not PID 1 here, so `kill -HUP 1` does not reload it.
   Egress stops for a moment; the agent container keeps running.
3. Check the new rule, for example with `sbxctr test`.

Squid stops on a line that names an ACL without an active `acl` line.
Uncomment or comment out an ACL together with every line that names it.
After an `update` that changes `sbx-base/squid.conf`, merge the change into your shadow (section 4, "Stale shadows").

## 10. Shell completion

`sbxctr.sh` prints its own completion code for bash and zsh.
`install` also writes it (section 7).
It completes the names `sbxctr.sh`, `sbxctr`, and then each alias in list order.
The aliases come from `--aliases` when given, even when empty, else from `SBXCTR_ALIASES`, then `aliases` in the user file; with the option, the key is not read.
Item rules and errors are those of `install` (section 7): a bad item in `--aliases` is a usage error, and a bad item in the key or the environment is skipped with a warning.

| Command | Effect |
|---|---|
| `sbxctr completion bash [--aliases <list>]` | Print bash completion; load it with `eval "$(sbxctr.sh completion bash)"` |
| `sbxctr completion zsh [--aliases <list>]` | Print zsh completion; load it after `compinit` with `eval "$(sbxctr.sh completion zsh)"` |
| `sbxctr completion bash --write [--force]` | Write the bash completion file and a symlink for `sbxctr` and each alias |
| `sbxctr completion zsh --write [--force]` | Write the zsh completion file `_sbxctr` and print the `fpath` line to add |

Completed words:

| Position | Words |
|---|---|
| Top level | `init`, `update`, `shadow`, `diff`, `exec`, `keep`, `completion`, `config`, `cf`, `pm`, `podman`, `dk`, `docker`, `install`, `help`, `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, `test`, `doctor`, `-h`, `--help`, `-v`, `--version` |
| `init` | its options, including `--base-repo` and `--base-ref`; `--code-dir` and `--dir` complete folders; `--here`, `--dir`, and `--code-dir` hide each other |
| `update` | `--base`, `--images`, `--dry-run`, `--yes`, `-y`, `--console`, `--help`; `--yes` and `--dry-run` hide each other |
| `shadow` | `--ack`, `--help`, then the base file names of the project |
| `diff` | `--help`, then the shadowed file names |
| `config`, `cf` | `show`, `path`, `gen`, `keys`, `validate`, `mounts`, then the options of each command |
| `pm`, `podman` | `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, `test`, `--help` |
| `build`, `pm build` | `--pull`, `--help` |
| `up`, `pm up` | `--build`, `--unsafe`, `--max-runtime`, `--revoke-grace`, `--help` |
| `start`, `broker-restart`, `pm start`, `pm broker-restart` | `--max-runtime`, `--revoke-grace`, `--help` |
| `broker-check`, `pm broker-check` | `--help` |
| `exec` | `--service` with the values `agent`, `proxy`, and `broker` |
| `keep` | `--service` with the values `agent`, `proxy`, and `broker`; `--force` and `--console`; no paths |
| `completion` | `bash`, `zsh`, then `--aliases`, `--write`; `--force` only after `--write`; no words after `--aliases` |
| `install` | `--install-dir` (completes folders), `--aliases`, `--completion` (then `bash`, `zsh`), `--no-completion`, `--force`; `--completion` and `--no-completion` hide each other; no words after `--aliases` |

- The commands that take `--console` (section 1, "Output") also complete it, and after it `auto`, `tty`, and `plain`
- `--write` for bash writes `${BASH_COMPLETION_USER_DIR%%:*}/completions/sbxctr.sh`, or `${XDG_DATA_HOME:-~/.local/share}/bash-completion/completions/sbxctr.sh`
  - bash-completion loads these files by command name, so `sbxctr` and each alias get a symlink with the value `sbxctr.sh` in the same folder
- `--write` for zsh writes `${XDG_DATA_HOME:-~/.local/share}/zsh/site-functions/_sbxctr`; add the printed `fpath=(...)` line to `~/.zshrc` before `compinit`
- `--write` uses the same checks as `install` and runs them on the file and on each bash symlink before it writes anything
  - a tagged version is refused without `--force`: `completion: version <VERSION> is a tagged build; use --force to continue`
  - an existing target, also a dangling symlink or a link that already points to `sbxctr.sh`, needs `--force`
  - a folder target is refused, also with `--force`
  - `--force` allows a tagged build and replaces the file and every symlink; no backup is kept
  - printing without `--write` works on any build; `--force` without `--write` is a usage error
- After you change `aliases`, rerun the command with `--force`, because the targets already exist
- The generated code runs no commands; it completes fixed words, and folders after `init --dir`, `init --code-dir`, and `install --install-dir`
- A path such as `./sbxctr.sh` or `/abs/path/sbxctr.sh` completes too: bash falls back to the name after the last `/`, and zsh does the same (tested in an interactive bash 5.2 and zsh 5.9, `tests/sbxctr-completion.bats`)

`eval "$(sbxctr.sh completion bash)"` needs `sbxctr.sh` on your `PATH`.
A link on `PATH`, like a copy made by `install`, runs `pm` and `config` for the project of the current folder (section 7).

## 11. Run without `sbxctr` (Docker and rootless Podman)

The `dk` group of `sbxctr` is not implemented yet, and `pm` is only a wrapper around `docker-compose`.
Both manual paths are untested in the current layout; this environment had no container engine.
The paths follow the compose files and `sbx-base/acceptance.sh`.

Run every command from the project folder, as your normal user.
`sbxctr init` must have created the layout with `sbx-base/`.
Compose reads `name:` from `compose.yaml`, so you need no `-p` option.

The compose files need these variables; `sbxctr` exports them for you (section 7):

| Variable | Value |
|---|---|
| `SBXI_NAME` | The project name, the value of `[project] name` |
| `SBX_SQUID_CONF` | The absolute path of the effective `squid.conf` |
| `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, `SBX_BROKER_IMAGE` | Optional; unset, the compose files use `ghcr.io/bugrasan/sbx-agent:1`, `sbx-proxy:1`, and `sbx-broker:1` |
| `AGENT_UID`, `AGENT_GID` | The user of the agent; `1000` for the published image |
| `COMPOSE_FILE` | The absolute paths of the effective compose files, joined by `:` |

`COMPOSE_FILE` lists the files in this order:
1. `compose.yaml`
2. `compose.podman.yaml`, only on Podman
3. `compose.broker.yaml`, only with the broker on; it also needs the `SBXI_` broker variables of section 7, so the manual path leaves the broker off
4. `compose.mounts.yaml`

`sbxctr` adds a generated override as the last file (section 7, "Images"); the manual path skips it.
So it runs the published images unless you set the image variables, and the agent starts in the working directory of its image.
The manual path also skips the check of the project name and sets no Git identity.

The effective file is `sbx-local/<f>` when that exists, else `sbx-base/<f>` (section 4).
This shell function prints its absolute path; define it once per shell:

```bash
eff() { if [ -f "sbx-local/$1" ]; then echo "$PWD/sbx-local/$1"; else echo "$PWD/sbx-base/$1"; fi; }
```

To use the image lock, export the pinned image of each record as well:

```bash
export $(awk -F'\t' '/^[^#]/ && NF == 3 { print $1 "=" $3 }' sbx-local/IMAGES.lock)
```

### Docker

1. Export the variables that `sbxctr` would set:
   ```bash
   unset COMPOSE_PROJECT_NAME   # it would override the project name
   export SBXI_NAME=<name> AGENT_UID=1000 AGENT_GID=1000
   export SBX_SQUID_CONF=$(eff squid.conf)
   export COMPOSE_FILE=$(eff compose.yaml):$(eff compose.mounts.yaml)
   ```
2. Check the project files:
   ```bash
   sbxctr config validate
   ```
3. Start; `docker compose` reads the files from `COMPOSE_FILE`, since it looks only for `compose.yaml` or `docker-compose.yaml` in the current folder by default ([How Compose works](https://docs.docker.com/compose/intro/compose-application-model/)):
   ```bash
   docker compose up -d
   ```
4. Check that all services run (`socket` exits with code 0):
   ```bash
   docker compose ps -a
   ```
5. Run the acceptance tests; expect no `FAIL` lines.
   `acceptance.sh` takes no arguments; it needs `SBXI_NAME` and `COMPOSE_FILE` (step 1).
   It reads the compose command from `COMPOSE` (default `docker-compose`) and the engine from `ENGINE` (default `podman`):
   ```bash
   COMPOSE="docker compose" ENGINE=docker bash "$(eff acceptance.sh)"
   ```
   Without `SBX_WORKING_DIR` it skips `AT-L1`.
   Without `SBXI_MOUNT_TARGETS` it skips the home-mount checks (AT-L4); set it to the container targets, one per line, to run them.
6. Start an agent session:
   ```bash
   docker compose exec agent claude
   ```
   Open a shell in the proxy (read-only root, runs as UID 13):
   ```bash
   docker compose exec proxy bash
   ```
7. Read the proxy log:
   ```bash
   docker compose logs proxy
   ```
8. Stop and start again, keeping the containers and the socket volume:
   ```bash
   docker compose stop
   docker compose start
   ```
9. Stop and remove everything, including the socket volume:
   ```bash
   docker compose down -v
   ```

The published agent image has the user `vscode` with UID 1000, and Docker maps no user namespace.
So files that the agent writes in `mnt-workspaces/` belong to host UID 1000.
If your host user has another UID, build an agent image with your IDs from the fetched base, and use it (untested):

```bash
docker build -t localhost/sbx-agent:<name>-mine \
  --build-arg AGENT_UID=$(id -u) --build-arg AGENT_GID=$(id -g) \
  -f sbx-base/images/agent/Dockerfile sbx-base
export SBX_AGENT_IMAGE=localhost/sbx-agent:<name>-mine AGENT_UID=$(id -u) AGENT_GID=$(id -g)
```

Files outside `/home/vscode` in the image keep UID 1000 (see `docs/tech-debt.md`, TD-01).

### Podman (rootless)

1. Do the one-time setup of section 3: install `docker-compose`, start `podman.socket`, and set `http_proxy = false`.
   In each shell, point `docker-compose` at the socket:
   ```bash
   export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock
   ```
2. Export the variables that `sbxctr pm` would set; the Podman override maps UID 1000 to your user, so `AGENT_UID` and `AGENT_GID` stay 1000:
   ```bash
   unset COMPOSE_PROJECT_NAME
   export SBXI_NAME=<name> AGENT_UID=1000 AGENT_GID=1000
   export SBX_SQUID_CONF=$(eff squid.conf)
   export COMPOSE_FILE=$(eff compose.yaml):$(eff compose.podman.yaml):$(eff compose.mounts.yaml)
   ```
3. Check the project files:
   ```bash
   sbxctr config validate
   ```
4. Start:
   ```bash
   docker-compose up -d
   ```
5. Check the services:
   ```bash
   docker-compose ps -a
   ```
6. Run the acceptance tests:
   ```bash
   COMPOSE=docker-compose bash "$(eff acceptance.sh)"
   ```
7. Start an agent session; this and the next steps need `DOCKER_HOST` from step 1:
   ```bash
   docker-compose exec agent claude
   ```
   Open a shell in the proxy (read-only root, runs as UID 13):
   ```bash
   docker-compose exec proxy bash
   ```
   Read the proxy log with `logs proxy` in place of `exec ...`.
8. Stop and start again, keeping the containers and the socket volume, with `stop` and `start` in place of `up -d`.
9. Stop and remove everything:
   ```bash
   docker-compose down -v
   ```

`sbxctr pm` runs steps 4, 5, 6, 8, and 9, and the proxy restart below.

### Check and restart the proxy by hand

After you edit `sbx-local/squid.conf` (section 9):
1. Set `SBX_SQUID_CONF` again, as a new or removed shadow changes the effective file: `export SBX_SQUID_CONF=$(eff squid.conf)`.
   Check the file with a temporary container of the proxy image; a non-zero exit means a broken file.
   Docker:
   ```bash
   docker run --rm --user 13:13 --cap-drop=ALL --security-opt=no-new-privileges \
     -v "$SBX_SQUID_CONF":/c.conf:ro "${SBX_PROXY_IMAGE:-ghcr.io/bugrasan/sbx-proxy:1}" \
     squid -k parse -f /c.conf
   ```
   Podman, as `pm proxy-restart` runs it:
   ```bash
   podman run --rm --user 13:13 --cap-drop=ALL --security-opt=no-new-privileges \
     --network=none --http-proxy=false \
     -v "$SBX_SQUID_CONF":/c.conf:ro "${SBX_PROXY_IMAGE:-ghcr.io/bugrasan/sbx-proxy:1}" \
     squid -k parse -f /c.conf
   ```
2. Recreate only the proxy with `up -d --no-deps --force-recreate proxy` in place of `up -d`.
   `restart proxy` would keep the mount of the old file.
   Squid is not PID 1 here, so `kill -HUP 1` does not reload it.
   Egress stops for a moment; the agent container keeps running.

## 12. GitHub token broker (optional)

The broker gives the agent short-lived GitHub App tokens, limited to named repos and permissions.
The GitHub App's private key never enters the agent container, not even as a path.
Behavior in this section follows the settled design in `docs/spec-gh-token-broker.md` (v4) and `docs/arch-decisions.md` (AD-38, AD-39); it is untested on a container engine (see "Limits and status").

How it works:
- A fourth service, `broker` (container `<name>.broker`), has no network, like the agent
- It reaches `api.github.com` only through its own listener of the proxy (port 3129) and its own allowlist
- It serves the current token on a socket that the agent mounts read-only
- Inside the agent, `git` (HTTPS) and `gh` ask that socket; no token sits in an environment variable
- The broker refreshes the token before its hour ends (every `broker_refresh` seconds) and revokes the old token after a grace (`broker_revoke_grace`); it attempts to revoke its tokens on stop
- When no refresh succeeds before the token expires, or when the maximum runtime (default 4 h; `0` turns the limit off) ends, the broker stops by itself and fails closed: the agent gets no token until you run `broker-restart` (see "When the broker stops by itself")

With the broker off (the default), the broker files change nothing.

### Set up once

1. Register and install the GitHub App, and encrypt its key: [`docs/github-app-setup.md`](docs/github-app-setup.md)
2. Install `age` (and `age-plugin-yubikey` for a YubiKey) on the host
3. Put the GitHub App keys into `[broker]` of the user file (section 1)
4. Run `sbxctr doctor` (see "Check the host with `doctor`")

For each project, set `enabled` and `gh_apps_token_repos` in `[broker]` of its `sbxctr.toml`.

### Enable it for a project

The keys live in the TOML files of section 1: the user file `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml` and the project file `<project root>/sbxctr.toml`.
`gh_apps_token_repos` is allowed only in the project file; every other key below is allowed in both files.
Precedence is in section 1.
`sbxctr config keys` lists all keys with their files and section, and `config show` prints the effective values.

| Key | Section | Default | Use |
|---|---|---|---|
| `enabled` | `[broker]` | `off` | `"on"` turns the broker on; env `SBXCTR_BROKER_ENABLED` |
| `gh_apps_client_id` | `[broker]` | – | Client ID of the app |
| `gh_apps_installation_id` | `[broker]` | – | Installation ID (digits) |
| `gh_apps_token_repos` | `[broker]` | none, required | Repos the token may reach, comma-separated names with no owner; project file only, no environment variable |
| `gh_apps_key_file` | `[broker]` | `~/.config/sbxctr/gh-app.pem.age` | Encrypted key file; see the path rule below |
| `age_identity` | `[broker]` | empty | `age` identity file for a YubiKey; empty means passphrase; see the path rule below |
| `gh_apps_token_perms` | `[broker]` | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | Comma-separated `name:level`; level `read`, `write`, or `admin` |
| `broker_refresh` | `[broker]` | `2700` | Seconds between new tokens; 300 to 3300; checked together with `broker_revoke_grace` |
| `broker_max_runtime` | `[broker]` | `4h` | Maximum broker run time; number with optional `s`, `m`, `h`, or `d` (`1.5h` is rejected); `0` (exactly, not `0h` or `00`) turns the limit off and the broker warns at start |
| `broker_revoke_grace` | `[broker]` | `600` | Seconds the old token stays valid after a refresh; 60 to 3600 − `broker_refresh` − 60 (see "Refresh and revoke grace") |
| `broker_key_timeout` | `[broker]` | `120` | Seconds the broker waits for the key; 10 to 600; also bounds each wait of `pm up`, `pm start`, and `pm broker-restart` (see "Failures are bounded") |
| `down_now_timeout` | `[project]` | `3` | Seconds per container for `pm down --now`; whole number, 1 to 3600; checked only when `--now` is used; env `SBXCTR_DOWN_NOW_TIMEOUT` |

`[broker]` also takes `image`, `build`, and `pull_policy` of the broker image (section 7, "Images").

Example user file, with the app keys for all projects:

```toml
[broker]
gh_apps_client_id = "Iv1.xxxxxxxxxxxx"
gh_apps_installation_id = 12345678
```

Example project file `sbxctr.toml`:

```toml
[broker]
enabled = "on"
gh_apps_token_repos = "repo1,repo2"
```

- `gh_apps_key_file` and `age_identity` take a path: `~` or `~/` expands to your home folder, an absolute path stays as is, and a relative path resolves against `~/` when it comes from the user file and against the project root (the folder with `sbxctr.toml`) when it comes from the project file
- With the broker on, `gh_apps_token_repos` is required, so a token never covers repos that nobody chose for this project; this holds also when the user file turns the broker on for all projects
- The Git identity of the agent does not depend on the broker (section 2, "Git identity of the agent")
- Permissions are per category (for example `contents`), not per API call
- A key in another section prints `<file>:<n>: '<key>' is not a key of [<this section>]`, with the right section in the hint, and is skipped
- The environment names are `SBXCTR_<KEY>`, for example `SBXCTR_BROKER_MAX_RUNTIME=2h`, and `SBXCTR_BROKER_ENABLED=on` for `enabled`; they override the key in both files.
  `gh_apps_token_repos` has none, because an exported variable would give the token of every project the same repos.
- Key names say what they configure: `broker_` is the broker process, `gh_apps_` the GitHub App, `gh_apps_token_` its installation token, and `age_` host encryption; `gh_cli_` is reserved for the `gh` tool and has no key today
- Precedence for each broker key: option (where one exists), environment variable, project file, user file, default; each file is read in `[broker]` only
- `broker_revoke_grace` must be a whole number from 60 through `3600 - broker_refresh - 60`, so the old token is revoked before GitHub expires it; with the defaults (2700 and 600) the limit is 840; a value outside the range stops the command with a message that names both `broker_revoke_grace` and `broker_refresh`

### Change the runtime or the grace for one run

`pm up`, `pm start`, and `pm broker-restart` (and the top-level forms) take two options for the broker run that the command starts:

| Option | Overrides | Value |
|---|---|---|
| `--max-runtime=<duration>` | `broker_max_runtime` | A nonzero whole number with `s`, `m`, `h`, or `d`, for example `2h` or `90m`, or exactly `0` for no limit; `1.5h` and `0h` are usage errors (exit 2) |
| `--revoke-grace=<seconds>` | `broker_revoke_grace` | Whole seconds, in the range of the key |

- The option beats `SBXCTR_BROKER_MAX_RUNTIME` or `SBXCTR_BROKER_REVOKE_GRACE`, the project file, the user file, and the default
- The option applies to this broker run only; no command writes it to a file
- A command that reuses a running broker (`pm up` or `pm start` with a `serving` broker) cannot change it: it prints a warning and names `sbxctr broker-restart` with the options you want
- `pm start` with an option and no running broker recreates only the broker so the option takes effect
- The options do not change GitHub's token life: each token lives one hour

### Check the proxy file

The broker needs the agent group `github` and the listener `http_port 127.0.0.1:3129 name=broker` with its rules in the effective `squid.conf`; `sbx-base/squid.conf` has them.
With the broker on, `pm up` stops when the effective `squid.conf` lacks the listener line.
A shadow `sbx-local/squid.conf` must keep these lines; when it lacks them, copy them from `sbx-base/squid.conf` and run `sbxctr proxy-restart` (for a stale shadow, see section 4, "Stale shadows").
The `github` group in the allowlist lets the agent reach `github.com`, `api.github.com`, and `codeload.github.com`.

### Start, stop, and restart

With the broker on, the services start in this order:
1. `socket` completes
2. The proxy becomes healthy (see "Health")
3. The broker starts
4. The key loads, when the broker needs it
5. The broker serves a token
6. The agent starts

`pm up` checks the settings, the key file, `age` on `PATH`, and the effective `squid.conf`, then runs `docker-compose up -d proxy`, which also runs `socket`, and waits at most `broker_key_timeout` seconds for the proxy to become healthy.
Only then it runs `docker-compose up -d --no-deps broker`, so that compose does not wait for the proxy health again; compose can recreate the broker when its configuration changed.
Then `sbxctr` reads the broker state and acts on it (table below), and last it starts the rest, including the agent, after the broker is `serving`.
`pm start` runs `docker-compose start proxy`, waits at most `broker_key_timeout` seconds for the proxy to become healthy, reads the broker state and acts on it, then starts the rest.
Both commands check that the broker is `serving` before they start the agent; they do not rely only on the compose health gate.

The broker state decides whether a key load is needed; a running container is not enough, because a broker can wait for a key while it runs:

| State | Meaning | `pm up` and `pm start` do |
|---|---|---|
| `none` | The broker container does not run | Start it, wait for `waiting`, then load the key |
| `init` | The entrypoint started; the key pipe does not exist yet | Wait for `waiting`, then load the key |
| `waiting` | The key pipe exists; the key is not read yet | Load the key |
| `minting` | The key is read; the first token is not served yet (also while the state file says `serving` but the socket does not exist yet) | Wait for `serving`; send no key; if the broker reaches `none`, stop with a hint and do not start the agent |
| `serving` | The socket exists and the health check passes | Nothing: no key load and no prompt |
| `stale` | The socket exists but the health check fails | Recreate the broker, then load the key |

- **The key load prompts on the host terminal**: the passphrase, or the YubiKey PIN and touch
- The key never enters a file, an environment variable, a command line, `podman inspect`, or the Podman secret store; it passes through the host `age`, `docker-compose`, and Podman service processes into the broker's memory (the stdin path is untested)
- If the state probe fails while the container runs, the command retries three times, then stops with the broker log hint
- `pm broker-restart` always recreates only the broker and loads the key; it does not recreate the agent, which keeps running and reads the socket on every call
- `pm stop` and `pm down` stop the agent first, then the broker (which attempts to revoke its tokens), then the proxy
- After you set `[broker] enabled = "off"`, `pm stop` and `pm down` still stop (`down`: remove) an existing broker container
- Every new or recreated broker needs the key again; a stopped broker means no token (`restart: "no"`)
- The top-level `sbxctr broker-restart` runs the same command for the default runtime

#### Failures are bounded

Every wait ends; these are the failures and their results:

| Failure | Result |
|---|---|
| The broker does not reach `waiting` or `serving` within `broker_key_timeout` seconds (default 120), including the wait after the key load | The broker stops; the command stops with `see 'podman logs <name>.broker'` |
| The proxy is not healthy within `broker_key_timeout` seconds | The command fails and does not start the agent; read `podman logs <name>.proxy` |
| The key load fails (wrong passphrase, YubiKey PIN or touch, missing plugin, bad key file) | The broker stops; `pm up` and `pm start` print `key load failed; the agent was not started`, and `pm broker-restart` prints `key load failed; the broker was stopped` |
| You press Ctrl-C (INT) or send TERM during the key load | The broker stops, so no broker waits for a key; the lock is released |
| A second lifecycle command runs while one holds the project lock | The second command fails with a message; the first continues |
| The lock folder has no owner PID, its owner cannot be checked, or a recovery claim is abandoned | The command fails with a hint for manual cleanup; it never deletes the lock by itself |

Restart commands after a failure:
- Repeat the command that failed (`pm up`, `pm start`, or `pm broker-restart`); a stopped broker needs the key again
- Use `sbxctr broker-restart` to start only a new broker; add `--max-runtime=<duration>` or `--revoke-grace=<seconds>` to change this run
- A lock left by a crashed command with a dead owner PID is taken over by the next command

#### Health

- Broker: `broker-health` succeeds only when `/run/broker/token.sock` exists and the token file is younger than `broker_refresh` + `broker_revoke_grace` + 60 seconds; compose checks every 2 s, allows a 150 s start period, and counts 15 retries
- The broker keeps its token file and state in `/tmp/broker` (tmpfs, owner 10015, mode 0700; the agent cannot read it); the file `state` holds `init`, `waiting`, `minting`, or `serving`, and the app key is never stored there
- Proxy (in `compose.broker.yaml` only): both egress sockets exist, and both Squid ports (3128 for the agent, 3129 for the broker) accept a connection; the broker waits for a healthy proxy before it starts
- With the broker off, the proxy health check covers only the agent socket and port 3128
- Nothing restarts a broker whose health check fails: a restart cannot supply the key (only a person at the host can), so `sbxctr` reads the state as `stale` and recreates the broker on the next `pm up` or `pm start`, or you run `pm broker-restart`
- Whether rootless Podman runs compose health checks on schedule through `docker-compose` is unverified (issue #8 tracks the container-engine tests)

#### When the broker stops by itself

The broker never continues without a valid token, and compose does not restart it.
The agent keeps running and gets no token until you restart the broker; git and `gh` that need GitHub authentication fail meanwhile.
- Token expired without refresh: if no refresh succeeds by one minute before the token expires, the broker stops serving, attempts to revoke every token it knows, removes the socket, exits with code 1, and prints `gh-app-token: token expired without refresh; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'`
  - Read the log with `podman logs <name>.broker`; typical causes are a network or proxy failure, a clock off by more than 60 s, or a revoked app
- Maximum runtime reached: after `broker_max_runtime` the broker exits with code 124, runs its cleanup, and prints `gh-app-token: max runtime <value> reached; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'`
- Recover with `sbxctr broker-restart`; it asks for the key, recreates only the broker, and leaves the agent running
  - Add `--max-runtime=<duration>` (for example `--max-runtime=8h`) to give this run a different limit; without it, the key `broker_max_runtime` applies
  - With `broker_max_runtime = 0` or `--max-runtime=0` this stop never happens: the broker keeps minting and refreshing tokens until you stop it, and prints a warning (orange on a color terminal) when it starts; the expiry rule above still applies

#### Refresh and revoke grace

- The broker mints a new token every `broker_refresh` seconds and writes it to the socket at once
- It revokes the old token at the earlier of two times: `broker_revoke_grace` seconds after it wrote the new token, or one minute before the old token expires
- The grace exists because the agent's `gh` shim reads the token once when a command starts; a `gh` command that keeps running across a refresh (for example `gh run watch`) needs the old token to stay valid until it ends
  - With the default grace of 600 s, such a command works for up to 600 s after the refresh and then gets `401`; a long `git fetch` or `git push` can fail the same way (unverified)
  - Raise `broker_revoke_grace` (up to the limit of its range) when your commands run longer; a larger grace keeps an old token valid for longer
  - After a delayed refresh, the grace can be shorter than configured, because the old token must be revoked before it expires
- The revoke runs in the background; the next refresh stays at `broker_refresh` and does not shift by the grace
- A failed mint retries every 60 s; that retry interval is separate from the grace
- A stop, `down`, the expiry rule, or the maximum runtime cancels the pending waits and attempts to revoke the current token and every old token at once; revocation is best effort (see "Limits and status")

### Check the broker with `broker-check`

`sbxctr broker-check` (also `pm broker-check`) tests the whole token path and changes nothing: it loads no key, restarts nothing, and writes no config.
It needs the broker on, loads the broker settings without the key checks, and prints a hint when the broker is off.
Run it after `pm up` or `pm start`, and when git or `gh` in the agent fails.

1. Broker state: one of `none`, `init`, `waiting`, `minting`, `serving`, or `stale`
2. The agent runs `gh-token-client check <repo,…>` through `docker-compose exec -T agent`; it uses the agent's `gh` shim, so the check covers the full path: agent, socket, token, agent proxy, Squid, `api.github.com`
   - Token: the `ghs_` prefix and the length only; the token itself is never printed
   - `GET /installation/repositories?per_page=100`, all pages: `total_count` and each `full_name`; the names in `gh_apps_token_repos` that are missing from the list, and reachable repos beyond `gh_apps_token_repos`, are reported
   - `GET /repos/<owner>/<repo>` for each configured repo: `ok <full_name>`, `failed <HTTP code>`, `failed (no HTTP response)`, or `missing` when the name is not in the installation list
3. Exit code 0 when every step succeeds; exit 1 when a configured repo is missing or a request fails, or when the agent does not run (`agent not running`)

Extra reachable repos are reported but do not fail the check.

### Use it in the agent

- `git clone https://github.com/<owner>/<repo>.git` and `git push` work with no token in the URL; the system Git config sets a credential helper
- `gh` reads the token once when each command starts, through a shim (script-tested only); a command that outlives a refresh by more than `broker_revoke_grace` gets `401`
- `gh-token-client token` prints the current token
- Without the broker, the helper stays silent and `gh` runs unchanged (script-tested only)
- `gh-token-client` stops waiting for the broker after 10 s; set `GH_BROKER_TIMEOUT` (seconds) in the agent environment to change it
- `~/.gitconfig` and `.git/config` in the agent can add other helpers after the system one; the setup is a convenience, not a control
- Agent tools with their own GitHub sign-in (Copilot, Claude) do not use the broker token

### Check the host with `doctor`

`sbxctr doctor` needs no project and starts nothing.
It prints one status line per check under the headings `required`, `optional`, and `info`, and exits 1 if a required check fails:
- `<tool>  OK  <version>` when the check passes
- `<tool>  Missing` with `✘` when a required tool is missing
- `<tool>  Outdated  <version>` with `✘` when bash or Podman is too old
- `<tool>  Skipped  optional, not found` with `-` when an optional tool is missing
- `git  Outdated  <version>` with `!` for a Git older than 2.48
- Below each `!` and `✘` line, a hint says what to do, such as `install jq with the package manager of your system`

```text
sbxctr version 8
required
 ✔ bash                OK       5.2 (needs 4.3 or later)
 ✔ podman              OK       6.2.1 (needs 6.2 or later)
 ✔ docker-compose      OK       2.33.1
 ✔ git                 OK       2.49.0 (2.48 or later for relative worktrees)
 ✔ jq                  OK       1.7
 ✔ age                 OK       1.1.1
 ✔ sha256sum           OK       256
 ✔ systemctl           OK
 ✔ XDG_RUNTIME_DIR     OK
optional
 - age-plugin-yubikey  Skipped  optional, not found
 ✔ shellcheck          OK       0.9.0
 ✔ bats                OK       1.11.0
 ✔ timeout             OK       (GNU coreutils) 9.4
info
swap: no swap
```

- Required: `bash` 4.3 or later, `podman`, `docker-compose`, `git`, `jq`, `age`, and `sha256sum`
- `podman` needs 6.2 or later, because `init` and `update` read image digests through its API; `up` and the other commands still run with an older one
  - On macOS, the version of the Podman machine counts
  - With `runtime = "docker"`, `podman` is optional
- `git` older than 2.48 gives a warning, not a failure: relative worktrees need 2.48 or later
- Required on Linux: `systemctl` and `XDG_RUNTIME_DIR`
- Required on macOS: the Homebrew GNU tools on `PATH`, and a running Podman machine
- Optional: `age-plugin-yubikey`, `shellcheck`, `bats`, `timeout` (GNU coreutils 9; the tests need it)
- Info only: swap encryption; the key sits in memory, and swap can write memory to disk (TD-07 in `docs/tech-debt.md`)
  - `doctor` reports `encryption unknown` for a device-mapper swap that is not dm-crypt, and for swap files and other devices
- Only Git 2.48, bash 4.3, and Podman 6.2 are verified minimums; other tools show their version with no minimum

### macOS (Podman machine)

Only Apple silicon (arm64) is supported.
No container of `sbxctr` has been tested on macOS: GitHub's macOS runners cannot run a Podman machine (`docs/spec-gh-test.md`, G9).

- Needs bash 4.3 or later; the macOS default `/bin/bash` is older, so install bash with Homebrew; the script stops with a hint otherwise
- The script prepends the Homebrew GNU folders (`coreutils`, `findutils`, `gnu-sed`) to `PATH` when they exist, because it uses `realpath -m`, `readlink -f`, and `find -printf`
- Install the GNU tools and `age` with Homebrew: `brew install bash coreutils findutils gnu-sed age`
- Start the machine first: `podman machine start`; the script reads the socket path from `podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}'` and stops with `podman machine is not running; run: podman machine start` otherwise ([podman machine inspect](https://docs.podman.io/en/latest/markdown/podman-machine-inspect.1.html))
- Bind mounts work only for folders shared into the machine; `podman machine init` mounts `$HOME:$HOME` by default, so `~/code` works; use `-v` to share other folders ([podman machine init](https://docs.podman.io/en/latest/markdown/podman-machine-init.1.html))

### Limits and status

- Memory of the host pipeline and of the broker can be swapped; `doctor` reports swap encryption
- The agent can read the current token; it is limited in repos, permissions, and lifetime
- Revocation is best effort: after a `SIGKILL`, when the stop takes more than 60 s, or when a revoke call fails, tokens stay valid until their hour ends; a stop during a refresh still attempts to revoke the new token, and each revoke call has a 10 s limit
- During the revoke grace, the previous token stays valid next to the current one; a longer `broker_revoke_grace` lengthens that window, and after a delayed refresh the grace can be cut short by the token's expiry, so a long-running command can lose access before the configured grace ends
- GitHub fixes the token life at one hour; neither `--max-runtime` nor `--revoke-grace` changes it
- `/tmp/broker` in the broker holds tokens and state, never the app key; the agent cannot read it; a process running as UID 10015 in the broker could read the broker's memory (unverified under `no-new-privileges`)
- `broker-check` shows the token prefix and length, repo names, and API results, not the token
- The token can leave through any host that the agent's allowlist allows
- `config validate` warns when a mount target is `.config`, `.config/gh`, or below it: personal `gh` credentials in the agent would bypass the broker
- Not tested on a container engine; the tests of the scripts run against a mock GitHub API
- Deferred: revoking tokens at a maximum age even when the refresh fails ([issue #7](https://github.com/bugrasan/sandbox-container/issues/7), a future key `broker_token_max_age`), and broker end-to-end tests in CI against a mock GitHub API ([issue #8](https://github.com/bugrasan/sandbox-container/issues/8), status to be decided)
- Phase B and later (Azure Key Vault, YubiKey signing, broker opt-out) are listed in the README todo

## Testing a pull request on GitHub

Comment `/gh-test <cells>` on a pull request, or start the workflow `gh-test` in the Actions tab with the inputs `pr` and `cells`.
The words in `<cells>` combine as a union:
- empty or `default` – `linux-amd64:unit` (bats), `linux-amd64:podman`, and `linux-arm64:podman` (end-to-end)
- `all` – all six cells, including docker and macOS
- `unit` – the bats cells: `linux-amd64:unit` and `macos`
- `linux`, `linux-amd64`, `linux-arm64`, `macos` – the cells of that platform
- `podman`, `docker` – the cells of that runtime
- a cell id such as `linux-arm64:podman`

Only an owner, member, or collaborator can start a run, and fork PRs are not supported.
The bot reports the result in one comment on the PR.
Details are in `docs/spec-gh-test.md`.

## Backup

Your data lives in five places of the project folder:
- `sbxctr.toml`: the project settings
- `sbx-local/`: your shadows, their ancestors, `SHADOWS`, `IMAGES.lock`, and custom Dockerfiles
- `mnt-home/`: the home mount sources, which may hold credentials
- `mnt-workspaces/`: your repos and worktrees
- `sbx-keep/`: the copies of `keep`, which may hold credentials; it exists only after the first `keep`

`sbx-base/` needs no backup: `sbxctr update` fetches it again, and `MANIFEST` records its source and commit.
`sbxctr` never deletes these folders; `pm down` removes only containers, the network, and the volume.

## Troubleshooting

Each error and warning prints a `hint:` line with the next step (section 1, "Hints"); the entries below explain the common ones.

- `util-linux getopt not found: 'getopt -T' must exit 4`: install util-linux (Linux) or `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH` (macOS); the check runs before every command, also `-h`
- `no project root found: no sbxctr.toml in <folder> or above`: no folder at or above the current one holds the marker; `cd` into the project, run `init --here` in the project folder (existing projects), or create a project with `init`
- `<root>/sbx-base missing` or `<root>/sbx-base/MANIFEST missing`: the project has no base snapshot, for example after a failed fetch in `init`; run `sbxctr update`
- `[project] name is not set in <root>/sbxctr.toml`: add the line `name = "<name>"` under `[project]`; the hint suggests a name
- `[project] name '<v>' is invalid` or `invalid project name '<n>'`: use lowercase letters, digits, `-`, and `_`, start with a letter or a digit, and use at most 31 characters (section 2, "Project name")
- `the name '<name>' is in use by <other folder>`: the containers of this name belong to another project folder, for example the original of a copied project; set another `[project] name` in `sbxctr.toml` (section 2, "Project names must be unique on a machine")
- `cannot list the containers of '<name>'`: Podman did not answer, so `sbxctr` cannot check the name; check it with `podman ps -a`
- `sbx-base/  Outdated`, or `warning: sbx-base/ v7 is older than sbxctr 8`: the base files are from another release than `sbxctr`; run `sbxctr update`, and change `base_ref` first when the hint says so (section "Update the sandbox")
- `docker-compose config failed: <Compose message>`: Compose cannot read the compose files; run `sbxctr update`, as `sbx-base/` may be older than `sbxctr`; else fix the file in `sbx-local/` that the message points to
- `<dir>/sbxctr.toml exists`: `init --here` never overwrites a project; use another folder for a new project, or edit the file by hand to change this one
- `<target> exists; use --force to replace it`: `install` and `completion --write` keep an existing target; add `--force`
- `<cmd>: version <VERSION> is a tagged build; use --force to continue`: `install` and `completion --write` refuse a tagged build without `--force`; `--force` allows it and also replaces existing targets, with no backup
- `<dir> is not on PATH`: `install` wrote its targets, but your shell does not search `<dir>`; add it to `PATH`
- `<file> exists; use --force to replace it (a backup is kept)`: `config gen` keeps an existing config file; add `--force`, or `--diff` to compare first
- `runtime is '<value>'; use podman or docker`: fix `runtime` in `config.toml` or `sbxctr.toml`, or `SBXCTR_RUNTIME` in the environment
- `dk (Docker) is not implemented yet`: `runtime = "docker"`, `dk`, or `docker` has no commands yet; use `pm` or the manual path in section 11
- `no name can be derived from '<url>'`: the last part of the repo URL holds no letter or digit; pass `--name`
- `'<repo>' cannot be a folder in mnt-workspaces/`: the last part of the repo URL is `worktrees` or no valid folder name; run `init --here` without `--repo`, and clone the repo by hand into a folder with another name
- Slow first `pm up`: it pulls the published images and can take minutes
  - `--userns=keep-id` does not explain it; `podman create` with and without `--userns=keep-id` took about 0.15 s on a warm image (measured)
  - A local build of the agent and proxy images took about 133 s (measured with version 6)
  - The creation of the agent container took about 100 s; the cause is under investigation (unverified)
  - Use `sbxctr up --build` only after a change of a local Dockerfile
- `<dir> exists`: `init` never reuses a project folder; choose another name with `--name` or another folder with `--dir`.
  After an interrupted `init`, run `sbxctr init --here --repo <url>` in that folder to continue.
- `<f> missing in sbx-base/ and sbx-local/`: a base file is gone from both folders; `sbxctr update` fetches the snapshot again
- `stale shadow: <f> (base changed since the shadow)`: an `update` changed the base file of a shadow; merge it as described in section 4, "Stale shadows", or set `[project] stale_shadow = "warn"`
- `ref 'v<VERSION>' not found in <url>`: the release tag of your `sbxctr.sh` does not exist yet, for example for a dev build; set `base_ref` to a branch, a tag, or a commit (section 2, "Base source")
- `ref '<ref>' not found in <url>`: `base_ref` names no branch, tag, or full ref of `base_repo`; fix `base_ref`, or use a full 40-character commit hash
- `cannot fetch <ref> from <url>: <Git error>`: `git ls-remote` or `git fetch` failed; check the network and `base_repo`; a local checkout works as well (section 2, "Base source")
- `base_repo '<v>' is invalid; use ...`: use `<owner>/<name>`, an `https://` or `ssh://` URL, `git@<host>:<path>`, or an absolute or `~/` path
- `base_ref '<v>' looks like a partial commit hash`: give the full 40-character hash
- `base_repo <path> is writable by the agent`: the local repo lies inside, equals, or contains `mnt-workspaces/` or `mnt-home/` of the project; use a checkout outside them
- `base snapshot check failed: no base files in <repo> at <ref>`: the commit has no files in the repo folder `sbx-base/`; check `base_repo` and `base_ref`; nothing was written, so `sbx-base/` stays as it was
- `sbx-base/MANIFEST has format <n>; this sbxctr.sh supports 1; install a newer sbxctr.sh`: install the script of a newer release (section 7)
- `sbx-base/<f> was edited (hash differs from MANIFEST)`: a file in the read-only `sbx-base/` changed; run `sbxctr update` to restore it, and shadow the file to change it (section 4)
- `sbx-local/<f> overrides the base without a SHADOWS record`: move the file away, run `sbxctr shadow <f>`, and copy your changes back (section 4)
- `invariant: <text>` and `refusing to start`: a shadowed compose file breaks an isolation check; fix the shadow (section 7, "Invariant checks")
- `build: nothing to build; the images are published ones`: no service has a `build` key; run `sbxctr update` for newer images, or set `build` in `[agent]`, `[proxy]`, or `[broker]` of `sbxctr.toml` (section 7, "Local builds")
- `<build>/Dockerfile missing`: the `build` folder of a service holds no `Dockerfile`; fix the key or add the file
- `[<section>] pull_policy '<v>' is invalid`: use `always`, `never`, `missing`, `build`, `daily`, `weekly`, or `every_<duration>`
- `sbx-local/IMAGES.lock:<n>: malformed record`: each record needs three tab-separated fields; fix the line, or run `sbxctr update --images`, which writes the file again
- `IMAGES.lock pins <old reference>, not <reference>`: the `image` key or the version of the base changed since the lock; run `sbxctr update --images`
- `cannot check the images: <reason>`: the registry was not reachable, the tag does not exist, or the image needs a login; fix it, or run `sbxctr update --base` to update only the base files
- `podman <version> cannot look up image digests; 6.2 or later is needed`: install a newer Podman; on macOS, also update the Podman machine
- `mnt-workspaces/<path> missing`: the host folder of `[agent] working_dir` does not exist; clone the repo there, or set `[agent] working_dir` to an existing folder (section 2, "Working directory")
- `git user.name is not set in your global Git config` (or `user.email`): `git_author = "host"` found no value; run `git config --global user.name "<name>"` on the host, then `sbxctr up` again.
  Git does not follow `[include]` lines with `--global`, so a value in an included file does not count.
- `git_author is app, but git_app_name is not set` (or `git_app_email`): set the key in `[agent]`, then run `sbxctr up` again
- `git identity  Skipped  <source> is mounted`: you mount your own Git config into the agent; set `user.name` and `user.email` there
- `[broker] gh_apps_token_repos is not set`: the broker is on, but the project names no repos; list them in `[broker]` of `sbxctr.toml`, for example `gh_apps_token_repos = "repo1,repo2"` (section 12)
- `[agent] working_dir '<v>' is invalid`: use `/workspaces/<repo>` or `/workspaces/<repo>/<path>`
- Pulling an image fails with an authorization error: the package in GHCR is not public yet; its owner sets the visibility (section 7, "Images")
- `init` or `up` warns that the host Git is older than 2.48: `up` sets no relative worktrees, so worktrees fail in the container; install Git 2.48 or later on the host and run `sbxctr up` again (section 2, "Relative worktrees")
- `pm up` warns about Git in the agent below 2.48: relative worktrees fail in the container; use a newer agent image, or a local build on a newer `base_image`
- `warning: could not check Git in the agent`: the agent did not answer `git --version`; check it with `sbxctr pm ps`
- `sbxctr: warning: <file>:<n>: <reason>` (in `config validate` the line `<file>:<n>  Error  <reason>`): fix or remove that line of the config file; a key outside its section (`config keys` lists it), a section of version 6, or a value that is not quoted prints such a warning; `CHANGELOG.md` lists where the keys of version 6 moved
- Source missing in mounts: create the entry under `mnt-home/`, or disable its line in `sbx-local/compose.mounts.yaml` (`sbxctr config mounts --update` does it)
- `pm proxy-restart` fails with `ERROR: ACL not found: <acl>` and `FATAL: Bungled ...`: a line names an ACL whose `acl` line is commented out; see "Change the allowlist"
- A site is blocked (403): add its hostname to `sbx-local/squid.conf` as described in "Change the allowlist"
- Files in the repo have the wrong owner: on Podman start through `sbxctr pm`, which adds `compose.podman.yaml`; on Docker see section 11 and TD-01 in `docs/tech-debt.md`
- `do not source it`: run `sbxctr.sh` as a command; load completion with `eval "$(sbxctr.sh completion bash)"`
- A push fails when it changes `.github/workflows/`: the app lacks the Workflows permission; see [Workflows permission](docs/github-app-setup.md#workflows-permission), and add it only for a project that needs it
- `key load failed; the agent was not started`: the host `age` or the broker failed; check the passphrase or the YubiKey (PIN, touch, plugin on `PATH`), `gh_apps_key_file`, and `sbxctr pm ps`; the broker is stopped, so repeat the command that failed (`pm up`, `pm start`, or `pm broker-restart`)
- `key load failed; the broker was stopped`: the same causes, from `pm broker-restart`; the agent keeps running without a token until you repeat `pm broker-restart`
- `broker-load-key: broker is not waiting for a key`: the broker did not create its key pipe within 30 s, or it already read a key or timed out (`broker_key_timeout`); run `pm broker-restart` and enter the key without delay
- The broker exits right after the start with a key error (exit code 3): the key was missing, empty, invalid, or late; check the encrypted file with `age -d <file> | openssl pkey -noout`
- `<file> has no broker listener (http_port 127.0.0.1:3129 name=broker)` (the broker is on): the effective `squid.conf` lacks the listener; follow "Check the proxy file" in section 12
- `invalid repo list` or an invalid permission in `gh_apps_token_perms`: repos are comma-separated names without owner or spaces; permissions are `name:level` with `read`, `write`, or `admin`
- `401` from `installations` or in the broker log: wrong client ID or key, or a clock more than 60 s off; sync the clock
- `404` when minting: wrong installation ID
- `422` or `403` when minting: a repo outside the installation's selection, or a permission the app lacks (see [`docs/github-app-setup.md`](docs/github-app-setup.md))
- A `gh` command in the agent uses personal credentials: a mount of `.config/gh` (or `.config`) brings your own `gh` login into the agent, which bypasses the broker; remove that mount (`config validate` warns)
- The agent does not start after `pm up`: it waits for a serving broker; read the broker log with `podman logs <name>.broker` (see `docs/dev-faq.md`)
- `see 'podman logs <name>.broker'`: the broker did not reach `waiting` or `serving` within `broker_key_timeout` seconds, and `sbxctr` stopped it; read the log, fix the cause, and repeat the command
- The proxy is not healthy (`pm up` or `pm start` stops before the agent): read `podman logs <name>.proxy`; check the effective `squid.conf` with `pm proxy-restart`
- `gh-app-token: token expired without refresh; run 'sbxctr.sh broker-restart ...'`: no refresh succeeded before the token expired, so the broker stopped and revoked its tokens; read `podman logs <name>.broker` for the cause (network, proxy, clock, app), fix it, then run `sbxctr broker-restart`; the agent keeps running and has no token until then
- `gh-app-token: max runtime <value> reached; run 'sbxctr.sh broker-restart ...'`: the broker ran for `broker_max_runtime` and exited with code 124; run `sbxctr broker-restart`, or `sbxctr broker-restart --max-runtime=<duration>` for a longer run
- `broker_revoke_grace` error naming `broker_refresh`: the grace must be a whole number from 60 through `3600 - broker_refresh - 60`; change one of the two keys, or the option `--revoke-grace`
- `--max-runtime` usage error (exit 2): the value must be a nonzero whole number with `s`, `m`, `h`, or `d`, for example `2h`, or exactly `0` for no limit; `1.5h` and `0h` are rejected
- A long `gh` command in the agent fails with `401` after a token refresh: it started before the refresh and ran longer than `broker_revoke_grace`; start the command again, or raise the grace (`broker_revoke_grace` or `--revoke-grace` on `broker-restart`)
- A lifecycle command (`pm up`, `pm start`, `pm broker-restart`, `pm stop`, `pm down`) fails because another one holds the project lock: wait for the other command; when no command runs, follow the manual-cleanup hint of the message (the lock is the folder `sbx-local/.lifecycle.lock`; do not remove it while a command runs)
- A warning that `--max-runtime` or `--revoke-grace` cannot change a running broker: `pm up` or `pm start` reused a `serving` broker; run `sbxctr broker-restart` with the options
- `sbxctr broker-check` prints `agent not running` (exit 1): start the agent with `pm up` or `pm start`; the check runs inside the agent
- `sbxctr broker-check` reports `missing` or `failed <HTTP code>` for a repo: the repo is not in the app's installation selection, or the app lacks a permission (see [`docs/github-app-setup.md`](docs/github-app-setup.md)); `failed (no HTTP response)` points to the proxy or the network; run `pm ps` and read the logs of the proxy and the broker
- `sbxctr doctor` shows `Missing`: install the named tool; on macOS, also start the Podman machine
