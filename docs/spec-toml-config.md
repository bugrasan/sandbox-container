# Spec – TOML config files (sbxctr.sh version `5-toml_conf`)

> **Version 11 (AD-97):** `sbxctr` makes the containers itself. Rules here about compose files, `COMPOSE_FILE`, the `socket` container, the token broker (`[broker]`, `broker-restart`, `broker-check`, `--max-runtime`, `--revoke-grace`), `sbx-local/compose.mounts.yaml`, and `--unsafe` describe version 10 and no longer hold. The rules that replace them are CT, WS-06, and IV in `docs/spec-layout-v2.md`. Isolation 13 removes the old text.

This spec is the single source of truth for the switch from `KEY=value` config files to TOML.
For version 8, section S13 replaces the sections, keys, env names, precedence, and generated bodies of S2, S3, S5, S6, S9, and S12; the parser rules of S1, S4, S7, and S8 stay.
It is a hard break: there is no migration and no support for the old format or the old file names.
The command line (verbs, options, help, messages) is specified in `docs/spec-cli.md`.

## S1 – files

- User file: `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/config.toml`; an empty `XDG_CONFIG_HOME` counts as unset
- Project file: `<project root>/sbxctr.toml`
  - it replaces `.sbxctr` as the project root marker and the project config
  - project discovery walks up from the current folder to the first folder that holds a regular file `sbxctr.toml`
  - a leftover `.sbxctr` or `sbxctr.conf` is ignored; nothing reads, warns about, or converts it
- Both files are parsed by the same bash code and never sourced
- `init` (also `init --here`) writes the project file; `config gen --user` and `config gen --project` write the user and project file
- Every message, hint, usage line, and completion text that names `.sbxctr` or `sbxctr.conf` names `sbxctr.toml` (project) or `config.toml` (user) instead

## S2 – sections

The parser accepts exactly these sections:

| section | meaning |
|---|---|
| `[general]` | settings for the whole tool |
| `[container]` | applies to every `[container.<name>]` |
| `[container.agent]` | the `agent` container |
| `[container.proxy]` | the `proxy` container |
| `[container.broker]` | the token broker container (the `broker_*`, `gh_apps_*`, and `age_identity` keys) |

- Sections organize keys; they do not change env names (S5)
- There is no `[project]` section: the file decides the scope (S6); a `[project]` header is an unknown section
- Both files may hold every section; the file scope of a key (S3) decides which file may hold the key
- Any other section name prints a warning and skips every key until the next valid header; all unknown sections of a file are one warning (HN-08 of `docs/spec-layout-v2.md`)
- A key before the first section header prints a warning and is skipped
- A section or key that appears twice in one file is a syntax error (S4)

## S3 – keys

Keys are lowercase, separated by `_`, and have no `SBXCTR_` prefix.
Each key lists the files and the sections that allow it.
A key in a section that does not allow it prints a warning and is skipped.
An unknown key prints a warning and is skipped; all unknown keys of a file are one warning (HN-08).

Implemented now:

