# Spec: GitHub token broker sidecar (phase A)

- Status: v3, 2026-12-01 (rebased onto `5-toml_conf`: TOML keys, `config` and `pm` command groups, `SBXI_` compose variables, service `proxy`), branch `feat/gh-auth-token`, version `5-toml_conf_broker`
- Scope: phase A – rootless Podman on Linux and macOS, through docker-compose and `sbxctr.sh`
- Base: an earlier handover (not in this repo) with scripts SCR-01 to SCR-03; this file replaces it and is the only spec for the implementation
- Evidence rule: "tested" names a test in this repo or an observed run; everything else says "unverified"

IDs: BR (broker design), KEY (key custody), CFG (configuration), CMD (`sbxctr.sh` commands), PRX (proxy), AGT (agent image), MAC (macOS), TST (tests), DOC (documentation), LIM (limits), FUT (future work).

## 1. Goal

- Agents get short-lived GitHub App installation tokens, limited to named repos and permissions
- The GitHub App's private key never enters the agent container, not even as a path
- Tokens refresh before their one-hour expiry and are revoked on stop and at a maximum runtime
- git (HTTPS) and `gh` in the agent pick up the current token with no manual step
- The broker is opt-in for now (`gh_broker = "on"`); it becomes opt-out later (FUT-04)

## 2. Topology

```text
host: age -d key.age ──stdin──> docker-compose exec -T token-broker broker-load-key ──FIFO──> gh-app-token (memory only)

agent (network none) ── /run/egress/http.sock ────────> proxy :3128 (agent rules)  ──> internet
broker (network none) ─ /run/egress-broker/http.sock ─> proxy :3129 (broker rules) ──> api.github.com only
agent ── /run/broker/token.sock (read-only volume) ──> broker: current token, one per connection
```

- **BR-01** New service `token-broker`, one per compose project, container name `<name>.token-broker`, image `localhost/token-broker:1` built from `Dockerfile.broker`
- **BR-02** `network_mode: none`, like the agent; it reaches the proxy only through its own socket (handover DEC-11 and SVC-10: one socket and one Squid port per client, for separate logs and allowlists)
- **BR-03** Inside the broker, `socat TCP-LISTEN:3128,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:/run/egress-broker/http.sock` gives `curl` a local proxy; the broker sets `HTTPS_PROXY=http://127.0.0.1:3128`
- **BR-04** The broker serves the current token on `/run/broker/token.sock` (volume `broker-sock`); the agent mounts that volume read-only
- **BR-05** Hardening: user `10015:10015`, `read_only: true`, `tmpfs: [/tmp]`, `cap_drop: [ALL]`, `no-new-privileges:true`, `pids_limit: 64`, `init: true`, `stop_grace_period: 60s`, `restart: "no"` (fail closed: a stopped broker means no token)
- **BR-06** UID 10015 differs from the agent (1000) and Squid (13), so files and log lines on shared volumes stay attributable
- **BR-07** Health check: `test -S /run/broker/token.sock`; interval 2s, `start_period` 150s, retries 15; the agent `depends_on` `token-broker: condition: service_healthy`
- **BR-08** Stop order: compose stops the agent, then the broker, then the proxy, so the revoke call still has its proxy (compose stops in dependency order)

## 3. Key custody (phase A: T1)

