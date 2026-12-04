# Handover – `sbxctr pm show`

Purpose: start a future session that designs and implements `sbxctr pm show`.
Nothing is implemented yet.
Decisions D1–D6 are open: settle them with the user first, then write the spec (`docs/spec-cli.md`), then the tests, then the code.

Basis: this repo at the commit that adds this file; `sbxctr.sh` line numbers refer to that state.
Re-check them after any edit of `sbxctr.sh`.
No real Podman or docker-compose was available when this was researched, so engine output is taken from the cited upstream docs, not from a live run.
Claims marked "unverified" need a live check (section 8).

ID prefixes in this file:

- F – finding about the current code
- P – proposed content item of `pm show`
- A – argument or option
- E – error case
- D – open decision
- T – test case
- L – live check

## 1. Goal

`pm show` prints one read-only report of the sandbox of the current project:

- what is configured (compose model)
- what exists (images, containers, volume)
- whether the two match

Proposed scope for v1 (open for review):

- no options besides `-h`
- text output only
- exit 0 whenever the report prints, 1 when the report cannot be produced, 2 for usage errors
- desired state from `docker-compose config`, actual state from the `podman` CLI (like `exec`)
- never starts `podman.socket`

Gaps in the current sandbox: there is no healthcheck and there are no image labels, so "health" and "image template version" do not exist today (F5, F6).

## 2. Current behavior

### F1 – `pm show` and a top-level `show` do not exist

- `pm_main` (`sbxctr.sh:1106`) accepts only `build up ps stop start down proxy-restart test` (`sbxctr.sh:1115`)
- `main` (`sbxctr.sh:1955`) routes the same eight words as top-level shortcuts (`sbxctr.sh:1972`)
- `pm show` fails with `pm: unknown command 'show'`, exit 2 (`uerr`, `sbxctr.sh:1118`)

### F2 – every pm command, including the read-only `ps`, starts `podman.socket`

- `pm_exec` (`sbxctr.sh:1081`) calls `export_compose_env` (`sbxctr.sh:1038`) at line 1091; `findReferences` shows this is its only caller
- `export_compose_env` runs `systemctl --user start podman.socket` (`sbxctr.sh:1043`) and then sets `DOCKER_HOST` (`sbxctr.sh:1044`)
- Reusing `pm_exec` would make `show` change system state

### F3 – a failing socket start ends the command without an `sbxctr.sh:` message

- `set -euo pipefail` (`sbxctr.sh:20`) aborts on the failing `systemctl` call at `sbxctr.sh:1043`
- The user sees only the text of `systemctl`, exit 1
- "Engine down" is a core error case of `pm show` (E2)

### F4 – pm commands hard-fail before any engine call when a local file is missing

- `pm_exec` calls `require_local_files` (`sbxctr.sh:1086`, defined at `sbxctr.sh:655`), which dies at the first missing file: `local/<file> missing; create it with '<run> config policy'`
- `export_compose_env` dies when `XDG_RUNTIME_DIR` is unset (`sbxctr.sh:1039`)
- For `pm show` both are facts to report, not reasons to stop (E4, E5)

### F5 – no service has a healthcheck

