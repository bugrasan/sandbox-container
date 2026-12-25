# Plan: one form for all error output

Status: proposal, not implemented.
This file is removed before the merge; its rules move to `docs/spec-cli.md` and `docs/spec-layout-v2.md`.

## Problem

| ID | Today | Cause |
|---|---|---|
| P1 | Error lines on a terminal have no color; warnings are orange and hints cyan | `err_line` and `print_messages` pass no color for errors |
| P2 | The last line of a usage error is `see 'sbxctr help up'`: no `hint:`, no color, and still there with `hints = "off"` | `uerr` and `build_services` print it with `con_err`; HN-01 and ER-01 ask for this form |
| P3 | Some errors hold the fix in the error text, and most of them then print the general hint | `split_message` splits only at `; run`, `; use`, and `; see`, and `uerr` does not split at all |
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
  - status lines keep their red glyph and plain text; messages that a caller captures (`DIE_WHOLE`, and the fetch in `init`) stay without color
- EO-02 A usage error prints its error line and one hint line, `hint: see '<PROG> help <topic>'`; `hints = "off"` drops it; the exit code stays 2
  - `uerr` and `build_services` read the `hints` key before the error line, as `die` does, so a warning about an invalid value never lands between an error and its hint
  - `user_config_path` uses `${HOME-}`, because usage errors now read the user file, also without `HOME`
- EO-03 `uerr <text> [<hint>]` picks its hint as `die` does: the second argument, else the step split off the text, else `see ... help`
  - so `--max-runtime`, `--revoke-grace`, `--base-repo`, and `--base-ref` with a wrong value get their step as the hint without a change of the text
  - `build` and `up --build` without a `build` key: the hint of UP-A5, and no `see` line
- EO-04 An error text says only what is wrong; the step is in the hint
  - each text in the table below gets its hint as the second argument of `die`, `uerr`, or `problem`
  - `split_message` keeps its three words; more verbs would also split texts where the words after `;` are no step, such as `; nothing was changed`
- EO-05 `update --rebuild` prints its warning with `warn`: `<PROG>: warning: rebuilding removes ...`
- EO-06 The three errors before the start have the form `<name>: error: <text>` and `hint: <step>`
  - they stay plain POSIX or Bash 3.2 code, without color, and ignore `hints`, because no setting is read yet

## Texts that change (EO-04)

| Error text after | Hint |
|---|---|
| `<t> is a folder` (`install`, `completion --write`) | `remove or rename the folder, then run the command again` |
| `sbx-local/<f> exists` (`shadow`) | `edit it, or run '<RUN> shadow --ack <f>' after an update` |
| `cannot remove old container <c>` | `run 'podman stop --time 60 <c>' and 'podman rm <c>', then run the command again`; not `rm -f`, which can kill the broker before it revokes its tokens (LIM-03) |
| `another lifecycle command is running (PID <n>)` | `wait until it ends, then run the command again` |
| `recovery claim <p> is abandoned` | `if no lifecycle command runs, remove it by hand and run the command again` |
| `lock ...` (5 texts that append `lock_hint`) | the text of `lock_hint` |
| `the broker is off` (`exec`) | `set [broker] enabled = "on" in sbxctr.toml or config.toml` |
| `broker-restart needs [broker] enabled = "on"`, `broker-check needs ...` | the same as above; the text becomes `the broker is off` |
| `<folder> missing` (`init --dir`) | `create the parent folder first` |
| `<folder>/sbxctr.toml exists` (`init --here`) | `use another folder; init never overwrites a project` |
| `refusing to start` (`up`) | unchanged: `fix the compose files in sbx-local/`; a failed isolation check never suggests `--unsafe`, which stays in the help |
| `no name can be derived from '<repo>'` (exit 2) | `give --name` |
| `invalid project name '<n>'` (3 places) | the text of `NAME_HINT`; where `init` also proposes a name, both |
| `invalid alias '<a>'` (exit 2) | the text of `ALIAS_HINT` |
| `unknown shell '<s>'` (2 places, exit 2) | `use bash or zsh` |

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

1. Tests first
   - The three test helpers that expect the `see` line: `sbxctr-helpers.bash`, `sbxctr-cf.bats`, and `sbxctr-exec-update.bats`
   - Color of `die`, `uerr`, and collected errors on a terminal; none with `NO_COLOR`, the `plain` form, and a pipe
   - Usage errors with hints on, off, and an invalid value, and without `HOME`
   - Each text of the table, and the startup errors
2. First commit: `err_line` and `print_messages` (EO-01), `uerr` and `build_services` (EO-02, EO-03), `rebuild_warning` (EO-05), and the startup errors (EO-06)
3. Second commit: the table (EO-04)
4. Documents
   - `docs/spec-cli.md`: ER-01, ER-03, ER-04, ER-07, UP-10, PR-04, PR-05, and the quoted texts of `install`, `completion`, and `init`
   - `docs/spec-layout-v2.md`: HN-01, HN-02, IV-03, and the quoted text of `shadow`
   - `docs/arch-decisions.md`: AD-86, which replaces the `see` rule of AD-68 and AD-83
   - `INSTRUCTIONS.md`, `docs/dev-faq.md`, and `CHANGELOG.md`
5. New and changed tests, `/code-review` with at most two rounds, then the pull request with the Linux unit and macOS cells; no image and no compose file changes, so no Podman cells

## Acceptance

- [ ] On a terminal, every error line is red and every hint cyan
- [ ] With `hints = "off"`, no command prints `hint:` or `see '... help ...'`, except the startup errors
- [ ] No text of the table names a step any more
- [ ] Exit codes do not change
- [ ] A failed isolation check does not suggest `--unsafe`