- **KEY-01** At rest: an age-encrypted PEM file on the host, default `~/.config/sbxctr/gh-app.pem.age`, encrypted to a passphrase or to an `age-plugin-yubikey` identity
- **KEY-02** The key is decrypted on the host only, by `age -d`, which prompts on the host terminal (passphrase, or YubiKey PIN and touch)
- **KEY-03** Delivery: `age -d [-i <gh_age_identity>] <gh_key_file> | docker-compose exec -T token-broker broker-load-key`
- **KEY-04** In the broker, `broker-entrypoint` creates `/tmp/key/` (mode 0700) and a FIFO `/tmp/key/key.fifo` (mode 0600) before it starts `gh-app-token`; a FIFO stores no data on the filesystem
- **KEY-05** `gh-app-token` reads the FIFO once into the unexported shell variable `APP_KEY`, with a time limit `GH_APP_KEY_TIMEOUT` (default 120 s), then removes the FIFO and its folder
- **KEY-06** `gh-app-token` checks the key with `openssl pkey -noout -in <(printf '%s\n' "$APP_KEY")`; a missing, empty, or invalid key exits with 3 and no request
- **KEY-07** Signing: one function `sign()` runs `openssl dgst -sha256 -sign <(printf '%s\n' "$APP_KEY") -binary`; the key passes through a `/dev/fd` pipe, never a file (tested here with OpenSSL 3.5)
- **KEY-08** `APP_KEY` is never exported; the wrapped command (`timeout … socat …`) runs through `env -u …` and gets no key in its environment
- **KEY-09** The key never appears in a host file, a container file, an environment variable, a command line, `podman inspect`, or the Podman secret store; on the host it passes through the memory of `age`, `docker-compose`, and the Podman service (untested)
- **KEY-10** Every broker start needs the key again: `pm up`, `pm start`, and `pm broker-restart` repeat KEY-03
- **KEY-11** Host mode stays: without `GH_APP_KEY_FIFO`, `gh-app-token` reads the file named by `GH_APP_KEY` into `APP_KEY` and signs the same way
- **KEY-12** Limits: process memory can be swapped (LIM-01); a process running as UID 10015 in the broker could read its memory (unverified under `no-new-privileges`)

## 4. Broker scripts (`broker/`)

Base: the earlier scripts SCR-01 v5 (`gh-app-token`), SCR-02 v3 (`gh-token-client`), and SCR-03 v3 (`broker-entrypoint`), tested against a mock GitHub API.
The read-only originals are in `/workspaces/sandbox-container/gh-auth-token/` (never commit that folder).

### 4.1 `broker/gh-app-token` (bash; image path `/usr/local/bin/gh-app-token`)

Keep every behavior of SCR-01 v5, and change:

- **BR-10** `load_key()` per KEY-05, KEY-06, KEY-11; called once by `installations`, `mint`, and `run` before the first signature; `revoke` and `credential` need no key
- **BR-11** `jwt()` uses `sign()` (KEY-07) instead of `-sign "$GH_APP_KEY"`
- **BR-12** Environment: `GH_APP_KEY_FIFO` (FIFO path), `GH_APP_KEY_TIMEOUT` (seconds, default 120), `GH_APP_KEY` (file path, host mode); `GH_APP_KEY_FIFO` wins when both are set
- **BR-13** The wrapped command loses `GH_APP_KEY`, `GH_APP_KEY_FIFO`, `GH_APP_KEY_TIMEOUT`, `GH_APP_CLIENT_ID`, and `GH_APP_INSTALLATION_ID`
- **BR-14** Exit codes: 2 invalid input (repos, permissions, refresh), 3 key missing, empty, invalid, or not delivered in time, 1 other failures; `run` passes the command's code through, 143 on TERM, 130 on INT
- **BR-15** Update the usage header for the new variables

### 4.2 `broker/broker-entrypoint` (bash; `/usr/local/bin/broker-entrypoint`)

