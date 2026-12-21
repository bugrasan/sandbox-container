# Run the agent sandbox: step by step

Run all commands as your normal user, never with `sudo`.
`sbxctr.sh` needs Bash 4 or newer, Git, util-linux `getopt`, `docker-compose`, `curl`, `tar`, `sha256sum`, and `jq`; Podman runs through its user API socket.
Linux has `getopt` in the `util-linux` package.
On macOS, run `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH`; the formula is keg-only, so Homebrew does not link it (see `docs/arch-decisions.md`, AD-27).
Without it, `sbxctr.sh` stops with `util-linux getopt not found`.

Install the command `sbxctr` once from the latest release (details in section 7, "Install a copy and run it from any folder"):

```bash
curl -fsSLO https://github.com/bugrasan/sandbox-container/releases/latest/download/sbxctr.sh
chmod +x sbxctr.sh
./sbxctr.sh install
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

| Section | Meaning |
|---|---|
| `[general]` | Settings for the whole tool |
| `[container]` | Applies to every `[container.<name>]` |
| `[container.agent]` | The `agent` container |
| `[container.proxy]` | The `proxy` container |
| `[container.broker]` | The token broker container (section 12) |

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
| `base_repo` | user | `general` | `bugrasan/sandbox-container` | GitHub repo `<owner>/<name>` of `tag:` and `git:` base sources (section 2, "Base sources") |
| `aliases` | user | `general` | empty | Extra command names for `install` and `completion`, comma-separated |
| `install_dir` | user | `general` | `~/.local/bin` | Folder that `install` copies `sbxctr.sh` to |
| `base_source` | project | `general` | `tag:latest` | Where `sbx-base/` comes from: `tag:<tag>`, `tag:latest`, `git:<sha>`, `git:latest`, or `file:<path>` (section 2, "Base sources") |
| `primary` | project | `general` | project name | Repo folder in `mnt-workspaces/` that the agent starts in (section 2) |
| `stale_shadow` | project | `general` | `refuse` | What `up` does with a stale shadow: `refuse` or `warn` (section 4) |
| `images` | project | `general` | `published` | Images that `up` uses: `published` or `local` (section 7) |
| `base_image` | user, project | `container.agent` | empty | Base image for local agent builds; empty means the Dockerfile default (section 7) |
| `runtime` | user, project | `general` | `podman` | Runtime of the top-level commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, and `test`: `podman` or `docker` |

File scope:
- A user-only key reads from the user file only, a project-only key only from `sbxctr.toml`, and a `user, project` key from both files
- A user-only key in `sbxctr.toml` prints `<file>:<n>: '<key>' is a user setting; put it in <user file>` and is skipped; `config validate` reports the same text as an error
- A project-only key in the user file prints `<file>:<n>: '<key>' is a project setting; put it in the sbxctr.toml of the project` and is skipped
- The broker keys and `down_now_timeout` are in section 12; `proxy_timeout` (seconds `up` and `start` wait for a healthy proxy, default 60) is listed by `config keys`
- The checks run in this order, and only the first failed one warns: unknown key, file scope, section
- An environment variable `SBXCTR_<KEY>` still overrides every key; the file scope limits only the files
- `aliases` replaces `complete_names`: `complete_names` is an unknown key, and `SBXCTR_COMPLETE_NAMES` is no longer read
- A list value such as `aliases` is one string with comma-separated items: `aliases = "sc,sbx"`

Example user file:

```toml
[general]
code_dir = "~/code"
base_repo = "bugrasan/sandbox-container"
aliases = "sc,sbx"
install_dir = "~/.local/bin"

runtime = "podman"
```

Example project file:

```toml
[general]
base_source = "tag:v7"
primary = "api"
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
- `sbxctr` parses the files and never sources them; `$`, backticks, and other shell syntax stay literal
- A missing file is fine

### Show, write, and check the files (`config`)

`config` (alias `cf`) manages both files.
Read commands default to both scopes; `gen` needs `--user` or `--project`.
Flags come after the command.

| Command | Effect |
|---|---|
| `sbxctr config show [--user\|--project]` | Print the effective values with their origin (`env`, `project`, `user`, or `default`); the header lists the file paths and, in a project, the effective file of each base file and the base version (section 6) |
| `sbxctr config path [--user\|--project]` | Print the path of each file, labeled; with a flag, only the bare path |
| `sbxctr config keys` | Print every key once with its env name, files, allowed sections, default, and explanation |
| `sbxctr config gen --user` | Write the user file with every section and every key commented out, its default, and a one-line explanation; fails if the file exists |
| `sbxctr config gen --project` | Same for the project file, with only the keys that the project file may hold; needs a project, which always has one, so add `--dry-run`, `--diff`, or `--force` |
| `sbxctr config gen --user --dry-run` | Print the template to stdout; write nothing |
| `sbxctr config gen --user --diff` | Show the file against the template as a diff (file to template); write nothing |
| `sbxctr config gen --user --force` | Replace an existing file; keep the old one as `<file>.bak-<UTC time>` |
| `sbxctr config validate [--user\|--project]` | Check the TOML files of the scope; with the project scope also the base snapshot, the shadows, the mounts, and the merged compose config (section 6) |

`config gen` creates the folder `${XDG_CONFIG_HOME:-~/.config}/sbxctr/` if it is missing.
`init` writes the project file with the same content as `config gen --project`.
The two bodies differ: the user body holds every key, and the project body holds only the keys whose file scope includes the project file, for example `base_source` and `runtime`, but not `code_dir`.
`--dry-run`, `--diff`, and `--force` exclude each other.

### Environment variables

