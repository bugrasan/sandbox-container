# Spec – layout v2: base snapshot, local shadows, workspaces, published images (version `7`)

This spec is the single source of truth for the project layout of `sbxctr.sh` version `7`.
It is a hard break: there is no migration from the v6 layout and no support for it.
A v6 project is created again with `init`.
The command-line rules that do not change stay in `docs/spec-cli.md`; the keys are in `docs/spec-toml-config.md`.
Every rule has an ID so tests can cite it; the decisions behind them are AD-53 to AD-66 in `docs/arch-decisions.md`.

## Conventions

- `<root>` is the project folder, the folder that holds `sbxctr.toml`; `<name>` is its basename without a leading `_`
- `sbx-base/<f>`, `sbx-local/<f>`, and so on are paths below `<root>`
- a "base file" is a regular file directly in `sbx-base/` other than `MANIFEST`
- `<short>` is the first 7 characters of a commit sha; files store full 40-character shas
- `sha256` is the lowercase hex sha256 of a file's bytes (`sha256sum`)
- record files (`MANIFEST`, `SHADOWS`, `IMAGES.lock`) hold one record per line, fields separated by one tab; empty lines and lines that start with `#` are ignored
- exit codes: 0 ok, 1 runtime error, 2 usage error (unchanged)

## LY – layout

- LY-01 The project root holds `sbxctr.toml`, `.hidden`, and four folders:

  ```text
  <root>/
  ├── sbxctr.toml
  ├── .hidden                    # mnt-home, sbx-base, sbx-local
  ├── mnt-home/                  # entries → /home/vscode/<target>
  ├── mnt-workspaces/            # → /workspaces (one bind mount, read-write)
  │   ├── <primary>/
  │   └── worktrees/<repo>/<branch>/
  ├── sbx-base/                  # read-only snapshot; replaced by update
  │   ├── MANIFEST
  │   ├── acceptance.sh
  │   ├── compose.yaml
  │   ├── compose.podman.yaml
  │   ├── compose.broker.yaml
  │   ├── compose.mounts.yaml
  │   └── squid.conf
  └── sbx-local/
      ├── SHADOWS
      ├── IMAGES.lock            # optional (IM-*)
      ├── .ancestor/<f>          # one per shadow
      ├── images/<image>/        # optional custom Dockerfile (BI-*)
      └── <f>                    # shadows and extra files
  ```

- LY-02 The repo folder `sbx-base/` holds exactly the files a project gets in `sbx-base/`, without `MANIFEST`; the repo never contains `MANIFEST` (D11)
- LY-03 `tests/acceptance.sh` moves to `sbx-base/acceptance.sh`: `test` runs the copy that matches the compose files of the snapshot (AD-60)
- LY-04 Reserved names, never shadowable and never base files: `MANIFEST`, `SHADOWS`, `IMAGES.lock`, `.ancestor`, and `images`
- LY-05 `sbx-base/` and `sbx-local/` are never mounted into the `agent` service (D6); the `proxy` service mounts the resolved `squid.conf` read-only
- LY-06 Write protection: after a fetch, every file in `sbx-base/` has mode `0444` and the folder `0555`
  - `update` gives the folder `u+w` back only to remove it (SY-06)
- LY-07 `.hidden` lists `mnt-home`, `sbx-base`, and `sbx-local`, one per line

## RS – resolution of base files (D9)

- RS-01 For a base file name `<f>`, the effective file is `sbx-local/<f>` when that is a regular file, else `sbx-base/<f>`
  - no merge: a shadow replaces the whole file
  - removing `sbx-local/<f>` makes `sbx-base/<f>` effective again
- RS-02 Every read of a base file by `sbxctr` goes through RS-01, including the mounts file and `acceptance.sh`
- RS-03 Neither file present: die `<f> missing in sbx-base/ and sbx-local/; run '<RUN> update'`, exit 1
- RS-04 Compose files are passed as absolute resolved paths in `COMPOSE_FILE`, in this order (F5):
  1. `compose.yaml`
  2. `compose.podman.yaml`
  3. `compose.broker.yaml`, only when the broker is on
  4. `compose.mounts.yaml`