- **BR-20** Requires `BROKER_REPOS` and `BROKER_PERMS` (JSON object); exits 2 if missing
- **BR-21** Starts the egress bridge of BR-03 in the background, unless `BROKER_EGRESS_SOCK` is empty (tests)
- **BR-22** Creates the FIFO of KEY-04 under `BROKER_KEY_DIR` (default `/tmp/key`), exports `GH_APP_KEY_FIFO`, then `exec gh-app-token run --refresh="${BROKER_REFRESH:-2700}" "$BROKER_REPOS" "$BROKER_PERMS" -- timeout "${BROKER_MAX_RUNTIME:-4h}" socat "UNIX-LISTEN:${BROKER_SOCK:-/run/broker/token.sock},fork,max-children=${BROKER_MAX_CLIENTS:-8},mode=666,unlink-early" SYSTEM:'cat "$GH_TOKEN_FILE"'`
- **BR-23** Overridable paths for tests: `BROKER_SOCK`, `BROKER_EGRESS_SOCK` (default `/run/egress-broker/http.sock`), `BROKER_KEY_DIR`, `BROKER_PROXY_PORT` (default 3128)
- **BR-24** `pids_limit >= 4 * BROKER_MAX_CLIENTS + 16`; each socket connection costs about 4 processes

### 4.3 `broker/broker-load-key` (sh; `/usr/local/bin/broker-load-key`)

- **BR-30** Waits up to `BROKER_LOAD_WAIT` seconds (default 30) for the FIFO `${BROKER_KEY_DIR:-/tmp/key}/key.fifo`, then copies stdin into it with `cat`
- **BR-31** Exits 1 with `broker-load-key: broker is not waiting for a key` if the FIFO does not appear; exits 1 if stdin is empty
- **BR-32** Never writes the key anywhere but the FIFO

### 4.4 `broker/gh-token-client` (sh; agent image `/usr/local/bin/gh-token-client`)

Keep SCR-02 v3, and change:

- **BR-40** `gh` subcommand: when `$GH_BROKER_SOCK` is not a socket (broker off), run `"$GH_REAL" "$@"` unchanged, with no token; when it is a socket but the read fails, exit 1 with `broker unreachable`
- **BR-41** `credential get` stays silent without a socket or token, so git falls back to its normal behavior
- **BR-42** Every socket read has a time limit, `GH_BROKER_TIMEOUT` (default 10 s), so a hung broker cannot hang git or `gh`

## 5. Images

- **BR-50** `Dockerfile.broker`: `FROM docker.io/library/debian:trixie-slim`; install `bash openssl curl jq socat ca-certificates`; user and group `broker` 10015:10015 with no home and no login shell; `mkdir /run/broker /run/egress-broker`; copy `broker/gh-app-token`, `broker/broker-entrypoint`, `broker/broker-load-key` to `/usr/local/bin/` with mode 0755; `USER 10015:10015`; `ENTRYPOINT ["/usr/local/bin/broker-entrypoint"]`; fail the build if `id -u broker` is not 10015
- **AGT-01** `Dockerfile.agent` copies `broker/gh-token-client` to `/usr/local/bin/gh-token-client` (0755)
- **AGT-02** At build time, find the real `gh` with `command -v gh`; if it exists and is not `/usr/local/bin/gh`, write the shim `/usr/local/bin/gh`: `#!/bin/sh` + `GH_REAL=<path> exec /usr/local/bin/gh-token-client gh "$@"`; without a real `gh`, write no shim
- **AGT-03** System git configuration: `git config --system --add credential.helper ''` then `git config --system --add credential.helper '!/usr/local/bin/gh-token-client credential'` (the empty value resets earlier helpers, per gitcredentials)
- **AGT-04** `ENV GH_BROKER_SOCK=/run/broker/token.sock GH_TOKEN_HOST=github.com`
- **AGT-05** With the broker off, the agent behaves as before: the helper is silent, and the shim runs the real `gh` unchanged
- **AGT-06** `~/.gitconfig` and `.git/config` in the agent can add helpers after the system level; the setup is a convenience, not a control

## 6. Proxy