- The env name of a key is `SBXCTR_` plus the key in uppercase, for example `code_dir` is `SBXCTR_CODE_DIR`; the section is dropped
- Note: an environment variable overrides its key for every section and every container; it cannot target one container; this may change in a future version
- `SBXI_` is the prefix of internal compose variables (`SBXI_NAME`, `SBXI_MOUNT_TARGETS`, and with the broker on `SBXI_BROKER*`, `SBXI_GH_APPS_*`, `SBXI_GIT_NAME`, and `SBXI_GIT_EMAIL`); they are not config keys
- `SBX_PRIMARY`, `SBX_SQUID_CONF`, `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, and `SBX_BROKER_IMAGE` are compose variables too (sections 7 and 11); only the image variables are read from your environment

### Precedence

For a key `k` and a container `c` (or no container), the first value that is set wins:
1. Command-line option, where one exists (`--code-dir`, `--base-source`, `--install-dir`, and for one broker run `--max-runtime` and `--revoke-grace`)
2. Environment variable `SBXCTR_<K>`
3. Project file: `[container.<c>]`, `[container]`, `[general]`; only for keys whose file scope includes the project file
4. User file: `[container.<c>]`, `[container]`, `[general]`
5. Default

- The file decides first, then the section
- An empty value counts as unset at every level
- A lookup without a container skips the two container sections
- `runtime`, `broker`, `broker_max_runtime`, `broker_revoke_grace`, `git_author`, `git_app_name`, and `git_app_email` are allowed in more than one section (section 12)

## 2. Create a project folder (`init`)

Run `sbxctr init` from any folder; it does not need a project folder.
Version 7 has no migration: a project folder of version 6 or older is created again with `init`.

```bash
sbxctr init --repo <git URL or path>
sbxctr init --here [--repo <git URL or path>]
sbxctr init --name <name> --repo <git URL or path>
sbxctr init --dir ~/work/<name> --repo <git URL or path> --base-source tag:v7
sbxctr init --code-dir ~/work --repo <git URL or path>
sbxctr init --interactive
```

| Option | Effect |
|---|---|
| `--here` | Use the current folder as the project folder; the name is its folder name without a leading `_`; excludes `--name`, `--dir`, and `--code-dir`; see "Use the current folder" |
| `--name <name>` | Project folder `<code dir>/_<name>`; creates `<code dir>` if it is missing; optional, see "Derived name" |
| `--dir <path>` | Project folder at `<path>`; its last component is `_<name>` or `<name>`, and its parent folder must exist; ignores `code_dir` |
| `--code-dir <path>` | `<code dir>` for this run; beats `SBXCTR_CODE_DIR` and `code_dir` in the files; excludes `--dir` |
| `--repo <url>` | Git URL or path of the project repository; `init` clones it into `mnt-workspaces/<name>/`; required without `--here` and without `--interactive` |
| `--base-source <src>` | Where `sbx-base/` comes from (see "Base sources"); beats `SBXCTR_BASE_SOURCE` and `base_source` in the files; `init` writes it into `sbxctr.toml` |
| `--no-relative-worktrees` | Do not set `worktree.useRelativePaths` in the repo clone |
| `--interactive` | Ask for a missing repo and name, show the plan, and continue only on `y` or `yes` |

- Pass each option at most once, in any order
- `--name` and `--dir` exclude each other, and so do `--code-dir` and `--dir`; `--here` excludes all three
- Without `--interactive`, `init` asks nothing; a missing or empty repo is a usage error (exit code 2)
- With `--interactive`, `init` asks for the repo first, then offers the derived name as an editable default
  - a name given with `--name` or `--dir` is not asked again
- `<name>`: lowercase letters, digits, and `-`; starts with a letter; at most 40 characters
  - the project name is the name of the project folder without one leading `_`: `_foo` and `foo` both give `foo`
  - reserved, because it collides with the layout: `worktrees` (the folder `mnt-workspaces/worktrees/`)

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
Otherwise it prints a plan, then creates:
- `mnt-home/` for the home mount sources (section 5) and `mnt-workspaces/worktrees/` for Git worktrees
- `sbx-local/` with an empty `SHADOWS` file (section 4)
- `.hidden` with the lines `mnt-home`, `sbx-base`, and `sbx-local`
- `sbxctr.toml`, the project root marker and project config
- `mnt-workspaces/<name>/`: a clone of your repository, with `worktree.useRelativePaths` set to `true`
- `sbx-base/`: the base snapshot, fetched from `base_source`

Example plan:

```text
Project folder: /home/u/code/_demo
  create mnt-home/
  create mnt-workspaces/worktrees/
  create sbx-local/SHADOWS
  create .hidden
  create sbxctr.toml (project root marker and config)
  clone mnt-workspaces/demo/ from https://github.com/acme/demo.git
  fetch sbx-base/ from tag:latest
relative worktrees: git -C /home/u/code/_demo/mnt-workspaces/demo config worktree.useRelativePaths true
Git on this machine: <output of git --version>
```

The project folder looks like this (the full tree is in `README.md`):

```text
<project folder>/
├── sbxctr.toml      # project root marker and project config
├── mnt-home/        # home mount sources
├── mnt-workspaces/  # mounted at /workspaces
│   ├── <name>/      # your repo
│   └── worktrees/
├── sbx-base/        # read-only base snapshot
└── sbx-local/       # your shadows and extra files
```

A failed clone or fetch prints a red error line; `init` continues and exits with code 1.
Fetch a missing `sbx-base/` later with `sbxctr update` in the project folder.
`init` prints the next steps at the end:

```text
Next steps:
  cd <project folder>
  put home mount sources in mnt-home/ and run 'sbxctr config mounts'
  sbxctr up
