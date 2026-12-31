# Spec – layout v2: base snapshot, local shadows, workspaces, published images (version `8`)

Message texts quoted here follow the output conventions OUT-01 to OUT-10 of `docs/spec-cli.md` (AD-77); where a rule quotes an older text, the message map OUT-10 holds.

This spec is the single source of truth for the project layout of `sbxctr.sh` version `8`.
It is a hard break: there is no migration from the v6 layout and no support for it.
A v6 project is created again with `init`.
The command-line rules that do not change stay in `docs/spec-cli.md`; the keys are in `docs/spec-toml-config.md`.
Every rule has an ID so tests can cite it; the decisions behind them are AD-53 to AD-81 in `docs/arch-decisions.md`.
AD-67 to AD-71 (todos T1 to T6 from manual testing) replace the release-asset and `file:` sources and the `init` output of the first draft; AD-71 sets the source keys `base_repo` and `base_ref`; AD-72 to AD-75 (todos T7, T9, T10, and Copilot findings) set the image keys, the config sections, and `working_dir`.
AD-78 to AD-81 set the project name, the optional `working_dir`, the Git identity of the agent, the explicit repo list of the broker token, and the check for an outdated snapshot.
Keys are named with their section, as `[agent] working_dir`; the sections are in `docs/spec-toml-config.md`, S13.

## Conventions

- `<root>` is the project folder, the folder that holds `sbxctr.toml`; `<name>` is the value of `[project] name` in that file (WS-07)
- `sbx-base/<f>`, `sbx-local/<f>`, and so on are paths below `<root>`
- a "base file" is a regular file directly in `sbx-base/` other than `MANIFEST`
- `<short>` is the first 7 characters of a commit sha; files store full 40-character shas
- `sha256` is the lowercase hex sha256 of a file's bytes
- record files (`MANIFEST`, `SHADOWS`, `IMAGES.lock`) hold one record per line, fields separated by one tab; empty lines and lines that start with `#` are ignored
- exit codes: 0 ok, 1 runtime error, 2 usage error (unchanged)

## LY – layout

- LY-01 The project root holds `sbxctr.toml`, `.hidden`, and four folders; `keep` adds a fifth, `sbx-keep/`:

  ```text
  <root>/
  ├── sbxctr.toml
  ├── .hidden                    # mnt-home, sbx-base, sbx-keep, sbx-local
  ├── mnt-home/                  # entries → /home/vscode/<target>
  ├── mnt-workspaces/            # → /workspaces (one bind mount, read-write)
  │   ├── <repo>/                # [agent] working_dir may point into one of them
  │   └── worktrees/<repo>/<branch>/
  ├── sbx-base/                  # read-only snapshot; replaced by update
  │   ├── MANIFEST
  │   ├── acceptance.sh
  │   ├── compose.yaml
  │   ├── compose.podman.yaml
  │   ├── compose.broker.yaml
  │   ├── compose.mounts.yaml
  │   ├── squid.conf
  │   └── images/<image>/        # build trees from the repo's images/ (BI-01)
  ├── sbx-keep/                  # copies of keep (KP), mode 0700; never mounted
  │   └── <service>.<yyyymmdd-hhmmss>/
  └── sbx-local/
      ├── SHADOWS
      ├── IMAGES.lock            # image digests (IM-05, UL)
      ├── .ancestor/<f>          # one per shadow
      ├── images/<image>/        # optional custom Dockerfile (BI-*)
      └── <f>                    # shadows and extra files
  ```

- LY-02 The repo folder `sbx-base/` holds exactly the base files a project gets in `sbx-base/`; the repo folder `images/` becomes `sbx-base/images/`; the repo never contains `MANIFEST` (D11)
  - `sbx-base/images/` is not a base file: it is never shadowed and never resolved by RS-01; its files are hashed in `MANIFEST` (MF-01)
- LY-03 `tests/acceptance.sh` moves to `sbx-base/acceptance.sh`: `test` runs the copy that matches the compose files of the snapshot (AD-60)
- LY-04 Reserved names, never shadowable and never base files: `MANIFEST`, `SHADOWS`, `IMAGES.lock`, `.ancestor`, and `images`
- LY-05 `sbx-base/` and `sbx-local/` are never mounted into the `agent` service (D6); the `proxy` service mounts the resolved `squid.conf` read-only
- LY-06 Write protection: after a fetch, every file in `sbx-base/` has mode `0444` and the folder `0555`
  - `update` gives the folder `u+w` back only to remove it (SY-06)
- LY-07 `.hidden` lists `mnt-home`, `sbx-base`, `sbx-keep`, and `sbx-local`, one per line

## RS – resolution of base files (D9)

- RS-01 For a base file name `<f>`, the effective file is `sbx-local/<f>` when that is a regular file, else `sbx-base/<f>`
  - no merge: a shadow replaces the whole file
  - removing `sbx-local/<f>` makes `sbx-base/<f>` effective again
- RS-02 Every read of a base file by `sbxctr` goes through RS-01, including the mounts file and `acceptance.sh`
- RS-03 Neither file present: die `<f> missing in sbx-base/ and sbx-local/; run '<RUN> update --base'`, exit 1
- RS-04 Compose files are passed as absolute resolved paths in `COMPOSE_FILE`, in this order (F5):
  1. `compose.yaml`
  2. `compose.podman.yaml`
  3. `compose.broker.yaml`, only when the broker is on
  4. `compose.mounts.yaml`
  5. the generated override of BI-03 (always, last)
- RS-05 Paths inside compose files that point at base files come from exported variables (F4); `compose.yaml` uses `${SBX_SQUID_CONF:?run through sbxctr}`
  - `sbxctr` exports `SBX_SQUID_CONF`, the absolute resolved path of `squid.conf`
- RS-06 Relative paths inside compose files start at the folder of the first compose file, which is `sbx-base/` or `sbx-local/`; `../` is `<root>` in both cases
- RS-07 `compose.yaml` mounts `../mnt-workspaces:/workspaces` and sets no `working_dir`; the generated override (BI-03) sets it only when `[agent] working_dir` is set (O73, AD-78)
  - `sbxctr test` passes the value to `acceptance.sh` as `SBX_WORKING_DIR`, empty when the key is unset (CM-07)
- RS-08 `SBXI_NAME`, `AGENT_UID`, and `AGENT_GID` stay as in v6

## WS – workspaces and home mounts

- WS-01 `mnt-workspaces/` is mounted read-write at `/workspaces` as one bind mount (D2); a repo added there appears at `/workspaces/<repo>` without a compose change
- WS-02 The key `[agent] working_dir` is the agent's working directory, a path inside the container (D4, O13, AD-74); it replaces `primary`
  - it has no default: unset, the container keeps the working directory of its image, `/home/vscode` for the published agent image (O73)
  - the value matches `^/workspaces/[^/]+(/[^/]+)*$` with no `.` or `..` component; else `[agent] working_dir '<v>' is invalid: use /workspaces/<repo>[/<path>]`, exit 1
  - `sbxctr` maps it to the host folder `mnt-workspaces/<path after /workspaces/>`; a worktree such as `/workspaces/worktrees/demo/feat` is allowed
  - only `up`, `start`, `build`, `test`, `proxy-restart`, `broker-restart`, `broker-check`, and `config validate` check the value; `down`, `stop`, and `ps` ignore the key, so a broken config never blocks a stop
  - when the key is set, `up`, `start`, and `config validate` need the mapped host folder; missing: `mnt-workspaces/<path> missing` with the hint `clone the repo there, or set [agent] working_dir in sbxctr.toml`, exit 1 (`validate`: error line, exit 1 at the end)
  - the key is a project setting only (file scope `project`): in `config.toml` it warns and is skipped (S13 of `docs/spec-toml-config.md`)
