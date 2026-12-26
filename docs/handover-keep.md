# Handover – `sbxctr keep`

Purpose: plan the command `sbxctr keep` of [issue #65](https://github.com/bugrasan/sandbox-container/issues/65), so that a fresh session can implement it.
Nothing is implemented yet.
Settle the decisions D1 to D9 first; the rest of this plan assumes their defaults.

Basis: commit `bc8f729`; the `sbxctr.sh` line numbers refer to it.
Check them again after any edit of `sbxctr.sh`.

ID prefixes in this file:

- D – open decision
- F – finding
- E – error case
- S – implementation step
- T – test case
- L – live check

## 1. Goal

`sbxctr keep <path>...` saves files of the agent's home folder that no mount covers.
It copies them to `mnt-home/`, enables their mount lines, and names `sbxctr up` as the next step.
It never stops, starts, or recreates a container.

```text
$ sbxctr keep ~/.copilot
.copilot  Copied  mnt-home/.copilot
.copilot  Enabled
compose.mounts.yaml  Written  2 mounts
sbxctr: warning: the agent is running; what it changes in .copilot from now on is lost with the next 'sbxctr up'
hint: to save the last state, run 'sbxctr stop' and 'sbxctr keep --force .copilot' before 'sbxctr up'

Next steps:
  sbxctr up
```

## 2. Decisions to settle

Each line gives the default, then the reason.

- D1 Path forms: accept `~/<p>`, `<p>`, `/home/vscode/<p>`, and `$HOME/<p>` of the host; refuse every other absolute path
  - The shell expands `~/.copilot` on the host before `sbxctr` sees it, so `$HOME/<p>` must work
  - `<p>` is always relative to the agent's home folder, never to the current folder
- D2 Existing target in `mnt-home/`: stop with an error; `--force` replaces it and keeps a backup
  - This matches `config mounts --force`
- D3 Running agent: copy and warn; do not stop or pause it
  - `podman cp` reads file by file, so a database that is in use can be inconsistent in the copy
  - `sbxctr stop` before `keep` avoids this and also avoids lost changes, so one warning covers both
- D4 Changes between `keep` and `up`: the same warning says it, and `keep --force` copies again
- D5 Credentials: no warning per run; the help text and `INSTRUCTIONS.md` say that the copy can hold them
  - `sbxctr` cannot tell which files are credentials, and a warning on every run is ignored soon
  - With the broker on, the existing warning for `.config/gh` applies (`warn_broker_mounts`, line 1931)
- D6 Deeper paths: allow them, for example `~/.config/gh`; refuse `~`, `.config`, `.local`, `.local/bin`, and `.cache`
  - A copy of `.config` or `.local` would also hold the files of the image, and later images could not update them
- D7 `keep` without a path: usage error in the first version; the list of unsaved files becomes a follow-up issue
  - `podman diff --format json` returns the data, but which entries are noise needs a look at real agent containers
- D8 Docker: with `runtime = "docker"`, `keep` ends with the message of `dk`, which is not implemented
  - The issue asks for tests with both runtimes; the Docker test has to wait for `dk`
- D9 Command name: top level only, like `exec`; no `pm keep`

## 3. Findings

### Code

- F1 `merge_mounts` (line 2464) already handles deeper paths
  - With the candidate `.config/gh` it enables the commented line, and with `.config/foo` it adds a new one (tested)
  - With the candidate `.config` it enables only `.config/gh`, so D6 must refuse `.config` before the copy
- F2 `config mounts --update` cannot be called as it is: it also adds all other candidates and disables lines whose source is gone (tested)
  - `keep` must change only the lines of its own paths
  - The disabling depends on the mode `update`, so a new mode `keep` needs only one change: skip `list_candidates`
- F3 The commented line for `.config/gh` has the mode `:ro`, so after `keep` and `up` the agent cannot change that folder
- F4 `list_candidates` (line 1766) takes every top-level entry of `mnt-home/`
  - A backup or a leftover copy there would become a mount, so both need a reserved folder that it skips
- F5 `exec_main` (line 5843) always calls `podman`; `run_runtime` (line 5768) is the pattern for D8
- F6 `acquire_lock` (line 3773) sets the exit traps, and `on_exit` (line 3761) is the place for the cleanup of `keep`

### Engine

Tested with Podman 4.9.3 on Linux; the project requires 6.2, so L1 repeats the tests there.

- F7 `podman cp` works with a running, a stopped, and a paused container
- F8 A failed copy leaves a partial target and exits with 125, so the copy needs a staging folder
- F9 Symlinks:
  - A symlink given as the path is followed inside the container, and its target is copied
  - Symlinks inside the folder are copied as symlinks, also absolute ones such as `/etc/shadow`
  - Symlinks to a file that exists only on the host failed in both container states, so no host file was read
  - `podman cp` writes through a symlink at the target on the host, so the target must be new
- F10 File modes stay, also setuid and `0600`; FIFOs are copied too
- F11 Rootless with `keep-id`: the copied files belong to the host user
  - A copied folder without write permission makes `rm -rf` fail, so the cleanup needs `chmod -R u+w` first
- F12 For a mount below the copied folder, a running container gives the mounted files, and a stopped one an empty folder
- F13 A program in the container cannot replace a mounted single file by a rename: `Device or resource busy`
  - Programs that save this way can fail after `keep` of a single file; a mounted folder has no such limit
- F14 Compose expands `$` in the mount line: `../mnt-home/a$HOME` became `mnt-home/a/root` (Docker Compose 5.8.1)
  - `keep` must refuse `$`; `config mounts` has this defect today, and it needs its own issue

The [manual of `podman cp`](https://raw.githubusercontent.com/containers/podman/v6.0.0/docs/source/markdown/podman-cp.1.md) for 6.0.0 confirms F7 for running and stopped containers.
It lists no option to pause the container.

## 4. Behavior

Usage: `sbxctr keep [--force] [--console <form>] <path>...`

1. Parse the options, load the config and the project, and check the runtime (D8)
2. Take the project lock, then run `check_container_folder`
3. Turn each path into `<p>` (D1) and check it (E1 to E3)
4. Read the mounts of `<name>.agent` with `podman inspect`, and the effective mounts file; check both (E4 to E7)
5. Check the target in `mnt-home/`, including symlinks in the folders above it (E8, E9)
6. Copy every path to `mnt-home/.sbxctr-keep/stage.<random>/`
7. Check that each copy is a regular file or a folder (E10)
8. With `--force`, move an old target to `mnt-home/.sbxctr-keep/backup-<UTC time>/<p>`
9. Move the copies to `mnt-home/<p>`
10. Shadow `compose.mounts.yaml` when it has no record, then write it through a temporary file and a rename
11. Print the status lines, the warning of D3 when the agent runs, and the next step

All paths succeed or none does.
A failure or a signal in steps 6 to 10 removes the copies, moves the backups back, and leaves the mounts file as it was.
The stage and the target are in the same folder tree, so step 9 is a rename and not a second copy.
An entry that is already active in the mounts file but not yet mounted in the container is no error: `keep --force` uses it to copy again.

## 5. Error cases

E1 exits with 2, all others with 1.
No error case changes a file.

| ID | Case | Hint |
|---|---|---|
| E1 | no path | name a path, for example `~/.copilot` |
| E2 | path outside the home folder, with `..`, or refused by D6 | name a deeper path in the agent's home folder |
| E3 | path with `:`, `"`, `\`, `$`, or a control character, or below `.sbxctr-keep` | rename it in the agent |
| E4 | two paths are equal or nested | name only the outer one |
| E5 | no container `<name>.agent` | run `sbxctr up`; after `down`, the files are gone |
| E6 | the container already mounts the path or a folder above it | nothing to do: the files are in `mnt-home/` |
| E7 | a mount lies below the path, or another entry uses the same target | name the unmounted paths one by one |
| E8 | the target exists, without `--force` | use `--force`, which keeps a backup |
| E9 | the target or a folder above it is a symlink | use the real file or folder |
| E10 | the copy failed, or is no regular file or folder | see the message of `podman` above |

## 6. Security

The command adds a flow from the agent to the host, so the same pull request updates `docs/threat-model.md` (TM-07).

- TM-01, B1: add the copy of `keep` next to the bind mounts
- TM-04: add a row for B1, "Tampering: the agent prepares files, names, or symlinks that `keep` copies to the host"
  - Mitigate: only paths you name, a new staging folder that is never mounted, no symlink in the target path, and no path that Compose would expand
  - Mitigate: `sbxctr` never opens or follows what is inside the copy; it only moves it, or removes it
- Accept: symlinks, setuid files, and a large size inside the copy, because the agent can already create them in `mnt-workspaces/`
- Show names from the container only in quoted form, so they cannot send control sequences to the terminal

## 7. Implementation steps

Work on one feature branch, and write the tests of each step before its code.

- S1 Spec: a section KP in `docs/spec-cli.md` from sections 4 and 5, the status word `Copied` in OUT-02, and AD-87 in `docs/arch-decisions.md` with D1 to D9
- S2 Mounts code:
  - mode `keep` of `merge_mounts` (F2)
  - `list_candidates` skips `.sbxctr-keep` without a warning (F4)
- S3 Command: `keep_main` next to `exec_main`, with one helper each for the path, the checks, the copy, and the rollback
  - `on_exit` calls the rollback (F6)
- S4 Places that list the commands:
  - `short_help` (line 212), `cmd_info` (line 327), `help_main` (line 609), and `main` (line 6355)
  - `emit_common` (line 5211): the command list, the `help` list, and a `keep` case with `--force`, `--console`, and `--help`
- S5 Docs:
  - `INSTRUCTIONS.md` section 5: the command, the order `stop`, `keep`, `up`, credentials, F3, and F13
  - `docs/dev-faq.md`: why `keep` does not pause the agent
  - `docs/threat-model.md` (section 6) and `CHANGELOG.md`
- S6 End-to-end test: a `keep` step in `.github/scripts/gh-test-run.sh` and its rule in `docs/spec-gh-test.md`
- S7 Review with `/code-review`, at most two rounds, then the live checks of section 9

## 8. Tests

New file `tests/sbxctr-keep.bats`.
The `podman` stub in `tests/sbxctr-helpers.bash` needs `cp` and `inspect`; `cp` copies from a fake home folder and can fail after a partial copy.
Per `CLAUDE.md`, run only the new tests, and the full suite only on request.

- T1 Every path form of D1 gives the same target
- T2 A commented line is enabled, and a path without one gets a new line, also for a deeper path
- T3 Other lines stay byte for byte the same, also an active line whose source is gone
- T4 Without a record, `compose.mounts.yaml` is shadowed first
- T5 Each case E1 to E10: exit code, message, hint, and no changed file
- T6 A copy that fails halfway, also on the second of two paths: no copy, no new parent folder, and no changed mounts file
- T7 The rollback works with a copied folder that has the mode `0500`
- T8 `--force` keeps a backup; a failure after the backup restores the old target
- T9 INT and TERM during the copy: same result as T6, and the lock is gone
- T10 A running agent gives the warning, a stopped one does not
- T11 No call of `up`, `stop`, `start`, `restart`, `pause`, or `rm` reaches the engine
- T12 `config mounts` ignores `.sbxctr-keep/`
- T13 `runtime = "docker"` gives the message of D8
- T14 Help and completion list `keep` and its options

## 9. Live checks

These need rootless Podman 6.2 or later and the real agent image.

- L1 F7 to F12 hold, with the running and the stopped agent
- L2 The full flow: write a file in the agent, `keep`, `up`, and read the file in the new container
- L3 The agent can write to the mounted folder after `up`
- L4 On macOS, `podman cp` through the Podman machine gives files that belong to your user (unverified)
- L5 `docker cp` behaves as F7 to F10 describe (unverified; needed only when `dk` exists)
