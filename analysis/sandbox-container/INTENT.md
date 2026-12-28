# Intent – modernization of sandbox-container

Written 2026-12-28.

| Point | Answer |
|---|---|
| Goal | transform: rewrite in another technology |
| From | `sbxctr.sh`, 6677 lines of Bash (version 9-dev) |
| To | one static Rust binary `sbxctr` |
| Must stay true | commands, texts, files, and exit codes match; the bats suite is the proof |
| Out of scope | `images/`, `sbx-base/`, the `dk` group |

In the user's words:
- "leave bats as they are; aside minor tweaks where needed"
- "for the rust implmentation use the mainstream libraries, instead of self-created code in bash, e.g. for cli parsing, toml parsing, etc."
- "sbxctr.sh script won't be used after the modernization."
- "what we leave out from this round of initial modernization, we create for each item a backlog md file"

## Target versions

| Part | Version | Source |
|---|---|---|
| Rust | 1.101.0 | stable channel of rustup, 2026-12-28 |
| Crates | `Cargo.lock` | crates.io, 2026-12-28 |

## Road

The steps `assess` to `brief` were skipped: the instructions already named the target, the libraries, and the acceptance test.
The decisions are AD-88 to AD-91 in `docs/arch-decisions.md`, and `docs/port-map.md` maps every function.