- RS-05 Paths inside compose files that point at base files come from exported variables (F4); `compose.yaml` uses `${SBX_SQUID_CONF:?run through sbxctr}`
  - `sbxctr` exports `SBX_SQUID_CONF`, the absolute resolved path of `squid.conf`
- RS-06 Relative paths inside compose files start at the folder of the first compose file, which is `sbx-base/` or `sbx-local/`; `../` is `<root>` in both cases
- RS-07 `sbxctr` exports `SBX_PRIMARY` (WS-02); `compose.yaml` mounts `../mnt-workspaces:/workspaces` and sets `working_dir: /workspaces/${SBX_PRIMARY:?run through sbxctr}`
- RS-08 `SBXI_NAME`, `AGENT_UID`, and `AGENT_GID` stay as in v6

## WS – workspaces and home mounts

- WS-01 `mnt-workspaces/` is mounted read-write at `/workspaces` as one bind mount (D2); a repo added there appears at `/workspaces/<repo>` without a compose change
- WS-02 The key `primary` names the primary repo (D4); the default is `<name>` (O13)
  - the value matches the name rule of `<name>` (`^[a-z][a-z0-9-]{0,39}$`); else `primary '<v>' is invalid: use lowercase letters, digits, and '-'; start with a letter; max 40`, exit 1
  - the reserved name `worktrees` (WS-07): `primary 'worktrees' is reserved`, exit 1 (`validate`: error line)
  - only `up`, `start`, `build`, `test`, `proxy-restart`, `broker-restart`, `broker-check`, and `config validate` check the value; `down`, `stop`, and `ps` export it unchecked as `SBX_PRIMARY`, so a broken config never blocks a stop
  - `up`, `start`, and `config validate` need the folder `mnt-workspaces/<primary>/`; missing: `mnt-workspaces/<primary> missing; clone the repo there or set primary in sbxctr.toml`, exit 1 (`validate`: error line, exit 1 at the end)
- WS-03 Worktrees live in `mnt-workspaces/worktrees/<repo>/<branch>/` (D3); `sbxctr` does not create them
- WS-04 Relative worktrees (O12): `up` and `config validate` warn once per repo for each folder `mnt-workspaces/<repo>/` (except `worktrees`) that holds `.git` and where `git -C <path> config --bool worktree.useRelativePaths` does not print `true`
  - text: `warning: mnt-workspaces/<repo>: worktree.useRelativePaths is not true; worktrees will not resolve in the container; run: git -C <path> config worktree.useRelativePaths true`
  - a warning never changes an exit status
- WS-05 Code that used `$PROJECT_DIR/$NAME` as the repo uses `mnt-workspaces/<primary>` (F10): the `origin` lookup for the `gh_apps_token_repos` default and the git author lookup of `git_author = "host"`
- WS-06 Home mount lines in the effective `compose.mounts.yaml` (F6) read `- "../mnt-home/<source>:/home/vscode/<target>[:<mode>]"`
  - `ENTRY_RE`, `LOOSE_SRC_RE`, and `mount_line` use `../mnt-home/`
  - the source folder for candidates and the source check is `mnt-home/` (was `mounts/`)
  - every other mounts rule of v6 stays (one line per entry, modes, checks, `~/` itself never a mount)
- WS-07 The only reserved project name is `worktrees`, because it would clash with `mnt-workspaces/worktrees/` as the default `primary`; `sandbox`, `mounts`, and `sandbox-local` are no longer reserved

## MF – MANIFEST

- MF-01 Format (O4, O16):

  ```text
  # sbxctr base manifest
  format	1
  version	<base version>
  source	<resolved source>
  commit	<40-hex sha>
  file	<sha256>	<f>
  ```

  - one `file` record per base file, sorted by name (C locale)
  - the record names are fixed; unknown record names are ignored; a record other than `file` that appears twice is an error
- MF-02 `format` is an integer; `sbxctr` supports format `1` and refuses a higher one: `sbx-base/MANIFEST has format <n>; this sbxctr.sh supports 1; install a newer sbxctr.sh`, exit 1
- MF-03 Base version and source by source type (D13, D14, O16):

  | `base_source` | `version` | `source` | `commit` |
  |---|---|---|---|
  | `tag:<t>` or `tag:latest` | `<t>` (resolved) | `tag:<t>` | from the release `MANIFEST` |
  | `git:<sha>` or `git:latest` | `git+<short>` | `git:<sha>` | `<sha>` |
  | `file:<path>` | `dev+<short>`, plus `-dirty` when the checkout has changes | `file:<abs path>` | `HEAD` of the checkout |

  - `latest` never appears in `MANIFEST` or `SHADOWS`
  - "has changes" means `git -C <path> status --porcelain` prints anything
