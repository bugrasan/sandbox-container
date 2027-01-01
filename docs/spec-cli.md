# Spec – sbxctr command line (version `8`)

> **Version 11 (AD-97):** `sbxctr` makes the containers itself. Rules here about compose files, `COMPOSE_FILE`, the `socket` container, the token broker (`[broker]`, `broker-restart`, `broker-check`, `--max-runtime`, `--revoke-grace`), `sbx-local/compose.mounts.yaml`, and `--unsafe` describe version 10 and no longer hold. The rules that replace them are CT, WS-06, and IV in `docs/spec-layout-v2.md`. Isolation 13 removes the old text.

This spec is the single source of truth for the command-line redesign: option parsing, help, `config`, `init --here`, `completion`, `exec`, and `update`.
Test writers and implementers work from this file and from `docs/spec-toml-config.md` (file formats, keys, precedence).
Every rule has an ID (for example `H-03`) so tests can cite it.
Version `7` (layout v2, `docs/spec-layout-v2.md`) changes rules through section V7; a V7 rule replaces every rule it names, and the named rule stays here only for its ID.
Version `8` (AD-77 to AD-81) changes the rules in place and adds the section OUT; the V7 IDs stay.
Version `10.0.0` is a Rust binary (AD-88): "the script" means the program, and rules marked "Bash script only" hold only for `sbxctr.sh`.

## Conventions

- `sbxctr` in examples stands for `$PROG`, the program name (PR-02)
- `<project>` is the project folder; `<name>` is `[project] name` in its `sbxctr.toml` (WS-07 of `docs/spec-layout-v2.md`)
- `U` is the user file `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr/config.toml`; an empty `XDG_CONFIG_HOME` counts as unset
- `P` is the project file `<project>/sbxctr.toml`
- stdout carries requested output; stderr carries messages, warnings, and errors
- exit codes: 0 ok, 1 runtime error, 2 usage error
- "unchanged" means the behavior of `sbxctr.sh` version `5-toml` stays as it is; tests for it keep passing after the names change
- changed names: `.sbxctr` and `sbxctr.conf` are no longer read; `uc`, `user-config`, `mark`, `sh`, `zsh`, `sh-file`, `zsh-file`, `cf check`, `cf local`, and `cf show` are gone (OP-09)

## PR – program name and prerequisites

- PR-01 (Bash script only) The script refuses to be sourced exactly as today (bash and zsh guard, exit 2); only the hint text changes to `completion` (see PR-05)
- PR-02 `PROG` is `basename "$0"`, evaluated once at start
  - usage lines, help text, the message prefix `<PROG>: `, `-v` output, and `see` hints use `PROG`
  - an installed copy named `sbxctr` reports `sbxctr`; the project copy reports `sbxctr.sh`
  - `RUN` (hint text that the user runs) stays as today: `./sbxctr.sh` when `PROG` is `sbxctr.sh`, else `PROG`
- PR-03 (Bash script only) Prerequisite check: right after the source guard and before any argument is read (also before `-h` and `-v`), the script runs `getopt -T`
  - it passes only if the exit status is exactly 4 (util-linux enhanced getopt)
  - a missing `getopt` (status 127) or BSD getopt (status 0) fails
- PR-04 (Bash script only) On failure the script prints to stderr and exits 1:

  ```text
  sbxctr: error: util-linux getopt not found: 'getopt -T' must exit 4
  hint: install util-linux getopt:
    # Linux: the package util-linux
    # macOS, then put "$(brew --prefix gnu-getopt)/bin" first on PATH:
    brew install gnu-getopt
  ```

  - the errors of PR-04, PR-05, and PR-06 have no color and ignore the key `hints`, because no setting is read yet
  - reference for the macOS formula: https://formulae.brew.sh/formula/gnu-getopt (keg-only)
- PR-05 (Bash script only) A sourced script prints `sbxctr.sh: error: run this file as a command with bash; do not source it` and `hint: load bash completion with: eval "$(sbxctr completion bash)"`, or the same line for zsh, and returns 2
- PR-06 (Bash script only) Bash older than 4.3 prints `sbxctr.sh: error: bash 4.3 or later is needed; this is bash <version>` and `hint: install a newer bash; on macOS: brew install bash`, exit 2

## OP – option parsing

- OP-01 Every command parses its arguments with one parser: `clap`; the Bash script uses `getopt` (util-linux, long options), called with the name `<PROG> <command>`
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
- OP-09 Removed names are plain unknown commands (ER-02); no alias, no hint, no migration
- OP-10 A command that takes no operands fails on the first one: `<cmd>: unexpected argument '<arg>'`, exit 2
- OP-11 Exclusive options fail together: `<cmd>: <a> and <b> exclude each other`, exit 2
  - with three or more exclusive options the message names the first two given (in command-line order) that clash
- OP-12 A list option (`--aliases`, `--completion`) takes one comma-separated value: `--aliases=sc,sbx` or `--aliases sc,sbx`
  - each item is trimmed of leading and trailing spaces and tabs
  - empty items are ignored, so `--aliases=` is an empty list and `--aliases=sc,` is the list `sc`
  - an item listed twice is `<cmd>: <opt> lists '<item>' twice`, exit 2
  - the option itself is not repeatable (OP-08): `--aliases a --aliases b` is `<cmd>: --aliases given twice`
- OP-13 An argument that is not valid UTF-8 is a usage error `<cmd>: argument '<arg>' is not valid UTF-8`, exit 2; the command words of `exec` are passed on as they are (AD-92)
  - the matching config key holds the same comma-separated string (spec-toml-config S3); for the key, the item rules of the option (IM-06) turn into warnings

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
- ER-05 (superseded by OUT-10 for version 8) Success messages stay as today: `<PROG>: wrote <path>`, `<PROG>: linked <path>`, `<PROG>: installed <path>` on stdout, and `saved <backup>`, `created local/<f>`, `kept local/<f>`, `wrote local/<f>` on stdout without prefix (unchanged)
- ER-06 Help output goes to stdout with exit 0 in every case (H-01); no usage text goes to stderr any more
- ER-07 The error for a missing project (unchanged except names), exit 1:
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
  - exception: the two path lines in the group help of `config` (H-07), whose length depends on `$HOME` and `XDG_CONFIG_HOME`
  - with `PROG` set to `sbxctr.sh` the limit still holds for all other lines
- H-04 Every command and every option has a one-line description in its help
  - exact descriptions are in the tables below; tests compare them verbatim
  - no help text mentions the hidden option `--rebuild` (UP-09)
- H-05 Short help: replaced by H-12
- H-06 Group help of `pm` (`sbxctr help pm`, `sbxctr pm`, `sbxctr pm -h`, same for `podman`), verbatim:

  ```text
  Usage: sbxctr pm <command> [options]            alias: podman

  Run the sandbox with rootless Podman and docker-compose.
  Each command also works at top level: sbxctr up, sbxctr ps, ...
  The top-level form follows the runtime key (podman or docker).

  Commands:
    build          build the images
    up             start the sandbox
    ps             list the containers
    stop           stop the containers
    start          start stopped containers
    down           remove the containers and their volumes
    proxy-restart  check local/squid.conf and restart the proxy
    broker-restart restart the GitHub token broker (needs broker = "on")
    broker-check   check the broker and gh in the agent (needs broker = "on")
    test           run the acceptance tests

  Options:
    --build        up: build the images first
    --max-runtime  up, start, broker-restart: broker run time (e.g. 2h)
    --revoke-grace up, start, broker-restart: old-token grace, seconds
    --now          down: stop fast, per-container timeout (default 3 s)
    -h, --help     show this help

  Exit codes: 0 ok, 1 error, 2 usage
  ```

- H-07 Group help of `config` (`sbxctr help config`, `sbxctr config`, `sbxctr config -h`, same for `cf`), verbatim
  - `{USER_FILE}` is replaced by the real path `U` (XDG honored); the line stays on one line whatever its length

  ```text
  Usage: sbxctr config <command> [options]        alias: cf

  Manage the TOML config files and the local policy files.

  Files:
    user     {USER_FILE}
    project  <project>/sbxctr.toml (also marks the project root)

  Precedence: option > env SBXCTR_<KEY> > project file > user file > default

  Commands:
    show      show effective values and where each one comes from
    path      print the config file paths
    gen       write a commented config template
    keys      list every key with sections, default, and explanation
    validate  check the config files, policy files, mounts, and broker settings
    policy    create or compare the local policy files
    mounts    generate or merge local/compose.mounts.yaml

  Options:
    --user       use the user file (show, path, gen, validate)
    --project    use the project file (show, path, gen, validate)
    --dry-run    gen: print the template to stdout; write nothing
    --diff       gen, policy, mounts: print a diff; write nothing
    --force      gen, policy, mounts: overwrite; keep a backup
    --update     mounts: merge new mount folders into the file (default)
    -h, --help   show this help

  Read commands (show, path, validate) default to both scopes.
  The write command gen needs --user or --project.
  Exit codes: 0 ok, 1 error, 2 usage
  Run 'sbxctr config <command> -h' for the options of one command.
  ```

- H-08 Command help has this layout; the tables below fill the placeholders
  - line 1: `Usage: <PROG> <usage>`
  - blank line, then the description line, then a blank line
  - `Options:` and one line per option: two spaces, the option spec, spaces so that the description starts in column 29; the line `-h, --help` is always last
  - blank line, then `Exit codes: 0 ok, 1 error, 2 usage`
  - example (`sbxctr exec -h`):

  ```text
  Usage: sbxctr exec [--service agent|proxy|broker] [--] [<command>...]

  Run a command in a running container of this project (default: bash).

  Options:
    --service <name>          service: agent (default), proxy, or broker
    --                        end of options; the rest is the command
    -h, --help                show this help

  Exit codes: 0 ok, 1 error, 2 usage
  ```

