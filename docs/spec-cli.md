# Spec – sbxctr command line

This spec is the single source of truth for the command line: option parsing, help, output, and every command.
Test writers and implementers work from this file and from `docs/spec-toml-config.md` (file formats, keys, precedence).
Every rule has an ID (for example `H-03`) so tests can cite it; IDs that are missing belonged to rules that were removed or replaced.
"The script" in older rules means the program, a Rust binary since version 10 (AD-88).

## Conventions

- `sbxctr` in examples stands for `$PROG`, the program name (PR-02)
- `<project>` is the project folder; `<name>` is `[project] name` in its `sbxctr.toml` (WS-07 of `docs/spec-layout-v2.md`)
- `U` is the user file `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/config.toml`; an empty `XDG_CONFIG_HOME` counts as unset
- `P` is the project file `<project>/sbxctr.toml`
- stdout carries requested output; stderr carries messages, warnings, and errors
- exit codes: 0 ok, 1 runtime error, 2 usage error

## PR – program name

- PR-02 `PROG` is `basename "$0"`, evaluated once at start
  - usage lines, help text, the message prefix `<PROG>: `, `-v` output, and `see` hints use `PROG`
  - `RUN`, in the texts of hints, is `PROG` too

## OP – option parsing

- OP-01 Every command parses its arguments with one parser, `clap`
- OP-02 Short options exist only for `-h` (help, every command) and `-v` (version, top level only)
  - clustered shorts, `-x`, and `-v` after a command are unknown options
- OP-03 Long options accept `--opt value` and `--opt=value` for options with a value
- OP-04 Abbreviated long options are rejected as unknown options
- OP-05 Options end at `--`, except for the first operand rule of `exec` (EX-03)
  - for all other commands options and operands may mix, and every operand count is checked after parsing
  - `POSIXLY_CORRECT` and `GETOPT_COMPATIBLE` do not change option parsing
- OP-06 `-h` or `--help` anywhere before `--` makes the command print its help to stdout and exit 0
  - the check runs before any other validation, before any config or project lookup, and before any file access
  - it wins over every other error, including unknown options and missing values
- OP-07 Value options reject a missing value: `<cmd>: <opt> needs a value`, exit 2
  - for `--code-dir` an empty value counts as missing
- OP-08 A repeated option that is not repeatable is a usage error `<cmd>: <opt> given twice`, exit 2 (today only `init` checks this; the rule now holds for every value option and flag)
- OP-09 Removed names are plain unknown commands (ER-02) or unknown options; no alias, no hint, no migration
- OP-10 A command that takes no operands fails on the first one: `<cmd>: unexpected argument '<arg>'`, exit 2
- OP-11 Exclusive options fail together: `<cmd>: <a> and <b> exclude each other`, exit 2
  - with three or more exclusive options the message names the first two given (in command-line order) that clash
- OP-12 A list option (`--aliases`, `--completion`) takes one comma-separated value: `--aliases=sc,sbx` or `--aliases sc,sbx`
  - each item is trimmed of leading and trailing spaces and tabs
  - empty items are ignored, so `--aliases=` is an empty list and `--aliases=sc,` is the list `sc`
  - an item listed twice is `<cmd>: <opt> lists '<item>' twice`, exit 2
  - the option itself is not repeatable (OP-08): `--aliases a --aliases b` is `<cmd>: --aliases given twice`
- OP-13 An argument that is not valid UTF-8 is a usage error `<cmd>: argument '<arg>' is not valid UTF-8`, exit 2; the command words of `exec` are passed on as they are (AD-92)
  - the matching config key holds the same comma-separated string (spec-toml-config S13.2); for the key, the item rules of the option (IM-06) turn into warnings

## ER – messages and exit codes

- ER-01 Usage errors (exit 2) print two lines to stderr and no usage text:

  ```text
  sbxctr: error: config gen: unknown option '--bogus'
  hint: see 'sbxctr help config'
  ```

  - line 1 is `<PROG>: error: <message>`
  - line 2 is a hint (HN-01): the step for this error if there is one, for example `hint: use bash or zsh`, else `hint: see '<PROG> help <topic>'`; `<topic>` is the group for commands inside a group (`config`, `pm`), the command name for other commands (`init`, `exec`), and empty at top level (`see 'sbxctr help'`)
- ER-02 Message formats (`<cmd>` is the canonical words: `config gen`, `pm up`, `init`; aliases are never used in messages)
  - top level unknown word: `unknown command '<word>'`
  - unknown word inside a group: `<group>: unknown command '<word>'`
  - unknown option: `<cmd>: unknown option '<opt>'` (the token as typed, without a value after `=`)
  - missing value: `<cmd>: <opt> needs a value`
  - repeated option: `<cmd>: <opt> given twice`
  - extra operand: `<cmd>: unexpected argument '<arg>'`
  - exclusion: `<cmd>: <a> and <b> exclude each other`
  - missing required option: `<cmd>: <opt> required` or `<cmd>: <a> or <b> required`
- ER-03 Runtime errors (exit 1) print `<PROG>: error: <message>` to stderr, then their hint (HN-01, HN-04)
  - every error line on stderr is red (`\e[31m`), the whole line, by the color rule of OUT-04
- ER-04 Warnings print `<PROG>: warning: <message>` to stderr and do not change the exit code; on a terminal on stderr (`[ -t 2 ]`) without `NO_COLOR` set, the line is wrapped in the 256-color orange `\e[38;5;208m` ... `\e[0m`; the status lines of `config validate` color only their glyph
  - a hint line follows each warning (HN-01 of `docs/spec-layout-v2.md`)
- ER-05 Success messages are status lines (OUT-01)
- ER-06 Help output goes to stdout with exit 0 in every case (H-01); no usage text goes to stderr any more
- ER-07 The error for a missing project exit 1:
  `<PROG>: error: no project root found: no sbxctr.toml in <cwd> or above`, with the hint `run '<RUN> init --here' in the project folder, or create a project with 'init'`
  - `<cwd>` is `pwd -P`

## H – help

- H-01 Help always goes to stdout and exits 0
  - `sbxctr`, `sbxctr help`, `sbxctr -h`, `sbxctr --help` print the short help (H-12)
  - `sbxctr help <group>`, `sbxctr <group> -h|--help`, and bare `sbxctr <group>` print the group help (H-06, H-07)
  - `sbxctr help <command>` and `sbxctr <command> -h|--help` print the command help (H-08)
  - `sbxctr help <group> <command>` and `sbxctr <group> <command> -h|--help` print the command help
- H-02 `sbxctr -h <word>` and `sbxctr -v <word>` fail with `unexpected argument '<word>'` (exit 2, `hint: see 'sbxctr help'`)
- H-03 Every help line has at most 80 columns
  - exception: the path lines in the group help of `config` (H-07), whose length depends on `$HOME` and `XDG_CONFIG_HOME`
- H-04 Every command and every option has a one-line description in its help
- H-06 Group help of `pm` (`sbxctr help pm`, `sbxctr pm`, `sbxctr pm -h`, same for `podman`): the text of `src/help/pm.txt`
- H-07 Group help of `config` and `cred`, in the same forms: the texts of `src/help/config.txt` and `src/help/cred.txt`
  - `{user_config}` is replaced by the real path `U` (XDG honored); the line stays on one line whatever its length
- H-08 Command help has this layout; `src/cli.rs` holds the texts
  - line 1: `Usage: <PROG> <usage>`
  - blank line, then the description line, then a blank line
  - `Options:` and one line per option: two spaces, the option spec, spaces so that the description starts in column 29; the line `-h, --help` is always last
  - blank line, then `Exit codes: 0 ok, 1 error, 2 usage`
  - example (`sbxctr exec -h`):

  ```text
  Usage: sbxctr exec [--service agent|proxy] [--] [<command>...]

  Run a command in a running container of this project (default: bash).

  Options:
    --service <name>          service: agent (default) or proxy
    --                        end of options; the rest is the command
    -h, --help                show this help

  Exit codes: 0 ok, 1 error, 2 usage
  ```

- H-09 The usage line shows the words as typed, with `cf` shown as `config`, `podman` as `pm`, and `credential` as `cred`; the top-level shortcuts show `up`, `ps`, and so on without `pm`
- H-10 Each option description has at most 52 characters, so a line stays within 80 columns; `-h, --help` is `show this help` everywhere
  - tests compare usage, description, and options of every command word for word (`tests/sbxctr-help.bats`)
- H-11 `help` takes at most two topic words; an unknown topic is `help: unknown topic '<word>'`, exit 2, `hint: see 'sbxctr help'`
  - valid topics: every command, group, alias, and shortcut of TL-01, and `<group> <command>` pairs
- H-12 Short help (`sbxctr -h`): the text of `src/help/short.txt`
  - `sbxctr` is `PROG`, except in the `install` row: there it is the literal name of the installed file (IM-08)

