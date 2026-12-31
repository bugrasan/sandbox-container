# Spec: GitHub token broker sidecar (phase A)

> **Version 10 only:** `sbxctr` 11 does not start the broker (AD-97). Isolation 13 removes this file and `images/broker/`.

Version 7 note: the broker switch is `[broker] enabled`, all broker keys live in the section `[broker]`, the `git_*` keys in `[agent]`, and `proxy_timeout` in `[proxy]`; there is no section fallback (`docs/spec-toml-config.md`, S13; AD-74).
This spec uses the version 8 names; messages say `[broker] enabled = "on"`.

- Status: v4 specification, 2026-12-02, branch `feat/gh-auth-token`, version `5-toml_conf_broker`
- Scope: phase A – rootless Podman on Linux and macOS, through docker-compose and `sbxctr.sh`
- Base: an earlier handover (not in this repo) with scripts SCR-01 to SCR-03; this file replaces it and is the only spec for the implementation
- Evidence rule: "tested" names a test in this repo or an observed run; everything else says "unverified"
- The lifecycle, health, live-check, revoke-grace, and naming changes in v4 are requirements, not claims that the current code implements them

IDs: BR (broker design), KEY (key custody), CFG (configuration), CMD (`sbxctr.sh` commands), PRX (proxy), AGT (agent image), MAC (macOS), TST (tests), DOC (documentation), LIM (limits), FUT (future work), OPEN (unsettled details).

## 1. Goal

- Agents get short-lived GitHub App installation tokens, limited to named repos and permissions
- The GitHub App's private key never enters the agent container, not even as a path
- Tokens refresh before their one-hour expiry; the broker attempts revocation on stop and at a maximum runtime
- git (HTTPS) and `gh` in the agent pick up the current token with no manual step
- The broker is opt-in for now (`[broker] enabled = "on"`); it becomes opt-out later (FUT-04)

## 2. Topology

```text
host: age -d key.age ──stdin──> docker-compose exec -T broker broker-load-key ──FIFO──> gh-app-token (memory only)

agent (network none) ── /run/egress/http.sock ────────> proxy :3128 (agent rules)  ──> internet
broker (network none) ─ /run/egress-broker/http.sock ─> proxy :3129 (broker rules) ──> api.github.com only
agent ── /run/broker/token.sock (read-only volume) ──> broker: current token, one per connection
```

- **BR-01** New service `broker`, one per compose project, container name `<name>.broker`, image `localhost/broker:1` built from `images/broker/Dockerfile`
- **BR-02** `network_mode: none`, like the agent; it reaches the proxy only through its own socket (handover DEC-11 and SVC-10: one socket and one Squid port per client, for separate logs and allowlists)
- **BR-03** Inside the broker, `socat TCP-LISTEN:3128,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:/run/egress-broker/http.sock` gives `curl` a local proxy; the broker sets `HTTPS_PROXY=http://127.0.0.1:3128`
- **BR-04** The broker serves the current token on `/run/broker/token.sock` (volume `broker-sock`); the agent mounts that volume read-only
- **BR-05** Hardening: user `10015:10015`, `read_only: true`, `tmpfs: [/tmp]`, `cap_drop: [ALL]`, `no-new-privileges:true`, `pids_limit: 64`, `init: true`, `stop_grace_period: 60s`, `restart: "no"` (fail closed: a stopped broker means no token)
- **BR-06** UID 10015 differs from the agent (1000) and Squid (13), so files and log lines on shared volumes stay attributable
- **BR-07** Health check: `broker-health` per BR-71; interval 2s, `start_period` 150s, retries 15; the agent `depends_on` `broker: condition: service_healthy`, and `sbxctr.sh` also checks `serving` before starting it (CMD-31)
- **BR-08** Stop order: compose stops the agent, then the broker, then the proxy, so the revoke call still has its proxy (compose stops in dependency order)

## 3. Key custody (phase A: T1)

- **KEY-01** At rest: an age-encrypted PEM file on the host, default `~/.config/sbxctr/gh-app.pem.age`, encrypted to a passphrase or to an `age-plugin-yubikey` identity
- **KEY-02** The key is decrypted on the host only, by `age -d`, which prompts on the host terminal (passphrase, or YubiKey PIN and touch)
- **KEY-03** Delivery: `age -d [-i <age_identity>] <gh_apps_key_file> | docker-compose exec -T broker broker-load-key`
- **KEY-04** In the broker, `broker-entrypoint` creates `/tmp/key/` (mode 0700) and a FIFO `/tmp/key/key.fifo` (mode 0600) before it starts `gh-app-token`; a FIFO stores no data on the filesystem
- **KEY-05** `gh-app-token` reads the FIFO once into the unexported shell variable `APP_KEY`, with a time limit `GH_APP_KEY_TIMEOUT` (default 120 s), then removes the FIFO and its folder
- **KEY-06** `gh-app-token` checks the key with `openssl pkey -noout -in <(printf '%s\n' "$APP_KEY")`; a missing, empty, or invalid key exits with 3 and no request
- **KEY-07** Signing: one function `sign()` runs `openssl dgst -sha256 -sign <(printf '%s\n' "$APP_KEY") -binary`; the key passes through a `/dev/fd` pipe, never a file (tested here with OpenSSL 3.5)
- **KEY-08** `APP_KEY` is never exported; the wrapped command (`timeout … socat …`) runs through `env -u …` and gets no key in its environment
- **KEY-09** The key never appears in a host file, a container file, an environment variable, a command line, `podman inspect`, or the Podman secret store; on the host it passes through the memory of `age`, `docker-compose`, and the Podman service (untested)
- **KEY-10** A new or recreated broker needs KEY-03; `up` and `start` do not reload a key into a broker in `minting` or `serving` (CMD-31)
- **KEY-11** Host mode stays: without `GH_APP_KEY_FIFO`, `gh-app-token` reads the file named by `GH_APP_KEY` into `APP_KEY` and signs the same way
- **KEY-12** Limits: process memory can be swapped (LIM-01); a process running as UID 10015 in the broker could read its memory (unverified under `no-new-privileges`)

## 4. Broker scripts (`images/broker/`)

Base: the earlier scripts SCR-01 v5 (`gh-app-token`), SCR-02 v3 (`gh-token-client`), and SCR-03 v3 (`broker-entrypoint`), tested against a mock GitHub API.
The read-only originals are in `/workspaces/sandbox-container/gh-auth-token/` (never commit that folder).

