# Plan: `update` asks before it changes anything, and images are locked by default

Status: draft, not implemented.
Scope: version 9 (`9-dev`), one pull request.

## Problem

- The compose files use the published images by their major tag, such as `sbx-proxy:1`, and `pull_policy` is `missing`; an image that exists on the machine is never replaced by a newer one
- `update` replaces `sbx-base/` but says nothing about images, so a project runs a new base with old images
- `up --build` without a `build` key answers `nothing to build` and does not say that the images are published ones
- `:1` follows `main`, so a project on an older base can get images made for a newer one
- `IMAGES.lock` is optional, and only the separate `images` commands write it

## Behavior

Rule: `update` changes files, `up` changes containers.

### `update`

| Command | Effect |
|---|---|
| `sbxctr update` | Check base and images, show all changes, ask once, then apply both |
| `sbxctr update --base` | Only `sbx-base/` |
| `sbxctr update --images` | Only `IMAGES.lock`, for the installed base; no fetch |
| `sbxctr update --dry-run` | The same report, no question, no change |
| `sbxctr update --yes`, `-y` | Apply without the question |

Sketch, wording not final:

```text
$ sbxctr update
 ! sbx-base/      Outdated    v8 -> main+599429c
 ! acceptance.sh  Changed
 ! proxy          Outdated    1.0.0 (2026-12-23) -> 1.1.0 (2026-12-25)
 ! broker         Rebuilt     1.0.2 (2026-12-25) -> 1.0.2 (2026-12-28)
 - agent          Up to date  1.0.0 (2026-12-23)

The next 'sbxctr up' downloads the new images and recreates: proxy, broker
Apply? [y/N]
```

- UQ-01 Nothing in the project changes before the answer; `n`, an empty answer, and end of input change nothing and exit 0
- UQ-02 Without changes there is no question, exit 0
- UQ-03 With changes, without a terminal on stdin, and without `--yes`: print the report, change nothing, name `--yes` in the hint, exit 1
- UQ-04 `--base --images` equals neither; `--yes` and `--dry-run` exclude each other (exit 2)
- UQ-05 The text above the question names the services the next `up` recreates
  - when the agent image, `compose.yaml`, `compose.podman.yaml`, or `compose.mounts.yaml` changes, it adds: `the agent may be recreated; its files outside the mounts are lost`
- UQ-06 Warnings about edited, missing, or extra files in `sbx-base/` come before the question
- UQ-07 The project lock is held until the answer, so `up` and `down` in another terminal fail with the existing lock message
- UQ-08 A failed image check (registry not reachable, tag not found, login needed) stops before the question, exit 1; the hint names `update --base`, which needs no registry
- UQ-09 `update --base` that leaves images behind says so and names `update --images`
- UQ-10 The hidden `--rebuild` keeps its steps after the question; it pulls the locked images

### Which image

- IL-01 Default images: the locked reference is `ghcr.io/bugrasan/sbx-<image>:<version>`, where `<version>` is the first line of `sbx-base/images/<image>/VERSION`
- IL-02 `image` set in `[agent]`, `[proxy]`, or `[broker]`: that reference is locked, for example `docker.io/library/debian:trixie`; the report shows digest and date, because the base has no version for it
- IL-03 Not locked, shown as `Skipped`: a service with `build`, a `localhost/` image, an image from an `SBX_<IMAGE>_IMAGE` variable, and an `image` that already has a digest
- IL-04 All three images are locked, also the broker while it is off, so turning it on needs no update
- IL-05 There is no `IMAGES` file in the base: digests and dates exist only after publishing, and a fixed base would never show a rebuild
- IL-06 There is no second place for overrides: `SHADOWS` and `IMAGES.lock` are written by `sbxctr` only

### `sbx-local/IMAGES.lock`

```text
# sbxctr image lock
SBX_PROXY_IMAGE	ghcr.io/bugrasan/sbx-proxy:1.1.0	ghcr.io/bugrasan/sbx-proxy@sha256:<64 hex>	2026-12-25
```

- LF-01 Four tab-separated fields: variable, reference, pinned image, build date
- LF-02 A file in the old form with three fields is malformed; the hint names `update --images`, which writes it again
- LF-03 It is written to a temp file and renamed; the base is swapped first, then the lock

### `up`

- UP-A1 `up` uses the locked digest; Compose downloads it only when it is missing, and recreates a service only when its image or its configuration changed
- UP-A2 Default image and the lock names another version than the base: warn, and still use the lock; the hint names `update --images`
- UP-A3 The `image` key changed since the lock: warn and use the new image without a digest, as today
- UP-A4 No lock: `up` keeps using `:1` as today, because another image name recreates the agent
- UP-A5 `up --build` and `build` without a `build` key say that the images are published ones, and the hint names `update`

### `init`