```

### Base sources

The project key `base_source` (or `init --base-source`) says where `sbx-base/` comes from:

| Value | Fetches | Base version |
|---|---|---|
| `tag:latest` (default) | The latest release of `base_repo` | The tag, for example `v7` |
| `tag:<tag>` | The release asset `sbx-base-<tag>.tar.gz` of the tag `<tag>` (`v` plus a number) | `<tag>` |
| `git:latest` | The branch `main` of `base_repo`, from the GitHub source archive; only its `sbx-base/` | `git+<short sha>` |
| `git:<sha>` | The commit `<sha>` (40 hex digits), the same way | `git+<short sha>` |
| `file:<path>` | The files in `<path>/sbx-base/` of a local Git checkout; `~/` is your home folder, and a relative path starts at the project root | `dev+<short sha>`, plus `-dirty` when the checkout has uncommitted changes |

- `base_repo` (user file, default `bugrasan/sandbox-container`) names the GitHub repo `<owner>/<name>` of `tag:` and `git:` sources; set it for a fork
- `latest` is resolved at each fetch; `sbx-base/MANIFEST` records the resolved version, source, and commit
- `tag:latest` needs a published release; a tag without a release is never fetched
- Every fetch builds the new snapshot in a temporary folder, checks the sha256 of each file against `MANIFEST`, and only then replaces `sbx-base/`; on a mismatch it stops with `base snapshot check failed: <f>: <reason>` and writes nothing
- After a fetch, the files in `sbx-base/` are read-only; change them through shadows (section 4)
- A `file:` source can also build local images (section 7, "Local images")

### Use the current folder (`init --here`)

`init --here` turns the current folder into a project folder:

```bash
cd <project folder>
sbxctr init --here [--repo <git URL or path>]
```

- The name is the folder name without one leading `_`; it must be valid and not reserved (see `init`)
- `init --here` refuses when `sbxctr.toml` exists, and changes nothing; a leftover `.sbxctr` or `sbxctr.conf` does not count
- It creates only what is missing and keeps the rest: `mnt-home/`, `mnt-workspaces/worktrees/`, `sbx-local/SHADOWS`, `.hidden`, `sbxctr.toml`, the clone `mnt-workspaces/<name>/` (only with `--repo`), and `sbx-base/` (kept when it holds `MANIFEST`)
- It stops before any change when `mnt-home`, `mnt-workspaces`, `mnt-workspaces/worktrees`, or `sbx-local` exists but is not a folder: `<dir>/<item> exists and is not a folder`
- It prints the plan first, with `create`, `keep`, `clone`, `fetch`, or `skip` per item, and the line `Project name: <name>`
- Without `--repo` and without `mnt-workspaces/<name>/`, it prints the `git clone` and `git config worktree.useRelativePaths true` commands to run later
- `--base-source`, `--no-relative-worktrees`, and `--interactive` work as for a new folder; `--interactive` asks `Proceed? [y/N]` after the plan

### Relative worktrees

`init` sets `worktree.useRelativePaths`, so Git links worktrees with relative paths ([git-worktree](https://git-scm.com/docs/git-worktree)).
Relative links resolve on the host and in the container, because `mnt-workspaces/` is mounted as a whole at `/workspaces`: the repos and `worktrees/` keep their places on both sides.
With absolute links, the host paths do not exist in the container:
- Git fails inside a worktree in the container
- Git in the container sees the host worktrees as deleted, so `git worktree prune` or automatic cleanup there removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))

Relative links need Git 2.48 or later on the host and in the container image.
`init` prints the Git version of the machine it runs on and warns below 2.48.
`pm up` checks the Git version in the agent image.
`--no-relative-worktrees` skips the setting; set it later with:

```bash
git -C <project folder>/mnt-workspaces/<name> config worktree.useRelativePaths true
```

Put worktrees in `mnt-workspaces/worktrees/<repo>/<branch>/`; `sbxctr` does not create them.
For example, from the project folder:

```bash
git -C mnt-workspaces/<repo> worktree add ../worktrees/<repo>/<branch> <branch>
```

A repo that you clone into `mnt-workspaces/` later appears at `/workspaces/<repo>` with no compose change; set `worktree.useRelativePaths` in it too.
`up` and `config validate` warn once per repo in `mnt-workspaces/` that holds `.git` and lacks the setting:

```text
warning: mnt-workspaces/<repo>: worktree.useRelativePaths is not true; worktrees will not resolve in the container; run: git -C <path> config worktree.useRelativePaths true
```

The agent starts in `/workspaces/<primary>`; the project key `primary` names that repo folder and defaults to `<name>`.
It follows the rules of `<name>`; `up`, `start`, and `config validate` stop when `mnt-workspaces/<primary>/` is missing.

Run all later commands from any folder inside the project (section 7); the project folder is a good start:

```bash
cd <project folder>
```

`sbxctr` derives the name and all paths from the project folder, which holds the file `sbxctr.toml`; there is no `.env` file.

## 3. Podman: one-time setup (rootless)

1. Install `docker-compose` and enable Podman's API socket:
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
It is a read-only snapshot of the repo folder `sbx-base/` at one release or commit, and `update` replaces it as a whole.
`sbx-base/MANIFEST` records the base version, the source, the commit, and the sha256 of each file.
Never edit a file in `sbx-base/`; `config validate` reports it as `sbx-base/<f> was edited (hash differs from MANIFEST)`.

| Base file | Use |
|---|---|
| `compose.yaml` | The services `socket`, `proxy`, and `agent` |
| `compose.podman.yaml` | Override for rootless Podman: maps UID 1000 to your user |
| `compose.broker.yaml` | Override for the token broker; used only with `broker = "on"` (section 12) |
| `compose.mounts.yaml` | Home mounts of the agent (section 5) |
| `squid.conf` | Egress allowlist of the proxy, mounted read-only (section 9) |
| `acceptance.sh` | Acceptance tests that `test` runs |

To change a base file, shadow it: a regular file `sbx-local/<f>` replaces `sbx-base/<f>` as a whole, with no merge.
This works like `/etc/` and `/usr/lib/` in systemd (AD-54 in `docs/arch-decisions.md`).
The file that applies is the effective file; `config show` lists it for each base file.

| Command | Effect |
|---|---|
| `sbxctr shadow <f>` | Copy `sbx-base/<f>` to `sbx-local/<f>` and to `sbx-local/.ancestor/<f>`, and add a record to `sbx-local/SHADOWS`; prints `shadowed <f>: edit sbx-local/<f>` |
| `sbxctr diff <f>` | Print a 3-way merge of `sbx-local/<f>`, its ancestor, and the current `sbx-base/<f>`; exit code 0 when the merge is clean, 1 when it has conflicts; writes nothing |
| `sbxctr shadow --ack <f>` | Accept the current `sbx-base/<f>` as the new ancestor; `sbx-local/<f>` is not touched; prints `acknowledged <f> at <version>` |

- `<f>` is a file name in `sbx-base/`, without a folder; `MANIFEST`, `SHADOWS`, `IMAGES.lock`, `.ancestor`, and `images` are reserved
- `shadow` refuses when `sbx-local/<f>` exists: `sbx-local/<f> exists; edit it, or use --ack after an update`
- The ancestor is the base file at the time of the shadow or the last `--ack`; `SHADOWS` records its source, commit, and sha256
- `diff` reads only local files, so it works offline
- `config mounts` shadows `compose.mounts.yaml` itself when needed (section 5)
- Other files and folders in `sbx-local/` are extra files; `sbxctr` ignores them
- A file `sbx-local/<f>` with the name of a base file but no record in `SHADOWS` is an error in `config validate` and `up`, because it could never be reported as stale: `sbx-local/<f> overrides the base without a SHADOWS record; remove it, or move it away, run 'sbxctr shadow <f>', and copy your changes back`
- To drop a shadow, delete `sbx-local/<f>`, its line in `sbx-local/SHADOWS`, and `sbx-local/.ancestor/<f>`; with only the file deleted, the base file applies, and `config validate` warns `SHADOWS lists <f>, but sbx-local/<f> is missing; the base file applies`

### Stale shadows

A shadow is stale when its base file changed since the shadow or the last `--ack`, or when the base no longer has the file.
`update` lists the stale shadows, and `config validate` warns about them.
The project key `stale_shadow` decides what `up` does:

| Value | `up` does |
|---|---|
| `refuse` (default) | Prints `stale shadow: <f> (base changed since the shadow)` for each one and the steps below, then starts nothing (exit code 1) |
| `warn` | Prints `warning: stale shadow: <f>; see 'sbxctr diff <f>'` for each one and starts |

`up --unsafe` does not skip this check.

To bring a stale shadow up to date:
1. Run `sbxctr diff <f>` and read the merge.
   A conflict block shows your lines (`sbx-local/<f>`), the ancestor, and the new base (`sbx-base/<f>`), with Git's conflict markers.
   A removed base file compares as an empty file.
2. Merge the changes of the base into `sbx-local/<f>` by hand.
   When `diff` exits with code 0, its output is the merged file: save it to a file outside `sbx-local/` first, check it, then move it over `sbx-local/<f>`.
3. Run `sbxctr shadow --ack <f>`.
   When the base no longer has `<f>`, `--ack` removes the record and the ancestor, and `sbx-local/<f>` stays as an extra file.
4. Run `sbxctr config validate`, then apply the change: `sbxctr proxy-restart` for `squid.conf`, `sbxctr up` for a compose file.

`config gen --diff` and `config mounts --diff` print a unified diff: `-` lines come from your current file and `+` lines from the new result.
A missing file compares as empty, so the whole result shows as `+` lines.
`sbxctr` colors diff lines only when its output is a terminal and `NO_COLOR` is unset; a pipe, a file, or an empty `NO_COLOR=` gives plain `diff -u` output.
A backup that `--force` writes is named `<file>.bak-<UTC time>`, for example `sbx-local/compose.mounts.yaml.bak-20260101T120000Z`; a second backup in the same second gets `-1`, and no backup is overwritten.

## 5. Home mounts

Files and folders in `<project folder>/mnt-home/` survive container rebuilds, for example agent sessions and caches.
Other files in `~/` of the container survive `stop` and `start`, but not `down`.
`mnt-home/` starts empty; create or copy each entry you need, for example `mnt-home/.claude/` and `mnt-home/.claude.json`.
Only entries listed in the effective `compose.mounts.yaml` are mounted.
`sbx-base/compose.mounts.yaml` lists common entries as comments; `config mounts` shadows it to `sbx-local/compose.mounts.yaml` and enables the lines whose source exists.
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
| `sbxctr config mounts` | Same as `--update` |
| `sbxctr config mounts --update` | Keep your lines, comments, and order; disable entries whose source is gone; enable or add new candidates; without `sbx-local/compose.mounts.yaml`, run `shadow compose.mounts.yaml` first |
| `sbxctr config mounts --force` | Write the file again from `sbx-base/compose.mounts.yaml` plus all candidates; save the old one as `sbx-local/compose.mounts.yaml.bak-<UTC time>` |
| `sbxctr config mounts --diff` | Show the change as a diff; write nothing; combine with `--force` or `--update` |

For each candidate, `--force` and `--update` uncomment a commented entry line with the same source, else they append a new line.
If the commented lines list only deeper paths of a candidate, for example `.config/gh` for `.config`, they enable each such line whose source exists and add no line for the candidate.
If none of these sources exists, they warn `skipping <candidate>` and add nothing; create one of them in `mnt-home/` or add a line by hand.
`--update` works line by line:
- An active entry whose source is gone becomes a comment (`disabled: <source>`)
- A candidate with a commented entry line is uncommented (`enabled: <source>`); deeper commented lines such as `.config/gh` work as described above
- Another new candidate gets a new line after the last entry line (`added: <source>`)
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

## 6. Check the configuration (`config validate`, `config show`)

`sbxctr config validate` checks, in this order, and prints each problem as one `error:` line:
- the TOML files (`config.toml` and, in a project, `sbxctr.toml`), with file and line
- `sbx-base/` against `MANIFEST`: an edited, missing, or unlisted file is an error, and so is a `MANIFEST` format that this `sbxctr.sh` does not support
- `sbx-local/SHADOWS` against `sbx-local/.ancestor/`, a shadow whose file is missing (warning), and an override of a base file without a record (error; section 4)
- stale shadows, as warnings
- the keys `base_source`, `primary`, `stale_shadow`, and `images`, and the folder `mnt-workspaces/<primary>/`
- every mount entry of the effective `compose.mounts.yaml` and the sources in `mnt-home/`, then the relative worktree setting of each repo in `mnt-workspaces/`
- then it prints `sbxctr: local files OK (<n> mounts, <k> shadows)` when these checks pass
- last, the start checks of `up` and the invariant checks on the merged compose config (section 7, "Invariant checks")
- it exits with code 1 when it printed an error; warnings never change the exit code
- `--user` or `--project` limits it to one scope; `--user` needs no project and reads no project files; with `--project` it also reads `broker` from the user file
- it warns once when the broker is on and a mount target is `.config`, `.config/gh`, or below it (personal `gh` credentials would bypass the broker)

`pm up` runs the same checks and starts nothing on errors.

`sbxctr config show` prints the paths of both TOML files and, in a project, one line per base file with its effective file, then the base version; for example (shortened):

```text
compose.yaml:        sbx-base/compose.yaml
compose.mounts.yaml: sbx-local/compose.mounts.yaml   [shadow]
squid.conf:          sbx-local/squid.conf   [shadow, stale]
base:                v7 (tag:v7, 1a2b3c4)
```

A file in `sbx-local/` without a record shows as `[override, untracked]`.
Then it prints a table of every key with its effective value and origin (`env`, `project`, `user`, or `default`).
`--user` or `--project` lists only the keys set in that file.
For a key that allows container sections, `config show` reads the most specific section first: `[container.<c>]`, then `[container]`, then `[general]`.
Without a flag it reads the project file first, then the user file, then the default; with a flag, only that file (then the default).
It writes nothing.

## 7. Run on Podman (`pm`)

| Command | Effect |
|---|---|
| `sbxctr pm build` | Build the local images (see "Local images") |
| `sbxctr pm up` | Run the `config validate` checks, the stale shadow check, and the invariant checks, start all services, then check Git in the agent; compose pulls an image only when it is missing |
| `sbxctr pm up --build` | Build the local images, then start; without a local image it is a usage error |
| `sbxctr pm up --unsafe` | Start despite failed invariant checks (see "Invariant checks") |
| `sbxctr pm up --max-runtime=<duration> --revoke-grace=<seconds>` | With the broker on, set the broker run time or the revoke grace for this run only (section 12); both options are optional |
| `sbxctr pm ps` | List all services; `socket` exits with code 0 |
| `sbxctr pm stop` | Stop the containers; keep them, the network, and the socket volume (`compose stop`) |
| `sbxctr pm start` | Start the stopped containers again (`compose start`); no mount checks, no build |
| `sbxctr pm down` | Stop and remove everything, including the socket volume (`down -v`) |
| `sbxctr pm down --now` | Like `pm down`, but `docker-compose down -v --timeout <n>` with `n` = `down_now_timeout` (default 3 s per container, not a total limit); the timeout replaces the stop grace periods, including the broker's, so a container can be killed before it finishes |
| `sbxctr pm proxy-restart` | Check the effective `squid.conf` with Squid in the proxy image, then recreate only the proxy |
| `sbxctr pm broker-restart [--max-runtime=<duration>] [--revoke-grace=<seconds>]` | Only with the broker on: recreate the token broker and load the key again; the options apply to this broker run only (section 12) |
| `sbxctr pm broker-check` | Only with the broker on: report the broker state and test the token and `gh` in the agent; changes nothing (section 12) |
| `sbxctr pm test` | Run the effective `acceptance.sh` with `bash`; expect no `FAIL` lines; `SKIP`, `WARN`, and the `AT-20` note are informational |

- Every `pm` command needs `sbx-base/` with `MANIFEST`; without it, the command stops with `<root>/sbx-base missing; run 'sbxctr update'`
- `pm up` and `pm start` stop when `mnt-workspaces/<primary>/` is missing: `mnt-workspaces/<primary> missing; clone the repo there or set primary in sbxctr.toml`
- After the start, `pm up` runs `git --version` in the agent and warns below 2.48; the warnings never change its exit code
- `pm stop` and `pm start` suit a pause: the containers, their writable layers, and the `egress` volume stay
- `pm start` starts existing containers only; after `pm down`, or after a change of a compose file or a shadow that needs new containers, run `pm up`
- `pm down` deletes the containers and the volume; the next `pm up` creates them again
- `squid.conf` sets `shutdown_lifetime 15 seconds` (Squid's default is 30), so `pm stop` and `pm down` take about 16 seconds for Squid, plus the other services; active connections can be cut when the 15 seconds end, and the proxy `stop_grace_period` (45 s) stays above the lifetime
- With a broker container present, `pm down --now` prints `warning: down --now can stop the broker before it revokes its token` and still runs
- With the broker on, `pm up`, `pm start`, `pm broker-restart`, `pm stop`, and `pm down` take one lock per project; a second one of these commands fails with a message while the first runs (section 12)

With the broker on (section 12), `pm up` and `pm start` also start the token broker, wait until it serves a token, and ask for its key on the host terminal when it needs one; `pm start` and `pm broker-restart` take the same two options as `pm up`.

The first `pm up` pulls the images and can take minutes; see "Troubleshooting".

`sbxctr pm` runs from the project folder and exports these variables for compose:
- `SBXI_NAME=<name>` and `SBX_PRIMARY=<primary>`
- `COMPOSE_FILE`: the effective `compose.yaml`, `compose.podman.yaml`, `compose.broker.yaml` (only with the broker on), and `compose.mounts.yaml`, in this order, as absolute paths joined by `:`
- `SBX_SQUID_CONF`: the absolute path of the effective `squid.conf`
- `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, and `SBX_BROKER_IMAGE` when "Images" resolves one; an unset variable takes the default of the compose file
- With the broker on: `SBXI_GH_APPS_CLIENT_ID`, `SBXI_GH_APPS_INSTALLATION_ID`, `SBXI_GH_APPS_TOKEN_REPOS`, `SBXI_GH_APPS_TOKEN_PERMS_JSON`, `SBXI_BROKER_REFRESH`, `SBXI_BROKER_MAX_RUNTIME`, `SBXI_BROKER_KEY_TIMEOUT`, `SBXI_BROKER_REVOKE_GRACE`, `SBXI_GIT_NAME`, and `SBXI_GIT_EMAIL` (section 12)
- `AGENT_UID=1000` and `AGENT_GID=1000`
- `DOCKER_HOST` for the Podman socket
- `SBXI_MOUNT_TARGETS` for `pm test`: the container targets of the mount entries, one per line
- it unsets `COMPOSE_PROJECT_NAME`, which would override the project name