- **PRX-01** `templates/squid.conf` goes to `# sbxctr-template: 3`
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
- **PRX-06** `cfg-01-compose.yaml`, service `proxy`, command: after the existing agent bridge, add `if [ -d /run/egress-broker ]; then socat UNIX-LISTEN:/run/egress-broker/http.sock,fork,mode=666,unlink-early TCP:127.0.0.1:3129 & fi` (a `||` list in the background would end at once and trip `wait -n`); the folder exists only when `cfg-02-broker.yaml` mounts it
- **PRX-07** When the broker is on, `sbxctr.sh` refuses to start if `local/squid.conf` has no line matching `^http_port 127\.0\.0\.1:3129 name=broker` and prints how to update (`config policy --diff`)

## 7. Compose override `cfg-02-broker.yaml`

- **BR-60** Added to `COMPOSE_FILE` only when the broker is on, after `cfg-01-compose-podman.yaml` and before the mounts file
- **BR-61** `token-broker` service per BR-01 to BR-07; `build: {context: ., dockerfile: Dockerfile.broker}`, `image: ${BROKER_IMAGE:-localhost/token-broker:1}`
- **BR-62** Broker environment, from variables `sbxctr.sh` exports (CFG-20):
  - `GH_APP_CLIENT_ID: ${SBXI_GH_CLIENT_ID:?…}`, `GH_APP_INSTALLATION_ID: ${SBXI_GH_INSTALLATION_ID:?…}`
  - `BROKER_REPOS: ${SBXI_GH_REPOS:?…}`, `BROKER_PERMS: ${SBXI_GH_PERMS_JSON:?…}`, `BROKER_REFRESH: ${SBXI_GH_REFRESH:-2700}`, `BROKER_MAX_RUNTIME: ${SBXI_GH_MAX_RUNTIME:-4h}`, `GH_APP_KEY_TIMEOUT: ${SBXI_GH_KEY_TIMEOUT:-120}`
  - `HTTPS_PROXY`, `https_proxy`: `http://127.0.0.1:3128`; `NO_PROXY`, `no_proxy`: `localhost,127.0.0.1,::1`
- **BR-63** Broker volumes: `broker-sock:/run/broker`, `egress-broker:/run/egress-broker:ro`; `depends_on: proxy: condition: service_started`
- **BR-64** `proxy` gets `egress-broker:/run/egress-broker`
- **BR-65** `socket-owner` gets both volumes and the command `["sh", "-c", "chown 13:13 /run/egress /run/egress-broker && chown 10015:10015 /run/broker"]`
- **BR-66** `agent`: `broker-sock:/run/broker:ro`; `depends_on: token-broker: condition: service_healthy`; environment `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_COMMITTER_NAME`, `GIT_COMMITTER_EMAIL` from `${SBXI_GIT_NAME:?…}` and `${SBXI_GIT_EMAIL:?…}`
- **BR-67** Top-level `volumes: {broker-sock: {}, egress-broker: {}}`
- **BR-68** Header comments in the style of `cfg-01-compose.yaml`; mark the file untested on a container engine

## 8. Configuration (`sbxctr.sh`)

TOML config files of `docs/spec-toml-config.md` (AD-20, AD-28): the user file `config.toml` and the project file `sbxctr.toml`; sections and precedence follow its S3 and S6; empty counts as unset.
Every broker key is allowed in both files (`user,project`).
The keys `gh_key_file` and `gh_age_identity` take a path: `~` or `~/` expands to `$HOME`; a relative path resolves against `~/` in the user file and against the project root in the project file; an absolute path stays as is.
Each key also has the environment name `SBXCTR_<KEY>` (S5), for example `SBXCTR_GH_BROKER`.