| key | files | sections | default | explanation |
|---|---|---|---|---|
| `code_dir` | user | general | `~/code` | folder that holds the project folders |
| `base_repo` | user, project | general | `bugrasan/sandbox-container` | Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path |
| `base_ref` | user, project | general | `v<VERSION>` | branch, tag, or full commit hash of base_repo |
| `relative_worktrees` | project | general | `on` | up sets worktree.useRelativePaths in mnt-workspaces/ repos: on or off |
| `hints` | user, project | general | `on` | print a hint line after each error: on or off |
| `primary` | project | general | project name | repo folder in mnt-workspaces/ that the agent starts in |
| `stale_shadow` | project | general | `refuse` | up with a stale shadow: refuse or warn |
| `images` | project | general | `published` | images up uses: published or local (local builds) |
| `base_image` | user, project | container.agent | empty | base image for local agent builds (empty: the Dockerfile default) |
| `aliases` | user | general | empty | extra command names for install and completion, comma-separated |
| `install_dir` | user | general | `~/.local/bin` | folder that `install` copies sbxctr.sh to |
| `runtime` | user, project | general | `podman` | container runtime for top-level commands: podman or docker |
| `broker` | user, project | general | `off` | GitHub token broker: on or off |
| `git_author` | user, project | general, container, container.agent | `host` | git author in the agent: host or app |
| `git_app_name` | user, project | general, container, container.agent | empty | git author name when `git_author` is app |
| `git_app_email` | user, project | general, container, container.agent | empty | git author email when `git_author` is app |
| `gh_apps_token_repos` | user, project | container.broker | repo name of `origin` | repos the broker token may use |
| `gh_apps_token_perms` | user, project | container.broker | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | broker token permissions as `name:level` pairs |
| `broker_refresh` | user, project | container.broker | `2700` | seconds before the broker mints a new token, 300 to 3300 |
| `broker_max_runtime` | user, project | general, container, container.broker | `4h` | longest broker run, a whole number with optional `s`, `m`, `h`, or `d`; `0` for no limit |
| `broker_revoke_grace` | user, project | general, container, container.broker | `600` | seconds the broker keeps the old token valid after a refresh, 60 to 3600 − `broker_refresh` − 60 |
| `gh_apps_client_id` | user, project | container.broker | empty | client ID of the GitHub App |
| `gh_apps_installation_id` | user, project | container.broker | empty | installation ID of the GitHub App |
| `gh_apps_key_file` | user, project | container.broker | `~/.config/sbxctr/gh-app.pem.age` | age-encrypted private key of the GitHub App |
| `age_identity` | user, project | container.broker | empty | age identity file for the key (empty: passphrase) |
| `broker_key_timeout` | user, project | container.broker | `120` | seconds the broker waits for the key, 10 to 600 |
| `down_now_timeout` | user, project | general | `3` | seconds per container for `down --now`, 1 to 3600 |
| `proxy_timeout` | user, project | general, container, container.proxy | `60` | seconds `up` and `start` wait for a healthy proxy, 10 to 600 |

`down_now_timeout` follows the generic rules of this spec: env `SBXCTR_DOWN_NOW_TIMEOUT`, then the project file, the user file, and the default `3` (S6); it has no command-line option.
The value is a whole number of seconds from 1 through 3600; `down --now` checks it before it runs any Compose command, and other commands ignore it (`docs/spec-cli.md`, IM-14).

`proxy_timeout` follows the same generic rules: env `SBXCTR_PROXY_TIMEOUT`, then `[container.proxy]`, `[container]`, and `[general]` of the project file and the user file, and the default `60` (S6); it has no command-line option.
The value is a whole number of seconds from 10 through 600; `up`, `start`, and `config validate` check it with the broker on or off, before any Compose command, and other commands ignore it (`docs/spec-cli.md`, IM-15).

File scope (the `files` column):
- `user`: the key is read only from the user file; `user, project`: from both files
- A user-only key in the project file prints the warning `<file>:<n>: '<key>' is a user setting` with the hint `put it in <user file>` and is skipped; `<user file>` is the real path of the user file
  - example: `sbxctr: warning: /home/u/code/demo/sbxctr.toml:2: 'code_dir' is a user setting`, then `hint: put it in /home/u/.config/sbxctr/config.toml`
  - `config validate` reports the same text as an error (`docs/spec-cli.md`, CF-55)
- The checks run in this order, and only the first failed one warns: unknown key, file scope, section
- The env variable (S5) still overrides every key; the file scope limits only the files
- `aliases` replaces `complete_names`: `complete_names` is an unknown key (warning, skipped), and `SBXCTR_COMPLETE_NAMES` is no longer read