- H-09 Command help content (`<usage>` follows `Usage: <PROG> `; option lines follow the column rule of H-08)

  | command | usage | description |
  |---|---|---|
  | `init` | `init [--here\|--name <n>\|--dir <p>] [--repo <url>] [options]` | `Create a project folder with the repo and the sandbox clones.` |
  | `update` | `update [--dry-run]` | `Pull the sandbox repo and compare changed templates with local/.` |
  | `exec` | `exec [--service agent\|proxy\|broker] [--] [<command>...]` | `Run a command in a running container of this project (default: bash).` |
  | `completion` | replaced by H-13 | replaced by H-13 |
  | `install` | replaced by H-13 | replaced by H-13 |
  | `help` | `help [<group> \| <command>]` | `Show the short help, or help for a group or command.` |
  | `dk` | `dk` | `Docker runtime; not implemented yet.` |
  | `config show` | `config show [--user\|--project]` | `Show effective values and where each one comes from.` |
  | `config path` | `config path [--user\|--project]` | `Print the config file paths.` |
  | `config gen` | `config gen --user\|--project [--dry-run\|--diff\|--force]` | `Write a commented config template.` |
  | `config keys` | `config keys` | `List every key with sections, default, and explanation.` |
  | `config validate` | `config validate [--user\|--project]` | `Check the config files; in a project also policy, mounts, and broker.` |
  | `config policy` | `config policy [--force\|--diff]` | `Create or compare the local policy files (squid.conf, mounts).` |
  | `config mounts` | `config mounts [--update\|--force] [--diff]` | `Generate or merge local/compose.mounts.yaml from ../mounts/.` |
  | `pm build`, `build` | `pm build` | `Build the images.` |
  | `pm up`, `up` | `pm up [--build] [--max-runtime <dur>] [--revoke-grace <sec>]` | `Start the sandbox.` |
  | `pm ps`, `ps` | `pm ps` | `List the containers.` |
  | `pm stop`, `stop` | `pm stop` | `Stop the containers.` |
  | `pm start`, `start` | `pm start [--max-runtime <dur>] [--revoke-grace <sec>]` | `Start stopped containers.` |
  | `pm down`, `down` | `pm down [--now]` | `Remove the containers and their volumes.` |
  | `pm proxy-restart`, `proxy-restart` | `pm proxy-restart` | `Check local/squid.conf with squid and restart the proxy.` |
  | `pm broker-restart`, `broker-restart` | `pm broker-restart [--max-runtime <dur>] [--revoke-grace <sec>]` | `Restart the token broker and load the GitHub App key (needs broker = "on").` |
  | `pm broker-check`, `broker-check` | `pm broker-check` | `Check the broker, the token, and gh in the agent (needs broker = "on").` and `Report only; exit 1 if a check fails.` |
  | `pm test`, `test` | `pm test` | `Run the acceptance tests.` |
  | `doctor` | `doctor` | `Check the tools and settings on this host; starts nothing.` and `Exit 1 if a required check fails.` |

  - the `init` synopsis uses the short placeholders `<n>` and `<p>` so the usage line stays within 80 columns with `PROG` `sbxctr.sh` (H-03)
  - the usage line shows the words as typed, with `cf` shown as `config` and `podman` shown as `pm`; the top-level shortcuts show `up`, `ps`, and so on without `pm`

- H-10 Option descriptions (the description column; `-h, --help` is `show this help` everywhere)

  | option | commands | description |
  |---|---|---|
  | `--here` | init | `use the current folder as the project folder` |
  | `--name <name>` | init | `project name; new folder: <code-dir>/<name>` |
  | `--dir <path>` | init | `new project folder; name: --name, else its basename` |
  | `--repo <url>` | init | `repo to clone (required unless --here)` |
  | `--code-dir <path>` | init | `folder that holds projects; excludes --dir` |
  | `--sandbox-url <url>` | init | `sandbox repo to clone` |
  | `--no-relative-worktrees` | init | `skip git worktree.useRelativePaths` |
  | `--interactive` | init | `ask for missing values and confirm the inputs` |
  | `--dry-run` | update, config gen | `update: change nothing; gen: print to stdout` |
  | `--service <name>` | exec | `service: agent (default), proxy, or broker` |
  | `--` | exec | `end of options; the rest is the command` |
  | `--write` | completion | `install into the user completion folder` |
  | `--force` | completion, install, config gen, config policy, config mounts | `overwrite an existing target; keep a backup` |
  | `--install-dir <dir>` | install | `target folder (default: install_dir key)` |
  | `--user` | config show, path, gen, validate | `use the user file` |
  | `--project` | config show, path, gen, validate | `use the project file` |
  | `--diff` | config gen, policy, mounts | `print a diff; write nothing` |
  | `--update` | config mounts | `merge new mount folders into the file (default)` |
  | `--build` | pm up, up | `build the images first` |
  | `--allow-proxy-restart` | pm up, up | `make the shared proxy new although others use it` (SP-08, SP-13 of `docs/spec-layout-v2.md`) |
  | `--allow-proxy-pull` | pm up, up | `pull a newer image for the shared proxy` (IM-17 there) |
  | `--max-runtime <dur>` | pm up, pm start, pm broker-restart, and their top-level forms | `broker run time, this run only (e.g. 2h)` |
  | `--revoke-grace <sec>` | pm up, pm start, pm broker-restart, and their top-level forms | `seconds to keep the old token, this run only` |
  | `--now` | pm down, down | `stop fast; per-container timeout, default 3 s` |

  - `--force` for `completion` and `install` reads `allow tagged builds and replace existing targets` instead (no backup is kept there; IM-09)
  - each description is at most 52 characters, so a line stays within 80 columns
  - `--max-runtime` and `--revoke-grace` take one value, as `--max-runtime=2h` or `--max-runtime 2h` (OP-12 style)
    - `--max-runtime`: a nonzero whole number and one of `s`, `m`, `h`, or `d`, or exactly `0` for no limit; `1.5h`, `0h`, and a missing unit are usage errors (exit 2)
    - `--revoke-grace`: whole seconds; the broker keys' range check (`docs/spec-gh-token-broker.md`, CFG-22) applies together with `broker_refresh`
    - both change the broker run that the command starts, never an existing broker that `up` or `start` reuses; they are not written to a file, and `broker-restart` with them is the way to change a running broker
    - precedence for each: option, `SBXCTR_BROKER_MAX_RUNTIME` or `SBXCTR_BROKER_REVOKE_GRACE`, project file, user file, default
    - the usage lines use `<dur>` and `<sec>` so they stay within 80 columns (H-03)

- H-11 `help` takes at most two topic words; an unknown topic is `help: unknown topic '<word>'`, exit 2, `hint: see 'sbxctr help'`
  - valid topics: `init`, `update`, `exec`, `completion`, `install`, `doctor`, `help`, `dk`, `docker`, `config`, `cf`, `pm`, `podman`, the ten shortcut names (`build up ps stop start down proxy-restart broker-restart broker-check test`), and `<group> <command>` pairs
- H-12 Short help (`sbxctr -h`), verbatim:

  ```text
  Usage: sbxctr <command> [options]

  Project:
    init           create a project folder (--here: use the current folder)
    update         pull the sandbox repo and show template changes
    exec           run a command in a container (default: bash in agent)
    doctor         check the tools and settings on this host

  Sandbox (see 'sbxctr help pm'):
    pm             sandbox commands with podman (alias podman)
    dk             sandbox commands with docker (alias docker; not implemented)
    build          build the images
    up             start the sandbox (--build: build first)
    ps             list the containers
    stop           stop the containers
    start          start stopped containers
    down           remove the containers and their volumes
    proxy-restart  check squid.conf and restart the proxy
    broker-restart restart the GitHub token broker (needs broker = "on")
    broker-check   check the broker and gh in the agent (needs broker = "on")
    test           run the acceptance tests

  Config (see 'sbxctr help config'):
    config         show, generate, and validate config and policy files

  Other:
    completion     print or install shell completion for bash or zsh
    install        install sbxctr.sh, the sbxctr link, aliases, and completion
    help           show this text, or help for a group or command

  Options:
    -h, --help     show this help
    -v, --version  show the version

  Groups: config (alias cf), pm (alias podman)
  Exit codes: 0 ok, 1 error, 2 usage
  Run 'sbxctr help <group>' for the commands of a group.
  ```

  - `sbxctr` is `PROG`, except in the `install` row: there `sbxctr.sh` and `sbxctr` are the literal installed names (IM-08)
  - `pm` and `dk` are command rows like `config`; `dk` and `docker` keep working as the stub (IM-03)
  - the `Sandbox` heading no longer names `podman`; the top-level forms follow the `runtime` key (TL-02)
  - with `PROG` `sbxctr.sh` the longest line has 77 columns (H-03)
- H-13 Command help of `completion` and `install` (replaces their H-09 rows)

  | command | usage | description |
  |---|---|---|
  | `completion` | `completion bash\|zsh [--aliases <list>] [--write [--force]]` | `Print the shell completion script, or install it with --write.` |
  | `install` | `install [--install-dir <dir>] [--aliases <list>] [options]` | `Install sbxctr.sh, the sbxctr and alias links, and shell completion.` |

  - `[options]` in the `install` usage stands for `--completion`, `--no-completion`, and `--force`; the full synopsis is in IM-04
  - with `PROG` `sbxctr.sh` both usage lines have 75 columns (H-03)
  - option lines of `completion`, in this order: `--aliases <list>`, `--write`, `--force`, `-h, --help`
  - option lines of `install`, in this order: `--install-dir <dir>`, `--aliases <list>`, `--completion <list>`, `--no-completion`, `--force`, `-h, --help`
- H-14 Descriptions of the new options (they extend the H-10 table)

  | option | commands | description |
  |---|---|---|
  | `--aliases <list>` | completion, install | `extra command names, comma-separated (key aliases)` |
  | `--completion <list>` | install | `shells for completion, comma-separated: bash, zsh` |
  | `--no-completion` | install | `install no shell completion` |

  - `--force` reads `allow tagged builds and replace existing targets` for `completion` and `install` (H-10 note); it covers every target of the run (IM-09)

## Top level

- TL-01 Dispatch on the first word after PR-03
  - none: short help (H-01); exit 0
  - `-h`, `--help`: short help
  - `-v`, `--version`: print `<PROG> version <VERSION>, build <commit>` to stdout, exit 0
  - `help`, `init`, `update`, `exec`, `completion`, `install`, `doctor`, `config`, `cf`, `pm`, `podman`, `dk`, `docker`, and the ten shortcuts `build up ps stop start down proxy-restart broker-restart broker-check test`
  - anything else: unknown command (ER-02), exit 2
- TL-02 The shortcuts load config and find the project only after `-h` handling; they forward to `pm` for runtime `podman` and to the `dk` stub for runtime `docker` (unchanged)
  - an invalid `runtime` value dies as today with the key named `runtime` in `config.toml`, `sbxctr.toml`, or env `SBXCTR_RUNTIME`: `runtime is '<v>'; use podman or docker (key runtime in sbxctr.toml or config.toml, or env SBXCTR_RUNTIME)`

## CF – `config` group (alias `cf`)

- CF-01 `config` and `cf` are the same group; messages use `config`
  - bare `config` prints the group help (exit 0)
  - an unknown verb is `config: unknown command '<verb>'`, exit 2
- CF-02 Verbs: `show`, `path`, `gen`, `keys`, `validate`, `policy`, `mounts`; there is no `get`, `set`, `unset`, `edit`, `check`, or `local`
- CF-03 Flags come after the verb (`config show --user`)
- CF-04 `--user` and `--project` exclude each other (OP-11)
- CF-05 Scope rules
  - read verbs `show`, `path`, `validate`: no flag means both scopes; a flag restricts to one scope
  - write verb `gen`: needs one flag; none is `config gen: --user or --project required`, exit 2
  - `keys`, `policy`, `mounts` take no scope flag; `--user` there is an unknown option
- CF-06 Project lookup
  - the project file is found by walking up from `pwd -P` to the first folder with a regular file `sbxctr.toml`
  - with both scopes and no project, the project scope is skipped without an error
  - with `--project` and no project, the command dies with ER-07, exit 1
  - `policy` and `mounts` always need a project (ER-07) and the project checks of `load_context` (unchanged): valid name, `sandbox/`, `sandbox/sbxctr.sh`, `sandbox/local/`; they run with the working folder `sandbox/`