| Key | Files | Sections | Lookup container | Default | Check |
|---|---|---|---|---|
| `gh_broker` | user,project | general | – | `off` | `on` or `off` |
| `gh_repos` | user,project | container.broker | broker | repo name of `origin` (CFG-10) | `^[A-Za-z0-9._-]+(,[A-Za-z0-9._-]+)*$`; entries `.` and `..` rejected |
| `gh_perms` | user,project | container.broker | broker | `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read` | CFG-11 |
| `gh_refresh` | user,project | container.broker | broker | `2700` | integer 300 to 3300 |
| `gh_max_runtime` | user,project | container.broker | broker | `4h` | `^[0-9]+[smhd]?$`, not 0 |
| `gh_client_id` | user,project | container.broker | broker | – | non-empty when the broker is on |
| `gh_installation_id` | user,project | container.broker | broker | – | digits |
| `gh_key_file` | user,project | container.broker | broker | `~/.config/sbxctr/gh-app.pem.age` | readable file; `~/` expands; relative path rule above |
| `gh_age_identity` | user,project | container.broker | broker | empty (passphrase) | readable file when set; `~/` expands; relative path rule above |
| `gh_key_timeout` | user,project | container.broker | broker | `120` | integer 10 to 600 |
| `git_author` | user,project | general, container, container.agent | agent | `host` | `host` or `app` |
| `git_app_name` | user,project | general, container, container.agent | agent | – | required when `git_author = "app"` |
| `git_app_email` | user,project | general, container, container.agent | agent | – | required when `git_author = "app"` |

- **CFG-01** All keys go into `CONF_KEYS` with their sections and a one-line explanation, so `config gen`, `config keys`, `config show`, `config validate`, and `init` list and check them; the key table marks every broker key with the files `user,project`
- **CFG-10** Default repo: `git -C "$PROJECT_DIR/$NAME" remote get-url origin`; strip a trailing `/` and `.git`; take the part after the last `/` or `:`; keep its case; die with a hint to set `gh_repos` if nothing remains
- **CFG-11** Permissions: comma-separated `name:level`; name `^[a-z_]+$`, level `read`, `write`, or `admin`; no duplicates; converted to a JSON object with `jq -nc`; any error dies before compose runs
- **CFG-12** Git identity: `host` reads `user.name` and `user.email` with `git -C "$PROJECT_DIR/$NAME" config`; `app` uses `git_app_name` and `git_app_email`; empty values die with a hint
- **CFG-20** With the broker on, `export_compose_env` exports `SBXI_GH_CLIENT_ID`, `SBXI_GH_INSTALLATION_ID`, `SBXI_GH_REPOS`, `SBXI_GH_PERMS_JSON`, `SBXI_GH_REFRESH`, `SBXI_GH_MAX_RUNTIME`, `SBXI_GH_KEY_TIMEOUT`, `SBXI_GIT_NAME`, `SBXI_GIT_EMAIL` (internal compose variables, spec-toml-config S7), and adds `cfg-02-broker.yaml` to `COMPOSE_FILE` (BR-60)
- **CFG-21** Checks of CFG-10 to CFG-12, PRX-07, the key file, `age` on `PATH`, and `age-plugin-yubikey` on `PATH` when the identity file mentions `AGE-PLUGIN-YUBIKEY`, run before any compose command of `up`, `start`, and `broker-restart`

## 9. Commands (`sbxctr.sh`)

- **CMD-01** `pm up [--build]` with the broker on:
  1. checks (CFG-21)
  2. `docker-compose up -d [--build] token-broker` (starts `socket-owner` and `proxy` too)
  3. key load (KEY-03); on failure: `docker-compose stop token-broker`, then die with `key load failed; the agent was not started`
  4. `docker-compose up -d [--build]` for all services; compose waits for the healthy broker
  5. `check_agent_git` as today