### Images

By default (`images = "published"`), the sandbox runs the images that CI builds from `images/<image>/` and publishes to GitHub Container Registry (GHCR):

| Variable | Service | Default in the compose file |
|---|---|---|
| `SBX_AGENT_IMAGE` | `agent` | `ghcr.io/bugrasan/sbx-agent:1` |
| `SBX_PROXY_IMAGE` | `proxy` | `ghcr.io/bugrasan/sbx-proxy:1` |
| `SBX_BROKER_IMAGE` | `broker` | `ghcr.io/bugrasan/sbx-broker:1` |

- Each image has its own version `X.Y.Z` in `images/<image>/VERSION`; the compose files name only the major tag, such as `:1`
- CI publishes `:X.Y.Z`, `:X.Y`, `:X`, and an immutable dated tag `:X.Y.Z-<yyyymmdd>.<run number>.<run attempt>`, and rebuilds every image once a week, so a major tag moves
- The `socket` service always runs `docker.io/library/debian:trixie-slim`

For each image, the first match wins:
1. The variable, set in the environment of `sbxctr` and not empty
2. The image's record in `sbx-local/IMAGES.lock`
3. With `images = "local"`: the local tag, when the image is local (see "Local images")
4. The default in the compose file

Lock the published images to their digests, so a moved major tag does not change the project:

| Command | Effect |
|---|---|
| `sbxctr images lock` | Pull each published image with `podman pull` and write `sbx-local/IMAGES.lock`, one record `<variable><TAB><repo>@sha256:<digest>` per image; refuses when the file exists |
| `sbxctr images update` | Pull the images again and rewrite the lock; prints `<variable> <old> -> <new>` or `<variable> unchanged` per image |

- `images lock` prints `locked <variable> <repo>@<short digest>` per record
- `up` uses the lock unless the variable is set in the environment
- The lock never holds a local image or the `socket` image
- To stop using the lock, delete `sbx-local/IMAGES.lock`

A new image, for example one that a fork publishes to `ghcr.io/<owner>/sbx-<image>` for the first time, is not public until the owner of the package sets it.
After its first CI run, the owner opens the package settings in GHCR and sets the visibility to public; until then, `up` and `images lock` cannot pull it without a login.

### Local images (`images = "local"`, `build`)

An image is local when one of these holds, checked in this order:
1. `sbx-local/images/<image>/Dockerfile` exists (a custom image); the build context is `sbx-local/images/<image>/`
2. `base_source` is `file:<path>`; the Dockerfile is `<path>/images/<image>/Dockerfile`, and the build context is `<path>`

`<image>` is `agent`, `proxy`, or `broker`.

| Command | Effect |
|---|---|
| `sbxctr build` | Build every local image with `podman build`; the broker image only with the broker on |
| `sbxctr up --build` | Build the local images, then start |

- The local tag is `localhost/sbx-<image>:<name>-<version>`; `<version>` is the first line of `VERSION` next to the Dockerfile, or `custom` without that file; so two projects on one machine never share a local image
- The agent build gets the build arguments `AGENT_UID=1000`, `AGENT_GID=1000`, and `BASE_IMAGE` when the key `base_image` is set
- Without a local image, `build` stops with `build: nothing to build: base_source is not file: and sbx-local/images/ has no Dockerfile` (exit code 2)
- `up` uses the local tags only with `images = "local"` in `sbxctr.toml`; with `images = "published"`, `build` ends with `note: images = "published"; set images = "local" to use these builds`
- With `images = "local"`, `up` stops when a local tag does not exist: `local image <tag> missing; run 'sbxctr build'`
- An image that is not local still runs the published image, also with `images = "local"`
- A record in `IMAGES.lock` beats the local tag; after you add a custom image, run `sbxctr images update`, which rewrites the lock without the local images

To test a change of the repo's base files or images before a release, point a project at your checkout:

```toml
[general]
base_source = "file:~/code/sandbox-container"
images = "local"
```

Then run `sbxctr update` to copy the checkout's `sbx-base/`, `sbxctr build` to build its images, and `sbxctr up`.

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
3. Set `images = "local"` in `[general]` of `sbxctr.toml`.
4. Run `sbxctr build`, then `sbxctr up`.

The key `base_image` in `[container.agent]` (user or project file) sets the build argument `BASE_IMAGE` of an agent build.
`images/agent/Dockerfile` starts with `ARG BASE_IMAGE=ghcr.io/bugrasan/devcontainer-base-ai/base:latest` and `FROM ${BASE_IMAGE}`, so `base_image` picks another base for a `file:` build; a custom Dockerfile uses it only if it declares `ARG BASE_IMAGE`.
`build` is the only command that reads `base_image`.