The broker keys (`broker`, the `git_*` keys, the `broker_*` keys, the `gh_apps_*` keys, and `age_identity`; `docs/spec-gh-token-broker.md`, section 8) exist on the branch `feat/gh-auth-token`, version `5-toml_conf_broker`.
Every one of them has the files `user,project`, and their sections are in the table above (AD-35).
Names follow the subject (`docs/spec-gh-token-broker.md` CFG-24, AD-38): `broker_` for the broker process, `gh_apps_` for the GitHub App, `gh_apps_token_` for its installation token, `age_` for host age encryption, and `git_` for git in the agent; `gh_cli_` is reserved for the `gh` tool and has no key today.
`broker_max_runtime` and `broker_revoke_grace` are allowed in `[general]`, `[container]`, and `[container.broker]`; the other broker keys stay in `[container.broker]`.
`broker_revoke_grace` is checked together with `broker_refresh`: it must be a whole number from 60 through `3600 - broker_refresh - 60`, and the error names both keys.

- Key names are unique across all sections, because the env name drops the section (S5)
- The key table in `sbxctr.sh` holds name, file scope, allowed sections, default, and explanation in one place; `config gen`, `config keys`, `config show`, `config validate`, the project file template, and the parser all read it
- List-like values (`aliases`) stay strings with comma-separated items (`aliases = "sc,sbx"`; item rules in `docs/spec-cli.md`, OP-12 and IM-06); a code comment at the value parser marks where TOML arrays go when a key needs them

## S4 – TOML

The crate `toml_edit` reads the whole file (AD-101), so everything that TOML allows is accepted: for example dotted and quoted keys, inline tables, and strings of several lines.

A file that is not valid TOML gives no value at all, for example with `runtime = podman`, a string without its end, or a section or key that appears twice:

- a command that needs its values stops with `<file>:<n>: invalid TOML: <reason of the crate>`, because it would run with wrong settings; this holds for `down` too
- `config validate` reports it as an `Error` line, and skips the project checks; with `--project`, only `sbxctr.toml` counts
- `doctor` reports it as an `Error` line, and `config gen --project` stops, as the name in the file is unknown
- the hint says to correct the line

Valid TOML with a wrong meaning gives a warning `<file>:<n>: <reason>` with a hint; the key is skipped, and the others stay (AD-08):

- an unknown section or key, or a key in a wrong section or file (S13)
- a value that is no string, whole number, or boolean: `value must be text, a whole number, true, or false`; whole numbers and booleans are stored as their text
- a list for a key that takes none (`value must not be a list`), another value for a key that takes a list (`value must be a list`), or a list with other items than strings of one line

A config file that the user cannot read is an error with the hint `make it readable for your user, for example 'chmod u+r <file>'`:

- a command that needs its values stops with `cannot read <file>`, because it would run with wrong settings
- `config validate` reports it as an `Error` line, and skips the project checks when it is `sbxctr.toml`
- `config validate --project` ignores an unreadable user file, because its problems belong to `--user`

Path values (`code_dir`, `install_dir`, and the broker keys `gh_apps_key_file` and `age_identity`) expand a leading `~` or `~/` to `$HOME`, from the config files and from the environment; so do `--dir` and `--code-dir` of `init`, and `--install-dir`.
A relative value of `gh_apps_key_file` or `age_identity` resolves against `~/` when it comes from the user file, and against the project root when it comes from the project file; an absolute value stays as is.

## S5 – environment variables

- The env name of a key is `SBXCTR_` + the key in uppercase: `code_dir` → `SBXCTR_CODE_DIR`
- The section is dropped; key names are unique, so the mapping is unambiguous
- Limit: an env variable overrides its key for every section and every container; it cannot target one container
  - this may change later; the docs and the architecture decision record the limit

## S6 – precedence

For a lookup of key `k` for container `c` (or no container):

1. command-line option, where one exists (`--code-dir`, `--sandbox-url`, `--install-dir`, and for one broker run `--max-runtime` and `--revoke-grace`)
2. env `SBXCTR_<K>`
3. project file: `[container.<c>]`, `[container]`, `[general]`; only for keys whose file scope includes the project file
4. user file: `[container.<c>]`, `[container]`, `[general]`
5. default