- **CMD-02** `pm start` with the broker on: `docker-compose start proxy token-broker`, key load, then `docker-compose start`
- **CMD-03** New `pm broker-restart`: needs the broker on; `docker-compose up -d --no-deps --force-recreate token-broker`, then key load; the agent keeps running and reconnects per request; the old broker revokes its token on stop
- **CMD-04** `pm stop`, `pm down`, `pm ps`, `pm build`, `pm proxy-restart`, and `pm test` keep their behavior; they skip the settings checks of CFG-21 and export placeholder values, so `cfg-02-broker.yaml` interpolates and a broken config never blocks a stop; `down` and `stop` treat an invalid `gh_broker` as `on`; with the broker on, `pm test` exports `SBXI_GH_BROKER=on` for `tests/acceptance.sh`
- **CMD-05** Top-level `broker-restart` forwards to the runtime group, like `up`; completion (bash and zsh) and `usage` list it
- **CMD-06** With the broker off, all commands behave exactly as in version 5, except the cleanup of CMD-08
- **CMD-07** `pm up` and `pm start` with a broker that already runs and holds its key do not load the key again and do not prompt; only a broker that is not running gets the key load (CMD-01 step 3, CMD-02)
- **CMD-08** `pm stop` and `pm down` also stop (`stop`) or remove (`down`) an existing `token-broker` container after `gh_broker` was switched off, so the broker never outlives its setting; with no broker container, they behave as in version 5
- **CMD-10** New top-level `doctor` (no project needed): one line per check, `ok` or `failed`, with the version found and the floor; green and red only on a terminal without `NO_COLOR`; exit 1 if a required check fails; never starts a service or machine
  - required: `bash` 4.3 or later (the bash running the script), `podman`, `docker-compose`, `git` 2.48 or later, `jq`, `age`
  - required on Linux: `systemctl` present, `XDG_RUNTIME_DIR` set
  - required on macOS: Homebrew GNU tools on `PATH` (MAC-02), and a running Podman machine (`podman machine inspect --format '{{.State}}'` prints `running`)
  - optional: `age-plugin-yubikey`, `shellcheck`, `bats`
  - info only: swap encryption (CMD-11)
  - versions: the first of the first 3 output lines of `--version` (`shellcheck` prints it on line 2)
  - floors: only Git 2.48 (relative worktrees) and bash 4.3 (namerefs) are verified needs; other tools show their version with no floor
- **CMD-11** Swap info, never fails:
  - Linux: read `/proc/swaps`; no entries: `no swap`; `/dev/zram*`: `zram (in memory)`; `/dev/dm-*` or `/dev/mapper/*`: `encrypted` if `/sys/block/<dm>/dm/uuid` starts with `CRYPT-`, else `encryption unknown` (LVM on LUKS has an `LVM-` uuid); files and other devices: `encryption unknown`
  - macOS: `sysctl -n vm.swapusage` contains `(encrypted)`: `encrypted`, else `not encrypted`
  - else `unknown`
  - `SBXCTR_ROOT` prefixes the `/proc` and `/sys` paths; it is a test-only hook
- **CMD-12** `exec --service broker [--] [<command>...]` runs a command in the broker container, like `--service agent|proxy`; it needs the broker on and stops with a hint when it is off; the help line reads `exec [--service agent|proxy|broker]` and the option text `service: agent (default), proxy, or broker`
- **CMD-20** `config validate` warns (not fails) when the broker is on and a mount target is `.config`, `.config/gh`, or below `.config/gh`: personal `gh` credentials would bypass the broker; the warning appears once per run
- **CMD-21** `config validate` loads `gh_broker` with the other keys; with `--project` it also considers `gh_broker` from the user file, so a broker turned on there still triggers the CMD-20 warning
- **CMD-30** `readonly VERSION=5-toml_conf_broker` in the tagged format of spec-toml-config S10; `-v`, `--version`, `usage`, and `doctor` print it; `install` refuses the tagged build

## 10. macOS (Podman machine)