### 4.1 `images/broker/gh-app-token` (bash; image path `/usr/local/bin/gh-app-token`)

Keep every behavior of SCR-01 v5, and change:

- **BR-10** `load_key()` per KEY-05, KEY-06, KEY-11; called once by `installations`, `mint`, and `run` before the first signature; `revoke` and `credential` need no key
- **BR-11** `jwt()` uses `sign()` (KEY-07) instead of `-sign "$GH_APP_KEY"`
- **BR-12** Environment: `GH_APP_KEY_FIFO` (FIFO path), `GH_APP_KEY_TIMEOUT` (seconds, default 120), `GH_APP_KEY` (file path, host mode); `GH_APP_KEY_FIFO` wins when both are set
- **BR-13** The wrapped command loses `GH_APP_KEY`, `GH_APP_KEY_FIFO`, `GH_APP_KEY_TIMEOUT`, `GH_APP_CLIENT_ID`, and `GH_APP_INSTALLATION_ID`
- **BR-14** Exit codes: 2 invalid input (repos, permissions, refresh, or revoke grace), 3 key missing, empty, invalid, or not delivered in time, 1 other failures; `run` passes the command's code through, 143 on TERM, 130 on INT; BR-73 and BR-74 specify expiry and maximum runtime
- **BR-15** Update the usage header for the new variables
- **BR-76** `api()` does not use `curl -f`; on a non-2xx status it prints `gh-app-token: <METHOD> <path>: HTTP <status>[: <message>]` to stderr and returns 1; `<path>` has no host, query, or credential; the message is `.message` plus each `.errors[]` entry joined with `; `; a body that is not JSON or has no message adds only `HTTP <status>`; transport errors keep curl's own message; exit codes, retries, `mint failed`, and `refresh failed, retrying` stay as before
- **BR-77** The message is one line, has no control characters, is capped at 300 characters, and replaces GitHub tokens (`gh[opsur]_…`, `github_pat_…`), JWT-like strings, and everything from `-----BEGIN` with `[redacted]`; the broker never prints a JWT, token, or private key from a request or response
- **BR-78** After HTTP 422 on a mint (`mint`, first mint of `run`, refresh mints), the broker reads `GET /app/installations/<id>` with a new JWT and prints `gh-app-token: installation <id> lacks permission <name>:<level> (has: <level|none>)` for each requested permission that is missing or lower (read < write < admin), and `gh-app-token: installation <id> is suspended` when `suspended_at` is set; the diagnosis prints nothing else, and its failure prints only the BR-76 line and changes neither exit status nor retries

### 4.2 `images/broker/broker-entrypoint` (bash; `/usr/local/bin/broker-entrypoint`)

- **BR-20** Requires `BROKER_REPOS` and `BROKER_PERMS` (JSON object); exits 2 if missing
- **BR-21** Starts the egress bridge of BR-03 in the background, unless `BROKER_EGRESS_SOCK` is empty (tests)
- **BR-22** Creates the FIFO of KEY-04 under `BROKER_KEY_DIR` (default `/tmp/key`), exports `GH_APP_KEY_FIFO`, then `exec gh-app-token run --refresh="${BROKER_REFRESH:-2700}" "$BROKER_REPOS" "$BROKER_PERMS" -- timeout "${BROKER_MAX_RUNTIME:-4h}" socat "UNIX-LISTEN:${BROKER_SOCK:-/run/broker/token.sock},fork,max-children=${BROKER_MAX_CLIENTS:-8},backlog=64,mode=666,unlink-early" SYSTEM:'cat "$GH_TOKEN_FILE"'`
- **BR-23** Overridable paths for tests: `BROKER_SOCK`, `BROKER_EGRESS_SOCK` (default `/run/egress-broker/http.sock`), `BROKER_KEY_DIR`, `BROKER_PROXY_PORT` (default 3128)
- **BR-24** `pids_limit >= 4 * BROKER_MAX_CLIENTS + 16`; each socket connection costs about 4 processes

### 4.3 `images/broker/broker-load-key` (sh; `/usr/local/bin/broker-load-key`)

- **BR-30** Waits up to `BROKER_LOAD_WAIT` seconds (default 30) for the FIFO `${BROKER_KEY_DIR:-/tmp/key}/key.fifo`, then copies stdin into it with `cat`
- **BR-31** Exits 1 with `broker-load-key: broker is not waiting for a key` if the FIFO does not appear; exits 1 if stdin is empty
- **BR-32** Never writes the key anywhere but the FIFO

### 4.4 `images/broker/gh-token-client` (sh; agent image `/usr/local/bin/gh-token-client`)

Keep SCR-02 v3, and change:

- **BR-40** `gh` subcommand: when `$GH_BROKER_SOCK` is not a socket (broker off), run `"$GH_REAL" "$@"` unchanged, with no token; when it is a socket but the read fails, exit 1 with `broker unreachable`
- **BR-41** `credential get` stays silent without a socket or token, so git falls back to its normal behavior
- **BR-42** Every socket read has a time limit, `GH_BROKER_TIMEOUT` (default 10 s), so a hung broker cannot hang git or `gh`
- **BR-69** For `gh`, when `GH_TOKEN_HOST` is not `github.com`, export `GH_HOST` and `GH_ENTERPRISE_TOKEN` for that host; for `github.com`, export `GH_TOKEN` as before
- **BR-70** `check <repo,…>` obtains a token through the socket and uses the agent's `gh` shim, not a direct API client; it performs the checks in CMD-35 using `gh api --paginate` and `gh api --jq` without adding `jq` to the agent

## 5. Images