- The file decides first, then the section
- Empty values count as unset at every level
- A lookup without a container skips the two container sections
- On `main`, every key uses `[general]` only; with the broker keys, the `git_*` keys allow `[container]` and `[container.agent]`, `broker_max_runtime` and `broker_revoke_grace` allow `[general]`, `[container]`, and `[container.broker]`, and the other `broker_*`, `gh_apps_*`, and `age_identity` keys allow `[container.broker]`, so the full order applies
- The options `--max-runtime=<duration>` and `--revoke-grace=<seconds>` of `up`, `start`, and `broker-restart` beat everything else for one broker run; they are never written to a file, and they do not change GitHub's one-hour token life
- The lookup for the broker keys passes the container `broker`, so within one file `[container.broker]` beats `[container]`, which beats `[general]`
- The container section order is covered by the tests that come with the broker keys

## S7 – internal compose variables

The script exports variables for compose interpolation that are not config keys.
They move to the prefix `SBXI_`, so no config key can collide with them:

| old | new |
|---|---|
| `SBXCTR_NAME` | `SBXI_NAME` |
| `SBXCTR_MOUNT_TARGETS` | `SBXI_MOUNT_TARGETS` |
| broker values | `SBXI_GH_APPS_CLIENT_ID`, `SBXI_GH_APPS_INSTALLATION_ID`, `SBXI_GH_APPS_TOKEN_REPOS`, `SBXI_GH_APPS_TOKEN_PERMS_JSON`, `SBXI_BROKER_REFRESH`, `SBXI_BROKER_MAX_RUNTIME`, `SBXI_BROKER_KEY_TIMEOUT`, `SBXI_BROKER_REVOKE_GRACE`, `SBXI_BROKER` |

- `SBXCTR_` is reserved for config keys (S5); `SBXI_` is reserved for internal variables
- Compose files, `tests/acceptance.sh`, and messages use the new names

## S8 – proxy service rename

- The compose service `egress-proxy` becomes `proxy`; its container is `<name>.proxy`
- `pm proxy-restart` keeps its name and restarts the service `proxy`
- The volume `egress` and the socket path `/run/egress/` keep their names
- `CHANGELOG.md` entries of earlier versions stay as written

## S9 – generated files

`config gen --user` writes the user file `config.toml`; `config gen --project` and `init` write the project file `sbxctr.toml`.
Both have a header, then a body; the bodies differ by file scope (S3).

User file header (two lines):

```toml
# sbxctr config file (user); parsed, never sourced; TOML (see INSTRUCTIONS.md)
# Precedence: command-line option > environment variable SBXCTR_<KEY> > project sbxctr.toml > this file > default
```

Project file header (three lines):

```toml
# sbxctr project root marker and project config; parsed, never sourced; TOML (see INSTRUCTIONS.md)
# The folder that holds this file is the project root; the key name in [project] is the project name
# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default
```

User body (after the header, each section preceded by a blank line); it holds every key:

```toml
[general]
# folder that holds the project folders
# code_dir = "~/code"
# Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path
# base_repo = "bugrasan/sandbox-container"
# branch, tag, or full commit hash of base_repo (default: the tag of this sbxctr.sh)
# base_ref = "v8"
# print a hint line after each error: on or off
# hints = "on"
# extra command names for install and completion, comma-separated
# aliases = ""
# folder that 'install' copies sbxctr.sh to
# install_dir = "~/.local/bin"
# container runtime for top-level commands: podman or docker
# runtime = "podman"

[container]

[container.agent]

[container.proxy]

[container.broker]
```

Project body; it holds only the keys whose file scope includes the project file:

```toml
[general]
# Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path
# base_repo = "bugrasan/sandbox-container"
# branch, tag, or full commit hash of base_repo (default: the tag of this sbxctr.sh)
# base_ref = "v8"
# up sets worktree.useRelativePaths in mnt-workspaces/ repos: on or off
# relative_worktrees = "on"
# print a hint line after each error: on or off
# hints = "on"
# repo folder in mnt-workspaces/ that the agent starts in
# primary = "<name>"
# up with a stale shadow: refuse or warn
# stale_shadow = "refuse"
# images up uses: published or local (local builds)
# images = "published"
# container runtime for top-level commands: podman or docker
# runtime = "podman"

[container]

[container.agent]

[container.proxy]

[container.broker]
```