- WS-03 Worktrees live in `mnt-workspaces/worktrees/<repo>/<branch>/` (D3); `sbxctr` does not create them
- WS-04 Relative worktrees (O12, AD-69): after the agent has started, `up` sets `worktree.useRelativePaths` to `true` inside the agent for each folder `mnt-workspaces/<repo>/` (except `worktrees`) that holds `.git` and where the value is not `true` yet
  - command: `docker-compose exec -T agent git -C /workspaces/<repo> config worktree.useRelativePaths true`; it prints `<PROG>: set worktree.useRelativePaths in mnt-workspaces/<repo>`
  - the setting turns on the repo extension `relativeWorktrees`, which Git before 2.48 refuses; so with a host Git older than 2.48 `up` sets nothing and warns once: `warning: host git <v> is older than 2.48; worktree.useRelativePaths not set, so worktrees will not resolve in the container` with the hint `install Git 2.48 or later on the host`
  - the key `[project] relative_worktrees` (`on` default, `off`) turns this off; `init --no-relative-worktrees` writes `relative_worktrees = "off"` into `sbxctr.toml`
  - `config validate` warns for each such repo without the setting: `mnt-workspaces/<repo>/  Missing  worktree.useRelativePaths is not true` with the hint `run '<PROG> up', which sets it` (or, with `relative_worktrees = "off"`, nothing)
  - a warning never changes an exit status; a failed `git config` in the agent is a warning, not an error: `could not set worktree.useRelativePaths in mnt-workspaces/<repo>; worktrees will not resolve in the container` with the hint `run 'git -C <root>/mnt-workspaces/<repo> config worktree.useRelativePaths true'`
- WS-05 No setting is derived from the repo in `[agent] working_dir`: `gh_apps_token_repos` is set by the user (CFG-10 of `docs/spec-gh-token-broker.md`), and the Git identity comes from the global Git config of the host (WS-08) (O75, O79)
- WS-06 Home mount lines in the effective `compose.mounts.yaml` (F6) read `- "../mnt-home/<source>:/home/vscode/<target>[:<mode>]"`
  - `ENTRY_RE`, `LOOSE_SRC_RE`, and `mount_line` use `../mnt-home/`
  - the source folder for candidates and the source check is `mnt-home/` (was `mounts/`)
  - every other mounts rule of v6 stays (one line per entry, modes, checks, `~/` itself never a mount)
- WS-07 The project name is the key `[project] name` in `sbxctr.toml`, and only there (O92, AD-78)
  - it matches `^[a-z0-9][a-z0-9_-]{0,30}$` (O80): the characters are the Compose rule for project names, and 31 characters plus the dot of `<name>.agent` make a container name prefix of at most 32
  - `init` always writes it; there is no fallback to the folder name, so a moved, renamed, or published project keeps its name
  - it has no environment variable, unlike the other keys: the name decides which containers a command acts on, so an exported variable, left over in a shell, would point `up` or `down` in every project at the containers of one
  - missing: `[project] name is not set in <root>/sbxctr.toml` with the hint `add name = "<suggestion>" under [project]`, exit 1; the suggestion is the folder name, turned into a valid name
  - invalid: `[project] name '<v>' is invalid`, exit 1, with the hint `use lowercase letters, digits, '-', and '_'; start with a letter or digit; max 31; set name = "<suggestion>" under [project]`
  - `config validate` checks it as an error line; `update`, `config show`, `config path`, `config gen`, and `config keys` work without a valid name
  - no project name is reserved; the repo folder name `worktrees` is (WS-03, V7-14 of `docs/spec-cli.md`)
- WS-08 Git identity of the agent (O79, O81 to O84, O88, AD-79): `[agent] git_author` says which `user.name` and `user.email` `up` sets in the agent, with or without the broker

  | `git_author` | `up` does |
  |---|---|
  | `none` (default) | nothing; `sbxctr` does not touch the agent's Git config |
  | `host` | runs `git config --global` in the agent with your global identity on the host |
  | `app` | runs `git config --global` in the agent with `git_app_name` and `git_app_email` |

  - after the agent has started: `docker-compose exec -T agent git config --global user.name <v>`, then the same for `user.email`; it runs as the container user, never as root, and prints `git identity  Set  <git_author>`
  - your own Git config wins: when a host file or folder is mounted in the agent at `/home/vscode` itself, `/home/vscode/.gitconfig`, `/home/vscode/.config`, or `/home/vscode/.config/git`, or below the last one (a mount such as `.config/gh` does not count), `up` leaves the agent's Git config alone and prints `git identity  Skipped  <source> is mounted; set user.name and user.email there`
    - the mounts come from the merged Compose config that IV-01 reads, so a bind mount in any compose file counts, in short and long syntax (RV-18); a volume or a `tmpfs` holds no file of yours and does not count
    - reason: Git saves by renaming a new file over the old one, which fails on a mounted file with `Device or resource busy`; in a mounted folder it would change your file
  - an identity in a repo's own `.git/config` wins over the one `up` sets
  - the identity survives a restart of the container, and a new container gets it from `up`; changing `host` or `app` to `none` takes effect after `down` and `up`
  - `host` runs `git config --global user.name` and `git config --global user.email` on the host and takes what Git answers, without any logic of its own
    - so it never uses the identity of a repo in `mnt-workspaces/`, nor one that your global config only pulls in with `[include]`: with `--global`, Git does not follow includes
    - a value Git does not have is a warning, and `up` goes on without it: `git user.name is not set in your global Git config; the agent gets none` with the hint `run 'git config --global user.name "<name>"', then '<PROG> up' again` (or `user.email`)
  - `app` without `git_app_name` or `git_app_email` is a warning too, and `up` goes on without that value (O96): `git_author is app, but git_app_name is not set; the agent gets no user.name` with the hint `set git_app_name in [agent], then run '<PROG> up' again` (or `git_app_email` and `user.email`)
  - with `host` and `app`, `up` removes a value it does not have from the agent (`git config --global --unset-all user.name` or `user.email`), so nothing is left of an earlier setting (RV-10)
  - any other value of `git_author` is the only error: `[agent] git_author is '<v>'; use "none", "host", or "app"`, exit 1 before any Compose call
  - `config validate` reports a missing value of `host` or `app` as a warning (`git identity  Warning  ...`), unless your own Git config is mounted, and an invalid `git_author` as an error
  - a failing `git config` in the agent is a warning with the hint `run '<PROG> up' again` and never changes the exit status

## MF – MANIFEST