## Top level

- TL-01 The first word selects the command
  - none, `-h`, or `--help`: short help (H-12), exit 0
  - `-v`, `--version`: VE-01
  - `help`, `init`, `update`, `exec`, `keep`, `completion`, `install`, `doctor`, the groups `config` (alias `cf`), `cred` (`credential`), `pm` (`podman`), and `dk` (`docker`), and the shortcuts of `pm`: `up ps stop start down proxy-restart`
  - anything else: unknown command (ER-02), exit 2
- TL-02 The shortcuts load config and find the project only after `-h` handling; they forward to `pm` for runtime `podman` and to the `dk` stub for runtime `docker`
  - an invalid `runtime` value dies with the key named `runtime` in `config.toml`, `sbxctr.toml`, or env `SBXCTR_RUNTIME`: `runtime is '<v>'; use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)`

## CF – `config` group (alias `cf`)

- CF-01 `config` and `cf` are the same group; messages use `config`
  - bare `config` prints the group help (exit 0)
  - an unknown verb is `config: unknown command '<verb>'`, exit 2
- CF-02 Verbs: `show`, `path`, `gen`, `keys`, `validate`, `mounts`, `ca`; there is no `get`, `set`, `unset`, `edit`, `check`, or `policy`
- CF-03 Flags come after the verb (`config show --user`)
- CF-04 `--user` and `--project` exclude each other (OP-11)
- CF-05 Scope rules
  - read verbs `show`, `path`, `validate`: no flag means both scopes; a flag restricts to one scope
  - write verb `gen`: needs one flag; none is `config gen: --user or --project required`, exit 2
  - `keys`, `mounts`, and `ca` take no scope flag; `--user` there is an unknown option
- CF-06 Project lookup
  - the project file is found by walking up from `pwd -P` to the first folder with a regular file `sbxctr.toml`
  - with both scopes and no project, the project scope is skipped without an error
  - with `--project` and no project, the command dies with ER-07, exit 1
  - `mounts` always needs a project (ER-07) with a valid name
- CF-07 TOML parse warnings (`<file>:<n>: <reason>`, spec-toml-config S4) print once per file to stderr as `<PROG>: warning: <file>:<n>: <reason>` before the command output, each with a hint; they wait until the file is read (HN-02, HN-07, and HN-08 of `docs/spec-layout-v2.md`)
- CF-08 Every diff goes from the current file (old side, `---`, `-` lines) to the new content (new side, `+++`, `+` lines): `config gen --diff` (CF-36), `config mounts --diff`, and the changes of `cred install`
  - a missing old file compares as an empty one, so the whole new side shows as `+` lines
- CF-09 `sbxctr` makes the diff itself, in the form of `diff -u`, and colors it by the rules of OUT-04; captured output has no escape code
  - colors:
    - the first two lines (the `--- ` and `+++ ` header): bold `\e[1m`
    - every other line that starts with `@@`: cyan `\e[36m`
    - every other line that starts with `-`: red `\e[31m`
    - every other line that starts with `+`: green `\e[32m`
    - each colored line ends with `\e[0m`; context lines and `\ No newline at end of file` stay plain
  - the header rule is positional, so a removed line `-- x` (printed `--- x`) inside a hunk is red, not bold

### `config show [--user|--project]`

- CF-10 Prints to stdout a header, a blank line, and a table
- CF-11 Header lines use the label width 13 (`printf '%-13s%s\n'`), in this order
  - `user:` then `U`, followed by `   [missing]` (three spaces) when the file does not exist
  - `project:` then `P`; with no project (both-scope mode) the value is `(none)`; omitted with `--user`
  - with `--user` the project line is omitted; with `--project` the `user:` line is omitted
- CF-12 The table follows after one blank line
  - header row `KEY`, `VALUE`, `SCOPE`; one row per key of the key table, in table order, named `<section>.<key>`
  - columns are padded with spaces to the widest cell of the column plus two; the last column is not padded
  - both-scope mode: `VALUE` is the effective value for a lookup without container (spec-toml-config S13.4); `SCOPE` is the origin: `env`, `project`, `user`, or `default`
  - scope-flag mode: only keys set (non-empty) in that file; `VALUE` is the parsed value; `SCOPE` is `user` or `project`; with no such key the table holds only the header row
  - an empty value prints as `""`
  - path keys print with `~` already expanded to `$HOME`
  - env origin: the variable `SBXCTR_<KEY>` is set and not empty; its value is shown
- CF-14 `show` no longer prints name, repo, worktrees, or the mount list; `validate` checks the mounts
- CF-15 Example (both scopes, `HOME=/home/u`, project `/home/u/code/demo`, `SBXCTR_RUNTIME=docker` in env, `install_dir` and `aliases` set in the user file):

  ```text
  user:        /home/u/.config/sbxctr/config.toml
  project:     /home/u/code/demo/sbxctr.toml

  KEY               VALUE         SCOPE
  user.code_dir     /home/u/code  default
  user.install_dir  /home/u/bin   user
  user.aliases      sc,sbx        user
  project.runtime   docker        env
  ```

- CF-16 File scope in `show` (spec-toml-config S13.2)
  - a user-only key never has the `SCOPE` `project`; a value for it in `P` is skipped with the warning of CF-07 and spec-toml-config S13.2
  - `show --project` lists only keys whose file scope includes the project file

### `config path [--user|--project]`

- CF-20 No flag: two lines to stdout, `printf '%-9s%s\n'`: `user:` then `U`, `project:` then `P` or `(none)` outside a project
- CF-21 With a flag: one bare path, nothing else; `--project` outside a project dies with ER-07
- CF-22 The command prints the path whether or not the file exists; exit 0

### `config gen --user|--project [--dry-run|--diff|--force]`

- CF-30 One of `--user` or `--project` is required (CF-05)
- CF-31 `--dry-run`, `--diff`, and `--force` exclude each other (OP-11)
- CF-32 The target is `U` for `--user` and `P` for `--project`; `--project` outside a project dies with ER-07
- CF-34 Default (no mode flag)
  - the target exists (also as a symlink, even dangling): `<target> exists; use --force to replace it (a backup is kept)`, exit 1
  - otherwise `mkdir -p` the folder, write the file, print `<PROG>: wrote <target>`, exit 0
  - an existing `P` always exists inside a project, so `gen --project` needs `--dry-run`, `--diff`, or `--force`
- CF-35 `--dry-run` prints the content to stdout, writes nothing, never touches the target, exit 0, even when the target exists
- CF-36 `--diff` compares the target with the content and writes nothing
  - output is `diff -u --label <target> --label '<target> (template)' <target> <content>` on stdout; a missing target compares as an empty file
  - when both are equal it prints `no differences`
  - exit 0 in every case
- CF-37 `--force` replaces the target
  - an existing file is first saved as `<target>.bak-<UTC YYYYmmddTHHMMSSZ>` (`-<n>` appended on collision; never overwrites a backup) and `saved <bak>` is printed
  - a dangling symlink is removed without backup
  - then the file is written and `<PROG>: wrote <target>` is printed
- CF-38 The content is the header of the scope plus the body of that file (spec-toml-config S13.5)
  - `--user`: the user body, with every key
  - `--project`: the project body, with only the keys whose file scope includes the project file
  - `init` and `init --here` write the same project content

### `config keys`

- CF-40 Prints every key once, in table order, to stdout; blocks are separated by one blank line; no scope flag; works outside a project
- CF-44 One block per key:

  ```text
  <key>
    env:       SBXCTR_<KEY>
    files:     <file>[, <file>]
    section:   <section>
    default:   <default>
    <explanation>
  ```

  - `files:` is the file scope of the key table (spec-toml-config S13.2): `user` or `user, project`
  - `default:` shows the default as in the key table; an empty default prints `""`
  - a key of several sections has one block per section
- CF-45 Example for the first key:

  ```text
  code_dir
    env:       SBXCTR_CODE_DIR
    files:     user
    section:   user
    default:   ~/code
    folder that holds the project folders
  ```

### `config validate [--user|--project]`

- CF-50 Scope selection as in CF-05; both-scope mode outside a project checks the user file only
- CF-51 All checks run; the exit status is 1 when any check reports an error, else 0
- CF-52 TOML file check, for the user file then the project file in scope
  - a missing file prints `<PROG>: <path> not found; nothing to check` to stdout and is not an error (only possible for `U`)
  - each parser problem prints `<PROG>: error: <file>:<n>: <reason>` to stderr (the same reasons as the warnings of CF-07, but not printed twice and with `error:`)
  - without problems it prints `<PROG>: <path> OK` to stdout
