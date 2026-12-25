# Plan: one form for all error output

Status: proposal, not implemented.
This file is removed before the merge; its rules move to `docs/spec-cli.md` and `docs/spec-layout-v2.md`.

## Problem

| ID | Today | Cause |
|---|---|---|
| P1 | Error lines on a terminal have no color; warnings are orange and hints cyan | `err_line` and `print_messages` pass no color for errors |
| P2 | The last line of a usage error is `see 'sbxctr help up'`: no `hint:`, no color, and still there with `hints = "off"` | `uerr` and `build_services` print it with `con_err`; HN-01 and ER-01 ask for this form |
| P3 | Some errors hold the fix in the error text and then print the general hint | `split_message` splits only at `; run`, `; use`, and `; see` |
| P4 | The warning of `update --rebuild` starts with `warning:`, without the program name | `rebuild_warning` prints its own text and does not call `warn` |
| P5 | The errors before the start (wrong Bash, no `getopt`, sourced file) have no `hint:`; the one about Bash has no `error:` | They run before the output functions exist |

Example, today and after:

```text
sbxctr: error: update: unknown option '--foo'
see 'sbxctr help update'
```

```text
sbxctr: error: update: unknown option '--foo'      (red)
hint: see 'sbxctr help update'                     (cyan)
```

## Rules

- EO-01 Every `<PROG>: error: ...` line on stderr is red (`\e[31m`), the whole line as for warnings, by the color rule of OUT-04
  - status lines keep their red glyph and plain text; messages that a caller captures (`DIE_WHOLE`) stay without color
- EO-02 A usage error prints its error line and one hint line, `hint: see '<PROG> help <topic>'`; `hints = "off"` drops it; the exit code stays 2
- EO-03 A usage error with a specific step prints that step as its only hint, as HN-04 does for other errors
  - `build` and `up --build` without a `build` key: the hint of UP-A5, and no `see` line
- EO-04 An error text says only what is wrong; the step is in the hint
  - each text in the table below gets its hint as the second argument of `die`, `uerr`, or `problem`
  - `split_message` keeps its three words; more verbs would also split texts where the words after `;` are no step
- EO-05 `update --rebuild` prints its warning with `warn`: `<PROG>: warning: rebuilding removes ...`
- EO-06 The three errors before the start have the form `<name>: error: <text>` and `hint: <step>`
  - they stay plain POSIX or Bash 3.2 code, without color, and ignore `hints`, because no setting is read yet

## Texts that change (EO-04)

| Error text after | Hint |
|---|---|
| `<t> is a folder` (`install`, `completion --write`) | `remove or rename the folder, then run the command again` |
| `sbx-local/<f> exists` (`shadow`) | `edit it, or run '<RUN> shadow --ack <f>' after an update` |
| `cannot remove old container <c>` | `run 'podman rm -f <c>', then run the command again` |
| `another lifecycle command is running (PID <n>)` | `wait until it ends, then run the command again` |
| `recovery claim <p> is abandoned` | `if no lifecycle command runs, remove it by hand and run the command again` |
| `lock ...` (4 texts that append `lock_hint`) | the text of `lock_hint` |
| `the broker is off` (`exec`) | `set [broker] enabled = "on" in sbxctr.toml or config.toml` |
| `broker-restart needs [broker] enabled = "on"`, `broker-check needs ...` | the same as above; the text becomes `the broker is off` |
| `<folder> missing` (`init --dir`) | `create the parent folder first` |
| `<folder>/sbxctr.toml exists` (`init --here`) | `use another folder; init never overwrites a project` |
| `refusing to start` (`up`) | `fix the compose files, or pass --unsafe` |
| `cannot read the broker state` | `see 'podman logs <name>.broker', and check that podman.socket is active` |
| `no name can be derived from '<repo>'` (exit 2) | `give --name` |

## Startup errors (EO-06)

```text
sbxctr.sh: error: bash 4.3 or later is needed; this is bash 3.2.57(1)-release
hint: install a newer bash; on macOS: brew install bash

sbxctr: error: util-linux getopt not found: 'getopt -T' must exit 4
hint: install util-linux getopt:
  # Linux: the package util-linux
  # macOS, then put "$(brew --prefix gnu-getopt)/bin" first on PATH:
  brew install gnu-getopt

sbxctr.sh: error: run this file as a command with bash; do not source it
hint: load bash completion with: eval "$(sbxctr completion bash)"
```

## Not in this change

- Errors that say only `podman not found` or `git not found` and get the general hint: their text holds no fix
- The `print -u2` line in the generated zsh completion
- The text `dk (Docker) is not implemented yet; see INSTRUCTIONS.md`: the e2e test of `docs/spec-gh-test.md` matches it

## Steps

1. Tests first: color of `die`, `uerr`, and collected errors on a terminal, without color for `NO_COLOR`, `plain`, and a pipe; hints on and off for usage errors; each text of the table; the startup errors
2. A test reads `sbxctr.sh` and fails for a `die`, `uerr`, or `problem` text with a step after `;`
3. `err_line` and `print_messages` (EO-01), `uerr` and `build_services` (EO-02, EO-03), `rebuild_warning` (EO-05)
4. The table (EO-04), then the startup errors (EO-06)
5. Specs: ER-01, ER-03, ER-04, HN-01, HN-02, UP-10, PR-04, PR-05, the quoted texts, and a new entry AD-86; `INSTRUCTIONS.md`, `docs/dev-faq.md`, and `CHANGELOG.md`
6. Full test run, `/code-review`, then the pull request with Linux and macOS cells; no image and no compose file changes, so no Podman cells

## Acceptance

- [ ] On a terminal, every error line is red and every hint cyan
- [ ] With `hints = "off"`, no command prints `hint:` or `see '... help ...'`, except the startup errors
- [ ] No error text names a step, except the listed exceptions
- [ ] Exit codes do not change
