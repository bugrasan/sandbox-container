# Handover – `sbxctr keep`

Purpose: plan the command `sbxctr keep` of [issue #65](https://github.com/bugrasan/sandbox-container/issues/65), so that a fresh session can implement it.
Nothing is implemented yet.
The decisions in section 2 are settled, except those marked "default", which nobody has confirmed yet.
They differ from the issue text: `keep` copies files to `sbx-keep/` and changes neither `mnt-home/` nor the mounts.

Basis: `sbxctr.sh` at commit `bc8f729`; the line numbers refer to it.
Check them again after any edit of `sbxctr.sh`.

ID prefixes in this file; a missing number belongs to a withdrawn item:

- D – decision
- F – finding
- E – error case
- S – implementation step
- T – test case
- L – live check

## 1. Goal

`sbxctr keep <path>...` copies files and folders from a container to a new folder below `sbx-keep/` in the project.
The copy has the same path as in the container.
The command never stops, starts, or recreates a container.

```text
$ sbxctr keep ~/.copilot ~/.config/foo
.copilot     Copied  sbx-keep/agent.20261226-143000/home/vscode/.copilot
.config/foo  Copied  sbx-keep/agent.20261226-143000/home/vscode/.config/foo
sbxctr: warning: the agent is running; files that changed during the copy can be inconsistent
hint: for a consistent copy, run 'sbxctr stop' and then the same command again

Next steps:
  # to mount a copy, move it to mnt-home/ and add its mount line:
  cp -a sbx-keep/agent.20261226-143000/home/vscode/. mnt-home/
  sbxctr config mounts
  sbxctr up
```

## 2. Decisions

- D1 Path forms for the agent: `~/<p>`, `<p>`, `/home/vscode/<p>`, and `$HOME/<p>` of the host all mean `/home/vscode/<p>`
  - The shell expands `~/.copilot` on the host before `sbxctr` sees it, so `$HOME/<p>` must work
  - `<p>` is relative to the agent's home folder, never to the current folder
- D2 Every run writes a new folder; `keep` never replaces or extends an earlier copy
- D3 A running container is copied with a warning; `keep` does not stop or pause it
- D5 No general warning about credentials; the help text and `INSTRUCTIONS.md` say that a copy can hold them
- D6 `~`, `.config`, `.local`, `.local/bin`, and `.cache` of the agent need `--force`, because they also hold files of the image
  - `--force` changes nothing else
- D7 `keep` without a path prints the help of the command and exits with 0, as `pm` without a command does
- D8 With `runtime = "docker"`, `keep` ends with the message of `dk`, which is not implemented
- D9 The command exists at top level only, like `exec`
- D10 `keep` only copies; it prints the steps to mount a copy and does not run them
- D11 Folder: `sbx-keep/<service>.<yyyymmdd-hhmmss>/<path in the container>`; all paths of one run share it
  - Default: the time is the local time of the host, and a second run in the same second gets the suffix `-1`
- D12 Absolute paths work in every container; `/`, `/proc`, `/sys`, `/dev`, and everything below the last three are refused, also with `--force`
  - `~/<p>` and `<p>` work only for the agent
- D13 Option `--service agent|proxy|broker` as in `exec`; the default is `agent`
  - `broker` always prints a warning, because the copy can hold a live GitHub token
- D14 A path that is mounted, lies in a mount, or contains one is refused, also with `--force`
  - So `keep --force ~` fails as soon as the project mounts any home folder; the error lists the mounts
- D15 A path that is a symlink is accepted: the copy holds the content of its target, under the name of the symlink
- D16 Default: copies stay until you delete them; `sbxctr` never deletes one

## 3. Findings

### Code

- F5 `exec_main` (line 5843) is the pattern for `--service` and always calls `podman`; `run_runtime` (line 5768) is the pattern for D8
- F6 `acquire_lock` (line 3773) sets the exit traps, and `on_exit` (line 3761) is the place for the cleanup of `keep`
- F15 `proxy` and `broker` have a read-only file system and a `tmpfs` at `/tmp` (`sbx-base/compose.yaml`, `sbx-base/compose.broker.yaml`)
  - Their other writable paths are volumes, which D14 refuses, so only `/tmp` can hold files worth keeping
- F16 The broker keeps its token in `/tmp/broker` (`images/broker/broker-entrypoint`)
- F17 `config mounts` adds only top-level entries of `mnt-home/`, and for `.config` and `.cache` only the prepared deeper lines
  - A copy of `.config/foo` needs a mount line that you add by hand; the printed steps must say so for such a path
- F18 The prepared line for `.config/gh` ends in `:ro`, so the agent cannot change that folder after `up`

### Engine

Tested with Podman 4.9.3 on Linux; the project requires 6.2, so L1 repeats the tests there.

- F7 `podman cp` works with a running, a stopped, and a paused container
- F8 A failed copy leaves a partial target and exits with 125, so the copy needs a staging folder
- F9 Symlinks:
  - A symlink given as the path is followed inside the container
  - Symlinks inside the folder are copied as symlinks, also absolute ones such as `/etc/shadow`
  - Symlinks to a file that exists only on the host failed in both container states, so no host file was read
  - `podman cp` writes through a symlink at the target on the host, so the target must be new
- F10 File modes stay, also setuid and `0600`; FIFOs are copied too
- F11 Rootless with `keep-id`: the copied files belong to the host user
  - A copied folder without write permission makes `rm -rf` fail, so the cleanup needs `chmod -R u+w` first
- F19 `podman cp` can exit with 0 and copy nothing: seen with a volume of a stopped container and with a symlink to `/proc`
  - `keep` must check that the copy exists
- F20 Files in a `tmpfs` can be copied only while the container runs; `podman inspect` does not list a `tmpfs` in `.Mounts`
  - So D14 does not refuse `/tmp`
- F21 Names with `:`, `$`, and blanks are copied correctly, also when the target path holds a `:`

The [manual of `podman cp`](https://raw.githubusercontent.com/containers/podman/v6.0.0/docs/source/markdown/podman-cp.1.md) for 6.0.0 confirms F7 for running and stopped containers.
It lists no option to pause the container.

## 4. Behavior

Usage: `sbxctr keep [--service agent|proxy|broker] [--force] [--console <form>] <path>...`

1. Parse the options; without a path, print the help (D7)
2. Load the config and the project, and check the runtime (D8) and the service (D13)
3. Take the project lock, so that no `up` or `down` runs during the copy, then run `check_container_folder`
4. Turn each path into an absolute container path without double slashes, `.`, or a trailing slash, and check it (E2 to E4)
5. Read the state and the mounts of the container with `podman inspect` (E5, E6)
6. Check that `sbx-keep` is a folder or missing (E9); create it with mode `0700`
7. Copy every path to `sbx-keep/.partial.<random>/<path in the container>`
8. Check that each copy exists and is a regular file or a folder (E10)
9. Rename the staging folder to `<service>.<yyyymmdd-hhmmss>` (D11)
10. Print the status lines, the warnings of D3 and D13, and the next steps

All paths succeed or none does.
A failure or a signal in steps 7 to 9 removes the staging folder.
The next steps appear only for paths in the agent's home folder.
They warn when an entry of the same name exists in `mnt-home/`, because `cp -a` would overwrite its files.

## 5. Error cases

E2 for `..` and an unknown service exit with 2, all others with 1.
No error case leaves a copy.

| ID | Case | Hint |
|---|---|---|
| E2 | path with `..`, refused by D12, or a relative path for `proxy` or `broker` | name an absolute path in the container |
| E3 | path with a control character | rename it in the container |
| E4 | two paths are equal or nested | name only the outer one |
| E5 | the container does not exist | run `sbxctr up`; after `down`, its files are gone |
| E6 | the path is mounted, lies in a mount, or contains one (D14) | for a mount from the host: its files are on the host already; name paths outside the mounts |
| E9 | `sbx-keep` is a symlink or no folder | move it away |
| E10 | the copy failed, is missing, or is no regular file or folder | check the path; files in `/tmp` of `proxy` and `broker` exist only while the container runs |
| E11 | a path of D6 without `--force` | name a deeper path, or use `--force` |

## 6. Security

The command adds a flow from the containers to the host, so the same pull request updates `docs/threat-model.md` (TM-07).

- TM-01: add the copy of `keep` to B1, and `sbx-keep/` as a folder that the agent never sees
- TM-02: add the copies in `sbx-keep/` to the credentials
- TM-04: add a row for B1, "Tampering: the agent prepares files, names, or symlinks that `keep` copies to the host"
  - Mitigate: only paths you name, a new staging folder that is never mounted, and no symlink at `sbx-keep`
  - Mitigate: `sbxctr` never opens or follows what is inside a copy; it only renames or removes the staging folder
- TM-04: add a row for B3, "Information disclosure: a copy of the broker holds a live token"
  - Mitigate: the warning of D13, and mode `0700` for `sbx-keep/`
- Accept: symlinks, setuid files, and a large size inside a copy, because the agent can already create them in `mnt-workspaces/`

## 7. Implementation steps

Work on one feature branch, and write the tests of each step before its code.

- S1 Spec:
  - a section KP in `docs/spec-cli.md` from sections 4 and 5, and the status word `Copied` in OUT-02
  - `sbx-keep/` in LY-01 and LY-07 of `docs/spec-layout-v2.md`
  - AD-87 in `docs/arch-decisions.md` with the decisions of section 2
- S3 Command: `keep_main` next to `exec_main`, with one helper each for the path, the checks, and the copy
  - `on_exit` removes the staging folder (F6, F11)
- S4 Places that list the commands:
  - `short_help` (line 212), `cmd_info` (line 327), `help_main` (line 609), and `main` (line 6355)
  - `emit_common` (line 5211): the command list, the `help` list, and a `keep` case with its options and the services
- S5 Docs:
  - `INSTRUCTIONS.md` section 5: the command, `stop` before `keep`, how to mount a copy, F17, F18, and credentials
  - `INSTRUCTIONS.md` section "Backup": `sbx-keep/`
  - `docs/dev-faq.md`: why `keep` does not pause the container
  - `docs/threat-model.md` (section 6) and `CHANGELOG.md`
- S6 End-to-end test: a `keep` step in `.github/scripts/gh-test-run.sh` and its rule in `docs/spec-gh-test.md`
- S7 Review with `/code-review`, at most two rounds, then the live checks of section 9
- S8 `init` writes `sbx-keep` to `.hidden` (line 5126); existing projects keep their file

## 8. Tests

New file `tests/sbxctr-keep.bats`.
The `podman` stub in `tests/sbxctr-helpers.bash` needs `cp` and `inspect`; `cp` copies from a fake container folder and can fail after a partial copy.
Per `CLAUDE.md`, run only the new tests, and the full suite only on request.

- T1 Every path form of D1 gives the same copy
- T5 Each case E2 to E11: exit code, message, hint, and no new file
- T6 A copy that fails halfway, also on the second of two paths, leaves nothing below `sbx-keep/`
- T7 The cleanup works with a copied folder that has the mode `0500`
- T9 INT and TERM during the copy: same result as T6, and the lock is gone
- T10 A running container gives the warning, a stopped one does not
- T11 No call of `up`, `stop`, `start`, `restart`, `pause`, or `rm` reaches the engine
- T13 `runtime = "docker"` gives the message of D8
- T14 Help and completion list `keep` and its options
- T15 Two paths of one run share one folder, and each has its full container path
- T16 Two runs in the same second give two folders, and the first copy stays unchanged
- T17 `mnt-home/` and the mounts file stay byte for byte the same
- T18 No path prints the help and exits with 0, also outside a project
- T19 `--force` allows the paths of D6, but not those of D12 and D14
- T20 `--service proxy` and `--service broker` use their own container and folder name; `broker` prints its warning
- T21 `podman cp` that exits with 0 but copies nothing is an error (F19)
- T22 `sbx-keep/` has the mode `0700`
- T23 The next steps appear only for the agent's home folder, and name an existing entry in `mnt-home/`

## 9. Live checks

These need rootless Podman 6.2 or later and the real images.

- L1 F7 to F11 and F19 to F21 hold, with a running and a stopped container
- L2 The full flow: write a file in the agent, `keep`, run the printed steps, and read the file in the new container
- L3 The agent can write to the mounted folder after `up`
- L4 On macOS, `podman cp` through the Podman machine gives files that belong to your user (unverified)
- L5 `docker cp` behaves as F7 to F10 describe (unverified; needed only when `dk` exists)