- CF-53 The checks of the project, when `P` is in scope, are CM-09 of `docs/spec-layout-v2.md`, after the TOML checks
- CF-54 `--user` reads no project file and needs no project
- CF-55 A user-only key in `P` is a parser problem of CF-52: `<PROG>: error: <P>:<n>: '<key>' is a user setting` with the hint `put it in <U>`, and `validate` exits 1
  - `<U>` is the real user file path; outside `validate` the same text is a warning (CF-07)
- CF-56 `up` uses the same functions for the same checks, so the rules exist once; `validate` reports every problem, and `up` stops before any change

### `config mounts [--update|--force] [--diff]`

- CF-70 It changes the list `mounts` in `[agent]` as SH-07 of `docs/spec-layout-v2.md` says; no flag means `--update`
- CF-71 `--update` and `--force` exclude each other (OP-11)
- CF-74 `--diff` prints the unified diff of the file against the result and writes nothing, also with `--update`
- CF-75 Needs a project (CF-06)

### `config ca [--replace]`

The CA of the proxy (AD-98); it belongs to the host user, so the command needs no project.

- CF-76 Without an option it makes a missing CA, and prints one status line: `<folder>/ca.pem  Created` or `OK`, with the details `until <local date>, <n> days left`; a day that has begun counts
- CF-77 The folder is `ca/` next to the user config file, with mode `0700`; in it are `ca-key.pem`, with key and certificate, and `ca.pem`, with the certificate only, both with mode `0644`
  - `ca-key.pem` is the original: a missing or changed `ca.pem` is written again from it
  - a folder that the group or others can open is refused, `other users can open <folder>, so they can know the key of the CA`, and so is a file without a key and its certificate, `<folder>/ca-key.pem is damaged`; both exit 1, with the hint `run '<PROG> config ca --replace'`
  - a folder that is a symlink is refused, also with `--replace`: `<folder> is a symlink`, because `up` protects only the folder of the user config from a mount
  - a file that is a symlink is refused, `<file> is a symlink`, with the hint above; `--replace` removes the link and leaves its target alone
- CF-78 `--replace` always makes a new CA, valid for 100 days, and prints `Updated`; it overwrites both files and never deletes or renames them, so a container that mounts one sees the new content at once
  - only after others could open the folder, it deletes both files first, because somebody can still have them open; a running container then needs a restart
  - it then restarts each running proxy that has this CA, of all projects, as Squid reads the key only at its start: `<name>.proxy  Restarted`; the containers and the tokens in memory stay
  - the line `agents  Unchanged` follows with the hint `programs that already run in an agent, such as claude, must start again`, or, when the files are new ones, `run '<PROG> stop' and '<PROG> start' in each project that runs`
  - without `podman`, or when it fails, the new CA stays, and a proxy that did not restart is a warning
- CF-79 With 30 days or less left, the line is a warning with the hint of CF-77; an expired CA is an error, `the CA expired on <local date>`, exit 1, with the same hint, and so is one from a clock that was ahead, `the CA is not valid before <local date>`
- CF-80 `up` and `start` need a valid CA; they check it after the settings and before any change
  - a missing one: they make it and print the line of CF-76; containers of the project that run are stopped first, as they still have the files of the lost CA
  - a CA that CF-77 or CF-79 refuses: the same error, exit 1
  - 30 days or less left: on a terminal the question `The CA expires in <n> days. Replace it now? [y/N] `, and `y` does the same as `config ca --replace`; without one, the warning `the CA expires in <n> days` with the hint of CF-77; both go on
- CF-81 `exec` warns in the same way, never asks, and still runs the command; for an expired CA it says `the CA has expired, so HTTPS fails in the agent`; it makes no CA

## CR – `cred`, and the credentials of `up`

The logins of the user for the proxy (AD-102). No message, argument, variable, or plain file ever holds a secret. The group has the alias `credential`.