- CF-07 TOML parse warnings (`<file>:<n>: <reason>`, spec-toml-config S4) print once per file to stderr as `<PROG>: warning: <file>:<n>: <reason>` before the command output, each with a hint; they wait until the file is read (HN-02, HN-07, and HN-08 of `docs/spec-layout-v2.md`)
- CF-08 Every diff goes from the current or local file (old side, `---`, `-` lines) to the template or new result (new side, `+++`, `+` lines)

  | path | rule | old side: label, file | new side: label, file |
  |---|---|---|---|
  | `config policy --diff` | CF-63 | `a/local/<f>`, `local/<f>` | `b/templates/<f>`, `templates/<f>` |
  | `config mounts --diff` | CF-74 | `a/local/compose.mounts.yaml`, the file | `b/local/compose.mounts.yaml`, the merge result |
  | `config gen --diff` | CF-36 | `<target>`, the target | `<target> (template)`, the template |
  | `update` | UP-08 | `a/local/<f>`, `local/<f>` | `b/templates/<f>`, the new template |

  - a missing old file compares as `/dev/null` under the same label, so the whole new side shows as `+` lines
  - so `-` lines are what the template removes from the local file and `+` lines what it adds; from `sandbox/`, `patch -p1` applies a policy or update diff to `local/<f>`
  - only `config policy` changes direction (it was template to local); mounts, gen, and update keep theirs
  - the exit-status handling of each path stays as today; the color filter of CF-09 must not hide a `diff` status above 1
- CF-09 Diff color applies to all four paths of CF-08
  - color only when the script's stdout is a terminal (`[ -t 1 ]`) and `NO_COLOR` is unset (`[ -z "${NO_COLOR+set}" ]`, as UP-10); an empty `NO_COLOR=` also turns color off
  - the test runs once in the script's own shell on its stdout, never inside a command substitution; when the output is captured (`$(...)`, a pipe, a file, a test harness), no escape code is printed
  - `sbxctr` makes the diff itself, in the form of `diff -u`, and colors it by the rules of OUT-04
  - each diff output (one per file pair) goes through one shared POSIX `awk` filter:
    - its first two lines (the `--- ` and `+++ ` header): bold `\e[1m`
    - every other line that starts with `@@`: cyan `\e[36m`
    - every other line that starts with `-`: red `\e[31m`
    - every other line that starts with `+`: green `\e[32m`
    - each colored line ends with `\e[0m`; context lines and `\ No newline at end of file` stay plain
  - the header rule is positional, so a removed line `-- x` (printed `--- x`) inside a hunk is red, not bold
  - only diff lines get color; `no differences`, `added: ...`, `changed templates:`, list lines, and `<PROG>: ...` lines never do
  - without color, the output is byte for byte the plain `diff -u` output

### `config show [--user|--project]`