- Each key of the body appears under every section that allows it, commented out, with its explanation and default
- The user and project bodies list `down_now_timeout` under `[general]` as `# down_now_timeout = "3"` with its explanation
- The user and project bodies list `proxy_timeout` under `[general]`, `[container]`, and `[container.proxy]` as `# proxy_timeout = "60"` with its explanation
- Empty sections are still written, so users see the structure
- There is no `[project]` section
- `config gen --force` keeps the backup behavior of today; `--dry-run` prints the file to stdout; `--diff` compares (see `docs/spec-cli.md`, CF-30 to CF-37)
- `init` and `init --here` write the project file from the same function; the project file never gets overwritten by `init`

`config keys` prints one block per key with env name, allowed sections, default, and explanation (`docs/spec-cli.md`, CF-40 to CF-43).

## S10 – version

- `readonly VERSION=5-toml_conf`
- Version format: `<n>` or `<n>-<tag>`, with `<tag>` matching `[a-z0-9][a-z0-9_]*` (the underscore is new; a tag may not start with it)
- The version reader accepts the line `readonly VERSION=<n>` or `readonly VERSION=<n>-<tag>` (`docs/spec-cli.md`, VE-02)
- `-v` and `--version` print the full string
- `install` refuses a tagged version without `--force`: `install: version 5-toml_conf is a tagged build; use --force to continue`, exit 1; with `--force` it installs and replaces existing targets without a backup
- `completion --write` refuses it the same way: `completion: version 5-toml_conf is a tagged build; use --force to continue`, exit 1; with `--force` it writes and replaces existing targets (`docs/spec-cli.md`, IM-09)
- The project-copy check (installed copy older than the project copy) compares only when both versions are plain `<n>`; otherwise it is skipped silently

## S11 – policy template version

- `templates/squid.conf` sets `shutdown_lifetime 15 seconds` and its first line is `# sbxctr-template: 4` (was `3`)
- `config policy` does not overwrite an existing `local/squid.conf`; a copy with an older template version is reported as `[outdated]` (`docs/spec-cli.md`, line `squid.conf:` of `config show`)
- To get the new lifetime, merge the line into `local/squid.conf`, update its version line, and run `pm proxy-restart`; a user may keep a custom lifetime
- The proxy `stop_grace_period` stays above 15 seconds so Squid can exit by itself
- With the template, an ordinary `down` can take about 16 seconds for Squid, plus the other services; active connections may be cut when the 15 seconds end

## S12 – version 7 keys (layout v2)

- `sandbox_url` is removed; in a file it is an unknown key (S3): warning, skipped
- `primary`, `stale_shadow`, and `images` are project keys in `[general]` (O14); env `SBXCTR_PRIMARY`, `SBXCTR_STALE_SHADOW`, `SBXCTR_IMAGES` (S5)
- `base_repo` and `base_ref` are allowed in `[general]` of both files (AD-71); env `SBXCTR_BASE_REPO`, `SBXCTR_BASE_REF`; `init --base-repo` and `--base-ref` beat them for `init`; `base_source` is removed
- `relative_worktrees` is a project key in `[general]`; env `SBXCTR_RELATIVE_WORKTREES` (`docs/spec-layout-v2.md`, WS-04)
- `hints` is allowed in `[general]` of both files; env `SBXCTR_HINTS` (`docs/spec-layout-v2.md`, HN-02)
- `base_image` is allowed in `[container.agent]` of both files; env `SBXCTR_BASE_IMAGE`; only `build` reads it
- The project template writes `primary` as `# primary = "<name>"` with the real project name
- `allowed_hosts`, `allowed_hosts_file`, and `squid_file` (AD-99):
  - the project file wins over the user file for the hosts, whichever of the two keys it has; in one file, `allowed_hosts_file` wins with a warning
  - an empty `allowed_hosts` is a value; an empty `allowed_hosts_file` or `squid_file` counts as unset
  - a value of a wrong type, a key outside of `[proxy]`, or an entry that is no host name, ends `up`, because the agent would have other hosts than you want
  - a relative path starts at the folder of its config file; a file that an agent can write, also of another project or through a symlink, is refused