- **BR-50** `images/broker/Dockerfile`: `FROM docker.io/library/debian:trixie-slim`; install `bash openssl curl jq socat ca-certificates`; user and group `broker` 10015:10015 with no home and no login shell; `mkdir /run/broker /run/egress-broker`; copy `images/broker/gh-app-token`, `images/broker/broker-entrypoint`, `images/broker/broker-load-key`, and `images/broker/broker-health` to `/usr/local/bin/` with mode 0755; `USER 10015:10015`; `ENTRYPOINT ["/usr/local/bin/broker-entrypoint"]`; fail the build if `id -u broker` is not 10015
- **AGT-01** `images/agent/Dockerfile` copies `images/broker/gh-token-client` to `/usr/local/bin/gh-token-client` (0755)
- **AGT-02** At build time, find the real `gh` with `command -v gh`; if it exists and is not `/usr/local/bin/gh`, write the shim `/usr/local/bin/gh`: `#!/bin/sh` + `GH_REAL=<path> exec /usr/local/bin/gh-token-client gh "$@"`; without a real `gh`, write no shim
- **AGT-03** System git configuration: `git config --system --add credential.helper ''` then `git config --system --add credential.helper '!/usr/local/bin/gh-token-client credential'` (the empty value resets earlier helpers, per gitcredentials)
- **AGT-04** `ENV GH_BROKER_SOCK=/run/broker/token.sock GH_TOKEN_HOST=github.com`
- **AGT-05** With the broker off, the agent behaves as before: the helper is silent, and the shim runs the real `gh` unchanged
- **AGT-06** `~/.gitconfig` and `.git/config` in the agent can add helpers after the system level; the setup is a convenience, not a control

## 6. Proxy

- **PRX-01** `sbx-base/squid.conf` holds the broker listener and ACLs (version 7: base files have no template version line; `docs/spec-layout-v2.md`, AD-63)
- **PRX-02** New agent group, added to both `acl allowlist` lines (active and commented): `acl github dstdomain -n github.com api.github.com codeload.github.com`, with a comment line above it; the `copilot` line stays unchanged
- **PRX-03** Second listener: `http_port 127.0.0.1:3129 name=broker`, after the existing `http_port` line, with a comment
- **PRX-04** Broker rules, as the first `http_access` lines, after the `acl CONNECT` line, each with a comment line above:

```text
acl from_broker myportname broker
acl broker_dst dstdomain -n api.github.com
http_access deny from_broker !CONNECT
http_access deny from_broker !SSL_ports
http_access deny from_broker !broker_dst
http_access deny from_broker private
http_access allow from_broker
```

- **PRX-05** The agent rules stay as in v2, so `private`, open-up examples, and `lan` keep working
- **PRX-06** `sbx-base/compose.yaml`, service `proxy`, command: after the existing agent bridge, add `if [ -d /run/egress-broker ]; then socat UNIX-LISTEN:/run/egress-broker/http.sock,fork,mode=666,unlink-early TCP:127.0.0.1:3129 & fi` (a `||` list in the background would end at once and trip `wait -n`); the folder exists only when `sbx-base/compose.broker.yaml` mounts it
- **PRX-07** When the broker is on, `sbxctr.sh` refuses to start if the effective `squid.conf` (`docs/spec-layout-v2.md`, RS-01) has no line matching `^http_port 127\.0\.0\.1:3129 name=broker` and prints how to update (version 7: `diff squid.conf` for a shadow)
- **PRX-08** In `sbx-base/compose.broker.yaml` only, the proxy healthcheck requires both egress sockets and successful connections to both Squid ports, 3128 and 3129; broker-off proxy behavior stays unchanged

## 7. Compose override `sbx-base/compose.broker.yaml`

- **BR-60** Added to `COMPOSE_FILE` only when the broker is on, after `sbx-base/compose.podman.yaml` and before the mounts file
- **BR-61** `broker` service per BR-01 to BR-07; no `build:` section (version 7), `image: ${SBX_BROKER_IMAGE:-ghcr.io/bugrasan/sbx-broker:1}` (`docs/spec-layout-v2.md`, IM-02)
- **BR-62** Broker environment, from variables `sbxctr.sh` exports (CFG-20):
  - `GH_APP_CLIENT_ID: ${SBXI_GH_APPS_CLIENT_ID:?…}`, `GH_APP_INSTALLATION_ID: ${SBXI_GH_APPS_INSTALLATION_ID:?…}`
  - `BROKER_REPOS: ${SBXI_GH_APPS_TOKEN_REPOS:?…}`, `BROKER_PERMS: ${SBXI_GH_APPS_TOKEN_PERMS_JSON:?…}`, `BROKER_REFRESH: ${SBXI_BROKER_REFRESH:-2700}`, `BROKER_MAX_RUNTIME: ${SBXI_BROKER_MAX_RUNTIME:-4h}`, `GH_APP_KEY_TIMEOUT: ${SBXI_BROKER_KEY_TIMEOUT:-120}`, `BROKER_REVOKE_GRACE: ${SBXI_BROKER_REVOKE_GRACE:-600}`
  - `HTTPS_PROXY`, `https_proxy`: `http://127.0.0.1:3128`; `NO_PROXY`, `no_proxy`: `localhost,127.0.0.1,::1`
- **BR-63** Broker volumes: `broker-sock:/run/broker`, `egress-broker:/run/egress-broker:ro`; `depends_on: proxy: condition: service_healthy`
- **BR-64** `proxy` gets `egress-broker:/run/egress-broker`
- **BR-65** `socket` gets both volumes and the command `["sh", "-c", "chown 13:13 /run/egress /run/egress-broker && chown 10015:10015 /run/broker"]`
- **BR-66** `agent`: `broker-sock:/run/broker:ro`; `depends_on: broker: condition: service_healthy`; no Git identity: that is independent of the broker (WS-08 of `docs/spec-layout-v2.md`)
- **BR-67** Top-level `volumes: {broker-sock: {}, egress-broker: {}}`
- **BR-68** Header comments in the style of `sbx-base/compose.yaml`; mark the file untested on a container engine
- **BR-71** `broker-health` succeeds only if `/run/broker/token.sock` exists and the broker token file is younger than `broker_refresh + broker_revoke_grace + 60` seconds; otherwise it fails
- **BR-72** In broker mode, `broker-entrypoint` creates `/tmp/broker` on tmpfs, owned by UID 10015 with mode 0700, and supplies it to `gh-app-token` as `GH_APP_WORKDIR`; the agent cannot read it.
  Host mode retains a separate `mktemp -d` directory under `XDG_RUNTIME_DIR` for each run.
  `broker-entrypoint` writes `init` when it starts and `waiting` after creating the FIFO to `/tmp/broker/state`, and passes that path as `GH_APP_STATE_FILE`.
  After `load_key`, `gh-app-token` writes `minting`; after the first `write_token`, it writes `serving`.
  These environment variables are optional, so host mode does not write broker state or share a work directory unless explicitly configured
