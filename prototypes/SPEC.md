# Prototype spec: Go and Rust against Docker, with runc and Kata

Throwaway code that compares two languages on the same job.
Linux only.
It is not part of `sbxctr` and ships in no release.

## Command

`sbxproto <up|check|exec|down|compose-up|compose-down> [flags] [-- command]`

| Flag | Default | Meaning |
|---|---|---|
| `--name` | `sbxproto` | Project name, prefix of all object names |
| `--runtime` | `runc` | Docker runtime of proxy and agent: `runc` or `io.containerd.kata.v2` |
| `--proxy-runtime` | value of `--runtime` | Runtime of the proxy only |
| `--transport` | `socket` | Path from agent to proxy: `socket` or `net` |
| `--image` | `ghcr.io/bugrasan/sbx-proxy:1` | Image of all containers (Debian, bash, socat, squid) |
| `--file` | none | Compose file, for `compose-*` |

- Use the engine API through a library for `up`, `check`, `exec`, and `down`; never run the `docker` command there
- Connect with the standard Docker environment variables and negotiate the API version
- Pull the image only when it is missing
- Every container, network, and volume carries the label `sbxproto=<name>`
- An error goes to stderr with the failed step and object; exit code 1; `up` removes what it created when it fails

## Objects of `up`

- Network `<name>_ext`: bridge, subnet `172.30.10.0/24`
- Volume `<name>_egress`, mounted at `/run/egress`; the proxy mounts it read-write, the agent read-only
- Container `<name>.socket` (one-shot, always `runc`, user 0, network none): `chown 13:13 /run/egress`; wait for exit code 0, then remove it
- Container `<name>.upstream` (always `runc`, on `_ext`, IP `172.30.10.20`, user 0):
  `socat TCP-LISTEN:443,fork,reuseaddr SYSTEM:'echo upstream-ok'`
- Container `<name>.proxy` (user `13:13`, on `_ext` with IP `172.30.10.10`, read-only root, tmpfs `/tmp`):
  - squid with a config that allows CONNECT to `allowed.test:443` only, with `http_access deny all` last
  - squid resolves `allowed.test` and `denied.test` to the upstream IP: add both as extra hosts; set `hosts_file /etc/hosts`
  - pass the config without a host file (write it to `/tmp` from the container command)
  - `socket`: squid listens on `127.0.0.1:3128`; `socat UNIX-LISTEN:/run/egress/http.sock,fork,mode=666,unlink-early TCP:127.0.0.1:3128`
  - `net`: squid listens on `0.0.0.0:3128`; no socat
  - health check: port 3128 accepts a connection, and for `socket` the socket file exists; `up` waits for healthy, at most 90 s
- Container `<name>.agent` (user `1000:1000`):
  - `socket`: network none; `socat TCP-LISTEN:3128,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:/run/egress/http.sock`
  - `net`: only on network `<name>_int` (see below), IP `172.30.11.20`; `socat TCP-LISTEN:3128,bind=127.0.0.1,fork,reuseaddr TCP:172.30.11.10:3128`
  - bind mount: `./work-<name>` of the current directory (create it, owner 1000:1000) at `/workspaces`
- Network `<name>_int`, only for `net`: bridge, `internal`, subnet `172.30.11.0/24`, option
  `com.docker.network.bridge.gateway_mode_ipv4=isolated`; the proxy joins it with IP `172.30.11.10` before it starts
- Proxy and agent: `cap_drop ALL`, `no-new-privileges:true`, `init` on, restart policy `no`
- Addresses are static because Docker's embedded DNS may not work in Kata

`up` prints one JSON line: `{"step":"up","ms":<n>}`.

## `check`

Run every check, even after a failure.
Print one JSON line per check: `{"id":"C1","name":"...","pass":true,"detail":"<what was observed>"}`.
Then print `{"step":"check","passed":<n>,"failed":<n>}`; the exit code is 1 when a check failed.
Every command in the agent has a limit of 20 s; a timeout is a failed check, never a hang.

| ID | Name | Pass condition |
|---|---|---|
| C1 | runtime | inspect shows the requested runtime; `uname -r` in the agent equals the host's for `runc` and differs for Kata |
| C2 | allowed host | in the agent, `socat - PROXY:127.0.0.1:allowed.test:443,proxyport=3128` prints `upstream-ok` |
| C3 | denied host | the same for `denied.test` does not print `upstream-ok`, and socat reports 403; any other failure does not pass |
| C4 | direct egress | the agent cannot connect to `172.30.10.20:443` directly |
| C5 | host access | `sbxproto` listens on a free port of `0.0.0.0`; the agent reaches it on neither `172.30.10.1` nor `172.30.11.1`; as a control, the upstream container reaches it on `172.30.10.1` |
| C6 | exec result | `sh -c 'echo o; echo e >&2; exit 7'` returns stdout `o`, stderr `e`, and exit code 7, each separate |
| C7 | exec stdin | 1 MiB of random bytes on stdin of `sha256sum`, then end of input, gives the right hash |
| C8 | exec TTY | an exec with a TTY of 40 rows and 120 columns prints `40 120` for `stty size` (a resize right after the start is fine; retry for 5 s) |
| C9 | hardening | in PID 1's child and in an exec: UID 1000, `CapEff` 0, `NoNewPrivs` 1 |
| C10 | bind mount | a file the agent writes to `/workspaces` has the right content and owner 1000 on the host |
| C11 | exec time | median of 10 runs of `true` in ms; it passes when all exit 0 |

`check` finds runtime and transport from the labels or inspect output of the containers, not from flags.

## Other commands

- `exec -- <command>`: run in the agent; forward stdin, stdout, stderr, and the exit code; with a terminal on stdin, use a TTY in raw mode and follow window size changes
- `down`: remove everything with the label `sbxproto=<name>`, also after a partial `up`; exit code 0 when nothing exists; print `{"step":"down","ms":<n>,"left":<objects still there>}`
- `compose-up --file <f>` and `compose-down --file <f>`: start and wait for healthy, stop and remove volumes
  - Go: the Compose SDK (`github.com/docker/compose/v5`)
  - Rust: no such SDK, so run `docker compose` as a subprocess and read the services from `docker compose config --format json` and `ps --format json`
  - both print `{"step":"compose-up","ms":<n>,"services":{"<service>":"<state>"}}`

## Code

- Go: module `sbxproto` in `prototypes/go`; clients `github.com/moby/moby/client` and the Compose SDK
- Rust: crate `sbxproto` in `prototypes/rust`; `bollard` with `tokio`, `clap`, `serde_json`; commit `Cargo.lock`
- Keep it small and clear; unit tests only for pure logic (flag rules, spec building, output parsing)
- `prototypes/.gitignore` covers build output and `work-*`