- MF-04 The release asset carries a `MANIFEST` with `format`, `version`, `commit`, and the `file` records (RL-03); `init` and `update` verify every `file` hash, then write the final `MANIFEST` with all five record types
- MF-05 Verification fails, and nothing is written, when a listed file is missing, a hash differs, or the snapshot holds a file without a `file` record: `base snapshot check failed: <f>: <reason>`, exit 1
  - a snapshot without any base file fails too: `base snapshot check failed: no base files in the source`, exit 1

## SY – sources and fetch

- SY-01 The key `base_source` (D12) takes `tag:<tag>`, `tag:latest`, `git:<40-hex sha>`, `git:latest`, or `file:<path>`; the default is `tag:latest`
  - `<tag>` matches `^v[0-9]+$` (AD-62); a `git:` value other than `latest` must be 40 lowercase hex digits
  - a `file:` path may start with `~/`; a relative path starts at `<root>`
  - any other value: `base_source '<v>' is invalid; use tag:<tag>, tag:latest, git:<sha>, git:latest, or file:<path>`, exit 1
- SY-02 The key `base_repo` (user file, `[general]`) is the GitHub repo `<owner>/<name>` of `tag:` and `git:` sources; the default is `bugrasan/sandbox-container`
  - it matches `^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`; else `base_repo '<v>' is invalid; use <owner>/<name>`, exit 1
- SY-03 URLs; `<gh>` is `https://github.com`
  - `tag:latest`: the `Location` of `<gh>/<repo>/releases/latest` names `.../releases/tag/<t>`; no redirect or no such tag: `no release found in <repo>`, exit 1
  - `tag:<t>`: download `<gh>/<repo>/releases/download/<t>/sbx-base-<t>.tar.gz`; the tar holds the folder `sbx-base/` with `MANIFEST` and the base files
  - `git:latest`: `git ls-remote <gh>/<repo> refs/heads/main` gives the sha
  - `git:<sha>`: download `<gh>/<repo>/archive/<sha>.tar.gz` and extract only `<top>/sbx-base/` (O2)
  - `file:<path>`: copy the regular files directly in `<path>/sbx-base/`; `<path>` must be a git work tree: else `file source <path> is not a git work tree`, exit 1
- SY-04 The hidden environment variable `SBXCTR_GITHUB_URL` replaces `<gh>` (tests only; not in help, completion, README, or INSTRUCTIONS)
- SY-05 A failed download or `ls-remote` dies `cannot fetch <what> from <url>`, exit 1; `curl` runs with `-fsSL`
- SY-06 Every fetch builds the new snapshot in a temp folder inside `<root>`, verifies it (MF-05), writes `MANIFEST`, sets the modes of LY-06, and only then replaces `sbx-base/` (rename of the old folder, rename of the new one, removal of the old one); an error leaves `sbx-base/` as it was
  - a base file that cannot be copied into the temp folder dies `cannot copy <f> from <folder>`, exit 1 (also in `init`)

## SH – shadows

- SH-01 `SHADOWS` format (D16):

  ```text
  # sbxctr shadows
  <f>	<resolved source>	<40-hex commit>[-dirty]	<sha256 of the ancestor>
  ```

  - one record per shadowed file, sorted by name; the source and commit come from `MANIFEST` at shadow time
- SH-02 `shadow <f>` (D15)
  - `<f>` must be a base file name (no `/`, not reserved): else `'<f>' is not a base file; see 'ls <root>/sbx-base'`, exit 1
  - `sbx-local/<f>` exists: `sbx-local/<f> exists; edit it, or use --ack after an update`, exit 1
    - without a `SHADOWS` record for `<f>` the text is that of SH-06 instead (`sbx-local/<f> overrides the base without a SHADOWS record; remove it, or move it away, run '<RUN> shadow <f>', and copy your changes back`), also when `config mounts` runs SH-02 (SH-07)
  - copies `sbx-base/<f>` to `sbx-local/<f>` (mode `0644`) and to `sbx-local/.ancestor/<f>`, writes the `SHADOWS` record, prints `<PROG>: shadowed <f>: edit sbx-local/<f>`
  - a leftover record or ancestor for `<f>` is replaced