- **BR-73** Record `expires_at` from each successful mint with the token.
  If no refresh succeeds by `expires_at - 60 s`, the refresh loop signals the parent `run` shell with USR1; sleeps, retries, and requests are bounded by that deadline.
  The handler stops and reaps `CHILD_PID` (`timeout … socat`), then exits once with status 1; an interrupted `wait` can return 138.
  Cleanup runs only from the EXIT trap, once; it stops (TERM, repeated until the process is gone, because Bash can miss one that comes just before its `wait`) and reaps the refresh loop, preserving any completed mint, then stops and reaps pending revoke workers.
  It attempts to revoke every known outstanding old token and the current token concurrently within the 60-second stop grace period.
  Retain outstanding-token records until successful revocation or expiry so cleanup can attempt them; the records live in the private work directory.
  Print `gh-app-token: token expired without refresh; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'`; the socket must be gone and client reads fail.
  The container does not restart automatically
- **BR-74** When the wrapped `timeout` ends the broker with exit 124, print `gh-app-token: max runtime <value> reached; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'`; retain exit 124 and cleanup; with `BROKER_MAX_RUNTIME=0`, GNU `timeout` sets no limit and this exit never occurs
- **BR-75** After a successful refresh, write the new token and schedule revocation of the old token in the background at the earlier of the new token's write time plus `broker_revoke_grace` or the old token's `expires_at - 60 s`; if the latter has passed, schedule it immediately.
  Track every outstanding old token independently, including overlapping grace periods; the next refresh remains scheduled at `broker_refresh`, not refresh plus grace.
  `gh-app-token run` reads the inherited broker environment variable `BROKER_REVOKE_GRACE`; `GH_APP_REFRESH_GRACE` is a test-only override.
  Failed mints use a separate 60-second retry constant.
  Stopping or BR-73 cancels pending waits and immediately attempts revocation of all outstanding old tokens and the current token.
  Revocation is best-effort; see LIM-03 and OPEN-01

## 8. Configuration (`sbxctr.sh`)

TOML config files of `docs/spec-toml-config.md` (AD-20, AD-28): the user file `config.toml` and the project file `sbxctr.toml`; sections, env names, and precedence follow its S13; empty counts as unset.
Every broker key is allowed in both files (`user,project`), except `gh_apps_token_repos` (project file only, CFG-10).
The keys `gh_apps_key_file` and `age_identity` take a path: `~` or `~/` expands to `$HOME`; a relative path resolves against `~/` in the user file and against the project root in the project file; an absolute path stays as is.
Each key except `gh_apps_token_repos` (CFG-10) also has the environment name `SBXCTR_<KEY>` (S13.3), for example `SBXCTR_BROKER_REFRESH`; `enabled` is `SBXCTR_BROKER_ENABLED`.

| Key | Files | Section | Default | Check |
|---|---|---|---|---|
| `enabled` | user,project | broker | `off` | `on` or `off` |
| `gh_apps_token_repos` | project | broker | – (required, CFG-10) | `^[A-Za-z0-9._-]+(,[A-Za-z0-9._-]+)*$`; entries `.` and `..` rejected |
| `gh_apps_token_perms` | user,project | broker | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | CFG-11 |
| `broker_refresh` | user,project | broker | `2700` | integer 300 to 3300 seconds; also CFG-22 |
| `broker_max_runtime` | user,project | broker | `4h` | CFG-23 |
| `broker_revoke_grace` | user,project | broker | `600` | CFG-22 |
| `gh_apps_client_id` | user,project | broker | – | non-empty when the broker is on |
| `gh_apps_installation_id` | user,project | broker | – | digits |
| `gh_apps_key_file` | user,project | broker | `~/.config/sbxctr/gh-app.pem.age` | readable file; `~/` expands; relative path rule above |
| `age_identity` | user,project | broker | empty (passphrase) | readable file when set; `~/` expands; relative path rule above |
| `broker_key_timeout` | user,project | broker | `120` | integer 10 to 600 |
| `git_author` | user,project | agent | `none` | `none`, `host`, or `app` (WS-08 of `docs/spec-layout-v2.md`); not a broker setting |
| `git_app_name` | user,project | agent | – | used when `git_author = "app"`; missing is a warning |
| `git_app_email` | user,project | agent | – | used when `git_author = "app"`; missing is a warning |

- **CFG-01** All keys go into `CONF_KEYS` with their sections and a one-line explanation, so `config gen`, `config keys`, `config show`, `config validate`, and `init` list and check them; the key table marks every broker key with the files `user,project`, except `gh_apps_token_repos` with `project`
- **CFG-10** `gh_apps_token_repos` is required with the broker on and is allowed only in the project file, so a token never covers repos that nobody chose for this project (AD-80)
  - missing: `[broker] gh_apps_token_repos is not set` with the hint `list the repos the token may use, for example gh_apps_token_repos = "repo1,repo2" under [broker] in sbxctr.toml`; every command that checks the broker settings stops with exit 1, and `config validate` reports it as an error line
  - in the user file it warns and is skipped, like every project-only key (S13.2 of `docs/spec-toml-config.md`)
  - it has no environment variable (RV-12): an exported one would give the token of every project the same repos
- **CFG-11** Permissions: comma-separated `name:level`; name `^[a-z_]+$`, level `read`, `write`, or `admin`; no duplicates; converted to a JSON object; any error dies before compose runs
- **CFG-12** Moved to WS-08 of `docs/spec-layout-v2.md`: the Git identity of the agent does not depend on the broker
- **CFG-20** With the broker on, `export_compose_env` exports `SBXI_BROKER`, `SBXI_GH_APPS_CLIENT_ID`, `SBXI_GH_APPS_INSTALLATION_ID`, `SBXI_GH_APPS_TOKEN_REPOS`, `SBXI_GH_APPS_TOKEN_PERMS_JSON`, `SBXI_BROKER_REFRESH`, `SBXI_BROKER_MAX_RUNTIME`, `SBXI_BROKER_KEY_TIMEOUT`, and `SBXI_BROKER_REVOKE_GRACE` (internal compose variables, spec-toml-config S7), and adds `sbx-base/compose.broker.yaml` to `COMPOSE_FILE` (BR-60)
- **CFG-21** Checks of CFG-10, CFG-11, CFG-22, CFG-23, PRX-07, the key file, `age` on `PATH`, and `age-plugin-yubikey` on `PATH` when the identity file mentions `AGE-PLUGIN-YUBIKEY`, run before any compose command of `up`, `start`, and `broker-restart`; `broker-check` loads broker settings without the key preflight
- **CFG-22** `broker_revoke_grace` is an integer number of seconds from 60 through `3600 - broker_refresh - 60`, inclusive; validate it together with `broker_refresh` and name both keys in the error
- **CFG-23** `broker_max_runtime` accepts exactly `0` (no time limit) or a nonzero number matching `^[0-9]+[smhd]?$`; `0h`, `00`, `0s`, and `0d` are errors (a typo such as a missing digit of `10h` must not turn the limit off).
  `--max-runtime=<duration>` takes exactly `0` or a nonzero whole number followed by `s`, `m`, `h`, or `d`; an invalid option value is a usage error, exit 2.
  When a started broker run has `0`, the command prints the warning `broker_max_runtime is 0: the broker runs without a time limit until it is stopped` with the hint `set broker_max_runtime in [broker] or --max-runtime to a duration, such as 4h` (not when it reuses a running broker); the value goes to the broker unchanged.
  The option overrides the key for the current broker run only on `pm up`, `pm start`, `pm broker-restart`, and top-level `broker-restart`; it is not written to a file.
  `--revoke-grace=<seconds>` overrides `broker_revoke_grace` for the same commands and run; neither option changes an existing broker that `up` or `start` reuses.
  When explicit per-run options cannot affect a reused broker, warn `the running broker keeps its settings` with the hint `to apply <options>, run '<PROG> broker-restart <options>'` (CMD-32).
  For each key, precedence is option, `SBXCTR_<KEY>`, project file, user file, default; each file is read in `[broker]` only.
  Neither option changes GitHub's token lifetime
