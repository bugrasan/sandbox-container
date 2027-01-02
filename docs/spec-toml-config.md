# Spec – TOML config files

This spec is the single source of truth for the config files of `sbxctr`: their format, sections, keys, and precedence.
The command line (verbs, options, help, messages) is specified in `docs/spec-cli.md`.
IDs that are missing here belonged to older versions of the files.

## S1 – files

- User file: `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/config.toml`; an empty `XDG_CONFIG_HOME` counts as unset
- Project file: `<project root>/sbxctr.toml`; it also marks the project root
  - project discovery walks up from the current folder to the first folder that holds a regular file `sbxctr.toml`
- `init` (also `init --here`) writes the project file; `config gen --user` and `config gen --project` write the user and project file
- The key table in `src/config.rs` holds name, file scope, section, default, and explanation in one place; `config gen`, `config keys`, `config show`, `config validate`, and the parser all read it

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

Path values (`code_dir` and `install_dir`) expand a leading `~` or `~/` to `$HOME`, from the config files and from the environment; so do `--dir` and `--code-dir` of `init`, and `--install-dir`.

`aliases` is a string with comma-separated items (`aliases = "sc,sbx"`; item rules in `docs/spec-cli.md`, OP-12 and IM-06).

## S13 – sections by scope (AD-74)

### S13.1 Sections

| section | files | holds |
|---|---|---|
| `[user]` | user only | personal settings of the tool |
| `[project]` | both: a default in the user file, an override in the project file | settings of a project |
| `[agent]` | both, as `[project]` | the `agent` service |
| `[proxy]` | both, as `[project]` | the `proxy` service |
| `[proxy.credentials]` | both, as `[project]` | the credentials of the proxy |

- Every key belongs to exactly one section; a key in another section warns `<file>:<n>: '<key>' is not a key of [<this section>]` with the hint `move it to [<section>]` and is skipped
- `[user]` in the project file warns once `<file>:<n>: [user] is allowed in the user file only` with the hint `move it to <user file>`, and its keys are skipped

### S13.2 Keys

| key | section | file scope | default | explanation |
|---|---|---|---|---|
| `code_dir` | user | user | `~/code` | folder that holds the project folders |
| `install_dir` | user | user | `~/.local/bin` | folder that `install` copies sbxctr to |
| `aliases` | user | user | empty | extra command names for install and completion, comma-separated |
| `hints` | user | user | `on` | print a hint line after each error and warning: on or off |
| `hint_alias` | user | user | `on` | hints and help name an alias that sbxctr was called with: on or off |
| `name` | project | project | none, required | project name, used for the containers (WS-07 of `docs/spec-layout-v2.md`) |
| `runtime` | project | user, project | `podman` | container runtime for top-level commands: podman or docker |
| `relative_worktrees` | project | user, project | `on` | up sets worktree.useRelativePaths in mnt-workspaces/ repos: on or off |
| `down_now_timeout` | project | user, project | `3` | seconds per container for `stop --now` and `down --now`, 1 to 3600 |
| `working_dir` | agent | project | empty | the agent's working directory, inside /workspaces (empty: the image default) |
| `mounts` | agent | project | empty | files and folders of `mnt-home/` in the agent: a list of `"<source>:/home/vscode/<target>[:<mode>]"` (WS-06) |
| `git_author` | agent | user, project | `none` | git identity in the agent: none, host (your global git identity), or app |
| `git_app_name` | agent | user, project | empty | git author name when `git_author` is app |
| `git_app_email` | agent | user, project | empty | git author email when `git_author` is app |
| `image` | agent, proxy | user, project | the published image | image of the service |
| `pull_policy` | agent, proxy | user, project | `missing` | when `up` pulls the image: always, never, missing, daily, weekly, every_<d> |
| `isolation` | agent, proxy | user, project | `container` | what separates the service from the host: `container`, `gvisor` (AD-106), or `microvm` (AD-107); in `config keys`, the row of `[agent]` comes before `mode`, that of `[proxy]` after the images |
| `vm_memory` | agent, proxy | user, project | agent `4096`, proxy `512` | MiB of memory of the microVM; after `isolation` in each section |
| `vm_cpus` | agent, proxy | user, project | agent `2`, proxy `1` | CPUs of the microVM |
| `mode` | proxy | user, project | `shared` | `shared`: one proxy for all projects, with the settings of the user file; `dedicated`: one for this project (AD-103) |
| `proxy_timeout` | proxy | user, project | `60` | seconds `up` and `start` wait for a healthy proxy, 10 to 600 |
| `allowed_hosts` | proxy | user, project | empty | list of the hosts that the agent may reach, besides those of the enabled credential files (AD-99, AD-104) |
| `allowed_hosts_file` | proxy | user, project | empty | file with the allowed hosts, one per line |
| `allow_all_hosts` | proxy | user, project | `false` | `true` opens all public hosts on all ports, HTTPS only (AD-112) |
| `squid_file` | proxy | user, project | empty | own `squid.conf` |
| `folder` | proxy.credentials | user, project | `~/.config/sbxctr/credentials.enabled` | folder with the enabled credential files (AD-102) |
| `age_file` | proxy.credentials | user, project | `~/.config/sbxctr/credentials.age` | `age` file with the credentials |
| `age_identity` | proxy.credentials | user, project | empty | file with the `age` key (empty: a passphrase) |
| `repo` | proxy.credentials | user | `bugrasan/sandbox-container` | Git repository of `cred install`, in the forms of SY-02 (AD-108) |
| `branch` | proxy.credentials | user | `main` | branch, tag, or full commit hash of `repo` |