- IN-A1 `init` writes the lock right after it fetches the base
- IN-A2 A failed image check is a failed step: error line, the hint `sbxctr update --images`, and exit 1; the other steps continue
- IN-A3 `init --here` with an existing `sbx-base/` writes no lock, because containers may exist

### Existing projects

- EP-01 A project without a lock is never locked silently; `update` shows its images as `Not locked` and asks
- EP-02 The first lock recreates every service, also when the image is the same; the text of UQ-05 then applies to the agent

### Removed

- The commands `images lock`, `images update`, and the group `images`, without an alias
- `update` in a script without `--yes`

## Reading digest and date

`skopeo inspect` returns both without a download, for any registry, and becomes a required tool of `init` and `update`, but not of `update --base`.
`--override-os linux` and the architecture of the host are always passed, because macOS has no images of its own.

| Alternative | Why not |
|---|---|
| `docker-compose config --resolve-image-digests` | Asks the container engine; Podman 6.1.0 and older do not support that request ([5.7.0](https://raw.githubusercontent.com/containers/podman/v5.7.0/pkg/api/server/register_distribution.go), [6.2.0](https://raw.githubusercontent.com/containers/podman/v6.2.0/pkg/api/server/register_distribution.go)); gives no date |
| `podman manifest inspect` | Returns the digests per platform, not the digest of the tag |
| `podman pull` | Downloads the image before the question |
| `curl` | Needs our own registry login code |

## Checked before this plan

Tested on Linux with Podman 4.9.3, docker-compose 5.8.1, and skopeo 1.13.3:
- `skopeo inspect` returns the digest and the build date of the proxy image and of `debian:trixie-slim`; about 2 seconds for one image
- After a pull, Podman stores the same digest that `skopeo` reports for a multi-platform image
- `up` with a locked digest finds a stored image and does not recreate the container on the second run
- `up` with a locked digest that is not stored downloads it
- The same image, changed from tag to digest, recreates the container (EP-02)

Not verified:
- the same on macOS with a Podman machine, and on Podman 6
- whether `skopeo` on macOS finds a login made with `podman login`
- the runtime `docker`

## Open decision

- OD-1 Images of older versions get no weekly rebuild.
  CI rebuilds only the version named on `main`, so a project on the `v8` base stays on `sbx-proxy:1.0.0` without later fixes of the Debian packages.
  - Option A, recommended: accept it; the fix is to update the base, and the documentation says so
  - Option B: CI also rebuilds the versions of the latest release tag; more CI work, and safer for projects that stay on a release

## Work steps

Tests come first in each step.

1. Lock: format, reading, writing, references from `VERSION` (`read_lock`, `resolve_images`, `images_lock_main`)
2. Image check with `skopeo`; `doctor` and the install hints list the tool
3. `update`: options, report, question, order of the changes (`update_main`, `update_report`)
4. `init`: lock after the fetch (`init_fetch`)
5. `up`, `build`, and `config validate`: messages of UP-A2, UP-A3, and UP-A5
6. Remove the `images` group from commands, help, and completion
7. Hints: messages that restore a missing or edited `sbx-base/` name `update --base`, about 15 places
8. CI: `skopeo` in `.github/scripts/gh-test-deps.sh` for Linux and macOS
9. Documents:
   - `docs/spec-layout-v2.md` (IM-04 to IM-08, BI-04, BI-05, CM-05, and the hints) and `docs/spec-cli.md` (help, V7-14, OUT-10)
   - `docs/arch-decisions.md`: one new decision that supersedes AD-58 and names the reasons above
   - `docs/threat-model.md`: the registry check on the host, with `skopeo` and its logins
   - `docs/tech-debt.md`: TD-14 (a literal image in a shadowed `compose.yaml` stays unlocked)
   - `INSTRUCTIONS.md`, also the `awk` line that reads `IMAGES.lock` and expects three fields; `README.md`; `CHANGELOG.md`
10. `/code-review`, at most two rounds, then `gh-test` on all cells

## Acceptance criteria

- [ ] `n`, an empty answer, and Ctrl+C leave `sbx-base/` and `IMAGES.lock` byte for byte unchanged
- [ ] Without a terminal and without `--yes`, nothing changes, and the exit code is 1
- [ ] After `y`, `up` starts exactly the images of the lock, and a second `up` recreates nothing
- [ ] A rebuilt image with the same version is reported as `Rebuilt`
- [ ] A locked project on an older base never gets an image of a newer version
- [ ] `update --base` works without access to the image registry
- [ ] `init` creates a project with a lock; with an unreachable registry it exits 1 and names the command to repeat
- [ ] A project without a lock stays unlocked until the user agrees
- [ ] No help text, hint, or document names `images lock` or `images update`, except the changelog and superseded decisions

## Not in this plan

- Saving unmounted files of the agent: [issue #65](https://github.com/bugrasan/sandbox-container/issues/65)
- A guard that stops `up` or `down` when the agent has unsaved files
- Locking the image of the `socket` service, `debian:trixie-slim`