- **CFG-24** Subject prefixes: `broker_` for the broker process, `gh_apps_` for GitHub Apps, `gh_apps_token_` for an installation token, `age_` for host age encryption, and `git_` for agent git; `gh_cli_` is reserved for the `gh` tool.
  Rename the previous broker keys and their `SBXCTR_` and `SBXI_` names to the names in this spec without aliases; the broker scripts' own `GH_APP_*` and `BROKER_*` names stay.
  Apply the names to code, compose, tests, documentation, help, completion, and error messages; retain released changelog history.
  `git_author`, `git_app_name`, and `git_app_email` do not change

## 9. Commands (`sbxctr.sh`)

- **CMD-01** `pm up [--build]` with the broker on performs CFG-21, follows CMD-31 and CMD-32, runs `docker-compose up -d [--build]` for the rest, then runs `check_agent_git` as before
- **CMD-02** `pm start` with the broker on performs CFG-21 and follows CMD-31 and CMD-32 before `docker-compose start` for the rest
- **CMD-03** `pm broker-restart` needs the broker on; it always runs `docker-compose up -d --no-deps --force-recreate broker`, then loads the key and waits for `serving` per CMD-32.
  It does not recreate the agent; the agent reconnects on each request, and the old broker attempts to revoke its outstanding tokens on stop
- **CMD-04** `pm stop`, `pm down`, `pm ps`, `pm build`, `pm proxy-restart`, and `pm test` keep their behavior except the lock in CMD-33; they skip the settings checks of CFG-21 and export placeholder values, so `sbx-base/compose.broker.yaml` interpolates and a broken config never blocks a stop; `down` and `stop` treat an invalid `[broker] enabled` as `on`; with the broker on, `pm test` exports `SBXI_BROKER=on` for `sbx-base/acceptance.sh`
- **CMD-05** Top-level `broker-restart` forwards to the runtime group, like `up`; completion (bash and zsh) and `usage` list it
- **CMD-06** With the broker off, all commands behave exactly as in version 5, except the cleanup of CMD-08
- **CMD-07** `pm up` and `pm start` decide whether to load a key from the state table in CMD-31, not from whether the container is running
- **CMD-08** `pm stop` and `pm down` also stop (`stop`) or remove (`down`) an existing `broker` container after `[broker] enabled` was switched off, so the broker never outlives its setting; with no broker container, they behave as in version 5
- **CMD-10** New top-level `doctor` (no project needed): one line per check, `ok` or `failed`, with the version found and the floor; green and red only on a terminal without `NO_COLOR`; exit 1 if a required check fails; never starts a service or machine
  - required: `podman`, `docker-compose`, `git`, `age`
  - required on Linux: `systemctl` present, `XDG_RUNTIME_DIR` set
  - required on macOS: a running Podman machine (`podman machine inspect --format '{{.State}}'` prints `running`)
  - optional: `age-plugin-yubikey`, `bash` 4 or later (for the command `test`), on macOS the GNU `find` (MAC-02), `shellcheck`, `bats`, `timeout` (GNU coreutils 9; the tests need it, TD-10)
  - info only: swap encryption (CMD-11)
  - versions: the first of the first 3 output lines of `--version` (`shellcheck` prints it on line 2)
  - floors: only Git 2.48 (relative worktrees, a warning) and Podman 6.2 are verified needs; other tools show their version with no floor
- **CMD-11** Swap info, never fails:
  - Linux: read `/proc/swaps`; no entries: `no swap`; `/dev/zram*`: `zram (in memory)`; `/dev/dm-*` or `/dev/mapper/*`: `encrypted` if `/sys/block/<dm>/dm/uuid` starts with `CRYPT-`, else `encryption unknown` (LVM on LUKS has an `LVM-` uuid); files and other devices: `encryption unknown`
  - macOS: `sysctl -n vm.swapusage` contains `(encrypted)`: `encrypted`, else `not encrypted`
  - else `unknown`
  - `SBXCTR_ROOT` prefixes the `/proc` and `/sys` paths; it is a test-only hook
- **CMD-12** `exec --service broker [--] [<command>...]` runs a command in the broker container, like `--service agent|proxy`; it needs the broker on and stops with a hint when it is off; the help line reads `exec [--service agent|proxy|broker]` and the option text `service: agent (default), proxy, or broker`
- **CMD-20** `config validate` warns (not fails) when the broker is on and a mount target is `.config`, `.config/gh`, or below `.config/gh`: personal `gh` credentials would bypass the broker; the warning appears once per run
- **CMD-21** `config validate` loads `[broker] enabled` with the other keys; with `--project` it also considers `[broker] enabled` from the user file, so a broker turned on there still triggers the CMD-20 warning
- **CMD-30** `readonly VERSION=5-toml_conf_broker` in the tagged format of spec-toml-config S10; `-v`, `--version`, `usage`, and `doctor` print it; `install` and `completion --write` refuse the tagged build unless `--force` is given (`docs/spec-cli.md`, IM-09).
  Superseded in version `6`: `VERSION` is the plain `6` (`docs/spec-cli.md`, VE-01 and VE-05)