- TK-01 The enabled credentials are the files `*.toml` in `folder` of `[proxy.credentials]`, by default `credentials.enabled/` next to the user config, or `sbx-local/credentials/` of a project with its own proxy (SP-12 of `docs/spec-layout-v2.md`); other files do not count. Without one that has a login there is no question, no volume, and no variable, and `age` is not needed
- TK-02 `up`, `start`, `proxy-restart`, `update`, and `config validate` check before any change: the keys, each enabled file (TK-03), `age`, `age-plugin-yubikey` when `age_identity` needs it, and that `age_file` and `age_identity` exist. A path in a folder of the agent is refused before it is read, also a credential file or its script, and also behind a symlink. A relative path in a variable starts at the folder where the command was called. `doctor` lists `age` as required when a credential is enabled
- TK-03 A credential file is `<name>.toml`; `<name>` has the characters of a project name
  - `format = 1` is required; a higher number is an error that asks for a newer `sbxctr`, before any other part is read
  - it has either `[inject]` or `[allow]`; both, or none of them, is an error
  - `[inject]` has `hosts`, `header`, and `format`; `user`, `provision`, and `[env]` are optional; any other key is an error with file and line
  - `[allow]` has only `hosts`, which are open without a login (AD-104); these can have a leading dot, for all subdomains. `user`, `provision`, and `[env]` are errors next to it
  - `hosts` of `[inject]` is a list of exact names; `header` is `Authorization` or `X-Api-Key`; `format` contains `{secret}` or `{basic}`, and no `"` or `\`
  - two enabled files with a login for the same host, or with the same variable, and a variable that `sbxctr` sets itself, are errors
- TK-04 `sbxctr` prints `Decrypting <file>` and runs `age -d` before it changes a container; after each start of the proxy, and before the agent starts, it sends the archive through a pipe to `podman volume import`; the line is `<volume>  Loaded  <credentials>`
- TK-05 The volume `<name>.proxy.credentials`, or `sbxctr.shared.proxy.credentials` (SP-11 of `docs/spec-layout-v2.md`), is in memory, has the label of the project, and is mounted only in the proxy, read-only; a volume of this name with other settings is refused. `down` removes it, that of the shared proxy with the last project
- TK-06 `age` runs only when the proxy does not have the credentials of this age file and these files: the volume holds a hash of both, which goes with the credentials
- TK-07 A restart of the proxy keeps the credentials; after `stop`, a reboot, or `proxy-restart` they are sent again. `start` ends with an error when the proxy was made for other hosts, with the hint to run `up`; the label `sbxctr.credentials` has the names of their files and a hash of the hosts, also of those without a login
- TK-08 A failure of `age`, or a missing or invalid secret, ends the command with exit 1 before any container changes, so a running agent keeps its credentials. Credentials that do not arrive end it before the agent starts; the proxy then refuses their hosts
- TK-09 A missing or invalid secret, or an invalid file, is an error that names the credential or the line, never the content
- TK-10 `up` and `proxy-restart` refuse a proxy image or a `squid_file` that does not read `/config/credential-hosts`, before any container changes
- TK-11 After the agent starts, `up` and `start` set its variables with `podman update`, and then run the scripts; `cred provision [<credential>]` does both again, with the script of one credential or of all. Not for an agent in gVisor, which gets its variables when it is made (IS-06 of `docs/spec-layout-v2.md`)
  - the variables of `[env]` reach new sessions at once, and the container stays the same; `SBXCTR_CREDENTIAL_ENV` names them, so those of a disabled credential go
  - `provision = true`: the file `<name>` next to the credential file goes through a pipe into the agent, runs there as its user, and is removed; a failure is a warning with the last line of its messages, and so is a script that does not end within 60 seconds; `sbxctr` keeps at most 64 KiB of its output, as the agent decides what it gets to do. The file must not be executable on the host
- TK-12 `cred set <credential>` stores one secret in `age_file` and keeps the others. It decrypts an existing file, asks for the secret without showing it, or reads one line of stdin without a terminal, and encrypts with a new passphrase, or for `age_identity`; an old file with a passphrase is decrypted with it, also when `age_identity` is set. It replaces the file by a rename, with mode `0600`; a failure keeps the old one. `cred unset <credential>` removes one; without any left, the file goes
- TK-13 For a credential with `{basic}`, `cred set` first asks for the user; an empty answer takes the one of the credential file
- TK-14 An input of several lines is refused, a long line is not cut, and no error of `cred` quotes an argument that is no known name, as it can be the secret; INT and TERM end `age` at once, and the terminal shows input again
- TK-15 `cred enable` and `cred disable` add and remove links from `folder` to `credentials.available/`; no secret and no config file changes; `enable` refuses a file that TK-03 refuses, also together with the enabled ones, and `disable` refuses to remove a file that is no link
  - `enable` shows the hosts: `<name>  Enabled  opens <hosts>`, after `for this project; ` with a proxy of its own
- TK-16 `cred list` prints one line per file of both folders: `<name>  Enabled` or `Disabled`, with the hosts; a wrong file is a warning. `--check` decrypts `age_file` and adds `stored` or `not stored`; a file without a login shows `no login`
- TK-17 The agent reaches the hosts of `allowed_hosts` or `allowed_hosts_file`, and those of all enabled files, and no others (AD-104), unless the proxy is open (PO-01 of `docs/spec-layout-v2.md`). `up` and `proxy-restart` compute them each time; no config file changes. A host with and without a login gets the login
- TK-18 `cred set` and `cred provision <name>` refuse a file without a login
- TK-19 `cred enable [--yes] <credential>...` checks all files together, shows a line `<name>  New  opens <hosts>` for each new one, and asks once; a script is named too. All links are made, or none. Without a terminal it needs `--yes`, else exit 1 and no change. Without a new file there is no question; the next `up` applies the change
- TK-20 `cred disable [--yes] <credential>...` removes the links first, then makes the running proxy new, when it was made for one of them: the shared one, also outside of a project, or that of the project with `mode = "dedicated"`
  - it asks before, with the names of the projects whose agents run, in the words of `up` (SP-08); `--yes`, or no running agent, means no question
  - with "no", or without a terminal and `--yes`, the proxy stays, with a warning whose hint is the same command with `--yes`, or `cred cleanup --force` for a name whose file is gone; this works also when the link is gone already. A failure gives the warning too, unless the proxy has the files no more, and exit 1
  - it needs neither `age` nor its files, nor a registry: the new proxy has the image of the old one, and gets the other logins from it, read under the lock of SP-07. The volume holds the name of the file for each login, so that of a disabled file never stays behind another file for the same host
  - when the logins were not up to date, for example after `cred set`, the next `up` asks `age`; a file that still waits for `up` is left out until then, with a hint
- TK-21 `cred install [--contrib | --all]` without a name fetches `repo` at `branch` (SY-03) and prints a line per file: `<name>  Available`, `Installed`, or `Changed`, with its hosts, and `with a login` or `no login`; a wrong file is a warning. It lists `credentials/`, with `--contrib` `credentials-contrib/`, and with `--all` both, with the source `main` or `contrib`. `--all` with a name, and with `--contrib`, is a usage error
  - a `repo` that an agent can write is refused (SY-02); without any credential file, the error names the key `branch`
- TK-22 `cred install [--contrib] [--yes] <credential>...` checks all files, together with the enabled ones, before the question; it shows a line `New` or `Changed` per file, the whole text of a new one or the differences of a changed one, and the whole script, where every character but ASCII is its number, such as `\u{202e}`, so that none can hide text; a file, a script, or the target of a link that an agent can write is refused; another file in the folder of the enabled ones is an error
  - after `Install and enable? [y/N]`, it asks for the secrets that the age file does not have, in the order of the names; a stored one that fits to the file is kept, with a line that names `cred set`
  - then it writes the age file, the files with mode `0600`, and last the links, all or none; a command that ends before leaves nothing enabled
  - files that are installed and enabled already get no question; without a login, `age` is not needed; without a terminal it needs `--yes`, and reads the secrets from stdin, one per line, each after the line for its user if it has one
- TK-23 The file `<name>` of `credentials-contrib/` is `<name>-contrib` on this computer, for its file, its link, and its secret; a file of `credentials/` with this ending is refused
- TK-24 `cred remove [--yes] <credential>...` asks once, with the projects whose agents it interrupts; then it does what TK-20 says, removes the secrets, and last the files of `credentials.available/`, except one that is enabled for the shared proxy while the project has its own; its secret stays too when both use the same age file. When `age` fails, the secret and the files stay, and the login is gone from the proxy; the command can run again
- TK-25 `cred cleanup [--force]` removes what has no credential file any more (AD-113), for the place that the other `cred` commands use
  - links in `folder` to a file of `credentials.available/` that is gone; a dead link to another place stays, with its secret
  - secrets in `age_file` without a file in `credentials.available/`, and without one of yours in the folder of the enabled files of this place or of the user; the secret of a disabled file stays. It does not see the folders of other projects that use the same `age_file`
  - logins and hosts that the running proxy still has of such a name; it is made new as in TK-20
  - it prints a line `<name>  Remove  <what>` for each and asks once, with the projects whose agents it interrupts; `--force` skips both. Without a terminal it needs `--force`, else exit 1 and no change
  - `age` runs only when there is an age file, and decrypts it once. Before the question, its failure changes nothing; with `--force`, the links and the login in the proxy are gone before `age` runs, and the command can run again. An age file that changed since it was read stays
  - nothing to remove: a line that says so, and exit 0
  - with an age file, it is an error when `credentials.available` is missing or leads to nothing, for example to a disk that is not mounted, as all secrets would look unused; so is a folder of enabled files that leads to nothing

## IN – `init`

- V7-14 Options: `--here`, `--name`, `--dir`, `--repo`, `--code-dir`, `--no-relative-worktrees`, `--interactive`
  - folder and name (O74, O92, O95, AD-78):
    - `--here`: the current folder (`pwd -P`); the name is `--name`, else the folder name
    - `--dir <path>`: that folder, which must not exist yet, while its parent must; the name is `--name`, else the folder name
    - otherwise: the folder is `<code_dir>/<name>`, which must not exist yet, and the name is `--name`, else it comes from the repo URL
    - a name from a URL and every suggestion follow one rule (RV-15): take `<repo>` (below), the folder name, or the rejected `--name`, in lowercase; replace each other character than `a-z`, `0-9`, `-`, and `_` with `-`; merge repeated `-`; drop leading characters that are no letter or digit; cut to 31 characters; drop a trailing `-`; example: `My.App` gives `my-app`
      - nothing left: `init: no name can be derived from '<url>'`, exit 2, with the hint `give --name`; a hint then shows `<name>` as a placeholder
    - an existing folder: `<dir> exists`, exit 1, before any change, with one of these hints:
      - it holds `mnt-workspaces/` but no `sbxctr.toml`, so an earlier `init` was interrupted (RV-16): `to continue, run 'cd <dir>' and '<PROG> init --here' with your other options` (such as `--name` and `--repo`)
      - else: `choose another name with --name, or another folder with --dir`
    - `--here`, `--dir`, and `--code-dir` exclude each other; `--name` goes with each of them
    - a name must follow WS-07 of `docs/spec-layout-v2.md`; nothing is stripped from a folder name, so `_foo` is not valid
    - an invalid name dies before any change, exit 1: `invalid project name '<n>'`, with the hint `use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31`; with `--here` or `--dir` the hint also suggests a valid one, for example `choose a name: <PROG> init --here --name <suggestion>`
    - `init` always writes the name into `sbxctr.toml` as `[project] name`
  - repo (O71): `--repo <url>` is cloned into `mnt-workspaces/<repo>/`; `<repo>` is the last part of the URL after `/` or `:`, without a trailing `/` and `.git`, in its original case
    - `<repo>` matches `^[A-Za-z0-9._][A-Za-z0-9._-]*$` and is not `.`, `..`, or `worktrees`; else `init: --repo: '<repo>' cannot be a folder in mnt-workspaces/`, exit 2, before any change
    - the project name and `<repo>` are independent
  - an existing project file is refused (IN-05): `<dir>/sbxctr.toml exists`, exit 1, with the hint `use another folder; init never overwrites a project`
  - `--repo` is required without `--here` and `--interactive`: `init: --repo required, not empty`
  - `--no-relative-worktrees` writes `relative_worktrees = "off"` under `[project]` (WS-04 of `docs/spec-layout-v2.md`); `init` itself never sets `worktree.useRelativePaths` (AD-69)
  - `--here` keeps existing items; `mnt-home`, `mnt-workspaces`, `mnt-workspaces/worktrees`, or `sbx-local` that exists but is not a folder dies `<dir>/<item> exists and is not a folder`, exit 1, before any change
  - output (AD-77, OUT-01 to OUT-10): first the label lines (OUT-05)

    ```text
    Project folder: <dir>
    Project name:   <name>
    ```

    - with `--interactive`, one more label line follows, then the question (IN-08); nothing changes before the answer, and anything except `y` or `yes` (any case) dies with `aborted`, exit 1:

      ```text
      Clone:          <url> into mnt-workspaces/<repo>/
      Proceed? [y/N]
      ```

      - without a repo the `Clone:` line reads `none (no --repo)`; `--interactive` asks for a missing name and, without `--here`, for a missing repo
    - without `--interactive` there is no plan; each step prints one status line (OUT-01) when it ends
  - steps, in this order, with their status lines (object, then status word and details):
    1. create the missing folders: `mnt-home/`, `mnt-workspaces/worktrees/`, and `sbx-local/`; one line per item: `Created`, or `Exists` for an item that exists (O58)
    2. write `.hidden` (LY-07) when missing: `.hidden  Created` or `Exists`
    3. with `--repo` and a missing repo folder: `git clone -- <url> <dir>/mnt-workspaces/<repo>`, a slow step (OUT-03): `mnt-workspaces/<repo>/  Cloning  <url>`, then `Cloned  <url>`; an existing repo folder: `Exists`; without `--repo`: `mnt-workspaces/  Skipped  no --repo`
    4. write `sbxctr.toml` from the project template: `sbxctr.toml  Created`, without details; these lines are not commented out:
       - `name`, always
       - `relative_worktrees = "off"`, with `--no-relative-worktrees`
       - `[agent] working_dir = "/workspaces/<repo>"`, when step 3 cloned the repo or found its folder (O72, O86); after a failed clone it stays commented out, because `up` refuses a missing folder
       - this step comes after the clone (O85), so an interrupted clone leaves no `sbxctr.toml` and `init --here` can run again
    5. write `sbx-local/IMAGES.lock` (IN-A1 to IN-A3 of `docs/spec-layout-v2.md`), a slow step: `sbx-local/IMAGES.lock  Checking  the registry for the images`, then `Created`, or `Exists`
  - a host Git older than 2.48 adds the line `git  Outdated  <version> is older than 2.48; 'up' cannot set worktree.useRelativePaths` with the warning glyph and the hint `install Git 2.48 or later on the host`, after the label lines
  - failures (O52): a failed step 1, 2, or 4 prints its error line (OUT-01, `Error`) and stops `init` with exit 1, because the later steps need its result; a failed clone or image check prints its error line and the run continues, ending with exit 1
    - the error line is the status line `✘ <object>  Error  <reason>`; no `<PROG>: error:` line repeats it
      - for a clone, `<reason>` is Git's last output line without a leading `fatal: ` or `error: `
    - Git's own output of the clone is hidden; on a failure its last 5 lines follow the error line on stderr, indented by 4 spaces (O54), and the hint comes after them (HN-01, O68)
  - command blocks (T3, AD-70): every block of lines the user may copy has commands without a prefix, so they can be pasted as they are, and text lines as shell comments starting with `# `
    - there is one block, `Next steps:` (O70), with these parts in this order:

      ```text
      Next steps:
        cd <dir>
        # clone your repos into mnt-workspaces/, for example:
        git clone -- <repo-url> mnt-workspaces/<repo>
        # optional: set the working directory of the agent container in sbxctr.toml:
        #   [agent]
        #   working_dir = "/workspaces/<repo>"
        # put home mount sources in mnt-home/, then:
        sbxctr config mounts
        sbxctr up
      ```

      - `cd <dir>`: only when the current folder (`pwd -P`) is not `<dir>`; with `--here` it never appears (OUT-06)
      - the clone and `working_dir` lines: only without `--repo` or after a failed clone; after a failed clone the comment reads `# clone the repo into mnt-workspaces/:`, and the command and the path hold the real URL and `<repo>` (a relative local path is printed as an absolute one)
    - without `--repo`, `<repo-url>` and `<repo>` stay these literal texts; the same command-block rule holds for every multi-line hint of `sbxctr` (HN-03 of `docs/spec-layout-v2.md`)