### Invariant checks

A shadowed compose file can weaken the isolation of the agent.
`up` and `config validate` therefore run `docker-compose config --format json` on the effective compose files and check with `jq`:
- `agent` has `network_mode: none`
- the `cap_drop` of `agent` contains `ALL`
- no bind mount of `agent` has a source inside `sbx-base/` or `sbx-local/`

Each failed check prints `invariant: <text>`; then `up` stops with `refusing to start; fix the compose files or pass --unsafe` (exit code 1).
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
| `images` | – | Lock the image digests (see "Images") |

The commands `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, and `test` also work without a group.
`init`, `update`, `shadow`, `diff`, `exec`, and `doctor` are top-level commands with no group; `doctor` checks the host tools and needs no project (section 12).
`sbxctr up` runs the command of the default runtime: the key `runtime` (`SBXCTR_RUNTIME`, `sbxctr.toml`, `config.toml`; default `podman`).
Today `podman` runs `pm`, and `docker` stops with `dk (Docker) is not implemented yet`; any other value stops with `runtime is '<value>'; use podman or docker`.
No `pm` command has the name of a group, so a name never means two things.

### Install a copy and run it from any folder

Each release carries `sbxctr.sh` as an asset.
Download it, and run `install` to put the script, the command links, and shell completion in place, so `sbxctr` runs from any folder:

```bash
curl -fsSLO https://github.com/bugrasan/sandbox-container/releases/latest/download/sbxctr.sh
chmod +x sbxctr.sh
./sbxctr.sh install                                  # ~/.local/bin/sbxctr.sh, the link ~/.local/bin/sbxctr, and completion for $SHELL
./sbxctr.sh install --install-dir ~/bin              # the same in ~/bin
./sbxctr.sh install --aliases sc,sbx                 # also the links sc and sbx, and completion for them
./sbxctr.sh install --completion bash,zsh            # completion for both shells
./sbxctr.sh install --no-completion                  # no completion
./sbxctr.sh install --force                          # replace existing targets; also allows a tagged build
```

To update `sbxctr`, download the asset of the new release and run `./sbxctr.sh install --force`.
A checkout of this repository works the same way: run `./sbxctr.sh install` in it.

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
  1. A tagged version such as `5-toml_conf` is refused without `--force`: `install: version <VERSION> is a tagged build; use --force to continue`
  2. A target that is a folder, or a link to a folder, fails with `<target> is a folder; remove it first`, also with `--force`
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
2. The name is the folder name without one leading `_`; it must match the rules of `init` and not be reserved
3. It runs from the project root and needs `sbx-base/` with `MANIFEST`; a missing one stops it with `<root>/sbx-base missing; run 'sbxctr update'` or `<root>/sbx-base/MANIFEST missing; run 'sbxctr update'`
4. It stops with `no project root found: no sbxctr.toml in <folder> or above; run '<command> init --here' in the project folder, or create a project with 'init'` when there is no marker; `init`, `install`, `completion`, `help`, `-h`, `--help`, `-v`, and `--version` need no project
5. There is no fallback to the folder of the script, so any copy can work on any project; `init --here` adds the marker to a project folder that has none

- A project holds no copy of `sbxctr.sh`: the base files come from the project's `sbx-base/` and `sbx-local/`, and the logic of the commands comes from the installed copy
- Hints in messages name the command as you called it, for example `run 'sbxctr update'`
- `sbxctr.sh` refuses a `MANIFEST` of a newer format: `sbx-base/MANIFEST has format <n>; this sbxctr.sh supports 1; install a newer sbxctr.sh`
- Nested projects: the nearest `sbxctr.toml` above the current folder wins
- `runtime` in `[general]` of `sbxctr.toml` sets the runtime of the top-level commands for that project (section 1)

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
sbxctr exec --service broker             # a command in the broker (needs broker = "on")
sbxctr exec --service agent -- ls -l     # -- ends the options
```

- `--service` is `agent` (default), `proxy`, or `broker`; `broker` needs `broker = "on"`; the command defaults to `bash`
- Options end at the first operand or at `--`, so `--service` after the command belongs to the command
- `exec` runs `podman exec -i[t] <name>.<service> <command>`; it adds `-t` only when stdin and stdout are terminals
- It always uses `podman`, whatever `runtime` says, and needs no compose file or mounts file
- The exit status is the one of the command; a container that is not running gives the Podman error

Read the proxy log with `podman logs <name>.proxy` (untested).

## Update the sandbox

`sbxctr update [--dry-run]` fetches the base snapshot again from `base_source` and replaces `sbx-base/`:
- `tag:latest` and `git:latest` resolve to the latest release or the latest commit of `main`; a fixed `tag:<tag>` or `git:<sha>` gets the same snapshot again, so change `base_source` in `sbxctr.toml` to move to another one
- A `file:` source copies the checkout's `sbx-base/` again
- It builds the new snapshot in a temporary folder and checks every hash against `MANIFEST` before it replaces `sbx-base/`; an error leaves `sbx-base/` as it was
- With the same commit and the same files, it prints `sbx-base is up to date (<version>)`
- Otherwise it prints the old and the new version, the changed base files, and every shadow that is stale against the new base (example below); an added or removed base file gets the suffix `[added]` or `[removed]`
- `--dry-run` fetches into a temporary folder, prints the same lines with `would update` in place of `updated`, and writes nothing
- It never edits `sbx-local/`, and it never refuses for stale shadows; merge them before the next `up` (section 4, "Stale shadows"), or set `stale_shadow = "warn"`
- Apply the new files afterwards: `sbxctr up` for compose files, `sbxctr proxy-restart` for `squid.conf`
- It changes neither the images nor the script: `up` keeps an image that exists (see section 7, "Images"), and a new `sbxctr.sh` comes from a release (section 7, "Install a copy and run it from any folder")