- The rows are in the order of `config keys`, `config show`, and the generated files: the keys that a user must set come first
- Any other key is an unknown key, and any other section an unknown one: a warning, and it is skipped (HN-08 of `docs/spec-layout-v2.md`)
- A user-only key in the project file warns `<file>:<n>: '<key>' is a user setting` with the hint `put it in <user file>` and is skipped
- A key of file scope `project` in the user file warns `<file>:<n>: '<key>' is a project setting` with the hint `put it in the sbxctr.toml of the project` and is skipped
- Values and their checks: `docs/spec-layout-v2.md` (WS-02, WS-04, WS-07, WS-08, IM-03, HN-02, SY-01, SY-02)
- `allowed_hosts`, `allowed_hosts_file`, and `squid_file` (AD-99):
  - the project file wins over the user file for the hosts, whichever of the two keys it has; in one file, `allowed_hosts_file` wins with a warning
  - an empty `allowed_hosts` is a value; an empty `allowed_hosts_file` or `squid_file` counts as unset
  - a value of a wrong type, a key outside of `[proxy]`, or an entry that is no host name, ends `up`, because the agent would have other hosts than you want
  - a relative path starts at the folder of its config file; a file that an agent can write, also of another project or through a symlink, is refused
- `allow_all_hosts` (AD-112) is `true` or `false`, also in double quotes. Another value, also an empty one, one of a wrong type, or the key outside of `[proxy]` ends `up`, and so does `true` together with `squid_file`. A project file with a list or a `squid_file` of its own, and without this key, ignores that of the user file
- `mode` in `[proxy]` (AD-103): with `shared`, any other key of `[proxy]` and any key of `[proxy.credentials]` in the project file or in the environment is an error (`docs/spec-layout-v2.md`, SP-02)
- `repo` and `branch` of `[proxy.credentials]` (AD-108) are only in the user file, as the files of `cred install` are for all projects; the shared proxy does not depend on them
- `folder`, `age_file`, and `age_identity` of `[proxy.credentials]` (AD-102), a section inside of `[proxy]`: TK-01 to TK-16 of `docs/spec-cli.md`; a value of a wrong type, or a key in another section, ends `up`

### S13.3 Environment names (O47)

- A key of `[user]` and `[project]`, and a key whose name is unique, has the env name `SBXCTR_` + the key in uppercase, as today: `runtime` → `SBXCTR_RUNTIME`, `proxy_timeout` → `SBXCTR_PROXY_TIMEOUT`
- A key that exists in more than one section, or a name that is not specific, has the section in its env name: `SBXCTR_<SECTION>_<KEY>`
  - `pull_policy` → `SBXCTR_AGENT_PULL_POLICY`, `SBXCTR_PROXY_PULL_POLICY`; `working_dir` → `SBXCTR_AGENT_WORKING_DIR`; `mode` → `SBXCTR_PROXY_MODE`; `isolation` → `SBXCTR_AGENT_ISOLATION`, `SBXCTR_PROXY_ISOLATION`, and `vm_memory` and `vm_cpus` likewise; `folder`, `age_file`, and `age_identity` → `SBXCTR_CREDENTIALS_` and the key
  - `name` and the lists `mounts` and `allowed_hosts` have no env name: an exported name would apply to every project, but it belongs to exactly one (WS-07 of `docs/spec-layout-v2.md`); `config keys` prints `env:       none` for them. `allow_all_hosts` has none either, so that no forgotten variable opens the proxy
  - `image` has no `SBXCTR_` name: its env variable is the existing `SBX_<IMAGE>_IMAGE` (`docs/spec-layout-v2.md`, IM-04 step 1)

### S13.4 Precedence

For a key: command-line option where one exists, then the env name of S13.3, then the project file, then the user file (both in the key's one section), then the default.

- There is no section fallback; the lookup reads one section per file
- Empty values count as unset at every level

### S13.5 Generated files

Both files start with a header of comment lines: what the file is, and the precedence of S13.4. User body (`config gen --user`), each key commented out with its explanation and default.
A key has `#` without a blank, `#image = "..."`, and an explanation has `# `, so the two are easy to tell apart (AD-84):

```toml
[user]
# folder that holds the project folders
#code_dir = "~/code"
# folder that 'install' copies sbxctr to
#install_dir = "~/.local/bin"
# extra command names for install and completion, comma-separated
#aliases = ""
# print a hint line after each error and warning: on or off
#hints = "on"
# hints and help name an alias that sbxctr was called with: on or off
#hint_alias = "on"

[project]
# (every [project] key except name; these are defaults for all projects)

[agent]
# (every [agent] key except working_dir)

[proxy]
# (every [proxy] key)

[proxy.credentials]
# (every [proxy.credentials] key)
```

Project body (`config gen --project` and `init`): `[project]` (with an active `name = "<name>"` line), `[agent]` (with `#working_dir = "/workspaces/<repo>"`), `[proxy]`, and `[proxy.credentials]`, each with every key of its section whose file scope includes the project file; no `[user]` section.
The `name` line of `config gen --project` keeps the current valid name (RV-13), also with `--force`; without one it holds the suggestion of WS-07, and without a suggestion it stays commented out (`#name = ""`).
`init` passes its values for `relative_worktrees` and `working_dir` to the generator, which writes these keys without `#`, as it does for `name`; nothing searches the generated text for a line to replace (AD-84).