- **MAC-01** The script needs bash 4.3 or later; at start, if `BASH_VERSINFO` is older, exit 2 with a hint to install bash with Homebrew
- **MAC-02** On Darwin, prepend the Homebrew GNU folders to `PATH` when they exist: `<prefix>/opt/coreutils/libexec/gnubin`, `<prefix>/opt/findutils/libexec/gnubin`, `<prefix>/opt/gnu-sed/libexec/gnubin`; `<prefix>` is `brew --prefix` when `brew` exists, else `/opt/homebrew`, then `/usr/local`; the script uses `realpath -m`, `readlink -f`, and `find -printf`
- **MAC-03** `export_compose_env`: on Linux unchanged (`XDG_RUNTIME_DIR`, `systemctl --user start podman.socket`, `$XDG_RUNTIME_DIR/podman/podman.sock`); on Darwin: `podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}'`, die with `podman machine is not running; run: podman machine start` if the state is not `running` or the path is empty
- **MAC-04** `script_version` drops the GNU-only sed command `T`: `sed -n '/^readonly VERSION=[0-9][0-9]*\(-[a-z0-9][a-z0-9]*\)\{0,1\}$/{s/^readonly VERSION=//p;q;}'`; it matches `<n>` and `<n>-<tag>`
- **MAC-05** Bind mounts work only for folders shared into the machine; the default share is `$HOME`, so `~/code` works (Podman documents `$HOME:$HOME` as the default)
- **MAC-06** All macOS behavior is untested; bats stubs `uname`, `brew`, and `podman`

## 11. Tests

- **TST-01** `tests/mock-github-api.py`: the earlier mock (GET installations, POST mint `ghs_<n>`, DELETE revoke, log file); also log the JWT `iss` claim
- **TST-02** `tests/broker.bats` against the mock (no container engine): key via FIFO, key timeout exit 3, invalid key exit 3, host mode via `GH_APP_KEY`, JWT verifies with the public key, no key file written (scan the work and key folders), `APP_KEY` absent from the wrapped command's environment and from `/proc/<pid>/environ`, mint, refresh at a short interval with revoke of the old token, TERM revokes and exits 143, max runtime exits 124 and revokes, invalid input exits 2 before any request, `broker-load-key` success, no FIFO, and empty stdin, client `token`, credential host checks, `gh` passthrough without a socket (BR-40)
- **TST-03** `tests/sbxctr*.bats` with stubbed tools: new keys, their sections, and precedence, defaults (CFG-10 to CFG-12), `COMPOSE_FILE` with and without the broker, command sequence of CMD-01 to CMD-03 (stub `docker-compose` and `age` log their arguments; key-load failure path), PRX-07, CMD-10 and CMD-11 output and exit codes (stub tools and files), CMD-20, MAC-01 to MAC-04 (stub `uname`, `podman machine inspect`), CMD-30, completion lists `broker-restart` and `doctor`
- **TST-04** `tests/acceptance.sh`, only with `SBXI_GH_BROKER=on` (set by `pm test`):
  - AT-B01: no `/run/secrets` and no `GH_APP_` variables in the agent
  - AT-B02: `gh-token-client token | cut -c1-4` prints `ghs_`
  - AT-B03: `printf 'protocol=https\nhost=example.com\n\n' | GIT_TERMINAL_PROMPT=0 git credential fill` prints no `password=`
  - AT-B04: `touch /run/broker/x` fails in the agent
  - AT-B05: no `GH_TOKEN`, `GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN`, or `GITHUB_ENTERPRISE_TOKEN` in the agent
  - AT-B06: in the broker, `curl --noproxy '*' -m 5 https://api.github.com` fails, and through the proxy `https://example.com` returns 403
  - AT-B07: 50 parallel `gh-token-client token` calls succeed, then AT-B02 passes
- **TST-05** Run: `bats tests/`, `shellcheck sbxctr.sh broker/gh-app-token broker/broker-entrypoint broker/broker-load-key broker/gh-token-client tests/acceptance.sh`

## 12. Documentation