```text
sbxctr: updated sbx-base: v7 -> v8
changed:
  compose.yaml
  squid.conf
stale shadows:
  squid.conf   (run 'sbxctr diff squid.conf')
```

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
| Top level | `init`, `update`, `shadow`, `diff`, `images`, `exec`, `completion`, `config`, `cf`, `pm`, `podman`, `dk`, `docker`, `install`, `help`, `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, `test`, `doctor`, `-h`, `--help`, `-v`, `--version` |
| `init` | its options, including `--base-source`; `--code-dir` and `--dir` complete folders; `--here` hides `--name`, `--dir`, and `--code-dir` |
| `update` | `--dry-run`, `--help` |
| `shadow` | `--ack`, `--help`, then the base file names of the project |
| `diff` | `--help`, then the shadowed file names |
| `images` | `lock`, `update`, `--help` |
| `config`, `cf` | `show`, `path`, `gen`, `keys`, `validate`, `mounts`, then the options of each command |
| `pm`, `podman` | `build`, `up`, `ps`, `stop`, `start`, `down`, `proxy-restart`, `broker-restart`, `broker-check`, `test`, `--help` |
| `up`, `pm up` | `--build`, `--unsafe`, `--max-runtime`, `--revoke-grace`, `--help` |
| `start`, `broker-restart`, `pm start`, `pm broker-restart` | `--max-runtime`, `--revoke-grace`, `--help` |
| `broker-check`, `pm broker-check` | `--help` |
| `exec` | `--service` with the values `agent`, `proxy`, and `broker` |
| `completion` | `bash`, `zsh`, then `--aliases`, `--write`; `--force` only after `--write`; no words after `--aliases` |
| `install` | `--install-dir` (completes folders), `--aliases`, `--completion` (then `bash`, `zsh`), `--no-completion`, `--force`; `--completion` and `--no-completion` hide each other; no words after `--aliases` |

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
`sbxctr init` must have created the layout, with `sbx-base/` and `mnt-workspaces/<primary>/`.
Compose reads `name:` from `compose.yaml`, so you need no `-p` option.

The compose files need these variables; `sbxctr` exports them for you (section 7):

| Variable | Value |
|---|---|
| `SBXI_NAME` | The project name `<name>` |
| `SBX_PRIMARY` | The repo folder in `mnt-workspaces/` that the agent starts in; default `<name>` |
| `SBX_SQUID_CONF` | The absolute path of the effective `squid.conf` |
| `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, `SBX_BROKER_IMAGE` | Optional; unset, the compose files use `ghcr.io/bugrasan/sbx-agent:1`, `sbx-proxy:1`, and `sbx-broker:1` |
| `AGENT_UID`, `AGENT_GID` | The user of the agent; `1000` for the published image |
| `COMPOSE_FILE` | The absolute paths of the effective compose files, joined by `:` |

`COMPOSE_FILE` lists the files in this order:
1. `compose.yaml`
2. `compose.podman.yaml`, only on Podman
3. `compose.broker.yaml`, only with the broker on; it also needs the `SBXI_` broker variables of section 7, so the manual path leaves the broker off
4. `compose.mounts.yaml`

The effective file is `sbx-local/<f>` when that exists, else `sbx-base/<f>` (section 4).
This shell function prints its absolute path; define it once per shell:

```bash
eff() { if [ -f "sbx-local/$1" ]; then echo "$PWD/sbx-local/$1"; else echo "$PWD/sbx-base/$1"; fi; }
```

To use the image lock, export its records as well:

```bash
export $(grep -v '^#' sbx-local/IMAGES.lock | tr '\t' '=')
```

### Docker

1. Export the variables that `sbxctr` would set:
   ```bash
   unset COMPOSE_PROJECT_NAME   # it would override the project name
   export SBXI_NAME=<name> SBX_PRIMARY=<primary> AGENT_UID=1000 AGENT_GID=1000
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
   `acceptance.sh` takes no arguments; it needs `SBXI_NAME`, `SBX_PRIMARY`, and `COMPOSE_FILE` (step 1), and it reads the compose command from `COMPOSE` (default `docker-compose`):
   ```bash
   COMPOSE="docker compose" bash "$(eff acceptance.sh)"
   ```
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
If your host user has another UID, build an agent image with your IDs from a checkout of this repo, and use it (untested):

```bash
docker build -t localhost/sbx-agent:<name>-mine \
  --build-arg AGENT_UID=$(id -u) --build-arg AGENT_GID=$(id -g) \
  -f <checkout>/images/agent/Dockerfile <checkout>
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
   export SBXI_NAME=<name> SBX_PRIMARY=<primary> AGENT_UID=1000 AGENT_GID=1000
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
3. Put the GitHub App keys into `[container.broker]` of the user file (section 1)
4. Run `sbxctr doctor` (see "Check the host with `doctor`")

### Enable it for a project

The keys live in the TOML files of section 1: the user file `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml` and the project file `<project root>/sbxctr.toml`.
Every key below is allowed in both files (files `user,project`); precedence is in section 1.
`sbxctr config keys` lists all keys with their files and sections, and `config show` prints the effective values.

| Key | Files | Sections | Default | Use |
|---|---|---|---|---|
| `broker` | `user,project` | `[general]` | `off` | `"on"` turns the broker on |
| `gh_apps_token_repos` | `user,project` | `[container.broker]` | repo name of `origin` | Repos the token may reach, comma-separated names with no owner |
| `gh_apps_token_perms` | `user,project` | `[container.broker]` | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | Comma-separated `name:level`; level `read`, `write`, or `admin` |
| `broker_refresh` | `user,project` | `[container.broker]` | `2700` | Seconds between new tokens; 300 to 3300; checked together with `broker_revoke_grace` |
| `broker_max_runtime` | `user,project` | `[general]`, `[container]`, `[container.broker]` | `4h` | Maximum broker run time; number with optional `s`, `m`, `h`, or `d` (`1.5h` is rejected); `0` (exactly, not `0h` or `00`) turns the limit off and the broker warns at start |
| `broker_revoke_grace` | `user,project` | `[general]`, `[container]`, `[container.broker]` | `600` | Seconds the old token stays valid after a refresh; 60 to 3600 − `broker_refresh` − 60 (see "Refresh and revoke grace") |
| `gh_apps_client_id` | `user,project` | `[container.broker]` | – | Client ID of the app |
| `gh_apps_installation_id` | `user,project` | `[container.broker]` | – | Installation ID (digits) |
| `gh_apps_key_file` | `user,project` | `[container.broker]` | `~/.config/sbxctr/gh-app.pem.age` | Encrypted key file; see the path rule below |
| `age_identity` | `user,project` | `[container.broker]` | empty | `age` identity file for a YubiKey; empty means passphrase; see the path rule below |
| `broker_key_timeout` | `user,project` | `[container.broker]` | `120` | Seconds the broker waits for the key; 10 to 600; also bounds each wait of `pm up`, `pm start`, and `pm broker-restart` (see "Failures are bounded") |
| `down_now_timeout` | `user,project` | `[general]` | `3` | Seconds per container for `pm down --now`; whole number, 1 to 3600; checked only when `--now` is used; env `SBXCTR_DOWN_NOW_TIMEOUT` |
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
- The default repo is the last part of the `origin` URL of `mnt-workspaces/<primary>/`, without `.git`; set `gh_apps_token_repos` when it differs
- With the broker on, the agent needs a Git identity; `host` reads it from `git -C mnt-workspaces/<primary> config user.name` and `user.email`, and the command stops with a hint when one is empty
- Permissions are per category (for example `contents`), not per API call
- A key in a section that does not allow it prints `<file>:<n>: key '<key>' is not allowed in [<section>]; allowed: ...` and is skipped
- The environment names are `SBXCTR_<KEY>`, for example `SBXCTR_BROKER=on` and `SBXCTR_BROKER_MAX_RUNTIME=2h`; they override the key in both files
- Key names say what they configure: `broker_` is the broker process, `gh_apps_` the GitHub App, `gh_apps_token_` its installation token, `age_` host encryption, and `git_` git in the agent; `gh_cli_` is reserved for the `gh` tool and has no key today
- Precedence for each broker key: option (where one exists), `SBXCTR_<KEY>`, project file, user file, default; inside one file, `[container.broker]` beats `[container]`, which beats `[general]`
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
- After you switch `broker` off, `pm stop` and `pm down` still stop (`down`: remove) an existing broker container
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
It prints one line per check, `ok` or `failed`, and exits 1 if a required check fails.