- **CMD-31** `broker_state` reads `/tmp/broker/state` and runs `broker-health` in one `docker-compose exec -T broker` call.
  It reports:
  - `none`: container not running
  - `init`: entrypoint started, FIFO not yet created
  - `waiting`: FIFO exists, key not yet read
  - `minting`: key read, first token not yet served; also report this when the state file says `serving` but the socket does not yet exist
  - `serving`: socket exists and health passes
  - `stale`: socket exists and health fails

  If exec fails while the container is running, retry three times, then die with the broker log hint.
  With the CMD-33 lock held, act on the state:
  - `none`: start the broker with `up -d --no-deps [--build] broker` or `start`, poll for `waiting`, then load the key; `start` with explicit per-run options uses the recreation in CMD-32 instead
  - `init`: poll for `waiting`, then load the key
  - `waiting`: load the key
  - `minting`: poll until `serving` or `none`; do not send a key; if it reaches `none`, fail with the broker log hint without starting the agent
  - `serving`: do not load a key or prompt
  - `stale`: recreate using `up -d --force-recreate --no-deps broker`, then load the key
- **CMD-32** Start order with the broker on: `socket` completed, proxy healthy, broker started, key loaded when needed, broker `serving`, then agent.
  `up` first runs `docker-compose up -d [--build] proxy`, which starts `socket`, then waits for proxy health for at most `proxy_timeout` seconds (`docs/spec-cli.md`, IM-15).
  Only after the proxy is healthy, it runs `docker-compose up -d --no-deps [--build] broker`; `--no-deps` avoids another compose dependency-health wait, and compose may recreate a broker when its configuration changes.
  Inspect the resulting state and apply CMD-31, including a key load if needed, before the existing `docker-compose up -d [--build]` for the rest.
  `start` starts `proxy`, waits for healthy, then inspects the broker.
  If no broker is running and either per-run option was explicitly supplied, recreate only the broker with `docker-compose up -d --force-recreate --no-deps broker` so the options take effect; poll for `waiting` and load the key.
  Otherwise start or reuse the broker according to CMD-31, then run `docker-compose start` for the rest.
  If either command reuses a running broker instead of recreating it, warn when explicit per-run options were supplied: they cannot change that run; use `sbxctr.sh broker-restart` with the desired options.
  Bound the wait for proxy health by `proxy_timeout` seconds, and each wait for `waiting` or `serving` by `broker_key_timeout` seconds, including the wait after key loading.
  On a broker wait timeout stop the broker and die with `see 'podman logs <name>.broker'`; on proxy timeout fail without starting the agent and point to `podman logs <name>.proxy`.
  On key-load failure stop the broker and die with `key load failed; the agent was not started`.
  Check `serving` before starting the agent rather than relying only on compose health gating.
  On INT, TERM, or HUP during the key load, stop the broker so it does not remain waiting without a key; a second Ctrl-C does not reach that stop
- **CMD-33** `pm_exec` acquires one project lock at dispatch for `up`, `start`, `broker-restart`, `stop`, and `down`, regardless of the broker setting; internal key-load, polling, and recreate helpers never acquire it.
  The lock is the `mkdir` directory `<root>/sbx-local/.lifecycle.lock`, with its owner PID in `pid`.
  A competing command fails with a clear message; a missing PID, an indeterminate liveness check, or an abandoned recovery claim encountered during recovery fails closed with a manual-cleanup hint.
  Serialize stale recovery with the atomic sibling-directory claim `<lock>.recover`.
  While holding the claim, reread the PID and confirm it is the same dead owner before removing `pid` and the empty lock directory; then remove the claim and retry normal atomic lock acquisition.
  If another process interferes, do not recursively delete either directory; retry acquisition or fail closed.
  A normal acquisition may create an absent lock while the sibling claim exists; the claim serializes recovery, not normal acquisition.
  Release only the owner's lock.
  The lock is released on normal exit, on an error, and on INT, TERM, and HUP (exit status 130, 143, and 129), also during the key load.
  Do not use `flock`, which is not available by default on macOS
- **CMD-34** Add `broker-check` at top level and under `pm`, with `cmd_info`, git-style help, short help under Sandbox, and bash and zsh completion like `broker-restart`.
  It needs the broker on and gives a hint like CMD-12 when off; it loads broker settings without key preflight.
  Report the broker state from CMD-31, then run `gh-token-client check <repo,…>` through `docker-compose exec -T agent`.
  If the agent is not running, report `agent not running` and exit 1.
  This command reports only; it does not load a key, restart, or change configuration
- **CMD-35** The agent check uses the `gh` shim for the full agent → socket → token → agent proxy → Squid → API path.
  Report the token's `ghs_` prefix and length only, never the token.
  Fetch `GET /installation/repositories?per_page=100` across all pages using `gh api --paginate` and `gh api --jq`; report `total_count`, each `full_name`, configured `gh_apps_token_repos` names absent from the list, and reachable repositories beyond that setting.
  For each configured repository, derive the owner from the matching listed `full_name` for the installation account, then call `gh api repos/<owner>/<repo>` and report `ok <full_name>` or `failed <HTTP code>`; report `missing` when no name matches.
  If a request fails without an HTTP response, report `failed (no HTTP response)` without exposing the token.
  A missing configured repository or failed request makes the check fail; extra reachable repositories are reported.
  Exit 0 only when every step succeeds, otherwise 1

## 10. macOS (Podman machine)

- **MAC-01** (Bash script only) The script needs bash 4.3 or later; at start, if `BASH_VERSINFO` is older, exit 2 with a hint to install bash with Homebrew
- **MAC-02** On Darwin, prepend the Homebrew GNU folders to `PATH` for `acceptance.sh` of the command `test`, when they exist (the Bash script: for every command): `<prefix>/opt/coreutils/libexec/gnubin`, `<prefix>/opt/findutils/libexec/gnubin`, `<prefix>/opt/gnu-sed/libexec/gnubin`; `<prefix>` is `brew --prefix` when `brew` exists, else `/opt/homebrew`, then `/usr/local`
- **MAC-03** `export_compose_env`: on Linux unchanged (`XDG_RUNTIME_DIR`, `systemctl --user start podman.socket`, `$XDG_RUNTIME_DIR/podman/podman.sock`); on Darwin: `podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}'`, die with `podman machine is not running; run: podman machine start` if the state is not `running` or the path is empty
- **MAC-04** (Bash script only) `script_version` drops the GNU-only sed command `T`: `sed -n '/^readonly VERSION=[0-9][0-9]*\(-[a-z0-9][a-z0-9]*\)\{0,1\}$/{s/^readonly VERSION=//p;q;}'`; it matches `<n>` and `<n>-<tag>`
- **MAC-05** Bind mounts work only for folders shared into the machine; the default share is `$HOME`, so `~/code` works (Podman documents `$HOME:$HOME` as the default)
- **MAC-06** The 2026-12-02 macOS `gh-test` cell ran with failures; a successful run after the planned fixes is unverified.
  Bats also stubs `uname`, `brew`, and `podman`