- **DOC-01** New `docs/github-app-setup.md`: one-time setup, because it adds initial effort
  - register the app (personal and organization URLs), webhook off, only on this account
  - permissions: required (Metadata read, automatic; Contents, Issues, Pull requests read and write); recommended read-only Actions, Checks, Commit statuses (REST endpoints verified in GitHub's "Permissions required for GitHub Apps"; whether `gh pr checks` and `gh run view` need more is unverified, FUT-07)
  - section with a fixed anchor "Workflows permission": pushes that change `.github/workflows/` need Workflows write; it is off by default because it lets the agent change CI that runs with repository secrets; how to add it (app settings, accept the new permission on the installation, add `workflows:write` to `gh_perms`)
  - install with "Only select repositories"; every project's repo must be in the selection (one app serves all projects)
  - note the client ID and the installation ID (`gh-app-token installations` on a host with network, or the installation's settings URL)
  - private key: download, encrypt with age at once, delete the plain file; passphrase (`age -p`) or YubiKey (`age-plugin-yubikey` identity and recipient); user config keys
  - branch ruleset for agentic development (recommended): steps from GitHub's "Creating rulesets for a repository"; rules: restrict deletions, block force pushes, require a pull request with 1 approval; the app stays off the bypass list; optional admin bypass "For pull requests only"; rulesets need a public repo on GitHub Free, or Pro, Team, Enterprise Cloud
  - "Require signed commits" is not supported: the agent cannot sign, so its pushes would fail
- **DOC-02** `INSTRUCTIONS.md`: broker section (enable, keys, `pm up` prompt, `pm broker-restart`, `doctor`, macOS notes, troubleshooting entries linking to the Workflows anchor, key-load failure, PRX-07)
- **DOC-03** `README.md`: file table, commands, layout notes, status; todo list: evaluate `jdx/fnox` and `isometry/ghait` for phase B or C, T2 decision, YAML config, broker opt-out, macOS test run, Azure Key Vault (phase B), YubiKey PIV signing (phase B or C)
- **DOC-04** `docs/arch-decisions.md`: AD-32 per-client proxy listeners (DEC-11), AD-33 broker without network, AD-34 key over stdin into memory (T1) and why not Podman secrets, tmpfs files, or a host signer, AD-35 broker keys in the TOML config files, AD-36 withdrawn version label, AD-37 macOS through Homebrew GNU tools
- **DOC-05** `docs/dev-faq.md`: broker questions (where is the key, why a FIFO, why UID 10015, how to see broker logs, how tokens are revoked, why my `gh` credentials bypass the broker)
- **DOC-06** `docs/tech-debt.md`: TD-07 swap exposure of the in-memory key, TD-08 git helpers in user-writable config, TD-09 macOS untested
- **DOC-07** `CHANGELOG.md`: `## [5-toml_conf_broker]` with Added, Changed

## 13. Limits

- **LIM-01** Memory of the host pipeline and of the broker can be swapped; `doctor` reports swap encryption
- **LIM-02** The agent can read the current token; it is limited in repos, permissions, and lifetime
- **LIM-03** A `SIGKILL` or a stop beyond 60 s leaves tokens valid until their hour ends; a TERM during a refresh still writes the new token, so cleanup revokes it; cleanup revokes use a 10 s limit each to fit the 60 s grace period
- **LIM-04** Permissions are per category, not per API call
- **LIM-05** The token can leave through any host the agent's allowlist allows
- **LIM-06** Harnesses with their own GitHub sign-in (Copilot, Claude) do not use the broker token

## 14. Future

- **FUT-01** Phase B: Azure Key Vault signing behind `sign()`
- **FUT-02** Phase B or C: YubiKey PIV signing (key never in RAM)
- **FUT-03** Decide T2 (one-way socket from the host) versus T1
- **FUT-04** Broker opt-out instead of opt-in
- **FUT-05** Evaluate `jdx/fnox` and `isometry/ghait`
- **FUT-06** YAML config format
- **FUT-07** With an authorized `gh`: confirm the read-only CI permissions for `gh pr checks` and `gh run view`; capture the push error without Workflows; run AT-B01 to AT-B07 on Linux and macOS; confirm `exec -T` stdin on Podman