- Required: `bash` 4.3 or later, `podman`, `docker-compose`, `git`, `jq`, `age`, `curl`, `tar`, and `sha256sum`
- `git` older than 2.48 gives a warning, not a failure: relative worktrees need 2.48 or later
- Required on Linux: `systemctl` and `XDG_RUNTIME_DIR`
- Required on macOS: the Homebrew GNU tools on `PATH`, and a running Podman machine
- Optional: `age-plugin-yubikey`, `shellcheck`, `bats`, `timeout` (GNU coreutils 9; the tests need it)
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

Your data lives in four places of the project folder:
- `sbxctr.toml`: the project settings
- `sbx-local/`: your shadows, their ancestors, `SHADOWS`, `IMAGES.lock`, and custom Dockerfiles
- `mnt-home/`: the home mount sources, which may hold credentials
- `mnt-workspaces/`: your repos and worktrees

`sbx-base/` needs no backup: `sbxctr update` fetches it again, and `MANIFEST` records its source and commit.
`sbxctr` never deletes these folders; `pm down` removes only containers, the network, and the volume.

## Troubleshooting

- `util-linux getopt not found: 'getopt -T' must exit 4`: install util-linux (Linux) or `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH` (macOS); the check runs before every command, also `-h`
- `no project root found: no sbxctr.toml in <folder> or above`: no folder at or above the current one holds the marker; `cd` into the project, run `init --here` in the project folder (existing projects), or create a project with `init`
- `<root>/sbx-base missing; run 'sbxctr update'` or `<root>/sbx-base/MANIFEST missing; run 'sbxctr update'`: the project has no base snapshot, for example after a failed fetch in `init`; run `sbxctr update`
- `invalid project name '<name>' from <folder>`: the name of the folder with `sbxctr.toml`, without one leading `_`, breaks the name rules; rename the folder
- `<dir>/sbxctr.toml exists; init --here never overwrites it`: `init --here` keeps an existing marker; edit the file by hand
- `<target> exists; use --force to replace it`: `install` and `completion --write` keep an existing target; add `--force`
- `<cmd>: version <VERSION> is a tagged build; use --force to continue`: `install` and `completion --write` refuse a tagged build without `--force`; `--force` allows it and also replaces existing targets, with no backup
- `<dir> is not on PATH`: `install` wrote its targets, but your shell does not search `<dir>`; add it to `PATH`
- `<file> exists; use --force to replace it (a backup is kept)`: `config gen` keeps an existing config file; add `--force`, or `--diff` to compare first
- `runtime is '<value>'; use podman or docker`: fix `runtime` in `config.toml` or `sbxctr.toml`, or `SBXCTR_RUNTIME` in the environment
- `dk (Docker) is not implemented yet`: `runtime = "docker"`, `dk`, or `docker` has no commands yet; use `pm` or the manual path in section 11
- `no name can be derived from '<repo>'; give --name`: the last part of the repo URL holds no letters or is reserved; pass `--name`
- Slow first `pm up`: it pulls the published images and can take minutes
  - `--userns=keep-id` does not explain it; `podman create` with and without `--userns=keep-id` took about 0.15 s on a warm image (measured)
  - A local build of the agent and proxy images took about 133 s (measured with version 6)
  - The creation of the agent container took about 100 s; the cause is under investigation (unverified)
  - Use `sbxctr up --build` only after a change of a local Dockerfile
- `'<name>' is reserved`: choose another name; `worktrees` collides with `mnt-workspaces/worktrees/`
- `<path> exists; choose another name or remove it`: `init` never reuses a project folder
- `<f> missing in sbx-base/ and sbx-local/; run 'sbxctr update'`: a base file is gone from both folders; `update` fetches the snapshot again
- `stale shadow: <f> (base changed since the shadow)`: an `update` changed the base file of a shadow; merge it as described in section 4, "Stale shadows", or set `stale_shadow = "warn"`
- `no release found in <repo>`: `tag:latest` found no release in `base_repo`; set `base_source` to a `git:` or `file:` source, or fix `base_repo`
- `cannot fetch <what> from <url>`: the download or `git ls-remote` failed; check the network, `base_repo`, and the tag or commit in `base_source`
- `base snapshot check failed: <f>: <reason>`: a fetched file does not match `MANIFEST`; nothing was written, so `sbx-base/` stays as it was; repeat the fetch, or report it for a release
- `file source <path> is not a git work tree`: a `file:` source must name a Git checkout of this repository
- `sbx-base/MANIFEST has format <n>; this sbxctr.sh supports 1; install a newer sbxctr.sh`: install the script of a newer release (section 7)
- `sbx-base/<f> was edited (hash differs from MANIFEST)`: a file in the read-only `sbx-base/` changed; run `sbxctr update` to restore it, and shadow the file to change it (section 4)
- `sbx-local/<f> overrides the base without a SHADOWS record`: move the file away, run `sbxctr shadow <f>`, and copy your changes back (section 4)
- `invariant: <text>` and `refusing to start; fix the compose files or pass --unsafe`: a shadowed compose file breaks an isolation check; fix the shadow (section 7, "Invariant checks")
- `local image <tag> missing; run 'sbxctr build'`: `images = "local"` needs the local build; run `sbxctr build`
- `build: nothing to build: ...`: no image is local; add `sbx-local/images/<image>/Dockerfile` or use a `file:` source (section 7, "Local images")
- `mnt-workspaces/<primary> missing; clone the repo there or set primary in sbxctr.toml`: clone the repo into `mnt-workspaces/<primary>/`, or set `primary` to an existing repo folder
- Pulling an image fails with an authorization error: the package in GHCR is not public yet; its owner sets the visibility (section 7, "Images")
- `init` warns that worktrees will use absolute paths: Git on this machine is older than 2.48; update it, then set `worktree.useRelativePaths` as shown in "Relative worktrees"
- `pm up` warns about Git in the agent below 2.48: relative worktrees fail in the container; use a newer agent image, or a local build on a newer `base_image`
- `warning: could not check Git in the agent`: the agent did not answer `git --version`; check it with `sbxctr pm ps`
- `sbxctr: warning: <file>:<n>: <reason>`: fix or remove that line of the config file; a key outside its allowed sections (`config keys` lists them) or a value that is not quoted prints such a warning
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
- `sbxctr doctor` shows `failed`: install the named tool; on macOS, also start the Podman machine