## 11. Tests

- **TST-01** `tests/mock-github-api.py`: the earlier mock (GET installations, POST mint `ghs_<n>`, DELETE revoke, log file); also log the JWT `iss` claim
- **TST-02** `tests/broker.bats` against the mock (no container engine): key via FIFO, key timeout exit 3, invalid key exit 3, host mode via `GH_APP_KEY`, JWT verifies with the public key, no key file written (scan the work and key folders), `APP_KEY` absent from the wrapped command's environment and the running broker process environment, mint, refresh at a short interval with revoke of the old token, TERM revokes and exits 143, max runtime exits 124 and revokes, invalid input exits 2 before any request, `broker-load-key` success, no FIFO, and empty stdin, client `token`, credential host checks, `gh` passthrough without a socket (BR-40).
  Check the running process environment using `/proc/<pid>/environ` on Linux and `ps -E -ww -o command= -p <pid>` on macOS; fail rather than skip if neither source works.
  Whether macOS exposes a same-user non-child process environment this way is unverified
- **TST-03** `tests/sbxctr*.bats` with stubbed tools: new keys, their sections, and precedence, defaults (CFG-10 to CFG-12), `COMPOSE_FILE` with and without the broker, command sequence of CMD-01 to CMD-03 (stub `docker-compose` and `age` log their arguments; key-load failure path), PRX-07, CMD-10 and CMD-11 output and exit codes (stub tools and files), CMD-20, MAC-01 to MAC-04 (stub `uname`, `podman machine inspect`), CMD-30, completion lists `broker-restart`, `broker-check`, and `doctor`
- **TST-04** `sbx-base/acceptance.sh`, only with `SBXI_BROKER=on` (set by `pm test`):
  - AT-B01: no `/run/secrets` and no `GH_APP_` variables in the agent
  - AT-B02: `gh-token-client token | cut -c1-4` prints `ghs_`
  - AT-B03: `printf 'protocol=https\nhost=example.com\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill` prints no `password=`
  - AT-B04: `touch /run/broker/x` fails in the agent
  - AT-B05: no `GH_TOKEN`, `GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN`, or `GITHUB_ENTERPRISE_TOKEN` in the agent
  - AT-B06: in the broker, `curl --noproxy '*' -m 5 https://api.github.com` fails, and through the proxy `https://example.com` returns 403
  - AT-B07: 50 parallel `gh-token-client token` calls succeed, then AT-B02 passes
- **TST-05** Run: `bats tests/`, and shellcheck on `sbxctr.sh`, all broker scripts including `broker-health`, and `sbx-base/acceptance.sh`
- **TST-06** Extend `tests/mock-github-api.py` with optional TLS certificate and key paths, the `/api/v3` prefix, paginated `GET /installation/repositories` with a `Link` header, `GET /repos/<owner>/<repo>` returning 401 for revoked or unknown tokens, configurable token lifetime and `expires_at`, and a mint-failure control endpoint.
  Override `server_bind` without `http.server`'s hostname lookup on macOS: call `socketserver.TCPServer.server_bind(self)`, then set `server_name` and `server_port` from `server_address`; keep this override with TLS.
  The bats setup creates a throwaway CA and server certificate with `openssl`.
  This mock runs without a container engine; the CI container-engine mock end-to-end test is deferred (FUT-08)
- **TST-07** Test `gh-token-client check` through real `gh` with the TLS mock and test CA, including pagination and an empty installation; test `broker-health`, state-file phases, and separate parallel host-mode directories.
  For expiry without refresh, assert exit 1, removed socket, failed client read, and single cleanup; distinguish the expiry message from the maximum-runtime exit 124 message.
  A fake long-running `gh` started before a timely refresh succeeds within the configured grace and receives 401 after revocation; verify that grace does not shift the refresh period and invalid grace names both keys.
  Cover overlapping old tokens, cleanup of all outstanding tokens, a delayed refresh whose grace is capped by expiry, the inherited grace and test override, and a request failure without an HTTP response or token disclosure
- **TST-08** With stubbed compose and `age`, cover every state and action in CMD-31, startup order, proxy health, health and state probe failures, key-load failure and timeout, interrupt cleanup, and a competing lifecycle command.
  Assert that `up` starts the proxy and waits for health before starting the broker, and that proxy-health timeout prevents broker and agent startup.
  Cover the `serving`-file/no-socket window, bounded waits, competing stale recoveries, missing PID and recovery claims, and lock cleanup.
  Check both runtime and revoke-grace options, their precedence and validation, their compose exports, the warning when reusing a running broker, `up` recreation after a configuration change, and broker-only recreation by `start` with explicit options and no running broker.
  Check the `restart: "no"` policy, no agent recreation on `broker-restart`, and `broker-check` output and failures.
  In the Darwin GNU-tool failure test, stub `brew --prefix` to a test folder and place a failing `realpath` in its `opt/coreutils/libexec/gnubin`; do not rely on a stub hidden behind the runner's real Homebrew path
- **TST-10** Cover BR-76 to BR-78 with the mock: `/_control/fail-mint` accepts `{"status": N, "body": …}`, `GET /app/installations/<id>` returns the permissions set by `--installation-perms`; test the HTTP line with the GitHub message, the missing-permission diagnosis, no diagnosis for other statuses, redaction of tokens, JWTs, PEM text, the request JWT, and the private key, the one-line cap, a non-JSON body, a transport error, and `run` exiting 1 with `mint failed` after the HTTP line
- **TST-09** Do not hide a missing or incorrect test setup with a skip.
  The three existing `docker-compose not installed` skips in `tests/sbxctr*.bats` are fixed separately on main, not in this change.
  Run the GitHub-hosted `gh-test` workflow on all cells, including macOS; the expected result is zero failures.
  A container-engine end-to-end restart check after maximum runtime belongs to the deferred FUT-08 work, not the in-scope bats mock