- `mode` in `[proxy]` (AD-103): with `shared`, any other key of `[proxy]` and any key of `[proxy.credentials]` in the project file or in the environment is an error (`docs/spec-layout-v2.md`, SP-02)
- `repo` and `branch` of `[proxy.credentials]` (AD-108) are only in the user file, as the files of `cred install` are for all projects; the shared proxy does not depend on them
- `folder`, `age_file`, and `age_identity` of `[proxy.credentials]` (AD-102), a section inside of `[proxy]`: TK-01 to TK-16 of `docs/spec-cli.md`; a value of a wrong type, or a key in another section, ends `up`
- Values and their checks: `docs/spec-layout-v2.md` (SY-01, SY-02, WS-02, WS-04, ST-01, BI-07, HN-02)
- S10 for version 8: `readonly VERSION=8`; the project-copy check is removed
- S11 is void: base files carry no `# sbxctr-template:` line; shadows (`docs/spec-layout-v2.md`, SH-*) replace the template version check

## S13 – version 7: sections by scope (T10, AD-74)

### S13.1 Sections

| section | files | holds |
|---|---|---|
| `[user]` | user only | personal settings of the tool |
| `[project]` | both: a default in the user file, an override in the project file | settings of a project |
| `[agent]` | both, as `[project]` | the `agent` service |
| `[proxy]` | both, as `[project]` | the `proxy` service |
| `[broker]` | both, as `[project]` | the token broker service |

- Every key belongs to exactly one section; a key in another section warns `<file>:<n>: '<key>' is not a key of [<this section>]` with the hint `move it to [<section>]` and is skipped
- `[user]` in the project file warns once `<file>:<n>: [user] is allowed in the user file only` with the hint `move it to <user file>`, and its keys are skipped
- `[general]`, `[container]`, and `[container.<name>]` are unknown sections (warning; their keys are skipped until the next valid header), so a v6 config file gets one warning that lists its old sections; `CHANGELOG.md` names the moves
- The `socket` service has no section

### S13.2 Keys