## CO – `completion`

- CO-02 Without `--write`, the script prints the completion code to stdout
- CO-05 `--force` requires `--write`: `completion: --force needs --write`, exit 2
- CO-06 The shell word is required and exactly one
  - none: `completion: shell required`, exit 2, with the hint `use bash or zsh`
  - other: `completion: unknown shell '<word>'`, exit 2, with the hint `use bash or zsh`
  - a second operand: `completion: unexpected argument '<word>'`, exit 2
- CO-07 Completion offers (both shells); the word lists come from one place and tests compare them with the dispatch table
  - word 1: the words of TL-01 and `-h --help -v --version`; the shortcuts and the commands of `pm`: `up ps stop start down proxy-restart`
  - each command offers its options and `--help`; `-h` is not offered
  - an option already used is not offered again, and neither is one that excludes it (OP-11): `--here`, `--dir`, and `--code-dir` of `init`, `--yes` and `--dry-run` of `update`, `--user` and `--project`, the three modes of `config gen`, and `--update` and `--force` of `config mounts`
  - values: folders after `--dir`, `--code-dir`, and `--install-dir`; `agent proxy` after `--service`; `auto tty plain` after `--console`; the names of the credential files for `cred`
  - `help`: the topics of H-11
- CO-08 Syntax: `completion bash|zsh [--aliases <list>] [--write [--force]]`
  - `--aliases` works with and without `--write`; without it, only the printed code changes
  - the list syntax follows OP-12
- CO-09 The completion code registers the command name `sbxctr`, and then each alias in list order
  - the aliases come from `--aliases` when given, even when empty; else from the `aliases` setting: env `SBXCTR_ALIASES`, then the user file, never the project file (spec-toml-config S13.2)
  - the option beats the key and env; with the option, the key is not read
  - each alias is checked as in IM-06: a bad item in `--aliases` is a usage error (exit 2), a bad item in the key or env is skipped with a warning
  - bash output ends with `complete -F _sbxctr sbxctr <alias>...`; the zsh file starts with `#compdef sbxctr <alias>...`
- CO-10 `--write` installs instead of printing, through the install helper of IM-09
  - bash file: `<dir>/completions/sbxctr`
    - `<dir>` is the first entry of `BASH_COMPLETION_USER_DIR` when set and not empty, else `${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion`
    - plus one symlink `<dir>/completions/<alias>` with the value `sbxctr` for each alias, in name order of CO-09
  - zsh file: `${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions/_sbxctr`
  - output on stdout, in this order:
    - `<PROG>: wrote <file>`
    - bash: one `<PROG>: linked <link>` per symlink
    - zsh: `add this line to ~/.zshrc before compinit:` and `  fpath=(<dir> $fpath)` (`%q`-quoted)
- CO-11 `--write` runs every guard of IM-09 on the file and on each bash symlink, before it writes anything
  - a tagged build is refused without `--force`: `completion: version <VERSION> is a tagged build; use --force to continue`, exit 1; with `--force` the run goes on
  - without `--write` the code is printed on any build (CO-02), and `--force` alone stays a usage error (CO-05)
  - an existing target, also a dangling symlink or a symlink that already points to `sbxctr`, needs `--force`: `<target> exists; use --force to replace it`, exit 1
  - a folder target is refused also with `--force`: `<target> is a folder`, exit 1, with the hint `remove or rename the folder, then run the command again`
  - `--force` allows a tagged build and replaces the file and every symlink; no backup is kept
  - this fixes two defects of the v4 logic: `--force` moved the file into a folder of the target name, and a dangling symlink was replaced without `--force`
- CO-12 Completion offers for `completion` and `install` (replace their CO-07 bullets)
  - `completion`: `bash zsh`; then `--aliases --write --help`; `--force` only when `--write` is already on the line; no candidates after `--aliases`
  - `install`: `--install-dir --aliases --completion --no-completion --force --help`
    - folders after `--install-dir`; no candidates after `--aliases`; `bash zsh` after `--completion`
    - `--completion` and `--no-completion` hide each other

## EX – `exec`

- EX-01 Syntax: `exec [--service agent|proxy] [--] [<command>...]`
- EX-02 `--service` takes `agent` (default) or `proxy`; any other value is `exec: unknown service '<v>'`, exit 2, with the hint `use agent or proxy`
- EX-03 Options end at the first operand or at `--`, so `exec ls -l` and `exec -- ls -l` both run `ls -l`; `--service` and `-h` after the command belong to the command
  - the help check of OP-06 looks only at the tokens before the first operand
- EX-04 The command defaults to `bash`
- EX-05 The project is found like other commands (ER-07); the folder may be any folder inside the project
  - the name is `[project] name`, checked as in WS-07 of `docs/spec-layout-v2.md`
- EX-06 Container name: `<name>.<service>`; for the shared proxy `sbxctr.shared.proxy` (SP-06 of `docs/spec-layout-v2.md`)
- EX-07 The script requires `podman` (`podman not found`, exit 1) and runs `exec podman exec -i[t] <name>.<service> <command>...`
  - `-i` is always passed
  - `-t` is added only when stdin and stdout are both terminals (`[ -t 0 ] && [ -t 1 ]`)
  - the command words are passed unchanged
- EX-08 `exec` replaces the shell, so the exit status is the one of `podman exec` and so of the command; it may be larger than 2
  - a container that is not running yields the podman error and its status; the script adds no message
- EX-10 It warns when the CA expires soon (CF-81)
- EX-09 No config key is read except `[project] name` (EX-05) and `runtime`-independent behavior: `exec` always uses `podman`, whatever the `runtime` key says
- EX-11 `attach` opens the one terminal of an agent in a microVM (AD-107): it replaces itself with `podman attach --detach-keys=ctrl-p,ctrl-q <name>.agent`, after the hint `press Ctrl-P, then Ctrl-Q, to leave; the agent goes on. 'herdr' opens more windows`
  - without a running agent: `container <name>.agent does not run`, with the hint `run '<RUN> up'`
  - an agent with another isolation: `<name>.agent does not run in a microVM, so it has no terminal of its own`, with the hint `run '<RUN> exec' to open a shell`
  - stdin or stdout is no terminal: `attach needs a terminal`; each exit 1
  - `up` and `start` end with the hint `run '<RUN> attach' to open the terminal of the agent` for such an agent
