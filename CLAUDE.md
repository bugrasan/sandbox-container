# Repository instructions

## Code review
- Run code review with Claude Code's `/code-review` agent.
- Review only the actual implemented changes (the diff).
- Perform a maximum of two review rounds.
- Triage security findings against `docs/threat-model.md` (TM-06):
  - a finding that needs a precondition from TM-05 (out of scope) is closed with a reference to TM-05
  - other findings get an SSVC rating: act or attend means a fix in the same change, track means a `docs/tech-debt.md` entry with the SSVC path and a CVSS vector
- A change to a trust boundary, service, mount, or credential path updates `docs/threat-model.md` in the same pull request (TM-07)

## Testing
- Run only the tests newly created for the requested code changes.
- Locally, run the full test suite only when the user explicitly requests it.
- On GitHub, after a change, run only the affected files:
  `gh workflow run gh-test.yaml --ref <branch> -f pr=<n> -f cells="linux-amd64:unit podman" -f tests="sbxctr-init live/keep"`
- Before a merge, one full run on the final state: the same with `-f cells="default macos"` and without `tests`. macOS earlier only for changes to terminal input
- After a full run, when only tests changed since and nothing in `src/` or `images/`: a run of the affected files is enough

## Rust
- `sbxctr` is a Rust binary; the bats suite is the specification
- A change of the behavior needs a change of the bats tests and an AD record
- Host programs: `std::process::Command` with an argument list, never `sh -c`; `unsafe` is forbidden
- A task that a mainstream crate does gets no code of its own
- Before a commit: `cargo fmt`, `cargo clippy --all-targets --all-features --locked -- -D warnings`, `cargo test --locked`, and `cargo deny check` when `Cargo.lock` changes
- `bats tests` builds the program under test first; `SBXCTR_BIN` names another one
- `sbxctr.sh` is the reference of the port: do not change it (AD-88)
- An option needs an entry in `src/cli.rs`, `src/help/`, and `src/completion/` (TD-24)
- Porting order, for more parts: output and errors, config, command line, base files, checks, lifecycle, commands

## macOS
- Supported: macOS on Apple silicon (arm64) only
- Never add, run, or propose a test, a trial, or a CI job for macOS on Intel
- GitHub's macOS runners cannot run containers, so tests that need them are exempt there (`docs/spec-gh-test.md`, G9)
- Exempt is its own result: it counts neither as passed nor as failed
- Keep the exempt tests up to date with each change, and able to run on macOS: the user runs them by hand on a Mac and reports the results for fixing