- MF-01 Format (O4, O16):

  ```text
  # sbxctr base manifest
  format	1
  version	<base version>
  source	<repo URL>
  ref	<ref>
  commit	<40-hex sha>
  file	<sha256>	<f>
  ```

  - one `file` record per base file and per regular file below `images/` (path relative to `sbx-base/`, such as `images/agent/Dockerfile`), sorted by path (C locale)
  - the record names are fixed; unknown record names are ignored; a record other than `file` that appears twice is an error
- MF-02 `format` is an integer; `sbxctr` supports format `1` and refuses a higher one: `sbx-base/MANIFEST has format <n>; this sbxctr.sh supports 1` with the hint `install a newer sbxctr.sh`, exit 1
- MF-03 Base version, source, ref, and commit (D13, D14, AD-71):

  | `base_ref` resolves to | `version` | `ref` | `commit` |
  |---|---|---|---|
  | a tag `<t>` | `<t>` | `<t>` | the commit of the tag |
  | a branch `<b>` | `<b>+<short>` | `<b>` | the branch head at fetch time |
  | a full commit hash | `<short>` | the hash | that commit |

  - `source` is the repo URL after SY-02 (shorthand expanded); `ref` keeps `base_ref` as written, so `update` follows a branch; `commit` records what was fetched
  - there is no `-dirty` version: a local repo holds committed content only (AD-67)
- MF-04 `init` and `update` hash every fetched file and write `MANIFEST` with all six record types; there is no release `MANIFEST` (AD-67)
- MF-05 A fetch fails, and writes nothing, when the fetched commit has no base file: `base snapshot check failed: no base files in <repo> at <ref>`, exit 1 (T9, AD-73)
  - the hashes of `MANIFEST` are written by `sbxctr` right after the fetch, and Git verifies the content, so a fetch does not check them again; `config validate` (CM-09) and `update` (CM-05) use them to find edits in `sbx-base/`
- MF-06 Version check (O97, AD-81): `up` and `config validate` compare the base version with the `VERSION` of `sbxctr`
  - only when `source` is the default repo and `version` is a release tag: `<major>.<minor>.<patch>`, or `v<n>` until version 8, which counts as `<n>.0.0` (AD-94); the parts compare as numbers; a branch or a commit hash has no order, and a fork may number its tags differently
  - it is a warning, never an error: an older snapshot may still work, and a pinned `base_ref` may be on purpose

  | Case | `sbx-base/  Outdated` | Hint |
  |---|---|---|
  | older, `base_ref` is already `v8` (the default) | `v7 is older than sbxctr 8` | `run '<PROG> update --base'` |
  | older, `base_ref` is something else | `v7 is older than sbxctr 8` | `set base_ref = "v8" or remove it, then run '<PROG> update --base'` |
  | newer | `v8 is newer than sbxctr 7` | `install a newer sbxctr` |

  - `config validate` prints the status line; `up` prints the same text as a warning on stderr, `<PROG>: warning: sbx-base/ <text>`, with the same hint, before any Compose call

## SY – sources and fetch