- EX-12 For an agent in a microVM whose image has the label `sbxctr.sshd=1`, `exec` replaces itself with `ssh` (AD-110, IS-12 of `docs/spec-layout-v2.md`): `podman unshare nsenter --net --target <pid> -- ssh -F none -p 2222 -i <key> -o <option>... -tt|-T vscode@<address of the agent> -- <command>`
  - `<command>` is `cd <working directory of the container> && { <words>; exit $?; }`, each word in single quotes, so that it arrives byte by byte as with `podman exec`; without words it is `bash`. `-tt` only when stdin and stdout are terminals
  - `ssh` runs in `sbx-local/.ssh/`, as it gives a meaning to `%`, `$`, and quotes in the path of a key
  - all words are one argument of `ssh`, which Linux limits to 128 KiB: `the command is too long for an agent in a microVM: at most 128 KiB with its quotes`, exit 1
  - the exit status is the one of the command, 128 and the number for a signal, or 255 from `ssh`
  - unlike `podman exec`, it returns without a terminal only when each process that the command left behind has closed its output
  - before each connection, `sbxctr` reads the host key from the container; without one: `<name>.agent has no host key for SSH`, and another text than one `ssh-ed25519` key: `the host key of <name>.agent is not valid`, each exit 1
- EX-13 With such an agent, the hint at the end of `up` and `start` is `run '<RUN> exec' for a shell in the agent, or '<RUN> attach' for its terminal`

## KP – `keep` (AD-87)

`keep` saves files that live only in a container to a new folder of the project.

- KP-01 Syntax: `keep [--service agent|proxy] [--force] [--console <form>] <path>...`
  - without a path it prints its command help on stdout and exits 0, before any project lookup
  - it exists at top level only; `pm keep` is unknown
- KP-02 `--service` follows EX-02, also with its error text; the container is that of EX-06
- KP-03 With `runtime = "docker"` it ends with the message of `dk` (IM-03)
- KP-04 Paths of the agent: `~`, `~/<p>`, `<p>`, and `$HOME` or `$HOME/<p>` of the host stand for `/home/vscode` and `/home/vscode/<p>`
  - order: `/home/vscode` and paths below it stay as they are; then `$HOME` is replaced, only on a component boundary; an empty `HOME` or `/` replaces nothing
  - any other absolute path is a path in the container
  - an empty path of the agent stands for its home folder
  - for `proxy` only absolute paths are valid, and `$HOME` is not replaced: `path '<p>' is not absolute` with the hint `name the full path in the container, for example /tmp/<file>`, exit 2
  - double slashes, `.` components, and trailing slashes are dropped; a `..` component is an error: `path '<p>' contains '..'`, exit 2
- KP-05 Refused paths, each exit 1:
  - `/`, `/proc`, `/sys`, `/dev`, and everything below the last three, also with `--force`: `cannot copy <path>` with the hint `name a deeper path, outside /proc, /sys, and /dev`
  - a path with a control character; the message shows it quoted
  - a path with `*`: `podman cannot copy a path with '*': <path>` with the hint `name the folder above it`
  - two paths that are equal or nested: `paths '<a>' and '<b>' overlap` with the hint `name only the outer one`
  - of the agent, without `--force`: `/home`, `/home/vscode`, and `.config`, `.local`, `.local/bin`, and `.cache` in it: `<path> also holds files of the image` with the hint `name a deeper path, or use --force`
- KP-06 It takes the project lock (CMD-33 of `docs/spec-layout-v2.md`), so that no `up` or `down` runs during the copy, and then runs the check of CM-11
- KP-07 A missing container is an error: `container <name>.<service> does not exist` with the hint `run '<RUN> up'; files of a removed container are gone`
- KP-08 A path that is a mount of the container, lies in one, or contains one is refused, also with `--force`: `<path> overlaps the mounts of <name>.<service>: <mount>, ...` with the hint `files of a mounted host folder are on the host already; name paths outside the mounts`
  - the mounts are the destinations in `.Mounts` of `podman inspect`; a `tmpfs` is not among them
  - only the path as named counts: a symlink in it that leads into a mount is not noticed, and the copy can then lack files
  - a running container in gVisor is refused after these checks (IS-07 of `docs/spec-layout-v2.md`)
- KP-09 The copy goes to `sbx-keep/<service>.<yyyymmdd-hhmmss>/<path in the container>` in the project; all paths of one run share the folder
  - the time is the local time of the host; when the name exists, `-1`, `-2`, and so on follow it
  - `keep` never changes an earlier copy, and nothing in `sbxctr` deletes one
  - `sbx-keep` that is a symlink or no folder is an error with the hint `move it away`; it gets mode `0700` on every run
- KP-10 The copy uses `podman cp` with an absolute target in the staging folder `sbx-keep/.partial.<random>/`, which is renamed when all copies are complete
  - a symlink given as the path is followed inside the container; symlinks inside a folder are copied as symlinks
  - `podman cp` reads the container path as a glob pattern, so `[`, `]`, `?`, and `\` in it are escaped
  - `/tmp` and paths below it in a stopped `proxy` are refused: `<name>.<service> is not running, so its files in /tmp are gone` with the hint `start it, and copy the files while it runs`; `podman cp` would copy the `/tmp` of the image and exit 0
  - each copy must exist and be a regular file or a folder, not a symlink: `podman cp` can exit 0 without a copy
  - failure: `cannot copy <path> from <name>.<service>`, exit 1, with the hint `check the path, also the target of a symlink; files in /tmp of a stopped container are gone`
- KP-11 All or nothing: after a failure, INT, or TERM no staging folder and no lock is left, also with copied folders that you cannot read or write
  - a cleanup that fails warns with the leftover path and still releases the lock
  - a leftover `.partial.*` folder, for example after KILL, is removed by the next `keep`, which holds the lock
- KP-12 Output: one line `<path>  Copied  sbx-keep/<folder>/<path in the container>` per path, in the given order; a path below the agent's home folder is shown relative to it
  - a running container warns: `<name>.<service> is running; files that changed during the copy can be inconsistent`
  - its hint for the agent is `for a consistent copy, run '<RUN> stop', then the same command again`; for the proxy `do not stop the container for a copy of /tmp; stopping deletes its files`
- KP-13 Next steps (OUT-06), only for copies below the agent's home folder and not for the paths that need `--force`
  - per copy: `mkdir -p` of the parent when it is missing, then `cp -a <copy> mnt-home/<p>`
  - when `mnt-home/<p>` exists, or a folder above it is a symlink, a comment replaces the commands and says to move it away first: a symlink that the agent planted there would lead `cp` to a file outside the project
  - a name that a mount entry cannot hold gets a comment instead
  - a copy with a comment instead of `cp` still gets its entry and the commands below; when no name fits an entry, only the comments appear
  - for paths with more than one component: the exact entries of `[agent] mounts` as comments, before `config mounts`, which would otherwise add the whole top-level folder
  - `<RUN> config mounts` when a copy has one component, and `<RUN> up` last
- KP-14 It never starts, stops, pauses, or recreates a container, and changes neither `mnt-home/` nor the mounts

## UP – `update`

- UP-01 `update [--dry-run] [--yes]` is CM-05 of `docs/spec-layout-v2.md`; any operand is `update: unexpected argument '<arg>'`, exit 2
- UP-11 `-h` works before the project lookup (OP-06)

## IM – `install`, `pm`, `dk`

- IM-02 The commands of `pm` and their shortcuts are `up`, `ps`, `stop`, `start`, `down`, and `proxy-restart` (CT of `docs/spec-layout-v2.md`); errors follow ER-01 and ER-02
- IM-03 `dk` and `docker` exit 1 with `dk (Docker) is not implemented yet; see INSTRUCTIONS.md`; `dk -h` prints the command help (H-09) first
- IM-04 Syntax: `install [--install-dir <dir>] [--aliases <list>] [--completion <list>|--no-completion] [--force]`
  - options are parsed as in OP-01; `-h` works (OP-06); no operands (OP-10)
  - `--completion` and `--no-completion` exclude each other (OP-11)
  - `--completion` with no item left after OP-12: `install: --completion needs a value`, exit 2
  - a `--completion` item other than `bash` or `zsh`: `install: unknown shell '<word>'`, exit 2, with the hint `use bash or zsh`
  - order: help, then usage errors (exit 2), then the tagged-build guard (IM-09; skipped with `--force`), then config and the other guards
- IM-05 The install folder `<dir>` is `--install-dir`, else the `install_dir` setting (env `SBXCTR_INSTALL_DIR`, then the user file, never the project file), else `~/.local/bin`; a leading `~` or `~/` expands to `$HOME`
- IM-06 Aliases (the same rules serve `completion`, CO-09)
  - the list comes from `--aliases` when given, even when empty; else from the `aliases` setting (env `SBXCTR_ALIASES`, then the user file, never the project file); default empty
  - one list serves the command links of IM-08 and the completion names
  - a valid alias matches `^[A-Za-z0-9_+][A-Za-z0-9._+-]*$`: letters, digits, `.`, `_`, `+`, and `-`, no leading `.` or `-`, so no `/` and no whitespace
  - reserved name: `sbxctr`
  - in `--aliases`, a bad item is a usage error, exit 2:
    - invalid: `<cmd>: invalid alias '<n>'`, with the hint `use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'`
    - reserved: `<cmd>: alias '<n>' is reserved`
    - duplicate: `<cmd>: --aliases lists '<n>' twice` (OP-12)
  - in the key or env, a bad item is skipped with a warning (ER-04) and the other items are used:
    - invalid: `skipping alias '<n>': the name is invalid` with the hint `use letters, digits, '.', '_', '+', and '-'; no leading '.' or '-'`
    - reserved: `skipping alias '<n>': the name is reserved` with the hint `remove it from the key aliases; it works without an alias`
    - duplicate: `skipping alias '<n>': listed twice` with the hint `remove one of them from the key aliases`
  - `<cmd>` is `install` or `completion`