- CF-10 Prints to stdout a header, a blank line, and a table
- CF-11 Header lines use the label width 13 (`printf '%-13s%s\n'`), in this order
  - `user:` then `U`, followed by `   [missing]` (three spaces) when the file does not exist
  - `project:` then `P`; with no project (both-scope mode) the value is `(none)`; omitted with `--user`
  - in a project, when `<project>/sandbox/local` is a folder: `squid.conf:` then `sandbox/local/squid.conf` and `mounts file:` then `sandbox/local/compose.mounts.yaml`, each followed by `   [missing]` when absent or `   [outdated]` when the template version is newer (same test as today's `is_outdated`)
  - with `--user` the project lines and the policy lines are omitted; with `--project` the `user:` line is omitted
- CF-12 The table follows after one blank line
  - header row `KEY`, `VALUE`, `SCOPE`; one row per key of the key table, in table order
  - columns are padded with spaces to the widest cell of the column plus two; the last column is not padded
  - both-scope mode: `VALUE` is the effective value for a lookup without container (spec-toml-config S6); `SCOPE` is the origin: `env`, `project`, `user`, or `default`
  - scope-flag mode: only keys set (non-empty) in that file; `VALUE` is the parsed value; `SCOPE` is `user` or `project`; with no such key the table holds only the header row
  - an empty value prints as `""`
  - path keys print with `~` already expanded to `$HOME`
  - env origin: the variable `SBXCTR_<KEY>` is set and not empty; its value is shown
- CF-13 Example: replaced by CF-15
- CF-14 `show` no longer prints name, repo, worktrees, or the mount list (replaced `cf show`); `validate` checks the mounts
- CF-15 Example (both scopes, `HOME=/home/u`, project `/home/u/code/demo`, `SBXCTR_RUNTIME=docker` in env, `install_dir` and `aliases` set in the user file):

  ```text
  user:        /home/u/.config/sbxctr/config.toml
  project:     /home/u/code/demo/sbxctr.toml
  squid.conf:  sandbox/local/squid.conf
  mounts file: sandbox/local/compose.mounts.yaml

  KEY          VALUE                                          SCOPE
  code_dir     /home/u/code                                   default
  sandbox_url  https://github.com/bugrasan/sandbox-container  default
  aliases      sc,sbx                                         user
  install_dir  /home/u/bin                                    user
  runtime      docker                                         env
  ```

- CF-16 File scope in `show` (spec-toml-config S3)
  - a user-only key never has the `SCOPE` `project`; a value for it in `P` is skipped with the warning of CF-07 and spec-toml-config S3
  - `show --project` lists only keys whose file scope includes the project file

### `config path [--user|--project]`

- CF-20 No flag: two lines to stdout, `printf '%-9s%s\n'`: `user:` then `U`, `project:` then `P` or `(none)` outside a project
- CF-21 With a flag: one bare path, nothing else; `--project` outside a project dies with ER-07
- CF-22 The command prints the path whether or not the file exists; exit 0

### `config gen --user|--project [--dry-run|--diff|--force]`

- CF-30 One of `--user` or `--project` is required (CF-05)
- CF-31 `--dry-run`, `--diff`, and `--force` exclude each other (OP-11)
- CF-32 The target is `U` for `--user` and `P` for `--project`; `--project` outside a project dies with ER-07
- CF-33 Content: replaced by CF-38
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
  - an existing file is first saved as `<target>.bak-<UTC YYYYmmddTHHMMSSZ>` (`-<n>` appended on collision; never overwrites a backup) and `saved <bak>` is printed (unchanged `backup_file`)
  - a dangling symlink is removed without backup (unchanged)
  - then the file is written and `<PROG>: wrote <target>` is printed
- CF-38 The content is the header of the scope plus the body of that file (spec-toml-config S9)
  - `--user`: the user body, with every key
  - `--project`: the project body, with only the keys whose file scope includes the project file
  - `init` and `init --here` write the same project content

### `config keys`

- CF-40 Prints every key once, in table order, to stdout; blocks are separated by one blank line; no scope flag; works outside a project
- CF-41 Block layout: replaced by CF-44
- CF-42 Example: replaced by CF-45
- CF-43 This replaces the old `uc keys` output (`<section>.<key>` lines)
- CF-44 One block per key:

  ```text
  <key>
    env:       SBXCTR_<KEY>
    files:     <file>[, <file>]
    sections:  <section>[, <section>...]
    default:   <default>
    <explanation>
  ```

  - `files:` is the file scope of the key table (spec-toml-config S3): `user` or `user, project`
  - `default:` shows the default as in the key table; an empty default prints `""`
  - sections appear in the order of the key table, separated by `, `
- CF-45 Example for the first key:

  ```text
  code_dir
    env:       SBXCTR_CODE_DIR
    files:     user
    sections:  general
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
- CF-53 Project policy check, when `P` is in scope: runs `cf check` logic of today (unchanged)
  - dies (exit 1) with ER-07 or a `load_context` message when the project is incomplete, after the TOML checks
  - a missing `local/squid.conf` or `local/compose.mounts.yaml` dies with `local/<f> missing; create it with '<RUN> config policy'`
  - an outdated file warns with `local/<f> is older than templates/<f>; see '<RUN> config policy --diff'`
  - mount problems print as `<PROG>: error: <msg>` on stderr
  - success prints `<PROG>: local files OK (<n> mounts)` on stdout
- CF-54 `--user` never reads the policy files and needs no project
- CF-55 A user-only key in `P` is a parser problem of CF-52: `<PROG>: error: <P>:<n>: '<key>' is a user setting` with the hint `put it in <U>`, and `validate` exits 1
  - `<U>` is the real user file path; outside `validate` the same text is a warning (CF-07)
- CF-56 Start check, when `P` is in scope, after the policy check: runs the settings checks of `up` and `start` – `proxy_timeout` (IM-15) always, and with the broker on (setting from `U` and `P`) the broker settings and preflight (CFG-10, CFG-11, CFG-21)
  - uses the one shared function that `up`, `start`, `broker-restart`, and `broker-check` use, so the rules exist once
  - reports every problem, each as its own line `<PROG>: error: <reason>` on stderr, and `validate` goes on with its other checks and exits 1
  - a value that another check needs is checked once: an invalid `broker_refresh` does not add a `broker_revoke_grace` error, and a failed repo default does not add a repo name error
  - an invalid `broker` value is one such error (`<PROG>: error: broker is '<v>'; use "on" or "off"`); the broker checks are then skipped, and the `proxy_timeout` check still runs
  - the checks read the config only: `--max-runtime` and `--revoke-grace` do not exist for `validate`
- CF-57 Success prints `<PROG>: broker settings OK` on stdout; with the broker off the check prints nothing
- CF-58 `--user` skips the start check of CF-56, including `proxy_timeout`: `gh_apps_token_repos` and `squid.conf` need a project
- CF-59 `up`, `start`, and `broker-restart` print every setting problem (`broker-restart`: broker only) from the same function as `<PROG>: error: <reason>` lines (the messages of CFG-10 to CFG-12 and CFG-21 stay) and exit 1 before any compose call; `broker-check` runs the same settings checks without the preflight

### `config policy [--force|--diff]`

- CF-60 Behavior and output: replaced by CF-63
- CF-61 `--force` and `--diff` are accepted together; `--diff` wins and writes nothing (unchanged)
- CF-62 Needs a project (CF-06)
- CF-63 Replaces `cf local` with the same behavior and output, except for the direction of `--diff`
  - per file of `squid.conf` and `compose.mounts.yaml`: `created local/<f>`, `kept local/<f>` (plus the outdated warning), `wrote local/<f>` with `--force` after `saved <bak>`, or a unified diff with `--diff` (unchanged)
  - `--diff` runs `diff -u --label a/local/<f> --label b/templates/<f> <cur> templates/<f>`; `<cur>` is `local/<f>`, or `/dev/null` when it is missing (CF-08)
  - equal files print nothing for that file (unchanged)
  - the output is colored by CF-09

### `config mounts [--update|--force] [--diff]`

- CF-70 Same merge and generate logic and output as `cf mounts` (unchanged), with one change: no flag means `--update`
- CF-71 `--update` and `--force` exclude each other (OP-11)
- CF-72 `--update` (explicit or default) needs the file: `local/compose.mounts.yaml missing; create it with '<RUN> config policy'`, exit 1
- CF-73 `--force` regenerates from `templates/compose.mounts.yaml`, saves a backup first (unchanged), and prints `<PROG>: wrote local/compose.mounts.yaml (<n> mounts)`
- CF-74 `--diff` prints the unified diff of the file against the result and writes nothing (unchanged), also with `--update`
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
- TK-08 A failure of `age`, or a missing or invalid secret, ends the command with exit 1 before any container changes, so a running agent keeps its credentials; `update --rebuild` runs `age` for this before `down`, and its `up` asks again. Credentials that do not arrive end it before the agent starts; the proxy then refuses their hosts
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
- TK-17 The agent reaches the hosts of `allowed_hosts` or `allowed_hosts_file`, and those of all enabled files, and no others (AD-104). `up` and `proxy-restart` compute them each time; no config file changes. A host with and without a login gets the login
- TK-18 `cred set` and `cred provision <name>` refuse a file without a login
- TK-19 `cred enable [--yes] <credential>...` checks all files together, shows a line `<name>  New  opens <hosts>` for each new one, and asks once; a script is named too. All links are made, or none. Without a terminal it needs `--yes`, else exit 1 and no change. Without a new file there is no question; the next `up` applies the change
- TK-20 `cred disable [--yes] <credential>...` removes the links first, then makes the running proxy new, when it was made for one of them: the shared one, also outside of a project, or that of the project with `mode = "dedicated"`
  - it asks before, with the names of the projects whose agents run, in the words of `up` (SP-08); `--yes`, or no running agent, means no question
  - with "no", or without a terminal and `--yes`, the proxy stays, with a warning whose hint is the same command with `--yes`; this works also when the link is gone already. A failure gives the warning too, unless the proxy has the files no more, and exit 1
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

## IN – `init`

Options (all from H-10): `--here`, `--name`, `--dir`, `--repo`, `--code-dir`, `--sandbox-url`, `--no-relative-worktrees`, `--interactive`.

- IN-01 Everything of today's `init` stays unchanged without `--here`, except
  - the project file is `<project>/sbxctr.toml` (header: spec-toml-config S9); the plan line reads `  writes <dir>/sbxctr.toml (project root marker and config)`
  - the manual-fix hint for a missing `local/` or `templates/` names `./sbxctr.sh config policy` instead of `cf local`
  - the usage errors follow ER-01 (no usage dump)
  - `--repo` is still required without `--here` and without `--interactive`: `init: --repo required, not empty`
- IN-02 (replaced by V7-14 for version 8) `--here` excludes `--name`, `--dir`, and `--code-dir` (OP-11)
- IN-03 (the name rule is replaced by V7-14 for version 8) With `--here` the project folder is `pwd -P`; the name is its basename without one leading `_`
  - an invalid or reserved name dies as today (`invalid name '<n>': use lowercase letters, digits, and '-'; start with a letter; max 40`, `'<n>' is reserved`), exit 1
  - no `code_dir` lookup, no `mkdir` of the project folder, no name prompt
- IN-04 With `--here`, `--repo` is optional; `--sandbox-url` and `--no-relative-worktrees` work as today
- IN-05 `--here` refuses an existing project file: `<dir>/sbxctr.toml exists`, exit 1, with the hint `use another folder; init never overwrites a project`, nothing else is changed
  - a leftover `.sbxctr` or `sbxctr.conf` does not count
- IN-06 `--here` creates only what is missing; an existing item is kept untouched
  - `mounts` or `worktrees` that exists but is not a folder, or a `.hidden` that is a folder, dies `<dir>/<item> exists and is not a folder` (`.hidden`: `... exists and is a folder`), exit 1, before the plan lists it and before any change
- IN-07 Plan, printed to stdout before any change (also with `--interactive`):

  ```text
  Project folder: <dir>
  Project name: <name>
    create mounts/
    create worktrees/
    create .hidden
    create sbxctr.toml (project root marker and config)
    clone <name>/ from <repo>
    clone sandbox/ from <sandbox-url>
    create sandbox/local/ files (missing ones)
    create sandbox-local symlink
  ```

  - an item that exists prints `  keep <item>` instead of `  create <item>` or `  clone ...`
  - `  clone <name>/ ...` appears only when `--repo` is given and `<name>/` is missing; without `--repo` and without `<name>/` the line is `  skip <name>/ (no --repo; see the commands below)`; with `<name>/` present it is `  keep <name>/`
  - the sandbox `create sandbox/local/ files` line is `  keep sandbox/local/ files` when both files exist
  - after the plan come the lines `relative worktrees: ...` and `Git on this machine: ...` with the warning for Git older than 2.48, exactly as in today's `init` (the worktrees line says `skipped` with `--no-relative-worktrees`)
- IN-08 With `--interactive` the script asks `Proceed? [y/N] ` on stderr after the plan; anything except `y` or `yes` (any case) dies with `aborted`, exit 1 (unchanged); `--here` never asks for the repo
- IN-09 Steps run in this order; a failing clone prints a red `error: ...` line (unchanged format, `red_error`) and the run continues, ending with exit 1
  1. `mkdir -p mounts worktrees` for the missing folders
  2. write `.hidden` with the line `mounts` when missing
  3. write `sbxctr.toml` from the project template
  4. with `--repo` and a missing `<name>/`: `git clone -- <repo> <dir>/<name>`; on success and without `--no-relative-worktrees`, `git -C <dir>/<name> config worktree.useRelativePaths true`; errors as today
  5. with a missing `sandbox/`: `git clone -- <sandbox-url> <dir>/sandbox`; error as today
  6. when `sandbox/local` and `sandbox/templates` are folders: copy each missing file of `squid.conf` and `compose.mounts.yaml` from `templates/` to `local/`; otherwise print the red error of IN-01
  7. create the symlink `sandbox-local` to `sandbox/local/` when missing
- IN-10 Without `--repo` and with `<name>/` missing, after step 7 `init --here` prints to stdout, then continues to the next steps

  ```text
  Clone the repo later:
    git clone -- <repo-url> <dir>/<name>
    git -C <dir>/<name> config worktree.useRelativePaths true
  ```

  - the second command is omitted with `--no-relative-worktrees`
  - `<repo-url>` is the literal text `<repo-url>`
- IN-11 The final block is today's `Next steps:` text; it names `./sbxctr.sh pm up --build` as today
- IN-12 Exit 0 when no step failed, else 1; usage errors exit 2

## CO – `completion`

- CO-01 Syntax: replaced by CO-08
- CO-02 Without `--write`, the script prints the completion code to stdout
  - `bash` prints what `sbxctr sh` printed (`emit_bash`)
  - `zsh` prints what `sbxctr zsh` printed (`emit_zsh_eval`)
  - the command names: replaced by CO-09
- CO-03 `--write` targets and output: replaced by CO-10
- CO-04 Existing targets: replaced by CO-11
- CO-05 `--force` requires `--write`: `completion: --force needs --write`, exit 2
- CO-06 The shell word is required and exactly one
  - none: `completion: shell required`, exit 2, with the hint `use bash or zsh`
  - other: `completion: unknown shell '<word>'`, exit 2, with the hint `use bash or zsh`
  - a second operand: `completion: unexpected argument '<word>'`, exit 2
- CO-07 Completion offers (both shells); the word lists come from one place and tests compare them with the dispatch table
  - word 1: `init update exec completion config cf pm podman install doctor help build up ps stop start down proxy-restart broker-restart broker-check test dk docker -h --help -v --version` (`dk` and `docker` stay offered; unchanged)
  - `init`: `--here --name --dir --repo --sandbox-url --code-dir --no-relative-worktrees --interactive --help`; options already used are not offered again; `--here` hides `--name`, `--dir`, `--code-dir`, and the reverse
  - `update`: `--dry-run --help`; never `--rebuild`
  - `exec`: `--service --help`; after `--service` the values `agent proxy broker`; `--service broker` needs `broker = "on"` (see `docs/spec-gh-token-broker.md`)
  - `doctor`: `--help`
  - `completion`: replaced by CO-12
  - `install`: replaced by CO-12
  - `config`, `cf`: `show path gen keys validate policy mounts --help`
    - `show`, `path`, `validate`: `--user --project --help`, one of the two hides the other
    - `gen`: `--user --project --dry-run --diff --force --help`; `--user` and `--project` hide each other; the three mode flags hide each other
    - `keys`: `--help`
    - `policy`: `--force --diff --help`
    - `mounts`: `--update --force --diff --help`; `--update` and `--force` hide each other
  - `pm`, `podman`: `build up ps stop start down proxy-restart broker-restart broker-check test --help`; `down` (also top level): `--now --help`; `up` (also top level): `--build --max-runtime --revoke-grace --help`; `start` and `broker-restart` (also top level): `--max-runtime --revoke-grace --help`; `broker-check` (also top level): `--help`
  - an option already used is not offered again; `--max-runtime` and `--revoke-grace` complete no values; `--now` is offered only for `down`
  - `help`: group and command topics of H-11
  - `-h` is not offered; `--help` is
- CO-08 Syntax: `completion bash|zsh [--aliases <list>] [--write [--force]]`
  - `--aliases` works with and without `--write`; without it, only the printed code changes
  - the list syntax follows OP-12
- CO-09 The completion code registers the command names `sbxctr.sh`, `sbxctr`, and then each alias in list order
  - the aliases come from `--aliases` when given, even when empty; else from the `aliases` setting: env `SBXCTR_ALIASES`, then the user file, never the project file (spec-toml-config S3)
  - the option beats the key and env; with the option, the key is not read
  - each alias is checked as in IM-06: a bad item in `--aliases` is a usage error (exit 2), a bad item in the key or env is skipped with a warning
  - bash output ends with `complete -F _sbxctr sbxctr.sh sbxctr <alias>...`; the zsh file starts with `#compdef sbxctr.sh sbxctr <alias>...` (form unchanged)
- CO-10 `--write` installs instead of printing, through the install helper of IM-09
  - bash file: `<dir>/completions/sbxctr.sh`
    - `<dir>` is the first entry of `BASH_COMPLETION_USER_DIR` when set and not empty, else `${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion` (unchanged)
    - plus one symlink `<dir>/completions/<name>` with the value `sbxctr.sh` for `sbxctr` and for each alias, in name order of CO-09
  - zsh file: `${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions/_sbxctr` (unchanged)
  - output on stdout, in this order:
    - `<PROG>: wrote <file>`
    - bash: one `<PROG>: linked <link>` per symlink
    - zsh: `add this line to ~/.zshrc before compinit:` and `  fpath=(<dir> $fpath)` (`%q`-quoted, unchanged)
- CO-11 `--write` runs every guard of IM-09 on the file and on each bash symlink, before it writes anything
  - a tagged build is refused without `--force`: `completion: version <VERSION> is a tagged build; use --force to continue`, exit 1; with `--force` the run goes on
  - without `--write` the code is printed on any build (CO-02), and `--force` alone stays a usage error (CO-05)
  - an existing target, also a dangling symlink or a symlink that already points to `sbxctr.sh`, needs `--force`: `<target> exists; use --force to replace it`, exit 1
  - a folder target is refused also with `--force`: `<target> is a folder`, exit 1, with the hint `remove or rename the folder, then run the command again`
  - `--force` allows a tagged build and replaces the file and every symlink; no backup is kept
  - this fixes two defects of the v4 logic: `--force` moved the file into a folder of the target name, and a dangling symlink was replaced without `--force`
- CO-12 Completion offers for `completion` and `install` (replace their CO-07 bullets)
  - `completion`: `bash zsh`; then `--aliases --write --help`; `--force` only when `--write` is already on the line; no candidates after `--aliases`
  - `install`: `--install-dir --aliases --completion --no-completion --force --help`
    - folders after `--install-dir` (unchanged); no candidates after `--aliases`; `bash zsh` after `--completion`
    - `--completion` and `--no-completion` hide each other

## EX – `exec`

- EX-01 Syntax: `exec [--service agent|proxy|broker] [--] [<command>...]`
- EX-02 `--service` takes `agent` (default), `proxy`, or `broker`; any other value is `exec: unknown service '<v>'`, exit 2, with the hint `use agent, proxy, or broker`
- EX-03 Options end at the first operand or at `--`, so `exec ls -l` and `exec -- ls -l` both run `ls -l`; `--service` and `-h` after the command belong to the command
  - the help check of OP-06 looks only at the tokens before the first operand
- EX-04 The command defaults to `bash`
- EX-05 The project is found like other commands (ER-07); the folder may be any folder inside the project
  - the name is `[project] name`, checked as in WS-07 of `docs/spec-layout-v2.md`
  - exec does not need `sandbox/` and reads no compose file
- EX-06 Container name: `<name>.<service>`; for the shared proxy `sbxctr.shared.proxy` (SP-06 of `docs/spec-layout-v2.md`)
- EX-07 The script requires `podman` (`podman not found`, exit 1, unchanged text) and runs `exec podman exec -i[t] <name>.<service> <command>...`
  - `-i` is always passed
  - `-t` is added only when stdin and stdout are both terminals (`[ -t 0 ] && [ -t 1 ]`)
  - the command words are passed unchanged
- EX-08 `exec` replaces the shell, so the exit status is the one of `podman exec` and so of the command; it may be larger than 2
  - a container that is not running yields the podman error and its status; the script adds no message
- EX-10 It warns when the CA expires soon (CF-81)
- EX-09 No config key is read except `[project] name` (EX-05) and `runtime`-independent behavior: `exec` always uses `podman`, whatever the `runtime` key says
- EX-10 `attach` opens the one terminal of an agent in a microVM (AD-107): it replaces itself with `podman attach --detach-keys=ctrl-p,ctrl-q <name>.agent`, after the hint `press Ctrl-P, then Ctrl-Q, to leave; the agent goes on. 'herdr' opens more windows`
  - without a running agent: `container <name>.agent does not run`, with the hint `run '<RUN> up'`
  - an agent with another isolation: `<name>.agent does not run in a microVM, so it has no terminal of its own`, with the hint `run '<RUN> exec' to open a shell`
  - stdin or stdout is no terminal: `attach needs a terminal`; each exit 1
  - `up` and `start` end with the hint `run '<RUN> attach' to open the terminal of the agent` for such an agent

## KP – `keep` (AD-87)

`keep` saves files that live only in a container to a new folder of the project.

- KP-01 Syntax: `keep [--service agent|proxy|broker] [--force] [--console <form>] <path>...`
  - without a path it prints its command help on stdout and exits 0, before any project lookup
  - it exists at top level only; `pm keep` is unknown
- KP-02 `--service` follows EX-02, also with its error text; the container is that of EX-06
  - `broker` with the broker off fails as in `exec`
- KP-03 With `runtime = "docker"` it ends with the message of `dk` (IM-03); it needs no `docker-compose` and no `sbx-base/`
- KP-04 Paths of the agent: `~`, `~/<p>`, `<p>`, and `$HOME` or `$HOME/<p>` of the host stand for `/home/vscode` and `/home/vscode/<p>`
  - order: `/home/vscode` and paths below it stay as they are; then `$HOME` is replaced, only on a component boundary; an empty `HOME` or `/` replaces nothing
  - any other absolute path is a path in the container
  - an empty path of the agent stands for its home folder
  - for `proxy` and `broker` only absolute paths are valid, and `$HOME` is not replaced: `path '<p>' is not absolute` with the hint `name the full path in the container, for example /tmp/<file>`, exit 2
  - double slashes, `.` components, and trailing slashes are dropped; a `..` component is an error: `path '<p>' contains '..'`, exit 2
- KP-05 Refused paths, each exit 1:
  - `/`, `/proc`, `/sys`, `/dev`, and everything below the last three, also with `--force`: `cannot copy <path>` with the hint `name a deeper path, outside /proc, /sys, and /dev`
  - a path with a control character; the message shows it quoted
  - a path with `*`: `podman cannot copy a path with '*': <path>` with the hint `name the folder above it`
  - two paths that are equal or nested: `paths '<a>' and '<b>' overlap` with the hint `name only the outer one`
  - of the agent, without `--force`: `/home`, `/home/vscode`, and `.config`, `.local`, `.local/bin`, and `.cache` in it: `<path> also holds files of the image` with the hint `name a deeper path, or use --force`
- KP-06 It takes the project lock (CMD-33 of `docs/spec-gh-token-broker.md`), so that no `up` or `down` runs during the copy, and then runs the check of CM-11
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
  - `/tmp` and paths below it in a stopped `proxy` or `broker` are refused: `<name>.<service> is not running, so its files in /tmp are gone` with the hint `start it, and copy the files while it runs`; `podman cp` would copy the `/tmp` of the image and exit 0
  - each copy must exist and be a regular file or a folder, not a symlink: `podman cp` can exit 0 without a copy
  - failure: `cannot copy <path> from <name>.<service>`, exit 1, with the hint `check the path, also the target of a symlink; files in /tmp of a stopped container are gone`
- KP-11 All or nothing: after a failure, INT, or TERM no staging folder and no lock is left, also with copied folders that you cannot read or write
  - a cleanup that fails warns with the leftover path and still releases the lock
  - a leftover `.partial.*` folder, for example after KILL, is removed by the next `keep`, which holds the lock
- KP-12 Output: one line `<path>  Copied  sbx-keep/<folder>/<path in the container>` per path, in the given order; a path below the agent's home folder is shown relative to it
  - a running container warns: `<name>.<service> is running; files that changed during the copy can be inconsistent`
  - its hint for the agent is `for a consistent copy, run '<RUN> stop', then the same command again`; for the others `do not stop the container for a copy of /tmp; stopping deletes its files`
  - `broker` always warns: `the copy can hold a live GitHub token` with the hint `delete it when you no longer need it`
- KP-13 Next steps (OUT-06), only for copies below the agent's home folder and not for the paths that need `--force`
  - per copy: `mkdir -p` of the parent when it is missing, then `cp -a <copy> mnt-home/<p>`
  - when `mnt-home/<p>` exists, or a folder above it is a symlink, a comment replaces the commands and says to move it away first: a symlink that the agent planted there would lead `cp` to a file outside the project
  - a name that a mount line cannot hold (`:`, `"`, `\`, or `$`) gets a comment instead
  - a copy with a comment instead of `cp` still gets its mount line and the commands below; when no name fits a mount line, only the comments appear
  - for paths with more than one component: `<RUN> shadow compose.mounts.yaml` when `sbx-local/compose.mounts.yaml` is missing, then the exact mount lines as comments, before `config mounts`, which would otherwise add the whole top-level folder
  - `<RUN> config mounts` when a copy has one component, and `<RUN> up` last
- KP-14 It never starts, stops, pauses, or recreates a container, and changes neither `mnt-home/` nor the mounts file

## UP – `update`

- UP-01 Syntax: `update [--dry-run]`; any operand is `update: unexpected argument '<arg>'`, exit 2
- UP-02 Needs a project with `sandbox/` (`load_context` checks, ER-07); `sandbox/` must be a Git work tree, else `<dir>/sandbox is not a git repository`, exit 1
- UP-03 Refuses uncommitted changes: when `git -C <dir>/sandbox status --porcelain` prints anything, die `<dir>/sandbox has uncommitted changes; commit or stash them first`, exit 1
  - `local/` is ignored by Git and never counts
- UP-04 Runs `git -C <dir>/sandbox fetch`; fetch errors die `git fetch failed in <dir>/sandbox`, exit 1; git's own error text stays on stderr (same for `pull`); a failing `git status` dies `git status failed in <dir>/sandbox`
  - `--dry-run` also fetches (it changes only remote-tracking refs)
- UP-05 Without an upstream branch: `<dir>/sandbox has no upstream branch; set one with git branch --set-upstream-to`, exit 1
- UP-06 Cannot fast-forward (`HEAD` is not an ancestor of the upstream): `<dir>/sandbox cannot fast-forward; merge or rebase it by hand`, exit 1; nothing is changed
- UP-07 When `HEAD` equals the upstream: print `<PROG>: sandbox is up to date` to stdout, exit 0 (no further output)
- UP-08 Otherwise
  1. print `<PROG>: pulled <old>..<new> (<n> commits)` after `git -C <dir>/sandbox pull --ff-only` succeeds; with `--dry-run` print `<PROG>: would pull <old>..<new> (<n> commits)` and pull nothing; `<old>` and `<new>` are 7-character abbreviations
  2. list the template files that changed between the two commits (`git diff --name-only <old> <new> -- templates`), printed as `changed templates:` and one line `  templates/<f>` per file in path order; none changed prints `<PROG>: no template changes` instead
  3. for each changed file `templates/<f>` that has a copy `local/<f>`, print `diff -u` of the local copy against the new template: `diff -u --label a/local/<f> --label b/templates/<f> local/<f> templates/<f>`
     - with `--dry-run` the new template comes from `git show <new>:templates/<f>`
     - a changed template without a local copy gets the suffix `   [no local copy]` on its list line and no diff
  4. when at least one diff was printed, print `<PROG>: update never edits local/; merge the changes by hand`
  - all of this goes to stdout; update never merges, copies, or edits files in `local/`
- UP-09 Hidden option `--rebuild` (not in any help text, completion, README, or INSTRUCTIONS; this spec is the only place)
  - it excludes `--dry-run` (OP-11)
  - it runs after a successful update (UP-07 and UP-08 included)
  - it prints the warning of UP-10 to stderr, then runs the equivalents of `pm down` and `pm up --build`, in this order
  - the pm steps run as child processes; when `pm down` fails, the script exits 1 without running `pm up --build`
  - there is no prompt
- UP-10 A warning as in ER-04: `<PROG>: warning: rebuilding removes the containers and volumes; uncommitted work in them can be lost`, with the hint `to keep the containers, run '<PROG> update' without --rebuild`
- UP-11 `-h` works before the project lookup (OP-06)
- UP-12 The diffs of UP-08 step 3 keep their direction (CF-08) and get color by CF-09
  - the color test uses the script's stdout, not the `$(...)` that captures a diff; so `update` on a terminal is colored, and `update | cat` or a captured run is not

## IM – `install`, `pm`, `dk`

IM-02 and IM-03 are unchanged; `install` changes (IM-04 to IM-12).

- IM-01 `install` behavior: replaced by IM-04 to IM-12
- IM-02 The `pm` commands and the top-level shortcuts behave as today, including `pm ps`, `pm down` (runs `docker-compose down -v`; `--now`: IM-14), `pm up [--build]`, `pm proxy-restart`, and `pm test`
  - errors follow ER-01 and ER-02; `pm up --bad` is `pm up: unknown option '--bad'`
  - the policy hints name `config policy`
- IM-03 `dk` and `docker` exit 1 with `dk (Docker) is not implemented yet; see INSTRUCTIONS.md`; `dk -h` prints the command help (H-09) first
- IM-04 Syntax: `install [--install-dir <dir>] [--aliases <list>] [--completion <list>|--no-completion] [--force]`
  - options are parsed as in OP-01; `-h` works (OP-06); no operands (OP-10)
  - `--completion` and `--no-completion` exclude each other (OP-11)
  - `--completion` with no item left after OP-12: `install: --completion needs a value`, exit 2
  - a `--completion` item other than `bash` or `zsh`: `install: unknown shell '<word>'`, exit 2, with the hint `use bash or zsh`
  - order: help, then usage errors (exit 2), then the tagged-build guard (IM-09; skipped with `--force`), then config and the other guards
- IM-05 The install folder `<dir>` is `--install-dir`, else the `install_dir` setting (env `SBXCTR_INSTALL_DIR`, then the user file, never the project file), else `~/.local/bin`; a leading `~` or `~/` expands to `$HOME` (unchanged)
- IM-06 Aliases (the same rules serve `completion`, CO-09)
  - the list comes from `--aliases` when given, even when empty; else from the `aliases` setting (env `SBXCTR_ALIASES`, then the user file, never the project file); default empty
  - one list serves the command links of IM-08 and the completion names
  - a valid alias matches `^[A-Za-z0-9_+][A-Za-z0-9._+-]*$`: letters, digits, `.`, `_`, `+`, and `-`, no leading `.` or `-`, so no `/` and no whitespace
  - reserved names: `sbxctr.sh` and `sbxctr`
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
  1. `<dir>/sbxctr.sh`: a copy of `readlink -f "${BASH_SOURCE[0]}"`, mode 755
  2. `<dir>/sbxctr`: a symlink with the relative value `sbxctr.sh`
  3. `<dir>/<alias>` for each alias in list order: a symlink with the value `sbxctr.sh`
  4. for each shell of IM-07, in order: the targets of CO-10, with the alias list of IM-06
  - called through the `sbxctr` link, the installed copy reports `PROG` `sbxctr` (PR-02)
- IM-09 Install helper, shared by `install` and `completion --write`
  - it checks every target of the run before it writes any; the first failed check dies, exit 1, and nothing is written
  - checks, in this order:
    1. tagged build, without `--force`: `<cmd>: version <VERSION> is a tagged build; use --force to continue`, before config is read
    2. folder: a target that is a folder, or a symlink to a folder: `<target> is a folder`, also with `--force`
    3. same file (only the copy `<dir>/sbxctr.sh`): when `readlink -f <target>` is the source: `<target> and <src> are the same file`, also with `--force`
    4. existing: a target that exists or is a symlink (also dangling, also one that already has the wanted value): without `--force`, `<target> exists; use --force to replace it`
  - `--force` skips only check 1 and check 4: it allows a tagged build and replaces existing targets; check 2, check 3, and all other validation still apply
  - then it writes each target in order
    - `mkdir -p` its folder
    - write a temp entry in the same folder (`mktemp "<folder>/.<name>.XXXXXX"`, for a symlink a temp link), then `mv -f` it onto the target
    - a trap removes a temp entry left by a failure
  - `--force` keeps no backup (unchanged)
  - a tagged build installs only with `--force`, so existing targets selected for the run, such as an installed release copy `<dir>/sbxctr.sh`, are replaced without a backup
  - output per target on stdout (ER-05): the copy prints `<PROG>: installed <target>`, a completion file `<PROG>: wrote <target>`, each symlink `<PROG>: linked <target>`
- IM-10 Hints
  - install, after all targets are written: when `<dir>` is not on `PATH` (compared as given and as `pwd -P`, a trailing `/` ignored), the warning `<dir> is not on PATH` with the hint `add this line to the startup file of your shell: 'export PATH="<dir>:$PATH"'`
  - zsh completion: the two `fpath` lines of CO-10, right after its `wrote` line (unchanged)
  - bash completion: no hint (unchanged)
- IM-11 Example: `HOME=/home/u`, `XDG_DATA_HOME` and `BASH_COMPLETION_USER_DIR` unset, `PROG` `sbxctr`, run `sbxctr install --install-dir /home/u/bin --aliases=sc --completion=bash,zsh`; stdout:

  ```text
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

  - when `/home/u/bin` is not on `PATH`, stderr gets `sbxctr: warning: /home/u/bin is not on PATH`
- IM-12 `install` never removes or edits other files
  - an alias dropped from the list keeps its old link
  - a plain file `<dir>/sbxctr` from an older install counts as existing (IM-09) and is replaced by the symlink only with `--force`
  - shell startup files (`~/.bashrc`, `~/.zshrc`) are never edited
- IM-16 `ps` runs `docker-compose ps -a --format <table>` with the columns NAME, IMAGE (without `sha256:`, at most 36 characters, so a digest is short), SERVICE, CREATED, STATUS, and PORTS, in every console form; the output of Compose passes through unchanged (OUT-09)
- IM-14 `down --now` (`pm down`, `pm podman down`, `down`, and the aliases of the group)
  - syntax: `pm down [--now]`; `--now` is a flag without a value; `down` without it runs exactly `docker-compose down -v`, with no `--timeout`; `stop` is unchanged
  - with `--now` the command runs `docker-compose down -v --timeout <n>`, where `<n>` is the setting `down_now_timeout` (default `3`)
  - `down_now_timeout` is a whole number of seconds from 1 through 3600 (`docs/spec-toml-config.md`, S3, S6); the check runs only when `--now` is used, before any Compose command, with no numeric overflow for long digit strings
  - an invalid value dies with exit 1 and the message `down_now_timeout '<value>' is invalid; use whole seconds from 1 to 3600`; no Compose command runs
  - `--now` rejects a value (`--now=1`) and a second `--now` (OP-07, OP-08); `down` without `--now` ignores an invalid `down_now_timeout`
  - the timeout applies to each container, not to the whole command; it replaces the stop grace periods of all services for this operation, including the broker
  - warning: when `--now` is used and a broker container is present (the broker is on, or a broker container exists from an earlier run with the broker on), stderr gets the line `warning: down --now can stop the broker before it revokes its token` with the hint `run '<PROG> down' without --now to let the broker revoke it`, and the command still runs; a project without a broker prints no warning
  - `--now` does not promise token revocation or a graceful stop of the proxy; plain `down` keeps the stop grace periods of the compose files
  - the broker lock of IM-13 applies as for plain `down`
- IM-13 Broker commands (`docs/spec-gh-token-broker.md`, CMD-01 to CMD-05, CMD-31 to CMD-35)
  - with the broker on, `pm up`, `pm start`, `pm broker-restart`, `pm stop`, and `pm down` take one project lock at dispatch; a second lifecycle command fails with a message while it is held, and the lock is released on exit, `die`, INT, and TERM
  - `pm up` and `pm start` decide from the broker state (`none`, `init`, `waiting`, `minting`, `serving`, `stale`) whether to load the key; `pm broker-restart` always recreates the broker and loads the key
  - `pm broker-check` and `broker-check` need the broker on, load the broker settings without the key preflight, report the broker state, then run `gh-token-client check` in the running agent; they report `agent not running` and exit 1 when the agent is down, and change nothing
  - the options `--max-runtime` and `--revoke-grace` (H-10) belong to `up`, `start`, and `broker-restart` only; a lifecycle command that reuses a running broker warns that they cannot change it and names `broker-restart`

- IM-15 Proxy health wait of `pm up` and `pm start` (issue #37), with the broker on or off
  - `up` runs `docker-compose up -d [--build] proxy`, and `start` runs `docker-compose start proxy`; both then poll `podman healthcheck run <name>.proxy` once per second for at most `proxy_timeout` seconds before the broker or the agent starts
  - the proxy healthcheck of `cfg-01-compose.yaml` needs the socket file and a connection to port 3128; `cfg-02-broker.yaml` adds port 3129
  - the agent keeps `depends_on` the proxy with `condition: service_started`; compose would wait on the health without a bound
  - `proxy_timeout` is a whole number of seconds from 10 through 600, default `60` (`docs/spec-toml-config.md`); the check runs before any Compose command, from the shared check of CF-56 and CF-59, with the broker problems when the broker is on
  - an invalid value prints `proxy_timeout '<value>' is invalid; use a number of seconds from 10 to 600` and exits 1; other commands ignore it
  - on timeout the command dies with `the proxy is not healthy within <n>s; see 'podman logs <name>.proxy', or raise proxy_timeout`, and the agent is not started
  - Podman only; a Docker runtime needs its own wait (`docs/dev-faq.md`, "Why does `up` wait for the proxy?")

## VE – version

- VE-01 `readonly VERSION=6`
- VE-02 The version reader `script_version` (reads the line `readonly VERSION=...` of a file without sourcing it) accepts `<n>` or `<n>-<tag>`
  - the line regex is `^readonly VERSION=([0-9]+(-[a-z0-9][a-z0-9_]*)?)$`
  - the old tag class `[a-z0-9]` gains `_`; a tag may not start with `_`
  - the `sed` form changes from `\(-[a-z0-9][a-z0-9]*\)` to `\(-[a-z0-9][a-z0-9_]*\)`
- VE-03 `-v` and the `--version` print `<PROG> version 6`
- VE-04 The project-copy check still compares only plain numbers (`^[0-9]+$` on both) and skips silently otherwise; `6` is a plain number, so the comparison runs when the other copy is also a plain number
- VE-05 `install` and `completion --write` accept the plain version `6` without `--force`, and refuse a tagged version such as `7-my_tag` without `--force` (IM-09)

## V7 – changes for layout v2

The layout, file formats, and messages of the new behavior are in `docs/spec-layout-v2.md`; this section names the command-line changes.

- V7-01 Replaces TL-01 (list of first words): `help`, `init`, `update`, `shadow`, `diff`, `exec`, `keep`, `completion`, `install`, `doctor`, `config`, `cf`, `pm`, `podman`, `dk`, `docker`, and the ten shortcuts
- V7-02 Replaces H-12 (short help), verbatim:

  ```text
  Usage: sbxctr <command> [options]

  Project:
    init           create a project folder (--here: use the current folder)
    update         update the base snapshot and the image lock, after a question
    shadow         copy a base file to sbx-local/ to edit it (--ack: accept)
    diff           3-way diff of a shadow, its ancestor, and the base file
    exec           run a command in a container (default: bash in agent)
    keep           copy files of a container to a new folder in sbx-keep/
    doctor         check the tools and settings on this host

  Sandbox (see 'sbxctr help pm'):
    pm             sandbox commands with podman (alias podman)
    dk             sandbox commands with docker (alias docker; not implemented)
    build          build the local images
    up             start the sandbox (--build: build first)
    ps             list the containers
    stop           stop the containers
    start          start stopped containers
    down           remove the containers and their volumes
    proxy-restart  check squid.conf and restart the proxy
    broker-restart restart the GitHub token broker (needs broker = "on")
    broker-check   check the broker and gh in the agent (needs broker = "on")
    test           run the acceptance tests

  Config (see 'sbxctr help config'):
    config         show, generate, and validate config and policy files

  Other:
    completion     print or install shell completion for bash or zsh
    install        install sbxctr.sh, the sbxctr link, aliases, and completion
    help           show this text, or help for a group or command

  Options:
    -h, --help     show this help
    -v, --version  show the version

  Groups: config (alias cf), pm (alias podman)
  Exit codes: 0 ok, 1 error, 2 usage
  Run 'sbxctr help <group>' for the commands of a group.
  ```

- V7-03 Changes H-06 (group help of `pm`): the lines `build          build the local images` and `proxy-restart  check squid.conf and restart the proxy`; after `--build` the option line `--unsafe       up: start despite failed invariant checks`
- V7-04 Changes H-07 (group help of `config`): the line `policy ...` is removed; the lines read
  - `Manage the TOML config files and the local files of the project.`
  - `validate  check the config, base, shadows, mounts, and broker settings`
  - `mounts    generate or merge sbx-local/compose.mounts.yaml`
  - `--diff       gen, mounts: print a diff; write nothing` and `--force      gen, mounts: overwrite; keep a backup`
- V7-05 Removed: the group `images` (AD-85 in `docs/arch-decisions.md`); `images` is an unknown command
- V7-06 Replaces these rows of H-09 and adds new ones:

  | words | `<usage>` | `<description>` |
  |---|---|---|
  | `init` | `init [--here\|--dir <p>] [--name <n>] [--repo <url>] [options]` | `Create a project folder with the base snapshot and the repo.` |
  | `update` | `update [--base] [--images] [--dry-run] [--yes]` | `Show new versions of the base snapshot and the images, then ask and apply.` |
  | `shadow` | `shadow [--ack] <file>` | `Copy a base file to sbx-local/ to edit it, or accept a changed base.` |
  | `diff` | `diff <file>` | `Show a 3-way merge of the shadow, its ancestor, and the base file.` |
  | `config validate` | `config validate [--user\|--project]` | `Check the config files; in a project also base, shadows, and mounts.` |
  | `config mounts` | `config mounts [--update\|--force] [--diff]` | `Generate or merge sbx-local/compose.mounts.yaml from mnt-home/.` |
  | `pm build`, `build` | `pm build` | `Build the local images.` |
  | `pm up`, `up` | `pm up [--build] [--unsafe] [options]` | `Start the sandbox.` |
  | `pm proxy-restart`, `proxy-restart` | `pm proxy-restart` | `Check squid.conf with squid and restart the proxy.` |

  - the row `config policy` is removed
  - the `pm up` usage line uses `[options]` for the broker run options so it stays within 80 columns (H-03)
- V7-07 Changes H-10 (options):

  | option | used by | description |
  |---|---|---|
  | `--base-repo <repo>` | init | `base repo: <owner>/<name>, Git URL, or path` |
  | `--base-ref <ref>` | init | `base branch, tag, or commit (default <VERSION>)` |
  | `--ack` | shadow | `accept the current base file as the new ancestor` |
  | `--unsafe` | pm up, up | `start despite failed invariant checks` |

  - `--sandbox-url` is removed; `--force` and `--diff` no longer list `config policy`
  - `--repo <url>` reads `repo to clone into mnt-workspaces/<repo>`
- V7-08 Changes H-11: the topics add `shadow` and `diff`; `config policy` is no longer a topic
- V7-09 Changes CF-02, CF-05, and CF-06: there is no `policy` verb (`config: unknown command 'policy'`, exit 2); `mounts` needs a project and the checks of `load_context` (`docs/spec-layout-v2.md`, CM-02) and runs from `<root>`
- V7-10 Replaces CF-08 and CF-09 for `config mounts --diff`: the labels are `a/sbx-local/compose.mounts.yaml` and `b/sbx-local/compose.mounts.yaml`; the rows `config policy` and `update` are gone; color rules stay
- V7-11 Replaces CF-53: the project part of `config validate` is CM-09 of `docs/spec-layout-v2.md`
- V7-12 Replaces CF-60 to CF-63 (`config policy`): removed
- V7-13 Changes CF-70 to CF-75 (`config mounts`): the file is `sbx-local/compose.mounts.yaml` (SH-07); `--update` without the file shadows `compose.mounts.yaml` first (SH-02) and then merges; `--force` regenerates from `sbx-base/compose.mounts.yaml`
- V7-14 Replaces IN-01 to IN-12 (`init`). Options: `--here`, `--name`, `--dir`, `--repo`, `--code-dir`, `--base-repo`, `--base-ref`, `--no-relative-worktrees`, `--interactive`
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
  - `--interactive` and the refusal of an existing project file stay as in IN-08 and IN-05; `--repo` is required without `--here` and `--interactive` (IN-01)
  - `--base-repo` and `--base-ref` are checked as SY-01 and SY-02 of `docs/spec-layout-v2.md` before any change (exit 2 on an invalid value, with the text of SY-01 or SY-02 after `init: --base-repo` or `init: --base-ref`); without them `init` uses env `SBXCTR_BASE_REPO` and `SBXCTR_BASE_REF`, then the user file, then the defaults of SY-01 (a project file above the current folder is never read for them)
  - `--no-relative-worktrees` writes `relative_worktrees = "off"` under `[project]` (WS-04 of `docs/spec-layout-v2.md`); `init` itself never sets `worktree.useRelativePaths` (AD-69)
  - `--here` keeps existing items; `mnt-home`, `mnt-workspaces`, `mnt-workspaces/worktrees`, or `sbx-local` that exists but is not a folder dies `<dir>/<item> exists and is not a folder`, exit 1, before any change; an existing `sbx-base/` with `MANIFEST` is kept; an `sbx-base` without `MANIFEST` dies `<dir>/sbx-base exists without MANIFEST; move it away first`, exit 1, before any change
  - output (AD-77, OUT-01 to OUT-10): first the label lines (OUT-05)

    ```text
    Project folder: <dir>
    Project name:   <name>
    ```

    - with `--interactive`, two more label lines follow, then the question of IN-08; nothing changes before the answer:

      ```text
      Clone:          <url> into mnt-workspaces/<repo>/
      Base:           <base-repo> at <base-ref>
      Proceed? [y/N]
      ```

      - without a repo the `Clone:` line reads `none (no --repo)`; `--interactive` asks for the repo and the name as before (IN-08), never for `base_repo` or `base_ref` (O61)
    - without `--interactive` there is no plan; each step prints one status line (OUT-01) when it ends
  - steps, in this order, with their status lines (object, then status word and details):
    1. create the missing folders: `mnt-home/`, `mnt-workspaces/worktrees/`, and `sbx-local/` with the file `sbx-local/SHADOWS` and its header line; one line per item: `Created`, or `Exists` for an item that exists (O58)
    2. write `.hidden` (LY-07) when missing: `.hidden  Created` or `Exists`
    3. with `--repo` and a missing repo folder: `git clone -- <url> <dir>/mnt-workspaces/<repo>`, a slow step (OUT-03): `mnt-workspaces/<repo>/  Cloning  <url>`, then `Cloned  <url>`; an existing repo folder: `Exists`; without `--repo`: `mnt-workspaces/  Skipped  no --repo`
    4. write `sbxctr.toml` from the project template: `sbxctr.toml  Created`, without details; these lines are not commented out:
       - `name`, always
       - `base_repo` and `base_ref`, with `--base-repo` or `--base-ref`, or for a valid value from env `SBXCTR_BASE_REPO` or `SBXCTR_BASE_REF` that differs from the default, so later commands use the same base; an invalid value is left to the fetch error of step 5
       - `relative_worktrees = "off"`, with `--no-relative-worktrees`
       - `[agent] working_dir = "/workspaces/<repo>"`, when step 3 cloned the repo or found its folder (O72, O86); after a failed clone it stays commented out, because `up` refuses a missing folder
       - this step comes after the clone (O85), so an interrupted clone leaves no `sbxctr.toml` and `init --here` can run again
    5. fetch `sbx-base/` (SY-06) unless it exists with `MANIFEST`, a slow step: `sbx-base/  Fetching  <base-repo> at <base-ref>`, then `Fetched  <version>`; an existing snapshot: `sbx-base/  Exists  <version>`
  - a host Git older than 2.48 adds the line `git  Outdated  <version> is older than 2.48; 'up' cannot set worktree.useRelativePaths` with the warning glyph and the hint `install Git 2.48 or later on the host`, after the label lines
  - failures (O52): a failed step 1, 2, or 4 prints its error line (OUT-01, `Error`) and stops `init` with exit 1, because the later steps need its result; a failed clone or fetch prints its error line and the run continues, ending with exit 1
    - the error line is the status line `✘ <object>  Error  <reason>`; no `<PROG>: error:` line repeats it
      - for a clone, `<reason>` is Git's last output line without a leading `fatal: ` or `error: `
    - Git's own output of the clone and the fetch is hidden; on a failure its last 5 lines follow the error line on stderr, indented by 4 spaces (O54), and the hint comes after them (HN-01, O68)
  - command blocks (T3, AD-70): every block of lines the user may copy has commands without a prefix, so they can be pasted as they are, and text lines as shell comments starting with `# `
    - there is one block, `Next steps:` (O70), with these parts in this order:

      ```text
      Next steps:
        cd <dir>
        # fix base_repo or base_ref in sbxctr.toml, then:
        sbxctr update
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
      - `# fix base_repo ...` and `sbxctr update`: only after a failed fetch
      - the clone and `working_dir` lines: only without `--repo` or after a failed clone; after a failed clone the comment reads `# clone the repo into mnt-workspaces/:`, and the command and the path hold the real URL and `<repo>` (a relative local path is printed as an absolute one)
    - without `--repo`, `<repo-url>` and `<repo>` stay these literal texts; the same command-block rule holds for every multi-line hint of `sbxctr` (HN-03 of `docs/spec-layout-v2.md`)
- V7-15 Changes CO-07: word 1 adds `shadow diff`; `update`: `--base --images --dry-run --yes -y --console --help`, where `--yes` and `--dry-run` hide each other; `init` offers `--base-repo` and `--base-ref` instead of `--sandbox-url`, `--here`, `--dir`, and `--code-dir` hide each other, and `--name` stays offered; `shadow`: `--ack --help`, then the base file names of the project; `diff`: `--help`, then the shadowed file names; `config`/`cf` verbs without `policy`; `up` (also `pm up`): `--build --unsafe --max-runtime --revoke-grace --help`
- V7-16 Replaces UP-01 to UP-08 and UP-12 (`update`): `docs/spec-layout-v2.md`, CM-05 and UL; UP-09 (`--rebuild`), UP-10, and UP-11 stay with the steps of CM-05
- V7-17 Changes IM-02: `pm build` and `build` build the services with a `build` key (BI-04 of `docs/spec-layout-v2.md`; `--pull` pulls newer base images); `pm up --build` runs BI-05; `pm up --unsafe` (IV-04); `pm test` runs the effective `acceptance.sh` (CM-07); `pm proxy-restart` checks the effective `squid.conf` and recreates only the proxy
- V7-18 Replaces VE-01, VE-03, VE-04, and VE-05: the version is `<major>.<minor>.<patch>` (AD-94), with `-dev` between two releases; `-v` prints `<PROG> version <VERSION>, build <commit>`, without the build part when built outside Git; the project-copy check is removed (CM-01); `install` and `completion --write` accept `10.0.0` without `--force`
- V7-19 `shadow` and `diff` take exactly one operand: none is `<cmd>: file required`, a second one `<cmd>: unexpected argument '<word>'`, exit 2
- V7-20 Replaces the `RUN` rule of PR-02: `RUN` is `PROG` in every case, because a project holds no `./sbxctr.sh` copy (CM-01); hints read `<PROG> <command>`
- V7-21 Config sections of version 8 (T10, `docs/spec-toml-config.md`, S13, AD-74):
  - `config show` prints each key as `<section>.<key>` in the KEY column (for example `project.base_ref`, `agent.working_dir`), and the SCOPE column as today
  - `config keys` prints the section in each block: `section: <section>` replaces the `sections:` line
  - `config gen --user` writes the user body of S13, `config gen --project` and `init` the project body of S13
  - `build` gets the option `--pull` (BI-04 of `docs/spec-layout-v2.md`); completion offers it for `build` and `pm build`
  - every help text, message, and completion text that says `broker = "on"` says `[broker] enabled = "on"`; in the verbatim help of V7-02 and H-06 the suffix `(needs broker = "on")` becomes `(needs [broker] enabled)`

## OUT – output conventions (AD-77, AD-82, AD-83)

These rules hold for every `sbxctr` command; they replace the message texts that the rules listed in OUT-10 quote.
They follow Docker Compose: a glyph, the object, then a capitalized status word ([compose](https://github.com/docker/compose): `cmd/display/tty_layout.go`, `cmd/display/plain.go`, `pkg/api/event.go`).

- OUT-01 Status line: one line on stdout per object a command changes or checks, printed when its step ends
  - tty form: ` <glyph> <object>  <Status>  <details>`; `<details>` is optional
  - plain form: `<object> <Status> <details>`, with single spaces and no glyph
  - glyphs: `✔` done, `-` skipped, `!` warning, `✘` error
  - in the tty form the object column has the width of the widest object of the command, and the status column the width of its widest status word
  - color by the rule of OUT-04: `✔` green, `!` yellow, `✘` red, `-` plain
- OUT-02 Status words, capitalized past tense or state (O56): `Created`, `Exists`, `Skipped`, `Cloned`, `Fetched`, `Up to date`, `Changed`, `Updated`, `Stale`, `Shadowed`, `Added`, `Enabled`, `Disabled`, `Acknowledged`, `Extra`, `Written`, `Saved`, `Set`, `Locked`, `Copied`, `Unchanged`, `Restarted`, `Installed`, `Linked`, `OK`, `Missing`, `Outdated`, `Warning`, `Error`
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
  - every command takes the option, except `help`, `dk`, `exec`, and `diff`; `completion` takes it only with `--write`; the env holds for all commands
  - color needs the `tty` form, a terminal, and an unset `NO_COLOR`, on each stream for itself; `NO_COLOR` removes only the color
- OUT-05 Label lines: `<Label>: <value>`, padded after the colon to the longest label of the block plus one space, as `git log` writes `Date:   ` next to `Author: `
- OUT-06 Command blocks: a blank line (O67), `Next steps:` or another title line, then indented commands without a prefix and text as `# ` comments (AD-70); a `cd <dir>` line appears only when `pwd -P` is not `<dir>`
- OUT-07 Diagnostics stay on stderr: `<PROG>: error: ...` for every error, with exit 1 and 2 (O106), `<PROG>: warning: ...`, and `hint: ...` (HN-01 of `docs/spec-layout-v2.md`); the program name shows who speaks between the lines of podman, Compose, and Git; status lines never carry the `<PROG>:` prefix (O62)
  - the hints of status lines (OUT-08) and the hint of OUT-13 belong to the table, so they go to stdout
- OUT-08 Check commands (`doctor`, `config validate`) report each check as a status line: `OK`, or `Missing`, `Outdated`, `Stale`, `Error` with the glyph `!` for a warning and `✘` for an error; the exit status is 1 when any `✘` line was printed
  - every status line with `!` or `✘`, of any command, has a hint (AD-83): the details say what is wrong, and a line `hint: <step>` below says what to do; with hints off, only this line is gone
  - tty form: the hint starts in the details column, or further left when a quoted command would not fit in W, cyan by the color rule of OUT-04; plain form: a line of its own, without indentation
  - consecutive status lines with the same hint print it once, below the last of them (HN-07)
  - a warning without a specific word uses `Warning`, with its text as details (O69), for example `<file>:<n>  Warning  line not checked: <line>`; other commands keep these warnings on stderr
  - the failed steps of `init` keep their hint on stderr, after the output of Git (V7-14)
- OUT-09 Output that comes from other tools (`docker-compose`, `git diff`, `podman`) is passed through unchanged
- OUT-11 Width (AD-82): the `tty` form uses the width W of the terminal, at least 80 and at most 120 columns, and 120 when it is unknown; the `plain` form has no limit and never cuts or wraps
- OUT-12 A table is the status lines of a command, or the lines of `config show`, `config path`, and `config keys`; in the `tty` form no line of a table is wider than W
  - a cell that does not fit is cut at its end and closed with `...`; a cell that is a single path (it starts with `/` or `~`, or holds a `/` and no blank) is cut at its start instead, `.../completions/sbxctr.sh`, because its end tells paths apart
  - status lines: the object column leaves room for the longest detail or hint, but at most 40 columns, or 25 with the prefix `DRY-RUN MODE - `; without details it leaves room for the status word only
  - the details of `!` and `✘` lines, and all hints, are not cut but wrap at blanks, with later lines under the details column; a single longer word stays whole
  - `config show`: the VALUE column shrinks until KEY and SCOPE fit; the marks `[missing]`, `[shadow]`, and the like stay whole
  - lengths count characters, never escape codes
- OUT-13 When a cell was cut, one line `hint: use '--console plain' to see the full content` follows the last line of the table on stdout, also before an error exit; not with hints off
- OUT-14 Errors, warnings, and hints on stderr wrap at blanks to W in the `tty` form, with later lines indented by two spaces
  - text in single quotes, such as a command, is never broken, and neither is a word; such a line may be wider than W
  - never cut or wrapped: the label lines (OUT-05), the command blocks (OUT-06), and the later lines of a hint block, because they are there to be copied; the output of other tools (OUT-09), diffs, generated files, completion scripts, and help texts (H-03)
- OUT-10 Message map: the new lines replace these texts

  | Rule | Old text | New status line |
  |---|---|---|
  | SH-02 | `<PROG>: shadowed <f>: edit sbx-local/<f>` | `<f>  Shadowed  sbx-local/<f>`, then `Next steps:` with `# edit sbx-local/<f>, then:` and `sbxctr up` |
  | SH-03 | `<PROG>: acknowledged <f> at <version>` | `<f>  Acknowledged  <version>` |
  | SH-03 | `<PROG>: <f> is no longer in the base; sbx-local/<f> is now an extra file` | `<f>  Extra  no longer in the base` (warning glyph), with the hint `remove sbx-local/<f> if you do not need it` |
  | WS-04 | `<PROG>: set worktree.useRelativePaths in mnt-workspaces/<r>` | `mnt-workspaces/<r>/  Set  worktree.useRelativePaths` |
  | CM-09 | `<PROG>: <file> OK`, `<PROG>: <file> not found; nothing to check` | `<file>  OK`, `<file>  Skipped  not found` |
  | CM-09 | `<PROG>: local files OK (<n> mounts, <m> shadows)` | `local files  OK  <n> mounts, <m> shadows` |
  | CM-09 | `<PROG>: broker settings OK` | `broker settings  OK` |
  | CM-09 | each `<PROG>: error: <text>` problem line | `<subject>  Error  <text>`; a warning: `<subject>  Stale` or the matching word, with `!` |
  | V7-13 | `<PROG>: wrote sbx-local/compose.mounts.yaml (<n> mounts)` | `compose.mounts.yaml  Written  <n> mounts` |
  | ER-05 (`config gen`) | `<PROG>: wrote <file>` | `<file>  Written` |
  | ER-05 (backups) | `saved <backup>` | `<backup>  Saved  backup of <file>` |
  | CM-05 | `<PROG>: sbx-base is up to date (<version>)` | `sbx-base/  Up to date  <version>` |
  | CM-05, UL (report) | – | `sbx-base/  Outdated  <old> -> <new>`, `<image>  Outdated\|Rebuilt  <version> (<date>) -> <version> (<date>)`, `<image>  Not locked  <version> (<date>)`, all with the warning glyph; `<image>  Up to date  <version>`, `<image>  Skipped  <reason>`; after the answer `IMAGES.lock  Written` |
  | CM-05 | `<PROG>: updated sbx-base: <old> -> <new>`, `<PROG>: fetched sbx-base: <version>` | `sbx-base/  Updated  <old> -> <new>`, `sbx-base/  Fetched  <version>`; with `--rebuild` the working line ends before `pm down`, and these lines print only after the swap |
  | CM-05 | `stale shadows:` and the indented `<f>   (run '<PROG> diff <f>')` lines | `<f>  Stale  base changed since the shadow`, with the warning glyph and the hint `run '<PROG> diff <f>'` |
  | CM-05 (`--dry-run`) | `would update`, `would fetch` | every status line and working line starts with `DRY-RUN MODE - `, in the tty form after the glyph, as in Docker Compose (`cmd/display/dryrun.go`) |
  | V7-13 | `added: <source>`, `enabled: <source>`, `disabled: <source>` on stderr | `<source>  Added`, `<source>  Enabled`, `<source>  Disabled` on stdout |
  | CM-05 | `changed:` and the indented file list | in the report, one `<f>  Changed` line per changed base file |
  | ER-05 (`install`, `completion`) | `<PROG>: installed <t>`, `linked <t>`, `wrote <t>` | `<t>  Installed`, `<t>  Linked`, `<t>  Written` |
  | CM-10 (doctor) | `ok     <text>`, `failed <text>` | `<tool>  OK  <version>`, `<tool>  Missing`, an optional tool: `<tool>  Skipped  optional, not found` |

- OUT-15 Hints of `doctor`:

  | Line | Hint |
  |---|---|
  | a tool is `Missing` or `Outdated` | `install <tool> with the package manager of your system`, with `<version> or later` after the tool when it has a minimum |
  | `GNU tools  Missing` (macOS; only the command `test` needs them) | `install findutils with Homebrew` |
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

`doctor`, macOS runtime support, and the git identity keys are no longer out of scope; see `docs/spec-gh-token-broker.md` and `docs/spec-toml-config.md`