## 12. Documentation

- **DOC-01** New `docs/github-app-setup.md`: one-time setup, because it adds initial effort
  - register the app (personal and organization URLs), webhook off, only on this account
  - permissions: required (Metadata read, automatic; Contents, Issues, Pull requests read and write); recommended read-only Actions, Checks, Commit statuses (REST endpoints verified in GitHub's "Permissions required for GitHub Apps"; whether `gh pr checks` and `gh run view` need more is unverified, FUT-07)
  - section with a fixed anchor "Workflows permission": pushes that change `.github/workflows/` need Workflows write; it is off by default because it lets the agent change CI that runs with repository secrets; how to add it (app settings, accept the new permission on the installation, add `workflows:write` to `gh_apps_token_perms`)
  - install with "Only select repositories"; every project's repo must be in the selection (one app serves all projects)
  - note the client ID and the installation ID (`gh-app-token installations` on a host with network, or the installation's settings URL)
  - private key: download, encrypt with age at once, delete the plain file; passphrase (`age -p`) or YubiKey (`age-plugin-yubikey` identity and recipient); user config keys
  - branch ruleset for agentic development (recommended): steps from GitHub's "Creating rulesets for a repository"; rules: restrict deletions, block force pushes, require a pull request with 1 approval; the app stays off the bypass list; optional admin bypass "For pull requests only"; rulesets need a public repo on GitHub Free, or Pro, Team, Enterprise Cloud
  - "Require signed commits" is not supported: the agent cannot sign, so its pushes would fail
- **DOC-02** `INSTRUCTIONS.md`: broker section (enable, keys, `pm up` prompt, `pm broker-restart`, `broker-check`, runtime and revoke-grace options, expiry and max-runtime recovery, `doctor`, macOS notes, troubleshooting entries linking to the Workflows anchor, key-load failure, PRX-07)
- **DOC-03** `README.md`: file table, commands, layout notes, status; todo list: evaluate `jdx/fnox` and `isometry/ghait` for phase B or C, T2 decision, YAML config, broker opt-out, macOS test run, Azure Key Vault (phase B), YubiKey PIV signing (phase B or C)
- **DOC-04** `docs/arch-decisions.md`: AD-32 per-client proxy listeners (DEC-11), AD-33 broker without network, AD-34 key over stdin into memory (T1), AD-35 broker keys in TOML files, AD-36 withdrawn version label, AD-37 macOS, AD-38 state-driven lifecycle S1, and AD-39 alternative S2
- **DOC-05** `docs/dev-faq.md`: broker questions (where is the key, why a FIFO, why UID 10015, how to see broker logs, how tokens are revoked, why my `gh` credentials bypass the broker)
- **DOC-06** `docs/tech-debt.md`: TD-07 swap exposure of the in-memory key, TD-08 git helpers in user-writable config, TD-09 successful macOS validation unverified
- **DOC-07** `CHANGELOG.md`: `## [5-toml_conf_broker]` with Added, Changed
- **DOC-08** Update `README.md`, `docs/dev-faq.md`, `docs/spec-cli.md` help and completion, and `docs/spec-toml-config.md` key rows for the settled names, scope, commands, and behavior; update `INSTRUCTIONS.md` section 12 and troubleshooting

## 13. Limits

- **LIM-01** Memory of the host pipeline and of the broker can be swapped; `doctor` reports swap encryption
- **LIM-02** The agent can read the current token; it is limited in repos, permissions, and lifetime
- **LIM-03** A `SIGKILL`, a stop beyond 60 s, or a failed revoke can leave tokens valid until their expiry.
  A TERM during a refresh still writes the new token, so cleanup attempts its revoke; each cleanup revoke has a 10-second limit, and concurrent attempts must fit the 60-second stop grace period
- **LIM-04** Permissions are per category, not per API call
- **LIM-05** The token can leave through any host the agent's allowlist allows
- **LIM-06** Harnesses with their own GitHub sign-in (Copilot, Claude) do not use the broker token
- **LIM-07** The fixed tmpfs folder contains tokens and state, not the app private key; it is inaccessible to the agent.
  The live check reveals token prefix and length only, repository names, and API results, not the token itself.
  The token and key remain exposed to their authorized process memory and to the existing LIM-01 and LIM-02 limits

## 14. Future

- **FUT-01** Phase B: Azure Key Vault signing behind `sign()`
- **FUT-02** Phase B or C: YubiKey PIV signing (key never in RAM)
- **FUT-03** Decide T2 (one-way socket from the host) versus T1
- **FUT-04** Broker opt-out instead of opt-in
- **FUT-05** Evaluate `jdx/fnox` and `isometry/ghait`
- **FUT-06** YAML config format
- **FUT-07** With an authorized `gh`: confirm the read-only CI permissions for `gh pr checks` and `gh run view`; capture the push error without Workflows; run AT-B01 to AT-B07 on Linux and macOS; confirm `exec -T` stdin on Podman
- **FUT-08** CI end-to-end broker tests against a mock GitHub API are deferred to issue #8, status to be decided; whether rootless Podman runs compose healthchecks on schedule through `docker-compose` remains unverified
- **FUT-09** Revoking tokens at a configured maximum age even when refresh fails is deferred to issue #7 (`broker_token_max_age`); GitHub's token lifetime is not changed by that future option

## 15. Implementation detail resolutions and remaining limit

- **OPEN-01** The plan's full configured grace and its intent to revoke before expiry conflict after a delayed refresh.
  BR-75 caps the grace at the expiry deadline, so a long-running command can lose access before the configured grace ends.
  Revocation before expiry cannot be guaranteed when a request fails; BR-73 attempts cleanup and LIM-03 states the limit
- **OPEN-02** Resolved by CMD-31 and CMD-32: a missing socket maps to `minting`, and waits are bounded
- **OPEN-03** Resolved by CMD-32: wait for proxy health before compose `up` of the broker and inspect the resulting state; warn on reused brokers, and recreate only the broker for `start` with explicit options and no running broker
- **OPEN-04** Resolved by CMD-33: missing or uncertain ownership fails closed, and a sibling-directory claim serializes stale recovery
- **OPEN-05** Resolved by BR-75 and CMD-35: use the inherited broker grace environment and report failures without an HTTP response