- IM-07 Completion shells
  - `--completion <list>`: the listed shells, in list order
  - `--no-completion`: no completion
  - neither: the basename of `$SHELL`; `bash` selects bash and `zsh` selects zsh, so `/bin/bash`, `/usr/bin/zsh`, and `/opt/homebrew/bin/bash` all match
  - any other basename, or `SHELL` unset or empty: no completion, and the warning `SHELL is '<value>', not bash or zsh; no completion installed` with the hint `use '--completion bash' or '--completion zsh'`; `<value>` may be empty
  - the detection reads only `$SHELL`, never `$BASH_VERSION` (the script always runs in bash) or the parent process
- IM-08 Targets, in this order
  1. `<dir>/sbxctr`: a copy of the running program, mode 755 (AD-111)
  2. `<dir>/<alias>` for each alias in list order: a symlink with the relative value `sbxctr`
  3. for each shell of IM-07, in order: the targets of CO-10, with the alias list of IM-06
  - called through an alias, the installed copy reports the alias as `PROG` (PR-02)
- IM-09 Install helper, shared by `install` and `completion --write`
  - it checks every target of the run before it writes any; the first failed check dies, exit 1, and nothing is written
  - checks, in this order:
    1. tagged build, without `--force`: `<cmd>: version <VERSION> is a tagged build; use --force to continue`, before config is read
    2. folder: a target that is a folder, or a symlink to a folder: `<target> is a folder`, also with `--force`
    3. same file (only the copy `<dir>/sbxctr`): when `readlink -f <target>` is the source: `<target> and <src> are the same file`, also with `--force`
    4. existing: a target that exists or is a symlink (also dangling, also one that already has the wanted value): without `--force`, `<target> exists; use --force to replace it`
  - `--force` skips only check 1 and check 4: it allows a tagged build and replaces existing targets; check 2, check 3, and all other validation still apply
  - then it writes each target in order
    - `mkdir -p` its folder
    - write a temp entry in the same folder (`mktemp "<folder>/.<name>.XXXXXX"`, for a symlink a temp link), then `mv -f` it onto the target
    - a trap removes a temp entry left by a failure
  - `--force` keeps no backup
  - a tagged build installs only with `--force`, so existing targets selected for the run, such as an installed release copy `<dir>/sbxctr`, are replaced without a backup
  - output per target on stdout (ER-05): the copy prints `<PROG>: installed <target>`, a completion file `<PROG>: wrote <target>`, each symlink `<PROG>: linked <target>`
- IM-10 Hints
  - install, after all targets are written: when `<dir>` is not on `PATH` (compared as given and as `pwd -P`, a trailing `/` ignored), the warning `<dir> is not on PATH` with the hint `add this line to the startup file of your shell: 'export PATH="<dir>:$PATH"'`
  - zsh completion: the two `fpath` lines of CO-10, right after its `wrote` line
  - bash completion: no hint
- IM-11 Example: `HOME=/home/u`, `XDG_DATA_HOME` and `BASH_COMPLETION_USER_DIR` unset, `PROG` `sbxctr`, run `sbxctr install --install-dir /home/u/bin --aliases=sc --completion=bash,zsh`; stdout:

  ```text
  sbxctr: installed /home/u/bin/sbxctr
  sbxctr: linked /home/u/bin/sc
  sbxctr: wrote /home/u/.local/share/bash-completion/completions/sbxctr
  sbxctr: linked /home/u/.local/share/bash-completion/completions/sc
  sbxctr: wrote /home/u/.local/share/zsh/site-functions/_sbxctr
  add this line to ~/.zshrc before compinit:
    fpath=(/home/u/.local/share/zsh/site-functions $fpath)
  ```

  - when `/home/u/bin` is not on `PATH`, stderr gets `sbxctr: warning: /home/u/bin is not on PATH`
- IM-12 `install` never removes or edits other files
  - an alias dropped from the list keeps its old link
  - the link `<dir>/sbxctr` of version 10 counts as existing (IM-09); `--force` replaces the link, and its file `<dir>/sbxctr.sh` stays
  - shell startup files (`~/.bashrc`, `~/.zshrc`) are never edited
- IM-16 `ps` runs `podman ps -a` with the columns of a table; its output passes through unchanged (OUT-09)
- IM-14 `stop --now` and `down --now` (also in `pm`, and the aliases of the group; AD-115)
  - `--now` is a flag without a value; `stop` and `down` without it give each container its own stop timeout (CT-07)
  - with `--now` each container, also the shared proxy when the last agent ends, has the setting `down_now_timeout` in seconds (default `3`)
  - `down_now_timeout` is a whole number of seconds from 1 through 3600 (`docs/spec-toml-config.md`, S13.2); the check runs only when `--now` is used, before any change
  - an invalid value dies with exit 1 and the message `down_now_timeout '<value>' is invalid; use whole seconds from 1 to 3600`
  - `--now` rejects a value (`--now=1`) and a second `--now` (OP-07, OP-08); `stop` and `down` without `--now` ignore an invalid `down_now_timeout`