- SH-03 `shadow --ack <f>` (O7) needs a record for `<f>`: else `<f> is not shadowed`, exit 1
  - with a base file: copies the current `sbx-base/<f>` to `.ancestor/<f>` and rewrites the record; the local file is not touched; prints `<PROG>: acknowledged <f> at <version>`
  - without a base file (removed upstream): removes the record and the ancestor; `sbx-local/<f>` stays as an extra file; prints `<PROG>: <f> is no longer in the base; sbx-local/<f> is now an extra file`
- SH-04 A shadow is stale when its ancestor sha256 differs from the current `sbx-base/<f>`, or `sbx-base/<f>` no longer exists (D17)
- SH-05 A record whose `sbx-local/<f>` is missing is ignored by `up` and the stale check; `config validate` warns `SHADOWS lists <f>, but sbx-local/<f> is missing; the base file applies`
- SH-06 Untracked files in `sbx-local/` (O6)
  - a top-level regular file with the name of a base file and no record is an error in `config validate`: `sbx-local/<f> overrides the base without a SHADOWS record; remove it, or move it away, run '<RUN> shadow <f>', and copy your changes back`
  - `up` refuses the same case with the same text, exit 1 (an untracked override would never be reported as stale)
  - other files and folders are extra files and are allowed
- SH-07 `config mounts` writes `sbx-local/compose.mounts.yaml`; when the file has no record, it runs SH-02 first (F6)
  - `--force` regenerates from `sbx-base/compose.mounts.yaml` and keeps a backup of the old local file (v6 behavior)

## DF – `diff <f>` (D18, O8)

- DF-01 Needs a record for `<f>` and the files `sbx-local/<f>` and `sbx-local/.ancestor/<f>`: else `<f> is not shadowed`, exit 1
- DF-02 Runs `git merge-file -p --diff3 -L sbx-local/<f> -L ancestor -L sbx-base/<f> sbx-local/<f> sbx-local/.ancestor/<f> sbx-base/<f>` and prints the result to stdout
  - a removed base file compares as an empty file
- DF-03 Exit 0 when the merge is clean, 1 when it has conflicts; a `git merge-file` error (status above 127) dies `git merge-file failed for <f>`, exit 1
- DF-04 It reads only local files, so it works offline and for `-dirty` sources

## ST – stale shadows on `up` (D19, O5)

- ST-01 The key `stale_shadow` takes `refuse` (default) or `warn`; any other value: `stale_shadow '<v>' is invalid; use refuse or warn`, exit 1
- ST-02 `up` checks the shadows after the settings checks and before any compose command
  - `refuse`: prints `<PROG>: stale shadow: <f> (base changed since the shadow)` per file, then `run '<RUN> diff <f>', merge into sbx-local/<f>, then '<RUN> shadow --ack <f>'; or set stale_shadow = "warn"`, exit 1
  - `warn`: prints `warning: stale shadow: <f>; see '<RUN> diff <f>'` per file and continues
- ST-03 `update` never refuses for stale shadows; it lists the shadows that became stale and exits 0 (O5)
- ST-04 `--unsafe` does not skip the stale check

## IV – invariant checks (D20)

- IV-01 `up` and `config validate` run `docker-compose config --format json` with the effective `COMPOSE_FILE` and the exported variables, and check with `jq`:
  - `services.agent.network_mode` is `none`
  - `services.agent.cap_drop` contains `ALL`
  - no `services.agent.volumes[]` entry of type `bind` has a source inside `<root>/sbx-base` or `<root>/sbx-local` (the folder itself included; compared after `realpath`)
    - nor a source that contains either folder or `<root>/sbxctr.toml`, or equals `<root>/sbxctr.toml` (for example `..`, `<root>`, or `/`)
    - nor a source inside or containing the user config folder `${XDG_CONFIG_HOME:-$HOME/.config}/sbxctr`, or one that equals or contains the user config file (both compared after `realpath -m`, as they may not exist), because the user config holds the same keys as `sbxctr.toml`
  - `read_only` is not checked (D7)