- `Dockerfile.agent`, `Dockerfile.proxy`, `cfg-01-compose.yaml`, and `cfg-01-compose-podman.yaml` contain no `healthcheck`
- Liveness comes from `restart: unless-stopped` (`cfg-01-compose.yaml:69` proxy, `:101` agent) and the entrypoint exiting when a child process dies
- `State.Healthcheck.Status` is empty; `podman healthcheck run` fails for such containers ([podman-healthcheck-run](https://docs.podman.io/en/latest/markdown/podman-healthcheck-run.1.html))
- Usable signals without a compose change: `State.Status`, `State.StartedAt`, `RestartCount` ([podman-container-inspect](https://docs.podman.io/en/latest/markdown/podman-container-inspect.1.html)); a growing restart count means a crash loop

### F6 – images carry no version label

- `Dockerfile.agent` and `Dockerfile.proxy` have no `LABEL` line; the compose file sets no `build.labels`
- Image tags are fixed: `localhost/agent:1` (`cfg-01-compose.yaml:78`) and `localhost/squid:1` (`cfg-01-compose.yaml:51`), so the tag does not change when the sandbox repo changes
- Available without a change: image ID and `Created` time ([podman-image-inspect](https://docs.podman.io/en/latest/markdown/podman-image-inspect.1.html))
- "Template version" applies only to `local/squid.conf` and `local/compose.mounts.yaml` (`# sbxctr-template: N`, `TVERSION_RE` at `sbxctr.sh:46`, `file_version` at `sbxctr.sh:622`); `config show` marks them `[outdated]` (`local_mark`, `sbxctr.sh:673`–`677`)
- A possible later step: set `org.opencontainers.image.revision` at build time ([OCI annotations](https://github.com/opencontainers/image-spec/blob/main/annotations.md)); see D4

### F7 – two engine paths exist

- `pm` commands use `docker-compose` over the socket: `DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock` (`sbxctr.sh:1044`)
- `exec_main` calls `podman exec` directly (`sbxctr.sh:1852`); `proxy_restart` (`sbxctr.sh:1047`) calls `podman run` directly, then `docker-compose restart`
- Both reach the same rootless storage; that the podman CLI works while the socket is stopped follows from `exec` and is unverified on a live host

### F8 – the pm command list is repeated in many places

- `group_cmds` (`sbxctr.sh:374`–`378`) has one caller, `help_main` (`sbxctr.sh:393`)
- The same words are hard-coded in these places (all in `sbxctr.sh`, grep for `proxy-restart`):
  - short help (`:87`) and `pm_help` (`:123`)
  - `cmd_info` (`:245`–`256`)
  - `help_main` (`:398`–`399`)
  - `pm_exec` (`:1094`–`1103`) and `pm_main` (`:1115`)
  - completion (`:1562`, `:1602`, `:1608`, `:1610`, `:1637`, `:1641`)
  - `main` (`:1972`)
- Tests that list them: `tests/sbxctr-completion.bats` (`WORD1`, line 46), `tests/sbxctr-help.bats` (grep for `proxy-restart`)
- Adding `show` touches every list; the test of CO-07 (`docs/spec-cli.md:586`) catches a miss

### F9 – the spec rules out `status`, `doctor`, `logs`, and `--json`

- `docs/spec-cli.md:775` ("Not in scope") lists them
- `pm show` must not turn into `doctor` (fixes, network probes) or `logs`

### F10 – compose records what it created

- docker-compose labels each container with `com.docker.compose.project`, `.service`, `.config-hash`, `.project.config_files`, and `.image` ([compose labels.go](https://raw.githubusercontent.com/docker/compose/main/pkg/api/labels.go))
- `docker-compose config --hash` prints the current hash per service ([docker compose config](https://docs.docker.com/reference/cli/docker/compose/config/))
- Comparing both would show "container out of date; run `pm up`" without parsing mounts by hand
- That Podman's compat API keeps these labels is unverified (L1)

## 3. Proposed content

Order follows the user's questions: which project, can I reach the engine, is it built, is it running, is it current.
`<n>` is the project name (`NAME`, exported as `SBXI_NAME`).

| ID | Item | Source and command | v1? |
| --- | --- | --- | --- |
| P1 | Project name and folders | `NAME`, `PROJECT_DIR`, `SBX_DIR` from `load_context` (`sbxctr.sh:466`–`484`); repo `<project>/<n>` and `<project>/worktrees` with `[missing]` marks, like `require_project_dirs` (`sbxctr.sh:1033`–`1036`) | yes |
| P2 | Runtime | `setting runtime podman`, as in `run_runtime` (`sbxctr.sh:1781`–`1790`) | yes |
| P3 | Engine | `podman info --format '{{.Version.Version}} {{.Host.Security.Rootless}} {{.Host.RemoteSocket.Path}}'` ([podman-info](https://docs.podman.io/en/latest/markdown/podman-info.1.html)) | yes |
| P4 | API socket | `systemctl --user is-active podman.socket` (never `start`) and the path `$XDG_RUNTIME_DIR/podman/podman.sock` | yes |
| P5 | Compose tool | `docker-compose version --short` (flag unverified on the standalone binary; fall back to the first line of `docker-compose version`) | yes |
| P6 | Compose files | the three `COMPOSE_FILE` entries (`sbxctr.sh:1042`) with `[missing]` marks | yes |
| P7 | Images | names from `docker-compose config --images`; per image `podman image inspect --format '{{.Id}} {{.Created}}' <image>`; `not built` when inspect fails | yes |
| P8 | Image freshness | `podman container inspect --format '{{.Image}}' <n>.<svc>` against the current ID of the tag; a difference means "image rebuilt; run `pm up`" | yes |
| P9 | Containers | per service (`socket-owner`, `proxy`, `agent`): `podman container inspect --format '{{.State.Status}}\|{{.State.StartedAt}}\|{{.State.ExitCode}}\|{{.RestartCount}}' <n>.<svc>`; `socket-owner` exited with 0 is normal (`restart: "no"`, `cfg-01-compose.yaml:43`) | yes |
| P10 | Config drift | label `com.docker.compose.config-hash` of the container against `docker-compose config --hash <svc>` (F10) | later (D5) |
| P11 | Egress bridge | `podman exec <n>.agent test -S /run/egress/http.sock`, only when the agent runs | yes |
| P12 | Allowlist file | `local/squid.conf`, template version (`file_version`), mtime; "changed after proxy start" when mtime is later than `State.StartedAt` of `<n>.proxy`, with hint `pm proxy-restart` | yes |
| P13 | Allowlist loaded | `podman exec <n>.proxy sha256sum /config/squid.conf` against `sha256sum local/squid.conf`; a mismatch means a stale single-file bind mount ([moby/moby#15793](https://github.com/moby/moby/issues/15793); Podman behavior unverified) | later (D5) |
| P14 | Home mounts | entries of `local/compose.mounts.yaml` via `parse_mounts_file` (`sbxctr.sh:517`), each with `[missing]` when the source is gone | yes |
| P15 | Mounts in effect | `podman container inspect --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' <n>.agent`; mark P14 entries that are not mounted | yes (diff against P14) |
| P16 | Volume | `podman volume inspect --format '{{.Name}} {{.CreatedAt}} {{.MountCount}}' <n>_egress` ([podman-volume-inspect](https://docs.podman.io/en/latest/markdown/podman-volume-inspect.1.html)); exact name unverified (L2) | yes |
| P17 | Agent Git version | `podman exec <n>.agent git --version`, the check of `check_agent_git` (`sbxctr.sh:1067`–`1078`) | Git only |

Not proposed:

- network test from the agent: that is `pm test` (`run_acceptance`, `sbxctr.sh:1056`) and would make `show` slow
- Squid log lines or denied hosts: `logs` is out of scope (F9)
- image layer sizes, capabilities, namespaces: no user decision depends on them
- config keys and `[outdated]` marks: `config show` already prints them

### Example (text, v1)

Versions and times are examples, not live output.

```text
project:     demo   /home/u/code/_demo
repo:        /home/u/code/_demo/demo
worktrees:   /home/u/code/_demo/worktrees
runtime:     podman (podman 5.4.2, rootless)
socket:      active   /run/user/1000/podman/podman.sock
compose:     docker-compose 2.39.1
files:       cfg-01-compose.yaml, cfg-01-compose-podman.yaml, local/compose.mounts.yaml

IMAGE                                 BUILT                 USED BY
localhost/agent:1                     2026-11-30 11:52 UTC  agent (current)
localhost/squid:1                     2026-11-30 11:50 UTC  proxy (rebuilt; run 'pm up')
docker.io/library/debian:trixie-slim  2026-11-20 08:01 UTC  socket-owner (current)

SERVICE       CONTAINER          STATE       UP     RESTARTS
socket-owner  demo.socket-owner  exited (0)  –      0
proxy         demo.proxy         running     2h13m  0
agent         demo.agent         running     2h13m  0

egress:      /run/egress/http.sock present in agent   volume demo_egress
allowlist:   local/squid.conf (template 2), changed after proxy start; run 'pm proxy-restart'
mounts:      2 in local/compose.mounts.yaml, 2 mounted
git:         agent has git 2.53.0
```

Hints use the existing wording ("run 'pm up'"); `show` never runs them.

## 4. Arguments

| ID | Argument | Meaning | Proposal |
| --- | --- | --- | --- |
| A1 | `-h`, `--help` | help | yes (OP-06) |
| A2 | `--service agent\|proxy\|socket-owner` | limit P8, P9, P11–P17 to one service | not in v1 (D6); `exec` already uses `--service` (EX-02) |
| A3 | `--format text\|json`, `--json` | machine output | no: `--json` is out of scope (F9); users can call `podman inspect` or `docker-compose ps --format json` |
| A4 | `--section <name>` | print one block | no: about 20 lines of output |
| A5 | `--quick` | skip the `podman exec` probes (P11, P13, P17) | maybe, only if the probes prove slow on a live host |
| A6 | operands | none | `pm show foo` fails with `pm show: unexpected argument 'foo'` (OP-10) |

## 5. Error cases and exit codes

General rule: `show` reports state, and a state is not an error.
It exits 1 only when it cannot produce the report.

| ID | Case | Detection | Output | Exit |
| --- | --- | --- | --- | --- |
| E1 | Not in a project | `find_root` (`sbxctr.sh:443`) | the message of ER-07 | 1 |
| E2 | `podman` missing or engine unreachable | `command -v podman`; `podman info` fails | project block (P1, P2) first, then `sbxctr.sh: podman not found` or `sbxctr.sh: cannot reach podman: <first stderr line>` | 1 |
| E3 | `docker-compose` missing | `command -v docker-compose` | report without P5, P10; image names fall back to the compose defaults (`cfg-01-compose.yaml:35`, `:51`, `:78`); warning `docker-compose not found` | 0 |
| E4 | Local file missing (F4) | `[ -f local/... ]` | `[missing]` mark plus hint `config policy`; P12–P15 skipped | 0 |
| E5 | `XDG_RUNTIME_DIR` unset (F4) | `[ -n ... ]` | `socket: unknown (XDG_RUNTIME_DIR is not set)` | 0 |
| E6 | Socket inactive | `systemctl --user is-active` fails | `socket: inactive; pm commands start it` | 0 |
| E7 | Image not built | `podman image inspect` fails | `not built; run 'pm build'` | 0 |
| E8 | Never started | `podman container inspect <n>.<svc>` fails | `no container; run 'pm up'` | 0 |
| E9 | Stopped or crash loop | `State.Status` is `exited` or `RestartCount` > 0 | state and count; proxy exited: hint `podman logs <n>.proxy` (`INSTRUCTIONS.md:482`) | 0 |
| E10 | `runtime = docker` | `setting runtime` | still reports Podman (it is the `pm` group); one line notes that top-level commands use docker | 0 |
| E11 | Usage error | `parse_opts` (`sbxctr.sh:284`) | ER-01 | 2 |

D1 asks whether a non-running sandbox should give a non-zero exit.

## 6. Difference from `pm ps` and `config show`

| | `pm ps` | `config show` | `pm show` (proposed) |
| --- | --- | --- | --- |
| Question | which containers exist? | which config values apply, and from where? | is my sandbox built, running, and current? |
| Source | `docker-compose ps -a` (`sbxctr.sh:1097`) | TOML files and environment | compose model and podman inspect |
| Engine needed | yes, via socket | no | podman CLI, no socket |
| Side effects | starts `podman.socket` (F2) | none | none |
| Missing local file | exit 1 (F4) | `[missing]` mark | `[missing]` mark, exit 0 |

- `pm ps` keeps its role: the raw compose view
- `config show` keeps its role and CF-14 (no mounts, no repo); `pm show` takes over the runtime view that CF-14 removed

## 7. Implementation notes

- Add a function `pm_show`, dispatched in `pm_main` before `pm_exec`; it must not call `pm_exec`, `export_compose_env`, or `require_local_files` (F2, F4)
- Call `load_config` and `load_context` like `pm_exec` (`sbxctr.sh:1083`–`1084`), so the project checks of CF-06 stay the same
- Guard every `podman` call with `2>/dev/null` and `|| ...`: `set -e` (`sbxctr.sh:20`) would otherwise end the report at the first missing container (same failure mode as F3)
- `docker-compose config` needs `SBXI_NAME` and `COMPOSE_FILE` (`cfg-01-compose.yaml:7`); set them like `export_compose_env` (`sbxctr.sh:1041`–`1042`) but skip `systemctl`; that `config` needs no engine connection is unverified (L4)
- `podman container inspect` accepts several names but may fail as a whole when one is missing (unverified); a per-name loop is simpler
- Container names are `${SBXI_NAME}.<service>` (`cfg-01-compose.yaml:36`, `:50`, `:77`), the same rule as EX-06
- Update every list of F8, the help texts, completion (CO-07), README, INSTRUCTIONS (section 7 table), CHANGELOG, and IM-02 in `docs/spec-cli.md`

## 8. Test strategy (fake podman)

Base: `setup_fixture` (`tests/sbxctr-helpers.bash:29`) and `write_stubs` (`tests/sbxctr-helpers.bash:133`); new tests go to `tests/sbxctr.bats` next to the `pm` tests.

Stub changes:

- today `podman` logs its call and exits `$PODMAN_RC` (stub in `write_stubs`); `show` needs answers
- proposed: a table-driven stub that prints `$TMP/podman.d/<subcommand>-<name>` (for example `container-inspect-demo.agent`) and exits 125 when the file is missing; `podman info` reads `$TMP/podman.d/info`
- `systemctl` stub answers `is-active` from `$SYSTEMCTL_ACTIVE` (default `active`, exit 0)
- `docker-compose` stub answers `config --images` and `config --hash` from fixed text

Cases (each fails without the feature):

- T1 `pm show` with three running containers prints the project block and three service rows, exit 0
- T2 `pm show` never calls `systemctl --user start` (`log_lacks`, `sbxctr-helpers.bash:273`) and never calls compose `up`, `start`, `restart`, or `down`
- T3 `podman info` fails: exit 1, `cannot reach podman`, project block printed first (E2)
- T4 `podman` missing (`hide_command`, `sbxctr-helpers.bash:282`): `podman not found`, exit 1
- T5 image inspect fails: `not built; run 'pm build'`, exit 0 (E7)
- T6 container inspect fails: `no container; run 'pm up'`, exit 0 (E8)
- T7 `local/squid.conf` missing: `[missing]`, exit 0 (E4; contrast with F4)
- T8 `squid.conf` mtime after proxy `StartedAt`: hint `pm proxy-restart` (P12)
- T9 container image ID differs from tag ID: `rebuilt; run 'pm up'` (P8)
- T10 mounts file lists an entry that `.Mounts` lacks: marked not mounted (P15)
- T11 `pm show --bogus`: ER-01 two lines, exit 2; `pm show x`: `unexpected argument`; `pm show -h` works outside a project (OP-06)
- T12 completion and help list `show` under `pm` (extend `tests/sbxctr-completion.bats`, `WORD1` at line 46, and the help tests)
- T13 `RestartCount` 3 on proxy: shown, exit still 0 (E9)

Live checks (manual, before the spec is final):

- L1 the labels of F10 survive Podman's compat API
- L2 exact volume name of P16
- L3 stale single-file bind mount of P13 on rootless Podman
- L4 `docker-compose config` works with the socket stopped

## 9. Open decisions

Settle each with the user before writing the spec.
Defaults are proposals, not decisions.

- D1 Exit code for "sandbox not running"
  - default: 0 (state is not an error; matches `pm ps`)
  - alternative: 1 for scripts that ask "is it up?"
  - a third code (3) would break "Exit codes: 0 ok, 1 error, 2 usage" printed in every help (`sbxctr.sh:103`, `:130`, `:166`, `:269`)
- D2 Top-level shortcut `show`
  - default: no (`sbxctr show` next to `sbxctr config show` is ambiguous; TL-02 forwards shortcuts by runtime)
  - alternative: yes, as the ninth shortcut
- D3 `dk show` stub
  - default: nothing extra (`dk` already dies for every command, IM-03)
- D4 Image provenance labels (F6)
  - default: not in v1
  - alternative: add `org.opencontainers.image.revision` via `build.labels` in the same change
- D5 P10 (config-hash drift) and P13 (loaded allowlist hash)
  - default: later, after L1 and L3
  - alternative: include in v1 now
- D6 `--service` (A2)
  - default: not in v1
  - alternative: add now, reusing the EX-02 wording

## 10. Spec rules referenced

All in `docs/spec-cli.md`:

- OP-06 `-h` anywhere before `--` prints help, exit 0 (line 53)
- OP-10 operand on a command without operands: usage error (line 60)
- ER-01 usage errors, exit 2 (line 72)
- ER-07 missing project, exit 1 (line 94)
- TL-02 shortcuts forward by runtime (line 328)
- CF-06 project lookup (line 343)
- CF-14 `config show` content (line 393)
- CO-07 completion word lists (line 586)
- EX-02 `--service` of `exec` (line 634)
- EX-06 container name `<name>.<service>` (line 641)
- IM-02 `pm` behavior unchanged (line 688)
- IM-03 `dk` stub (line 691)
- "Not in scope" (line 773)

## 11. External sources

- podman container inspect – https://docs.podman.io/en/latest/markdown/podman-container-inspect.1.html
- podman image inspect – https://docs.podman.io/en/latest/markdown/podman-image-inspect.1.html
- podman volume inspect – https://docs.podman.io/en/latest/markdown/podman-volume-inspect.1.html
- podman info – https://docs.podman.io/en/latest/markdown/podman-info.1.html
- podman healthcheck run – https://docs.podman.io/en/latest/markdown/podman-healthcheck-run.1.html
- docker compose config – https://docs.docker.com/reference/cli/docker/compose/config/
- compose labels – https://raw.githubusercontent.com/docker/compose/main/pkg/api/labels.go
- OCI annotations – https://github.com/opencontainers/image-spec/blob/main/annotations.md
- file bind mount does not update – https://github.com/moby/moby/issues/15793 (Docker; Podman behavior unverified)