- IM-15 Proxy health wait of `up` and `start` (issue #37): at most `proxy_timeout` seconds before the agent starts (CT-04, CT-10)
  - `proxy_timeout` is a whole number of seconds from 10 through 600, default `60` (`docs/spec-toml-config.md`); the check runs before any change
  - an invalid value prints `proxy_timeout '<value>' is invalid; use a number of seconds from 10 to 600` and exits 1; other commands ignore it
  - on timeout the command dies with `the proxy is not healthy within <n>s; see 'podman logs <name>.proxy', or raise proxy_timeout`, and the agent is not started

## VE – version

- VE-01 The version is `<major>.<minor>.<patch>` (AD-94), with `-dev` between two releases; `-v` prints `<PROG> version <VERSION>, build <commit>`, without the build part when built outside Git
- VE-05 `install` and `completion --write` accept a release without `--force`, and refuse a tagged version such as `11.0.0-dev` (IM-09)

## OUT – output conventions (AD-77, AD-82, AD-83)

These rules hold for every `sbxctr` command; they replace the message texts that the rules listed in OUT-10 quote.
They follow Docker Compose: a glyph, the object, then a capitalized status word ([compose](https://github.com/docker/compose): `cmd/display/tty_layout.go`, `cmd/display/plain.go`, `pkg/api/event.go`).

- OUT-01 Status line: one line on stdout per object a command changes or checks, printed when its step ends
  - tty form: ` <glyph> <object>  <Status>  <details>`; `<details>` is optional
  - plain form: `<object> <Status> <details>`, with single spaces and no glyph
  - glyphs: `✔` done, `-` skipped, `!` warning, `✘` error
  - in the tty form the object column has the width of the widest object of the command, and the status column the width of its widest status word
  - color by the rule of OUT-04: `✔` green, `!` yellow, `✘` red, `-` plain
- OUT-02 Status words, capitalized past tense or state (O56): `Created`, `Exists`, `Skipped`, `Cloned`, `Fetched`, `Up to date`, `Changed`, `Updated`, `Added`, `Removed`, `Written`, `Saved`, `Set`, `Locked`, `Copied`, `Unchanged`, `Restarted`, `Installed`, `Linked`, `OK`, `Missing`, `Outdated`, `Warning`, `Error`
- OUT-03 Slow steps (a clone, a fetch, an image pull) print a working line first, with the `-ing` word: `Cloning`, `Fetching`, `Pulling`
  - tty: the working line ` … <object>  <Working>  <details>` has no newline; when the step ends, `\r` and `\e[2K` erase it, and the status line takes its place
  - a step whose tool writes to the terminal while it runs (the image pulls of IM-06) ends its working line with a newline first, so no other output lands on it
  - plain: the working line is a line of its own, before the status line
  - no line shows an elapsed time (O77, replaces O59), so the output of two equal runs is equal; a `TODO` comment in the code notes that a later `--verbose` or `--debug` option could show it
- OUT-04 Console form (AD-82): option `--console <form>` and env `SBXCTR_CONSOLE`, with `auto` (default), `tty`, or `plain`
  - `tty` and `plain` are the two forms; `auto` only picks one of them: `tty` when the stream is a terminal and `TERM` is not `dumb`, else `plain`
  - with `auto`, stdout and stderr each pick by their own stream; an explicit form holds for both
  - the option beats the env; an invalid option value is a usage error, `<cmd>: --console '<v>' is invalid`, exit 2, with the hint `use auto, tty, or plain`; an invalid env value warns `SBXCTR_CONSOLE is '<v>'; using auto` (O60) with the hint `set SBXCTR_CONSOLE to auto, tty, or plain`
  - help lists `--console <form>` with the text `output form: auto, tty, or plain`; completion offers `--console` and, after it, `auto tty plain`
  - every command takes the option, except `help`, `dk`, and `exec`; `completion` takes it only with `--write`; the env holds for all commands
  - color needs the `tty` form, a terminal, and an unset `NO_COLOR`, on each stream for itself; `NO_COLOR` removes only the color
- OUT-05 Label lines: `<Label>: <value>`, padded after the colon to the longest label of the block plus one space, as `git log` writes `Date:   ` next to `Author: `
- OUT-06 Command blocks: a blank line (O67), `Next steps:` or another title line, then indented commands without a prefix and text as `# ` comments (AD-70); a `cd <dir>` line appears only when `pwd -P` is not `<dir>`
- OUT-07 Diagnostics stay on stderr: `<PROG>: error: ...` for every error, with exit 1 and 2 (O106), `<PROG>: warning: ...`, and `hint: ...` (HN-01 of `docs/spec-layout-v2.md`); the program name shows who speaks between the lines of Podman and Git; status lines never carry the `<PROG>:` prefix (O62)
  - the hints of status lines (OUT-08) and the hint of OUT-13 belong to the table, so they go to stdout
- OUT-08 Check commands (`doctor`, `config validate`) report each check as a status line: `OK`, or `Missing`, `Outdated`, `Error` with the glyph `!` for a warning and `✘` for an error; the exit status is 1 when any `✘` line was printed
  - every status line with `!` or `✘`, of any command, has a hint (AD-83): the details say what is wrong, and a line `hint: <step>` below says what to do; with hints off, only this line is gone
  - tty form: the hint starts in the details column, or further left when a quoted command would not fit in W, cyan by the color rule of OUT-04; plain form: a line of its own, without indentation
  - consecutive status lines with the same hint print it once, below the last of them (HN-07)
  - a warning without a specific word uses `Warning`, with its text as details (O69), for example `<file>:<n>  Warning  line not checked: <line>`; other commands keep these warnings on stderr
  - the failed steps of `init` keep their hint on stderr, after the output of Git (V7-14)
- OUT-09 Output that comes from other tools (`podman`, `git`) is passed through unchanged
- OUT-11 Width (AD-82): the `tty` form uses the width W of the terminal, at least 80 and at most 120 columns, and 120 when it is unknown; the `plain` form has no limit and never cuts or wraps
- OUT-12 A table is the status lines of a command, or the lines of `config show`, `config path`, and `config keys`; in the `tty` form no line of a table is wider than W
  - a cell that does not fit is cut at its end and closed with `...`; a cell that is a single path (it starts with `/` or `~`, or holds a `/` and no blank) is cut at its start instead, `.../completions/sbxctr`, because its end tells paths apart
  - status lines: the object column leaves room for the longest detail or hint, but at most 40 columns, or 25 with the prefix `DRY-RUN MODE - `; without details it leaves room for the status word only
  - the details of `!` and `✘` lines, and all hints, are not cut but wrap at blanks, with later lines under the details column; a single longer word stays whole
  - `config show`: the VALUE column shrinks until KEY and SCOPE fit; the marks `[missing]` and the like stay whole
  - lengths count characters, never escape codes
- OUT-13 When a cell was cut, one line `hint: use '--console plain' to see the full content` follows the last line of the table on stdout, also before an error exit; not with hints off
- OUT-14 Errors, warnings, and hints on stderr wrap at blanks to W in the `tty` form, with later lines indented by two spaces
  - text in single quotes, such as a command, is never broken, and neither is a word; such a line may be wider than W
  - never cut or wrapped: the label lines (OUT-05), the command blocks (OUT-06), and the later lines of a hint block, because they are there to be copied; the output of other tools (OUT-09), diffs, generated files, completion scripts, and help texts (H-03)
- OUT-10 Message map: the new lines replace these texts

  | Rule | Old text | New status line |
  |---|---|---|
  | WS-04 | `<PROG>: set worktree.useRelativePaths in mnt-workspaces/<r>` | `mnt-workspaces/<r>/  Set  worktree.useRelativePaths` |
  | CM-09 | `<PROG>: <file> OK`, `<PROG>: <file> not found; nothing to check` | `<file>  OK`, `<file>  Skipped  not found` |
  | CM-09 | `<PROG>: local files OK (<n> mounts)` | `local files  OK  <n> mounts` |
  | CM-09 | each `<PROG>: error: <text>` problem line | `<subject>  Error  <text>`; a warning: the matching word, with `!` |
  | ER-05 (`config gen`) | `<PROG>: wrote <file>` | `<file>  Written` |
  | ER-05 (backups) | `saved <backup>` | `<backup>  Saved  backup of <file>` |
  | CM-05, UL (report) | – | `<image>  Outdated  <tag> (<date>) -> <tag> (<date>)`, `<image>  Not locked  <tag> (<date>)`, with the warning glyph; `<image>  Up to date  <tag>`, `<image>  Skipped  <reason>`; after the answer `IMAGES.lock  Written`; with `--dry-run` every line starts with `DRY-RUN MODE - `, in the tty form after the glyph |
  | SH-07 (`config mounts`) | – | `<source>  Added`, `<source>  Removed`, then `sbxctr.toml  Written` |
  | ER-05 (`install`, `completion`) | `<PROG>: installed <t>`, `linked <t>`, `wrote <t>` | `<t>  Installed`, `<t>  Linked`, `<t>  Written` |
  | CM-10 (doctor) | `ok     <text>`, `failed <text>` | `<tool>  OK  <version>`, `<tool>  Missing`, an optional tool: `<tool>  Skipped  optional, not found` |

- OUT-15 Hints of `doctor`:

  | Line | Hint |
  |---|---|
  | a tool is `Missing` or `Outdated` | `install <tool> with the package manager of your system`, with `<version> or later` after the tool when it has a minimum |
  | `podman machine  Error  not running` (macOS) | `run 'podman machine start'` |
  | `runsc  Missing` (only with `isolation = "gvisor"`) | `install gVisor, with runsc in /usr/local/bin` |
  | `krun  Missing` (the last three only with `isolation = "microvm"`) | `install crun with libkrun, as krun in /usr/local/bin`; without libkrun: `build crun with libkrun, or install a package that has it`; before 1.31: `install crun 1.31 or later, built with libkrun` |
  | `/dev/kvm  Missing` | `turn on virtualization, and make your user the owner with a udev rule (INSTRUCTIONS.md, "microVM")` |
  | `/usr/bin/passt  Missing` | `install passt with the package manager of your system` |
  | `systemctl  Missing` | `use a host with systemd, which starts podman.socket` |
  | `XDG_RUNTIME_DIR  Missing  not set` | `log in as this user, not with su or sudo` |

## PA – folder paths from the user

- PA-01 `--install-dir`, and the keys `install_dir` and `code_dir` from the user file or the environment: repeated slashes become one, and slashes at the end are removed (`/` stays `/`)
  - the completion folders of `install` and `completion --write` (`BASH_COMPLETION_USER_DIR`, `XDG_DATA_HOME`, or `HOME`) follow the same rule
  - only the text changes: symlinks and `..` stay as they are
  - so no target that `init`, `install`, or `completion --write` prints holds `//`

## Not in scope

- `status`, `upgrade`, `rm`, `restart`, `ls`, `logs`, squid commands, `config get`, `config set`, `config edit`, `--json`