- IV-02 Each failed check prints `<PROG>: invariant: <text>`:
  - `agent network_mode is '<v>', not none`
  - `agent cap_drop does not contain ALL`
  - `agent mounts <source>, which contains or is inside sbx-base/, sbx-local/, sbxctr.toml, or the sbxctr user config`
- IV-03 `up` refuses on any failure, exit 1, with the last line `refusing to start; fix the compose files or pass --unsafe`
- IV-04 `up --unsafe` prints the failures as warnings, `warning: --unsafe: starting despite failed invariant checks`, and continues
- IV-05 A failing `docker-compose config` dies `docker-compose config failed; run it with COMPOSE_FILE set to see why`, exit 1 (`validate`: error line)
- IV-06 With the broker off, `up` and `validate` export the broker placeholders as `stop` does, so the check never needs broker settings

## IM – images

- IM-01 The image variables are `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, and `SBX_BROKER_IMAGE` (F8); `AGENT_IMAGE`, `SQUID_IMAGE`, and `BROKER_IMAGE` are gone (O9)
- IM-02 `sbx-base/compose.yaml` and `compose.broker.yaml` reference the floating major through a default (D23): `${SBX_AGENT_IMAGE:-ghcr.io/bugrasan/sbx-agent:1}`, `${SBX_PROXY_IMAGE:-ghcr.io/bugrasan/sbx-proxy:1}`, `${SBX_BROKER_IMAGE:-ghcr.io/bugrasan/sbx-broker:1}`
  - the `socket` service keeps `docker.io/library/debian:trixie-slim`
  - no compose file has a `build:` section (F9)
- IM-03 Precedence per image, first match wins (F8, O32, O35):
  1. the variable set in the environment of `sbxctr` (not empty)
  2. the image's record in `sbx-local/IMAGES.lock`
  3. with `images = "local"`: the local tag of BI-02, when that image is local (BI-01)
  4. the default in `compose.yaml` (the variable stays unset)
- IM-04 `IMAGES.lock` format (D25):

  ```text
  # sbxctr image lock
  SBX_AGENT_IMAGE	<repo>@sha256:<64 hex>
  ```

  - only the three image variables; the `socket` image is never locked
- IM-05 `images lock` writes `IMAGES.lock` for every image that IM-03 resolves through step 4, or through step 1 to a non-`localhost/` reference
  - the reference comes from `docker-compose config --format json` (`services.<svc>.image`; the broker from `compose.broker.yaml` also with the broker off)
  - each reference is pulled with `podman pull` and resolved with `podman image inspect --format '{{.Digest}}'`; the record is `<repo>@<digest>`, where `<repo>` is the reference without its tag
  - `IMAGES.lock` exists: `sbx-local/IMAGES.lock exists; run '<RUN> images update'`, exit 1
  - prints one line `<PROG>: locked <VAR> <repo>@<short digest>` per record
- IM-06 `images update` needs `IMAGES.lock` (`sbx-local/IMAGES.lock missing; run '<RUN> images lock'`, exit 1), resolves as IM-05 with the lock ignored, rewrites the file, and prints `<PROG>: <VAR> <old short> -> <new short>` or `<PROG>: <VAR> unchanged`
- IM-07 `up` exports the variables resolved by IM-03 before any compose command (D25)

## BI – local builds

- BI-01 An image is local when one of these holds, checked in this order (O35):
  1. `sbx-local/images/<image>/Dockerfile` exists (custom image, D26 as changed by AD-64); build context `sbx-local/images/<image>/`
  2. `base_source` is `file:<path>`; build context `<path>`, Dockerfile `<path>/images/<image>/Dockerfile` (O10, O17)
  - `<image>` is `agent`, `proxy`, or `broker`
- BI-02 The local tag is `localhost/sbx-<image>:<name>-<version>` (O31)
  - `<version>` is the first line of `VERSION` in the folder of the Dockerfile; without that file it is `custom`
  - so two projects on one machine never share a local image
- BI-03 `build` builds every local image with `podman build -t <tag> -f <Dockerfile> <context>`
  - agent build arguments: `AGENT_UID`, `AGENT_GID`, and `BASE_IMAGE` when the key `base_image` is set (O33)
  - the broker image is built only when the broker is on
  - no local image: `build: nothing to build: base_source is not file: and sbx-local/images/ has no Dockerfile`, exit 2 (DF9)
  - with `images = "published"` it ends with `<PROG>: note: images = "published"; set images = "local" to use these builds`
- BI-04 `up --build` runs BI-03 first; with no local image it is the usage error of BI-03, exit 2
- BI-05 `up` with `images = "local"` and a local image whose tag does not exist (`podman image exists`): `local image <tag> missing; run '<RUN> build'`, exit 1
- BI-06 `images/agent/Dockerfile` starts with `ARG BASE_IMAGE=ghcr.io/bugrasan/devcontainer-base-ai/base:latest` and `FROM ${BASE_IMAGE}`
- BI-07 The key `images` takes `published` (default) or `local`; any other value: `images '<v>' is invalid; use published or local`, exit 1
  - `down`, `stop`, and `ps` do not check the value; an invalid one counts as `published` there

## CM – commands

- CM-01 Every project command finds `<root>` by walking up (unchanged) and runs from `<root>`; the project holds no `sbxctr.sh` copy, so the project-copy version warning is gone
- CM-02 `load_context` needs `sbx-base/` with `MANIFEST`: else `<root>/sbx-base missing; run '<RUN> update'` or `<root>/sbx-base/MANIFEST missing; run '<RUN> update'`, exit 1
- CM-03 New top-level commands and a new group:
  - `shadow [--ack] <f>` (SH-02, SH-03)
  - `diff <f>` (DF-*)
  - `images lock`, `images update` (IM-05, IM-06); `images` alone prints the group help
- CM-04 `up` gets `--unsafe` (IV-04)
- CM-05 `update [--dry-run]` (F2)
  - fetches from `base_source` as SY-06 and replaces `sbx-base/`
    - it holds the project lock of CMD-33 (`docs/spec-gh-token-broker.md`) from before the fetch until the swap is done, so a held lock fails `update` with the CMD-33 message and changes nothing; `--dry-run` takes no lock, and `--rebuild` releases it for `pm down` and takes it again for the swap
    - first it compares the current `sbx-base/` with its `MANIFEST` hashes and prints one warning per edited, missing, or extra file, in name order, and continues:
      - edited: `warning: sbx-base/<f> was edited; update replaces it; to keep the edits, copy the file away, run update, then '<PROG> shadow <f>' and reapply them` (a `shadow` before `update` would record the edited file as the ancestor)
      - missing: `warning: sbx-base/<f> is missing; update restores it`
      - extra: `warning: sbx-base/<f> is not in MANIFEST; update removes it`
  - same `commit` and the same `file` records as before: prints `<PROG>: sbx-base is up to date (<version>)`
  - else prints `<PROG>: updated sbx-base: <old version> -> <new version>`, then `changed:` with one line `  <f>` per added, removed, or changed base file (suffix `   [added]`, `   [removed]`), then every shadow that is stale against the new base (SH-04) as `stale shadows:` and `  <f>   (run '<RUN> diff <f>')`
  - `--dry-run` fetches into the temp folder, prints the same lines with `would update` for `updated`, and writes nothing
  - hidden `--rebuild` (UP-09 of `docs/spec-cli.md`) runs `pm down`, then `build` when an image is local, then `docker-compose pull` for the services whose image is not local, then `pm up`
    - before the lock it checks `primary` (WS-02), `broker`, `images` (BI-07), and `stale_shadow` (ST-01) as `up` does; a failure is exit 1 with no change
    - `pm down` runs after the fetch and before the swap, with the old compose files, so that a service the new base removes or renames goes down too; a failing `pm down` is exit 1 and leaves `sbx-base/` as it was
    - with `stale_shadow = "refuse"` and a shadow that is stale against the new base, it updates and prints as without `--rebuild`, then prints the lines of ST-02 and exits 1 without `pm down`
    - it builds only the local images that IM-03 selects, not every image of BI-03
    - an image is local when IM-03 resolves it through step 3, as for `up`: `images = "local"`, BI-01 holds, and neither the environment nor `IMAGES.lock` sets it; with `images = "published"` and a `file:` source it builds nothing and pulls `agent` and `proxy` (and `broker` with the broker on)
    - a service whose image the caller set in the environment to a `localhost/` reference is neither built nor pulled, as `images lock` skips it
- CM-06 `init` (F1) is specified in `docs/spec-cli.md`, IN-*
- CM-07 `test` runs the effective `acceptance.sh` (RS-02) with `bash`
  - `AT-L2-source` compares the source of the agent's `/workspaces` mount, as `ENGINE inspect` (default `podman`) reports it, with the physical path of `<root>/mnt-workspaces`
- CM-08 `config policy` is removed (O19); `config show` lists, after the project file line, one line per base file: `<f>:` followed by `sbx-local/<f>   [shadow]`, `sbx-local/<f>   [shadow, stale]`, `sbx-local/<f>   [override, untracked]`, or `sbx-base/<f>`; and the line `base:` with `<version> (<source>, <short>)`
- CM-09 `config validate` (F3), project part, in this order; each problem is one `<PROG>: error: <text>` line on stderr, warnings stay warnings, and the exit status is 1 when any error was printed:
  1. `MANIFEST` format (MF-02), then each `file` record against `sbx-base/`: `sbx-base/<f> was edited (hash differs from MANIFEST)`, `sbx-base/<f> missing`, `sbx-base/<f> is not in MANIFEST`
  2. `SHADOWS` against `.ancestor/`: `SHADOWS lists <f>, but sbx-local/.ancestor/<f> is missing`, `sbx-local/.ancestor/<f> does not match its SHADOWS hash`; and SH-05, SH-06
  3. stale shadows as warnings (`warning: stale shadow: <f>; see '<RUN> diff <f>'`)
  4. keys `base_source`, `primary`, `stale_shadow`, `images`, and the `primary` folder (WS-02)
  5. mounts (v6 checks on the effective `compose.mounts.yaml` and `mnt-home/`), then WS-04
  6. the start check (CF-56 of `docs/spec-cli.md`), then IV-01
  - success of steps 1–5 prints `<PROG>: local files OK (<n> mounts, <k> shadows)` on stdout
- CM-10 `doctor` adds `curl`, `tar`, `sha256sum`, and `jq` to the required tools, and warns when the host Git is older than 2.48 (`worktree.useRelativePaths` needs 2.48)

## RL – releases and images in CI

- RL-01 `release.yaml` runs on a pushed tag `v*`; it fails unless the tag matches `^v[0-9]+$` and equals `v` plus the `VERSION` of `sbxctr.sh`
- RL-02 It writes `sbx-base/MANIFEST` with `.github/scripts/base-manifest.sh <dir> <version> <commit>` and packs `sbx-base-<tag>.tar.gz` with the top folder `sbx-base/` (F7)
  - the script fails, exit 1, with `base-manifest.sh: <f> is a reserved name (LY-04)` when `<dir>` holds a regular file named `SHADOWS`, `IMAGES.lock`, `.ancestor`, or `images`; an existing `MANIFEST` is its own output and is replaced, never listed
- RL-03 It creates the GitHub release `<tag>` with the assets `sbx-base-<tag>.tar.gz` and `sbxctr.sh` (O11, DF5); integrity rests on TLS and the `MANIFEST` hashes (DF1)
- RL-04 `images.yaml` builds `agent`, `proxy`, and `broker` from the repo root with `-f images/<image>/Dockerfile` (O17), for `linux/amd64` and `linux/arm64` (O34)
- RL-05 The files of an image: `images/<image>/**`; the agent also `images/broker/gh-token-client` (O17)
- RL-06 Triggers (O15, O36, D22):
  - `pull_request` and `push` to `main` with changes under `images/**`, `sbx-base/compose.yaml`, `sbx-base/compose.broker.yaml`, or the workflow: checks (RL-07), then build; push only on `push`
  - `schedule` weekly, Monday 03:17 UTC, and `workflow_dispatch`: checks (RL-07), then build every image with `--no-cache` and push
  - every run except `pull_request` checks the range from the head of the last successful run of the workflow on `main` (not a `pull_request` run) to its own head; without such a run, or when its commit is gone, from the parent of head
    - so a failed run, a pending run that GitHub replaced in the concurrency group, or a scheduled rebuild never publishes an image change that the checks did not pass, and a push builds every image that changed since the last successful run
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

## Not in scope

- Migration of v6 projects (withdrawn O1)
- Signing of release assets
- The `dk` (Docker) runtime stays a stub
