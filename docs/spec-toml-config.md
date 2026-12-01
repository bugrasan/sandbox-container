# Spec – TOML config files (sbxctr.sh version `5-toml_conf`)

This spec is the single source of truth for the switch from `KEY=value` config files to TOML.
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
| `[container.broker]` | the token broker container (not on `main` yet) |

- Sections organize keys; they do not change env names (S5)
- There is no `[project]` section: the file decides the scope (S6); a `[project]` header is an unknown section
- Both files may hold every section
- Any other section name prints a warning and skips every key until the next valid header
- A key before the first section header prints a warning and is skipped
- A section that appears twice in one file prints a warning; keys in the repeated section are still read, and a key repeated in the same section and file is a duplicate (S4)

## S3 – keys

Keys are lowercase, separated by `_`, and have no `SBXCTR_` prefix.
Each key lists the sections that allow it.
A key in a section that does not allow it prints a warning and is skipped.
An unknown key prints a warning and is skipped.

Implemented on `main` now:

| key | sections | default | explanation |
|---|---|---|---|
| `code_dir` | general | `~/code` | folder that holds the project folders |
| `sandbox_url` | general | `https://github.com/bugrasan/sandbox-container` | sandbox repository that init clones |
| `complete_names` | general | empty | extra command names for shell completion, separated by spaces |
| `install_dir` | general | `~/.local/bin` | folder that `install` copies sbxctr to |
| `runtime` | general | `podman` | container runtime for top-level commands: podman or docker |

Target mapping for keys that live on `feat/gh-auth-token` only.
`main` does not implement them; whoever merges that branch adds them with these sections:

| key | sections |
|---|---|
| `gh_broker` | general |
| `gh_repos`, `gh_perms`, `gh_refresh`, `gh_max_runtime`, `gh_client_id`, `gh_installation_id`, `gh_key_file`, `gh_age_identity`, `gh_key_timeout` | container.broker |
| `git_author`, `git_app_name`, `git_app_email` | general, container, container.agent |

- Key names are unique across all sections, because the env name drops the section (S5)
- The key table in `sbxctr.sh` holds name, allowed sections, default, and explanation in one place; `config gen`, `config keys`, `config show`, `config validate`, the project file template, and the parser all read it
- List-like values (`complete_names`) stay strings; a code comment at the value parser marks where TOML arrays go when a key needs them

## S4 – TOML subset

Accepted:
- blank lines and full-line `#` comments
- trailing `# comment` after a value, outside quotes
- headers `[name]` and `[name.sub]`, with optional spaces inside the brackets
- `key = value` with optional spaces around `=`; bare keys `[a-z][a-z0-9_]*`
- values:
  - basic strings `"…"` with the escapes `\\`, `\"`, `\t`, `\n`, `\r`
  - literal strings `'…'`, no escapes
  - integers `[+-]?[0-9]+` (stored as their text)
  - booleans `true` and `false` (stored as their text)

Rejected with a warning `<file>:<n>: <reason>`; the line is skipped:
- arrays `[…]`, with the reason `arrays are not supported yet`
- inline tables `{…}`
- multiline strings `"""` and `'''`
- dotted or quoted keys
- unquoted values other than integers and booleans (for example `runtime = podman`), with the reason `value must be quoted`
- unterminated strings and any other text that does not match
- a key repeated in the same section of the same file (the first value stays)

Path values (`code_dir`, `install_dir`) expand a leading `~` or `~/` to `$HOME`, as today.

## S5 – environment variables

- The env name of a key is `SBXCTR_` + the key in uppercase: `code_dir` → `SBXCTR_CODE_DIR`
- The section is dropped; key names are unique, so the mapping is unambiguous
- Limit: an env variable overrides its key for every section and every container; it cannot target one container
  - this may change later; the docs and the architecture decision record the limit

## S6 – precedence

For a lookup of key `k` for container `c` (or no container):

1. command-line option, where one exists (`--code-dir`, `--sandbox-url`, `--install-dir`)
2. env `SBXCTR_<K>`
3. project file: `[container.<c>]`, `[container]`, `[general]`
4. user file: `[container.<c>]`, `[container]`, `[general]`
5. default

- The file decides first, then the section
- Empty values count as unset at every level
- A lookup without a container skips the two container sections
- With the keys on `main`, every key uses `[general]` only; the lookup function still implements the full order so later keys work unchanged
- The container section order is untested until the first key allows a container section; that change adds the test

## S7 – internal compose variables

The script exports variables for compose interpolation that are not config keys.
They move to the prefix `SBXI_`, so no config key can collide with them:

| old | new |
|---|---|
| `SBXCTR_NAME` | `SBXI_NAME` |
| `SBXCTR_MOUNT_TARGETS` | `SBXI_MOUNT_TARGETS` |

- `SBXCTR_` is reserved for config keys (S5); `SBXI_` is reserved for internal variables
- Compose files, `tests/acceptance.sh`, and messages use the new names

## S8 – proxy service rename

- The compose service `egress-proxy` becomes `proxy`; its container is `<name>.proxy`
- `pm proxy-restart` keeps its name and restarts the service `proxy`
- The volume `egress` and the socket path `/run/egress/` keep their names
- `CHANGELOG.md` entries of earlier versions stay as written

## S9 – generated files

`config gen --user` writes the user file `config.toml`; `config gen --project` and `init` write the project file `sbxctr.toml`.
Both have a header, then the same body: every section, every key commented out.

User file header (two lines):

```toml
# sbxctr config file (user); parsed, never sourced; TOML subset (see INSTRUCTIONS.md)
# Precedence: command-line option > environment variable SBXCTR_<KEY> > project sbxctr.toml > this file > default
```

Project file header (three lines):

```toml
# sbxctr project root marker and project config; parsed, never sourced; TOML subset (see INSTRUCTIONS.md)
# The folder that holds this file is the project root; its name without a leading '_' is the project name
# Precedence: command-line option > environment variable SBXCTR_<KEY> > this file > user config.toml > default
```

Body (after the header, each section preceded by a blank line):

```toml
[general]
# folder that holds the project folders
# code_dir = "~/code"
...
# container runtime for top-level commands: podman or docker
# runtime = "podman"

[container]

[container.agent]

[container.proxy]

[container.broker]
```

- Each key appears under every section that allows it, commented out, with its explanation and default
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
- `install` refuses a tagged version: `install: version 5-toml_conf is a tagged build; tagged builds are not installable`, exit 1
- The project-copy check (installed copy older than the project copy) compares only when both versions are plain `<n>`; otherwise it is skipped silently