| key | section | file scope | default | explanation |
|---|---|---|---|---|
| `code_dir` | user | user | `~/code` | folder that holds the project folders |
| `install_dir` | user | user | `~/.local/bin` | folder that `install` copies sbxctr.sh to |
| `aliases` | user | user | empty | extra command names for install and completion, comma-separated |
| `hints` | user | user | `on` | print a hint line after each error and warning: on or off |
| `name` | project | project | none, required | project name, used for the containers (WS-07 of `docs/spec-layout-v2.md`) |
| `runtime` | project | user, project | `podman` | container runtime for top-level commands: podman or docker |
| `base_repo` | project | user, project | `bugrasan/sandbox-container` | Git repo of sbx-base/: <owner>/<name> (GitHub), https:// or ssh:// URL, git@host:path, or path |
| `base_ref` | project | user, project | `<VERSION>` | branch, tag, or full commit hash of base_repo |
| `stale_shadow` | project | user, project | `refuse` | up with a stale shadow: refuse or warn |
| `relative_worktrees` | project | user, project | `on` | up sets worktree.useRelativePaths in mnt-workspaces/ repos: on or off |
| `down_now_timeout` | project | user, project | `3` | seconds per container for `down --now`, 1 to 3600 |
| `working_dir` | agent | project | empty | the agent's working directory, inside /workspaces (empty: the image default) |
| `mounts` | agent | project | empty | files and folders of `mnt-home/` in the agent: a list of `"<source>:/home/vscode/<target>[:<mode>]"` (WS-06) |
| `git_author` | agent | user, project | `none` | git identity in the agent: none, host (your global git identity), or app |
| `git_app_name` | agent | user, project | empty | git author name when `git_author` is app |
| `git_app_email` | agent | user, project | empty | git author email when `git_author` is app |
| `base_image` | agent | user, project | empty | base image for building the agent (empty: the Dockerfile default) |
| `image` | agent, proxy, broker | user, project | the published image | image name of the service (Compose `image`) |
| `build` | agent, proxy, broker | user, project | empty | folder with a Dockerfile; set, the service is built (Compose `build`) |
| `pull_policy` | agent, proxy, broker | user, project | `missing` | Compose pull policy: always, never, missing, build, daily, weekly, every_<d> |
| `isolation` | agent, proxy | user, project | `container` | what separates the service from the host: `container`, `gvisor` (AD-106), or `microvm` (AD-107); in `config keys`, the row of `[agent]` comes before `mode`, that of `[proxy]` after the images |
| `vm_memory` | agent, proxy | user, project | agent `4096`, proxy `512` | MiB of memory of the microVM; after `isolation` in each section |
| `vm_cpus` | agent, proxy | user, project | agent `2`, proxy `1` | CPUs of the microVM |
| `mode` | proxy | user, project | `shared` | `shared`: one proxy for all projects, with the settings of the user file; `dedicated`: one for this project (AD-103) |
| `proxy_timeout` | proxy | user, project | `60` | seconds `up` and `start` wait for a healthy proxy, 10 to 600 |
| `allowed_hosts` | proxy | user, project | empty | list of the hosts that the agent may reach, besides those of the enabled credential files (AD-99, AD-104) |
| `allowed_hosts_file` | proxy | user, project | empty | file with the allowed hosts, one per line |
| `squid_file` | proxy | user, project | empty | own `squid.conf` |
| `folder` | proxy.credentials | user, project | `~/.config/sbxctr/credentials.enabled` | folder with the enabled credential files (AD-102) |
| `age_file` | proxy.credentials | user, project | `~/.config/sbxctr/credentials.age` | `age` file with the credentials |
| `age_identity` | proxy.credentials | user, project | empty | file with the `age` key (empty: a passphrase) |
| `repo` | proxy.credentials | user | `bugrasan/sandbox-container` | Git repository of `cred install`, in the forms of `base_repo` (AD-108) |
| `branch` | proxy.credentials | user | `main` | branch, tag, or full commit hash of `repo` |
| `enabled` | broker | user, project | `off` | GitHub token broker: on or off |
| `gh_apps_client_id` | broker | user, project | empty | client ID of the GitHub App |
| `gh_apps_installation_id` | broker | user, project | empty | installation ID of the GitHub App |
| `gh_apps_token_repos` | broker | project | empty | repos the broker token may use, separated by ','; required when the broker is on |
| `gh_apps_key_file` | broker | user, project | `~/.config/sbxctr/gh-app.pem.age` | age-encrypted private key of the GitHub App |
| `age_identity` | broker | user, project | empty | age identity file for the key (empty: passphrase) |
| `gh_apps_token_perms` | broker | user, project | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | broker token permissions as `name:level` pairs |
| `broker_refresh` | broker | user, project | `2700` | seconds before the broker mints a new token, 300 to 3300 |
| `broker_max_runtime` | broker | user, project | `4h` | longest broker run, a whole number with optional `s`, `m`, `h`, or `d`; `0` for no limit |
| `broker_revoke_grace` | broker | user, project | `600` | seconds the broker keeps the old token valid after a refresh, 60 to 3600 − `broker_refresh` − 60 |
| `broker_key_timeout` | broker | user, project | `120` | seconds the broker waits for the key, 10 to 600 |