- SY-01 Two keys select the base (D12, AD-71), in the style of `chezmoi init <repo>` with its separate `--branch`, `--tag`, and `--revision` flags ([chezmoi init](https://raw.githubusercontent.com/twpayne/chezmoi/master/assets/chezmoi.io/docs/reference/commands/init.md)):
  - `base_repo`: the Git repo, as SY-02 describes; the default is `bugrasan/sandbox-container`
  - `base_ref`: a branch, a tag, a full 40-hex commit hash, or a full ref such as `refs/pull/123/head`; the default is `<VERSION>`, the tag of the running `sbxctr` (AD-94), so program and base come from the same release
  - a partial hash is refused: `base_ref '<v>' looks like a partial commit hash; use the full 40-character hash`, exit 1
  - examples: `base_ref = "v8"`, `base_ref = "claude/practical-johnson-wgp6ol"`, `base_ref = "1ce670857bdbaa1566a59da1db37ea29563c2ca3"`
- SY-02 `base_repo` takes, checked in this order:
  1. a shorthand `<owner>/<name>` (exactly one `/`, no scheme, no leading `/` or `~`): `https://github.com/<owner>/<name>.git` (GitHub when the host is omitted)
  2. a URL with the scheme `https://` or `ssh://`, or the SSH form `git@<host>:<path>`: used as it is
  3. an absolute path or one that starts with `~/`: a local repo, used as it is after `~` expansion
  - a local path that is inside, equals, or contains `<root>/mnt-workspaces` or `<root>/mnt-home` (after `realpath`) is refused, because the agent can write there (Copilot finding 4935946177, AD-75): `base_repo <path> is writable by the agent`, with the hint `use a checkout outside mnt-workspaces/ and mnt-home/`, exit 1
  - `http://`, `git://`, and `file://` are refused, as is anything else: `base_repo '<v>' is invalid; use <owner>/<name>, an https:// or ssh:// URL, git@<host>:<path>, or an absolute path`, exit 1
  - examples: `bugrasan/sandbox-container`, `https://github.com/bugrasan/sandbox-container.git`, `git@github.com:bugrasan/sandbox-container.git`, `/Users/u/code/sandbox-container`
- SY-03 Fetch, with `<url>` the repo of SY-02 and `<ref>` the value of `base_ref`:
  1. resolve the ref with `git ls-remote <url>`: a branch (`refs/heads/<ref>`), then a tag (`refs/tags/<ref>`, peeled), then a full ref; a 40-hex ref is used as the commit
  2. fetch that commit with `git fetch --depth 1` into a new repo in the temp folder of SY-06; when the server refuses a commit that no ref names, fetch again without `--depth`
  3. copy the regular files directly in `sbx-base/` and the tree `images/` of that commit into the new snapshot
  - every host Git call of a fetch runs with `-c core.fsmonitor=false` and never in the source repo (the fetch reads it only through `git ls-remote` and `git fetch`)
  - a ref that `ls-remote` does not list and that is not 40-hex: `ref '<ref>' not found in <url>`, exit 1
- SY-04 Removed: the test variable `SBXCTR_GITHUB_URL`; tests use local repos as `base_repo` (AD-67)
- SY-05 A failed `ls-remote` or `fetch` dies `cannot fetch <ref> from <url>: <first line of the Git error>`, exit 1, with the hint of HN-05 (T1)
  - the default `base_ref` names a tag that exists only after the release of that version; so a dev build fails with `ref '<VERSION>' not found in <url>` until `base_ref` is set
- SY-06 Every fetch builds the new snapshot in a temp folder inside `<root>`, verifies it (MF-05), writes `MANIFEST`, sets the modes of LY-06, and only then replaces `sbx-base/` (rename of the old folder, rename of the new one, removal of the old one); an error leaves `sbx-base/` as it was
  - a file that cannot be copied into the temp folder dies `cannot copy <f> from <folder>`, exit 1 (also in `init`)

## SH – shadows

- SH-01 `SHADOWS` format (D16):

  ```text
  # sbxctr shadows
  <f>	<source>	<40-hex commit>	<sha256 of the ancestor>
  ```

  - one record per shadowed file, sorted by name; the source and commit come from `MANIFEST` at shadow time
- SH-02 `shadow <f>` (D15)
  - `<f>` must be a base file name (no `/`, not reserved): else `'<f>' is not a base file; see 'ls <root>/sbx-base'`, exit 1
  - `sbx-local/<f>` exists: `sbx-local/<f> exists`, exit 1, with the hint `edit it, or run '<RUN> shadow --ack <f>' after an update`
    - without a `SHADOWS` record for `<f>` the text is that of SH-06 instead (`sbx-local/<f> overrides the base without a SHADOWS record` with the hint `remove it, or move it away, run '<RUN> shadow <f>', and copy your changes back`), also when `config mounts` runs SH-02 (SH-07)
  - copies `sbx-base/<f>` to `sbx-local/<f>` (mode `0644`) and to `sbx-local/.ancestor/<f>`, writes the `SHADOWS` record, prints `<PROG>: shadowed <f>: edit sbx-local/<f>`
  - a leftover record or ancestor for `<f>` is replaced
- SH-03 `shadow --ack <f>` (O7) needs a record for `<f>`: else `<f> is not shadowed`, exit 1
  - with a base file: copies the current `sbx-base/<f>` to `.ancestor/<f>` and rewrites the record; the local file is not touched; prints `<PROG>: acknowledged <f> at <version>`
  - without a base file (removed upstream): removes the record and the ancestor; `sbx-local/<f>` stays as an extra file; prints `<PROG>: <f> is no longer in the base; sbx-local/<f> is now an extra file`
- SH-04 A shadow is stale when its ancestor sha256 differs from the current `sbx-base/<f>`, or `sbx-base/<f>` no longer exists (D17)
- SH-05 A record whose `sbx-local/<f>` is missing is ignored by `up` and the stale check; `config validate` warns `sbx-local/<f>  Missing  listed in SHADOWS; the base file applies` with the hint `run '<RUN> shadow <f>' to create it, or remove its line from sbx-local/SHADOWS`
- SH-06 Untracked files in `sbx-local/` (O6)
  - a top-level regular file with the name of a base file and no record is an error in `config validate`: `sbx-local/<f> overrides the base without a SHADOWS record` with the hint `remove it, or move it away, run '<RUN> shadow <f>', and copy your changes back`
  - `up` refuses the same case with the same text, exit 1 (an untracked override would never be reported as stale)
  - other files and folders are extra files and are allowed
- SH-07 `config mounts` writes `sbx-local/compose.mounts.yaml`; when the file has no record, it runs SH-02 first (F6)
  - `--force` regenerates from `sbx-base/compose.mounts.yaml`, keeps a backup of the old local file (v6 behavior), and sets the ancestor and the record to the current base file, so the result is never stale (Copilot finding 4936578185, AD-75)
  - `--update` with a record but no `sbx-local/compose.mounts.yaml` runs SH-02 again, so the record and the ancestor are current

## DF – `diff <f>` (D18, O8)

- DF-01 Needs a record for `<f>` and the files `sbx-local/<f>` and `sbx-local/.ancestor/<f>`: else `<f> is not shadowed`, exit 1
- DF-02 Runs `git merge-file -p --diff3 -L sbx-local/<f> -L ancestor -L sbx-base/<f> sbx-local/<f> sbx-local/.ancestor/<f> sbx-base/<f>` and prints the result to stdout
  - a removed base file compares as an empty file
- DF-03 Exit 0 when the merge is clean, 1 when it has conflicts; a `git merge-file` error (status above 127) dies `git merge-file failed for <f>`, exit 1
- DF-04 It reads only local files, so it works offline

## ST – stale shadows on `up` (D19, O5)

- ST-01 The key `[project] stale_shadow` takes `refuse` (default) or `warn`; any other value: `stale_shadow '<v>' is invalid; use refuse or warn`, exit 1
- ST-02 `up` checks the shadows after the settings checks and before any compose command
  - `refuse`: prints `<PROG>: error: stale shadow: <f> (base changed since the shadow)` per file, each with the hint `run '<RUN> diff <f>', merge into sbx-local/<f>, then '<RUN> shadow --ack <f>'; or set [project] stale_shadow = "warn"`, exit 1
  - `warn`: prints `warning: stale shadow: <f>` per file, each with the hint `run '<RUN> diff <f>'`, and continues
- ST-03 `update` never refuses for stale shadows; it lists the shadows that became stale and exits 0 (O5)
- ST-04 `--unsafe` does not skip the stale check

## IV – invariant checks (D20)

- IV-01 `up` and `config validate` run `docker-compose config --format json` with the effective `COMPOSE_FILE` and the exported variables, and check the result:
  - `services.agent.network_mode` is `none`
  - `services.agent.cap_drop` contains `ALL`
  - `services.agent.cap_add` is missing or empty (Copilot finding 4936577719, AD-75)
  - no `services.agent.volumes[]` entry of type `bind` has a source inside `<root>/sbx-base` or `<root>/sbx-local` (the folder itself included; compared after `realpath`)
    - nor a source that contains either folder or `<root>/sbxctr.toml`, or equals `<root>/sbxctr.toml` (for example `..`, `<root>`, or `/`)
    - nor a source inside or containing the user config folder `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr`, or one that equals or contains the user config file (both compared after `realpath -m`, as they may not exist), because the user config holds the same keys as `sbxctr.toml`
  - `read_only` is not checked (D7)
- IV-02 Each failed check prints `<PROG>: error: invariant: <text>`:
  - `agent network_mode is '<v>', not none`
  - `agent cap_drop does not contain ALL`
  - `agent cap_add adds <caps>` (comma-separated)
  - `agent mounts <source>, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config`
- IV-03 `up` refuses on any failure, exit 1, with the last line `refusing to start`; the hint `fix the compose files in sbx-local/` follows once (HN-07) and never names `--unsafe`
- IV-04 `up --unsafe` prints the failures as warnings with the hint of IV-03, then `warning: --unsafe: starting despite failed invariant checks` with the hint `fix the listed checks, then run '<PROG> up' without --unsafe`, and continues
- IV-05 A failing `docker-compose config` shows why (O97, AD-81): `docker-compose config failed: <last line of its error output, unchanged>` with the hint `sbx-base/ may be older than this sbxctr; run '<PROG> update --base'`, exit 1 (`validate`: an error status line with this hint)
  - this covers what MF-06 cannot compare (a branch, a commit hash, a fork) and mistakes in the files of `sbx-local/`
- IV-06 With the broker off, `up` and `validate` export the broker placeholders as `stop` does, so the check never needs broker settings

## IM – images

- IM-01 The image variables are `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, and `SBX_BROKER_IMAGE` (F8); `AGENT_IMAGE`, `SQUID_IMAGE`, and `BROKER_IMAGE` are gone (O9)
- IM-02 `sbx-base/compose.yaml` and `compose.broker.yaml` reference the floating major through a default (D23): `${SBX_AGENT_IMAGE:-ghcr.io/bugrasan/sbx-agent:1}`, `${SBX_PROXY_IMAGE:-ghcr.io/bugrasan/sbx-proxy:1}`, `${SBX_BROKER_IMAGE:-ghcr.io/bugrasan/sbx-broker:1}`
  - the `socket` service keeps `docker.io/library/debian:trixie-slim` (no section, no image keys)
  - no base compose file has a `build:` section (F9); builds come only from the generated override of BI-03
- IM-03 Each of the sections `[agent]`, `[proxy]`, and `[broker]` takes the Compose fields `image`, `build`, and `pull_policy` for its service (T7, AD-72; [Compose spec](https://raw.githubusercontent.com/compose-spec/compose-spec/main/spec.md), [build](https://raw.githubusercontent.com/compose-spec/compose-spec/main/build.md)):
  - `image`: the image name, remote (`ghcr.io/...`) or local (`localhost/...`)
  - `build`: a folder, relative to `<root>` or absolute, that holds a `Dockerfile`; set, it builds the image (BI-01)
  - `pull_policy`: one of Compose's values `always`, `never`, `missing`, `build`, `daily`, `weekly`, or `every_<duration>`; the default is `missing` (O46)
  - an invalid `pull_policy`: `[<section>] pull_policy '<v>' is invalid; use always, never, missing, build, daily, weekly, or every_<duration>`, exit 1
  - an `image` with whitespace or an empty `build` folder name is invalid the same way
- IM-04 The image of a service, first match wins (F8, O46, AD-72):
  1. the variable `SBX_<IMAGE>_IMAGE` set in the environment of `sbxctr` (not empty); it ignores `build` and the lock
  2. with `build` set: `image`, else `localhost/sbx-<image>:<name>-<version>` (BI-02); the lock does not apply
  3. without `build`: `image`, else the default of IM-02; a record of `IMAGES.lock` (IM-05) replaces it with the pinned digest by the rules UP-A1 to UP-A4 (UL)
- IM-05 `IMAGES.lock` format (D25, AD-72):

  ```text
  # sbxctr image lock
  SBX_AGENT_IMAGE	<reference>	<repo>@sha256:<64 hex>
  ```

  - `<reference>` is the image name that was locked (IL-01, IL-02 in UL)
  - only the three image variables; the `socket` image is never locked; a service with `build` is never locked
  - a line that is not a comment, not empty, and not three tab-separated fields of this form is an error in `up` and `config validate`: `sbx-local/IMAGES.lock:<n>: malformed record`, with the hint `run '<RUN> update --images'`, exit 1 (AD-75)
- IM-06 Removed: `images lock` (AD-85); `init` and `update` write the lock (UL)
- IM-07 Removed: `images update` (AD-85)
- IM-08 `up` exports the variables resolved by IM-04 before any compose command (D25)

## BI – local builds

- BI-01 A service builds when its `build` key is set (T7, AD-72); there is no `images` key any more
  - the Dockerfile is `<build>/Dockerfile`; missing: `<build>/Dockerfile missing`, exit 1
  - the build context is the `build` folder, except for a folder below `sbx-base/images/`, whose context is `sbx-base/` because those Dockerfiles copy `images/broker/...` (O17, O44)
  - examples: `[agent] build = "sbx-base/images/agent"` builds the fetched agent image; `[agent] build = "sbx-local/images/agent"` builds a custom image (D26 as changed by AD-64)
- BI-02 With `build` set and no `image`, the image is `localhost/sbx-<image>:<name>-<version>` (O31); `<version>` is the first line of `VERSION` in the `build` folder, without that file `custom`
  - so two projects with different names never share a local image; CM-11 covers a copy with the same name while the original has containers
- BI-03 `sbxctr` writes a Compose override and adds it as the last file of `COMPOSE_FILE` (RS-04); every Compose command sees it
  - it sets `image` (IM-04) and `pull_policy` (IM-03) of each service, and `build` (`context`, `dockerfile`, `args`) of each service with a `build` key
  - it sets `working_dir` of the agent when `[agent] working_dir` is set (RS-07)
  - agent build arguments: `AGENT_UID`, `AGENT_GID`, and `BASE_IMAGE` when `[agent] base_image` is set (O33)
  - the broker service is in the override only when the broker is on
  - the file is generated for every command in a temp folder and removed at exit; its content depends only on the config
  - with the Podman runtime, `sbxctr` exports `DOCKER_BUILDKIT=0`: Compose's built-in BuildKit cannot see images in Podman's local storage, while the classic builder uses Podman's build API (verified with docker-compose 5.8.1 and Podman 6.2.1, AD-72)
- BI-04 `build [--pull]` runs `docker-compose build [--pull]` for the services with a `build` key (T8 folded into T7)
  - no service with `build`: the usage error of UP-A5 (UL), exit 2 (DF9)
- BI-05 `up --build` runs `docker-compose up --build`; without a service with `build` it is the usage error of BI-04, exit 2
- BI-06 `images/agent/Dockerfile` starts with `ARG BASE_IMAGE=ghcr.io/bugrasan/devcontainer-base-ai/base:latest` and `FROM ${BASE_IMAGE}`
- BI-07 Removed: the key `images` (AD-72)

## UL – `update` with a question, and the image lock (AD-85)

Rule: `update` changes files, `up` changes containers.

The question of `update`:

- UQ-01 Nothing in the project changes before the answer; `n`, an empty answer, and end of input change nothing and exit 0
- UQ-02 Without changes there is no question, exit 0
- UQ-03 With changes, without a terminal on stdin, and without `--yes`: print the report, change nothing, name `--yes` in the hint, exit 1
- UQ-04 `--base --images` equals neither; `--yes` and `--dry-run` exclude each other (exit 2)
- UQ-05 The text above the question names the services the next `up` recreates, also when only the lock of a service is removed (IL-03)
  - when the agent image, `compose.yaml`, `compose.podman.yaml`, or `compose.mounts.yaml` changes, it adds: `the agent may be recreated; its files outside the mounts are lost`
  - the same holds when the agent builds from `sbx-base/` and the new `VERSION` changes its tag (BI-02)
- UQ-06 Warnings about edited, missing, or extra files in `sbx-base/` come before the question
- UQ-07 The project lock is held until the answer, so `up` and `down` in another terminal fail with the existing lock message
- UQ-08 A failed image check (registry not reachable, tag not found, login needed) stops before the question, exit 1; the hint names `update --base`, which needs no registry
- UQ-09 `update --base` that leaves images behind says so and names `update --images`; without a lock it shows them as `Not locked`
- UQ-10 The hidden `--rebuild` keeps its steps after the question; it pulls the locked images
- UQ-11 An image without a build date shows its short digest instead: `Rebuilt  1.0.2 (89b2146) -> 1.0.2 (4c1d9e0)`

The images that are locked:

- IL-01 Default images: the locked reference is `ghcr.io/bugrasan/sbx-<image>:<version>`, where `<version>` is the first line of `sbx-base/images/<image>/VERSION`
- IL-02 `image` set in `[agent]`, `[proxy]`, or `[broker]`: that reference is locked, for example `docker.io/library/debian:trixie`; the report shows the digest and, if the image has one, the build date, because the base has no version for it
- IL-03 Not locked, shown as `Skipped`: a service with `build`, a `localhost/` image, an image from an `SBX_<IMAGE>_IMAGE` variable, an `image` that already has a digest, and a service with the `pull_policy` `always`, `daily`, `weekly`, or `every_<duration>`, which asks for a moving tag
  - a record of such a service is not used: `up` warns `IMAGES.lock pins <reference>, but pull_policy is <v>; using <image>` until `update` removes it
- IL-04 All three images are locked, also the broker while it is off, so turning it on needs no update
- IL-05 There is no `IMAGES` file in the base: digests and build dates exist only after publishing, and a fixed base would never show a rebuild
- IL-06 There is no second place for overrides: `SHADOWS` and `IMAGES.lock` are written by `sbxctr` only

The lock file `sbx-local/IMAGES.lock` (IM-05):

- LF-01 A record holds the variable, the reference, and the pinned image, separated by tabs
- LF-02 The build date is not stored; the report reads it from the registry for the old and the new digest
- LF-03 It is written to a temp file and renamed; the base is swapped first, then the lock

The lock in `up` and `build`:

- UP-A1 `up` uses the locked digest; Compose downloads it only when it is missing, and recreates a service only when its image or its configuration changed
- UP-A2 Default image and the lock names another version than the base: warn, and still use the lock; the hint names `update --images`
- UP-A3 The `image` key changed since the lock: warn and use the new image without a digest
- UP-A4 No lock: `up` uses the major tag of IM-02, because another image name recreates the agent
- UP-A5 `up --build` and `build` without a `build` key say that the images are published ones, and the hint names `update`

The lock in `init`, and projects without one:

- IN-A1 `init` writes the lock right after it fetches the base
- IN-A2 A failed image check is a failed step: error status line, the hint `run '<RUN> update --images'`, and exit 1; the other steps continue
- IN-A3 `init --here` with an existing `sbx-base/` writes no lock, because containers may exist
- EP-01 A project without a lock is never locked silently; `update` shows its images as `Not locked` and asks
- EP-02 The first lock recreates every service, also when the image is the same; the text of UQ-05 then applies to the agent

Digest and date, read without a download:

- RD-01 Digest: `docker-compose config --resolve-image-digests` on a temporary compose file with the references to check
  - Compose asks the container engine, so it works for the runtimes `podman` and `docker`, with the login of Compose
  - Podman supports this request from version 6.2.0 ([6.1.0](https://raw.githubusercontent.com/containers/podman/v6.1.0/pkg/api/server/register_distribution.go) does not, [6.2.0](https://raw.githubusercontent.com/containers/podman/v6.2.0/pkg/api/server/register_distribution.go) does)
- RD-02 Date: `podman manifest inspect <repo>@<digest>`, annotation [`org.opencontainers.image.created`](https://raw.githubusercontent.com/opencontainers/image-spec/main/annotations.md) of the platform entries
  - it reads the digest of RD-01, not the tag, so both values belong to the same image
  - only for images that changed
  - a missing date or a failed read is never an error (UQ-11)
- RD-03 CI sets this annotation on the platform entries of `sbx-agent`, `sbx-proxy`, and `sbx-broker` (`annotations` of `docker/build-push-action` in `images.yaml`)
  - images built before this rule have none, and show a digest

The minimum version of Podman:

- PV-01 `doctor` reports a Podman older than 6.2 as `Outdated` with `✘`, exit 1
- PV-02 `update`, `update --images`, and the lock step of `init` check the version first and name the needed one
- PV-03 `up`, `update --base`, and all other commands do not check it, so existing setups keep running
- PV-04 On macOS, the version of the server in the Podman machine counts, not that of the client
- PV-05 With the runtime `docker`, there is no Podman check
- PV-06 `README.md` and `INSTRUCTIONS.md` name the minimum; Ubuntu 26.04 ships 5.7.0, so its users need another source, such as Homebrew

## CM – commands

- CM-01 Every project command finds `<root>` by walking up (unchanged) and runs from `<root>`; the project holds no `sbxctr.sh` copy, so the project-copy version warning is gone
  - a project in `mnt-workspaces/` or `mnt-home/` of a project above it is refused, because an agent can write it (AD-93): `<root>/sbxctr.toml is refused: the agent of <outer> can write in <folder>/`, exit 1
- CM-02 `load_context` needs `sbx-base/` with `MANIFEST`: else `<root>/sbx-base missing; run '<RUN> update --base'` or `<root>/sbx-base/MANIFEST missing; run '<RUN> update --base'`, exit 1
- CM-03 New top-level commands and a new group:
  - `shadow [--ack] <f>` (SH-02, SH-03)
  - `diff <f>` (DF-*)
- CM-04 `up` gets `--unsafe` (IV-04)
- CM-05 `update [--base] [--images] [--dry-run] [--yes]` (F2); the question and the images are in UL
  - fetches from `base_repo` at `base_ref` as SY-06 and replaces `sbx-base/`
    - it holds the project lock of CMD-33 (`docs/spec-gh-token-broker.md`) from before the fetch until the swap is done, so a held lock fails `update` with the CMD-33 message and changes nothing; `--dry-run` takes no lock, and `--rebuild` releases it for `pm down` and takes it again for the swap
    - first it compares the current `sbx-base/` with its `MANIFEST` hashes and prints one warning per edited, missing, or extra file, in name order, and continues:
      - edited: `warning: sbx-base/<f> was edited; update replaces it` with the hint of CM-09 for an edited file (a `shadow` before `update` would record the edited file as the ancestor)
      - missing: `warning: sbx-base/<f> is missing; update restores it` with the hint `to change a base file, run '<PROG> shadow <file>' instead of removing it`
      - a file that cannot be read counts as edited: the warning only, no error line (review finding of round 2)
      - extra: `warning: sbx-base/<f> is not in MANIFEST; update removes it` with the hint `to keep such files, copy them away before the update; '<PROG> update --dry-run' lists them`
  - then it reports the changes and asks once (UL); the lines below print before the question, and `Updated` after it
  - same `commit`, `source`, `ref`, and `file` records, and no edited, missing, or extra file: prints `sbx-base/  Up to date  <version>` and leaves `sbx-base/` alone
  - else prints `sbx-base/  Outdated  <old version> -> <new version>`, one `<f>  Changed` line per added, removed, or changed base file (details `added` or `removed`), and `<f>  Stale  base changed since the shadow` with the hint `run '<RUN> diff <f>'` per shadow that is stale against the new base (SH-04)
  - after the swap it prints `sbx-base/  Updated  <old version> -> <new version>`, or `Fetched  <version>` when `sbx-base/` was missing
  - `--dry-run` fetches into the temp folder, prints the report with the prefix `DRY-RUN MODE - `, and writes nothing
  - hidden `--rebuild` (UP-09 of `docs/spec-cli.md`) runs `pm down`, then `build` for the services with a `build` key, then `docker-compose pull` for the others, then `pm up`
    - before the lock it checks that the containers belong to this folder (CM-11), `[agent] working_dir` (WS-02), `[broker] enabled`, the image keys (IM-03), and `[project] stale_shadow` (ST-01) as `up` does; a failure is exit 1 with no change
    - `pm down` runs after the fetch and before the swap, with the old compose files, so that a service the new base removes or renames goes down too; a failing `pm down` is exit 1 and leaves `sbx-base/` as it was
    - with `stale_shadow = "refuse"` and a shadow that is stale against the new base (with `--images`: the installed one), it updates and prints as without `--rebuild`, then prints the lines of ST-02 and exits 1 without `pm down`
    - it builds the services with a `build` key (BI-04) and pulls the others
    - a service whose image the caller set in the environment (IM-04 step 1) to a `localhost/` reference is neither built nor pulled
- CM-06 `init` (F1) is specified in `docs/spec-cli.md`, IN-*
- CM-07 `test` runs the effective `acceptance.sh` (RS-02) with `bash`
  - `AT-L2-source` compares the source of the agent's `/workspaces` mount, as `ENGINE inspect` (default `podman`) reports it, with the physical path of `<root>/mnt-workspaces`
  - `AT-L1` (working directory) prints `SKIP AT-L1: [agent] working_dir is not set` when `SBX_WORKING_DIR` is empty (O76)
  - `AT-20` (file owner) needs no manual step (O91): the agent creates a file in its working directory below `/workspaces`, or in `/workspaces` when the key is unset; the script compares the owner of the file on the host with your user ID (with `ENGINE=docker`: `AGENT_UID`), prints `PASS` or `FAIL`, and deletes the file through the agent
- CM-08 `config policy` is removed (O19); `config show` lists, after the project file line, one line per base file: `<f>:` followed by `sbx-local/<f>   [shadow]`, `sbx-local/<f>   [shadow, stale]`, `sbx-local/<f>   [override, untracked]`, or `sbx-base/<f>`; and the line `base:` with `<version> (<source>, <short>)`
- CM-09 `config validate` (F3), project part, in this order; each check prints one status line on stdout (OUT-01 and OUT-08 of `docs/spec-cli.md`): `OK`, a warning with `!`, or an error with `✘` and the problem text; the exit status is 1 when any error was printed:
  1. `MANIFEST` format (MF-02), then each `file` record against `sbx-base/`: `sbx-base/<f> was edited (hash differs from MANIFEST)`, `sbx-base/<f> missing`, `sbx-base/<f> is not in MANIFEST`; then the version check (MF-06)
  2. `SHADOWS` against `.ancestor/`: `SHADOWS lists <f>, but sbx-local/.ancestor/<f> is missing`, `sbx-local/.ancestor/<f> does not match its SHADOWS hash`; and SH-05, SH-06
  3. stale shadows as warnings (OUT-10 of `docs/spec-cli.md`)
  4. keys `[project] name` (WS-07), `base_repo`, `base_ref`, `stale_shadow`, the image keys (IM-03), `IMAGES.lock` (IM-05), `[agent] working_dir` and its host folder (WS-02), and `git_author` (WS-08)
  5. mounts (v6 checks on the effective `compose.mounts.yaml` and `mnt-home/`), then WS-04
  6. the start check (CF-56 of `docs/spec-cli.md`), which includes all broker keys, then IV-01
  - each key is reported in one step only
  - hint texts (OUT-08 of `docs/spec-cli.md`) where the texts above name none (RV-20):

    | Problem | Fix |
    |---|---|
    | step 1: a base file is missing | `run '<PROG> update --base'` |
    | step 1: a base file is edited | `to keep the edits, copy the file away, run '<PROG> update --base', then '<PROG> shadow <f>', and reapply them` (`update` alone would drop them); below `images/`: `copy the file away, run '<PROG> update', and put the changes into an image of your own (INSTRUCTIONS.md, "Custom images")` (a copy of the folder would not build: its context is `sbx-base/`, BI-01) |
    | step 1: a file is not in `MANIFEST` | `move it away; '<PROG> update --base' would remove it` |
    | step 1: `MANIFEST` is not valid | `run '<PROG> update --base'` |
    | step 2: `.ancestor/<f>` is missing or does not match | `run '<PROG> shadow --ack <f>'` |
    | step 2: a line of `SHADOWS` is not a record | `remove the line, then run '<PROG> config validate' again` (it then says how to record the file, SH-06) |
    | step 4: a record of `IMAGES.lock` is malformed | `run '<PROG> update --images'` |
    | step 4: `<folder>/Dockerfile` is missing | `add it, or change build in [<section>]` |
    | step 5: a mount source is missing | `create it, or remove the entry` |
    | step 5: a mount source is a symlink | `use the real file or folder` |
    | step 5: duplicate or nested entries | `remove one of them` |
    | step 6: `docker-compose` not found | `install it; '<PROG> doctor' lists the required tools` |
    | step 6: a permission is listed twice | `remove one of them` |
    | the config file: an unknown section or key | HN-08 |
    | the config file: a duplicate section or key | `remove one of them` |
    | the config file: `[user]` in the project file, or a key of the other file | `move it to <user file>`; `put it in <user file>`, `put it in the sbxctr.toml of the project` |
    | the config file: a key in a wrong section | `move it to [<section>]` |
    | step 5: a source or target that is no plain relative path | `correct the <source or target> path of this entry` |
    | step 5: a line that is not checked | `write it as '- "../mnt-home/<path>:/home/vscode/<path>"', or check it by hand` |
    | step 5: a mount of `gh` settings with the broker on (CMD-20) | `remove this mount; gh in the agent gets its token from the broker` |
    | step 6: a failed invariant (IV-02) | `fix the compose files in sbx-local/` |

  - an error text that only states the rule it breaks, such as `value must be quoted`, has a hint too, such as `put the value in double quotes`
  - success of steps 1–5 prints `<PROG>: local files OK (<n> mounts, <k> shadows)` on stdout
- CM-10 `doctor` warns when the host Git is older than 2.48 (`worktree.useRelativePaths` needs 2.48; WS-04)
- CM-11 A project name belongs to one folder at a time (O93, O94, AD-78). Before a command acts on containers, `sbxctr` checks that the containers of `<name>` were started from `<root>`:

  | The containers were started from | `sbxctr` |
  |---|---|
  | this folder, or there are none | continues |
  | another folder that still exists | stops |
  | a folder that no longer exists (moved or renamed project) | continues |

  - how: Compose stores the folder of the first compose file on each container, in the label `com.docker.compose.project.working_dir`; that is `<root>/sbx-base` or `<root>/sbx-local`, so its parent is the project folder
  - lookup: `podman ps -a --filter label=com.docker.compose.project=<name>`, which also finds stopped containers
  - commands: `up`, `start`, `stop`, `down`, `proxy-restart`, `broker-restart`, `update --rebuild`, `build`, `exec`, `test`, and `broker-check`; the check runs before any change
    - without it, `build` in a copied project folder would replace the local images of the original (RV-17)
    - without it, `exec` in a copied project folder would open a shell in the agent of the original
    - `ps` only lists containers and has no check
  - refusal: `the name '<name>' is in use by <other folder>` with the hint `set another [project] name in <root>/sbxctr.toml`, exit 1
  - a failing lookup stops the command: `cannot list the containers of '<name>'`, exit 1; it never counts as "no containers"
  - accepted limits: TD-22 in `docs/tech-debt.md`

## RL – releases and images in CI

- RL-01 `release.yaml` runs on a pushed tag `<major>.<minor>.<patch>`, without a `v`; it fails unless each built binary prints that version and the commit of the tag (AD-91, AD-94)
- RL-02 Removed: the base snapshot asset and `.github/scripts/base-manifest.sh`; a project fetches the base from Git (SY-03, AD-67)
  - a CI check (in `image-checks.sh` or its own step) fails when the repo folder `sbx-base/` holds a reserved name of LY-04 or a folder
- RL-03 It creates the GitHub release `<tag>` with one binary `sbxctr-<target>` for `x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl`, and `aarch64-apple-darwin`, and their checksums in `SHA256SUMS`; integrity of a fetched base rests on Git and the `MANIFEST` hashes (DF1)
- RL-04 `images.yaml` builds `agent`, `proxy`, and `broker` from the repo root with `-f images/<image>/Dockerfile` (O17), for `linux/amd64` and `linux/arm64` (O34)
- RL-05 The files of an image: `images/<image>/**`; the agent also `images/broker/gh-token-client` (O17)
- RL-06 Triggers (O15, O36, D22):
  - `pull_request` and `push` to `main` or `feat/rust-port` with changes under `images/**`, `sbx-base/compose.yaml`, `sbx-base/compose.broker.yaml`, or the workflow: checks (RL-07), then build; push only on `push`
  - `schedule` weekly, Monday 03:17 UTC, and `workflow_dispatch`: checks (RL-07), then build every image with `--no-cache` and push
  - every run except `pull_request` checks the range from the head of the last successful run of the workflow on its branch (not a `pull_request` run), or for the first run of a branch from the commit where it left `main`, to its own head; without such a run, or when its commit is gone, from the parent of head
    - so a failed run, a pending run that GitHub replaced in the concurrency group, or a scheduled rebuild never publishes an image change that the checks did not pass, and a push builds every image that changed since the last successful run
  - `feat/rust-port` publishes an image only when its major differs from that on `main` (AD-96)
  - no build runs unless the checks succeed
- RL-07 `.github/scripts/image-checks.sh <base sha> <head sha>` fails (exit 1, one `error:` line per problem) when (D24, O36, AC8):
  - the files of an image changed but its `VERSION` did not
  - a `VERSION` is not `^[0-9]+\.[0-9]+\.[0-9]+$` or is not higher than before
  - the major of a `VERSION` at `<head>` differs from the major that `sbx-base/compose.yaml` or `compose.broker.yaml` references for that image
- RL-08 Image names `ghcr.io/<owner>/sbx-<image>` with `<owner>` in lowercase (O15)
  - a push publishes `:<X.Y.Z>`, `:<X.Y>`, `:<X>`, and the immutable `:<X.Y.Z>-<yyyymmdd>.<run number>.<run attempt>`; a re-run keeps the run number, so the attempt keeps the tag of an earlier attempt
  - the weekly rebuild pushes the same four tags with a new date and run number
  - each image carries the label `org.opencontainers.image.source` with the repo URL
- RL-09 Each image starts at `VERSION` `1.0.0` (DF7); a change to `gh-token-client` bumps both `agent` and `broker`
- RL-10 Each platform entry of the image index has the annotation `org.opencontainers.image.created` with the build time in UTC; `update` shows it as the build date (AD-85)

## HN – hints on errors (T1, T5, AD-68)

- HN-01 Every error that exits 1 and every warning prints, right after its line, one line `hint: <next step>` on stderr (AD-83)
  - a usage error (exit 2) has the hint `see '<PROG> help ...'`, or its own step instead (ER-01 of `docs/spec-cli.md`); its text is never split at `;` (HN-03), as it often quotes what the user typed
  - each warning has a hint of its own that says what to do in that case; the general hint of HN-04 is never used for a warning
  - a hint names only what to do now, never what an earlier version did
  - status lines, such as those of `config validate` (CM-09) and `doctor`, print their hints on stdout (OUT-08 of `docs/spec-cli.md`)
  - `init` prints a failed step as a status line, followed by its hint (V7-14 of `docs/spec-cli.md`)
- HN-02 The key `[user] hints` takes `on` (default) or `off`; user file only; env `SBXCTR_HINTS`
  - `off` drops every `hint:` line, on stderr and in tables, except those of the errors before the start (PR-04 to PR-06 of `docs/spec-cli.md`); the other lines and the exit status do not change
  - an invalid value prints `warning: hints '<v>' is invalid; using on` once, with its hint, and counts as `on`
  - without `HOME` and `XDG_CONFIG_HOME` there is no user file: none is read, and the hint names only `SBXCTR_HINTS`
  - the warnings of a config file are printed after the whole file is read, so its own `hints` key already holds for them
- HN-03 Message split: an error line says what failed; the next step goes to the hint line
  - an error that names its next step after `;` today (such as `<root>/sbx-base missing; run '<RUN> update --base'`) keeps the failure in the error line (`<root>/sbx-base missing`) and moves the step to the hint (`hint: run '<RUN> update'`)
  - a hint with more than one step continues on the next lines, indented by two spaces, as a command block: commands without a prefix, text lines as `# ` comments (as in V7-14 of `docs/spec-cli.md`)
  - every rule of this spec and of section V7 of `docs/spec-cli.md` that quotes a message with `; run ...`, `; use ...`, or `; see ...` follows this split; the tests change with it
- HN-04 An error without a specific next step gets the default hint `hint: run '<PROG> config validate' to check the project, or '<PROG> help <command>' for the command`
- HN-05 Fetch errors (T1; SY-03, SY-05) name the repo and the ref they used and get this hint block:

  ```text
  hint: check base_repo and base_ref in <root>/sbxctr.toml (or --base-repo and --base-ref of init), then run '<PROG> update'
    # a local checkout works as well:
    # base_repo = "/path/to/sandbox-container"
    # base_ref = "<branch>"
  ```

- HN-06 `hint:` is cyan (`\e[36m`) by the color rule of OUT-04 (`docs/spec-cli.md`); captured output has no escape codes
- HN-07 Messages that are collected before they print (the warnings of one config or mounts file, the setting and mount problems, status lines) print a hint once when consecutive messages have the same one, below the last of them; two different errors in a row each keep their own hint
- HN-08 Unknown sections of one config file are one warning, and so are its unknown keys:
  - one: `<file>:<n>: unknown section [<s>]; skipping its keys`, `<file>:<n>: unknown key '<k>'`
  - more: `<file>: unknown sections [<s>] (line <n>), [<s>] (line <n>); skipping their keys`, `<file>: unknown keys '<k>' (line <n>), '<k>' (line <n>)`
  - hint for sections: `move the keys you need to a section listed by '<PROG> config keys', then remove the unknown sections` (one: `the unknown section`)
  - hint for keys: `see '<PROG> config keys' for the valid keys, or remove the unknown keys` (one: `the unknown key`)
  - `config validate` shows the same as an error status line, with the subject `<file>:<n>` or `<file>`

## Not in scope

- Migration of v6 projects (withdrawn O1)
- Signing of release assets
- The `dk` (Docker) runtime stays a stub