- The rows are in the order of `config keys`, `config show`, and the generated files, apart from `image`, `build`, and `pull_policy`, which come after `age_identity` in `[broker]`: the keys that a user must set come first
- Removed: `primary` (now `[agent] working_dir`), `broker` (now `[broker] enabled`), `images` (now the image keys), `base_source`, and `sandbox_url`; each is an unknown key (warning, skipped)
- A key of file scope `project` in the user file warns `<file>:<n>: '<key>' is a project setting` with the hint `put it in the sbxctr.toml of the project` and is skipped
- Values and their checks: `docs/spec-layout-v2.md` (SY-01, SY-02, WS-02, WS-04, WS-07, WS-08, ST-01, IM-03, HN-02); the broker keys as in `docs/spec-gh-token-broker.md`, section 8

### S13.3 Environment names (O47)

- A key of `[user]` and `[project]`, and a key whose name is unique, has the env name `SBXCTR_` + the key in uppercase, as today: `base_ref` → `SBXCTR_BASE_REF`, `proxy_timeout` → `SBXCTR_PROXY_TIMEOUT`, `gh_apps_client_id` → `SBXCTR_GH_APPS_CLIENT_ID`
- A key that exists in more than one section, or a name that is not specific, has the section in its env name: `SBXCTR_<SECTION>_<KEY>`
  - `build` → `SBXCTR_AGENT_BUILD`, `SBXCTR_PROXY_BUILD`, `SBXCTR_BROKER_BUILD`; `pull_policy` → `SBXCTR_AGENT_PULL_POLICY` and so on; `enabled` → `SBXCTR_BROKER_ENABLED`; `working_dir` → `SBXCTR_AGENT_WORKING_DIR`; `mode` → `SBXCTR_PROXY_MODE`; `isolation` → `SBXCTR_AGENT_ISOLATION`, `SBXCTR_PROXY_ISOLATION`, and `vm_memory` and `vm_cpus` likewise; `folder`, `age_file`, and `age_identity` → `SBXCTR_CREDENTIALS_` and the key
  - `name` and `gh_apps_token_repos` have no env name: an exported variable would apply to every project, but they belong to exactly one (WS-07 of `docs/spec-layout-v2.md`, CFG-10 of `docs/spec-gh-token-broker.md`); `config keys` prints `env:       none` for them
  - `image` has no `SBXCTR_` name: its env variable is the existing `SBX_<IMAGE>_IMAGE` (`docs/spec-layout-v2.md`, IM-04 step 1)

### S13.4 Precedence

For a key: command-line option where one exists, then the env name of S13.3, then the project file, then the user file (both in the key's one section), then the default.

- There is no section fallback; the lookup reads one section per file
- Empty values count as unset at every level (unchanged)
- The options `--max-runtime` and `--revoke-grace` keep their rule (S6)

### S13.5 Generated files

The headers of S9 stay. User body (`config gen --user`), each key commented out with its explanation and default.
A key has `#` without a blank, `#image = "..."`, and an explanation has `# `, so the two are easy to tell apart (AD-84):

```toml
[user]
# folder that holds the project folders
#code_dir = "~/code"
# folder that 'install' copies sbxctr.sh to
#install_dir = "~/.local/bin"
# extra command names for install and completion, comma-separated
#aliases = ""
# print a hint line after each error and warning: on or off
#hints = "on"

[project]
# (every [project] key except name; these are defaults for all projects)

[agent]
# (every [agent] key except working_dir)

[proxy]
# (every [proxy] key)

[broker]
# (every [broker] key except gh_apps_token_repos)
```

Project body (`config gen --project` and `init`): `[project]` (with an active `name = "<name>"` line), `[agent]` (with `#working_dir = "/workspaces/<repo>"`), `[proxy]`, and `[broker]`, each with every key of its section whose file scope includes the project file; no `[user]` section.
The `name` line of `config gen --project` keeps the current valid name (RV-13), also with `--force`; without one it holds the suggestion of WS-07, and without a suggestion it stays commented out (`#name = ""`).
`init` passes its values for `base_repo`, `base_ref`, `relative_worktrees`, and `working_dir` to the generator, which writes these keys without `#`, as it does for `name`; nothing searches the generated text for a line to replace (AD-84).

