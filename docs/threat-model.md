# Threat model – agent sandbox

This file says what the sandbox defends against, and what it does not.
It is the yardstick for security findings from reviews, human or automated ([AD-76](arch-decisions.md#ad-76--a-threat-model-as-the-yardstick-for-review-findings)).
It follows the four questions of the [Threat Modeling Manifesto](https://www.threatmodelingmanifesto.org/), as summarized in the [OWASP Threat Modeling Cheat Sheet](https://raw.githubusercontent.com/OWASP/CheatSheetSeries/master/cheatsheets/Threat_Modeling_Cheat_Sheet.md):
what are we working on, what can go wrong, what are we going to do about it, and did we do a good enough job.
There is no single industry standard for threat models; the cheat sheet says so too.

## TM-01 – System (what are we working on)

Components:
- the host: you, the `sbxctr` binary and the programs it runs (`git`, `docker-compose`, `age`), Podman or Docker, and the project folder (`docs/spec-layout-v2.md`, LY)
- `agent`: the container the AI agent works in
- `proxy`: Squid with an allowlist, the only way out to the network; its image can also intercept TLS and add tokens (AD-95), but no `squid.conf` of the sandbox uses that yet, and nothing sends it a token
- `broker`: mints short-lived GitHub App tokens, when `[broker] enabled = "on"` (`docs/spec-gh-token-broker.md`)
- `socket`: a one-shot helper that sets the owner of the proxy socket volume

Trust boundaries:
- B1 agent ↔ host files: the bind mounts `mnt-workspaces/` at `/workspaces` and the `mnt-home/` entries (WS-01, WS-06), and the copies that `keep` writes to `sbx-keep/`, which the agent never sees (KP)
- B2 agent ↔ network: the agent has `network_mode: none` and reaches the proxy only through a Unix socket
- B3 agent ↔ GitHub credentials: the agent reads a token from the broker socket; the App private key stays in the broker's memory; on the host it goes from `age` to `docker-compose exec` through a pipe, never through a file or `sbxctr` itself (AD-89)
- B4 agent-writable data ↔ sandbox config: `sbx-base/`, `sbx-local/`, `sbxctr.toml`, the user config, and the base fetch from `base_repo`

## TM-02 – Assets

- host files outside the mounts, and the rights of the host user
- credentials: the GitHub App private key and SSH keys, and those in the copies in `sbx-keep/`
- your Git identity on the host (name and email)
- the network policy: only allowlisted hosts are reachable
- the sandbox config, because it defines the walls of TM-04

## TM-03 – Attacker

The agent is untrusted.
A prompt injection, for example in a README, an issue, or a web page it reads, can steer it.
It can:
- read and write everything below its mounts, including the Git data of the repos in `mnt-workspaces/`
- run any code in the container as its user
- send requests through the proxy, and read a token from the broker when the broker is on
- wait until you run `sbxctr` later, for example `update`, `build`, or `up`

## TM-04 – Threats and responses (what can go wrong, and what we do about it)

Each threat uses a STRIDE category; each response is mitigate, eliminate, transfer, or accept.

| Boundary | Threat (STRIDE) | Response | Rules |
|---|---|---|---|
| B1 | Tampering: the agent writes files that define the sandbox | Mitigate: `sbx-base/`, `sbx-local/`, `sbxctr.toml`, and the user config are never mounted into the agent; `up` refuses a compose config that mounts them | LY-05, IV-01 |
| B1 | Tampering: the agent prepares files, names, or symlinks that `keep` copies to the host | Mitigate: only paths you name, into a new folder that is never mounted; `sbxctr` follows no symlink of a copy; the printed steps never copy into an existing entry of `mnt-home/`, where a symlink of the agent could lead `cp` outside the project. Accept: symlinks, setuid files, and size inside a copy, because the agent can create the same in `mnt-workspaces/` | KP-08 to KP-13 |
| B2 | Information disclosure: the agent sends data to any host | Mitigate: agent `network_mode: none`; Squid allows only the hosts in `squid.conf` | IV-01, `sbx-base/squid.conf` |
| B3 | Information disclosure, elevation of privilege: the agent gets the App key or a broad token | Mitigate: the key never enters the agent; tokens are short-lived and limited to named repos and permissions | `docs/spec-gh-token-broker.md`, BR-04, BR-05 |
| B3 | Information disclosure: `keep --service broker` copies a live token to the host | Mitigate: only on your command, with a warning; `sbx-keep/` has mode `0700` | KP-09, KP-12 |
| B1 | Information disclosure: the agent learns your Git name and email | Mitigate: they are shared only with `[agent] git_author = "host"`, which you choose; the default is `none` | WS-08 |
| B4 | Tampering, elevation of privilege: agent-written data becomes sandbox config; `sbxctr test` runs `acceptance.sh` with bash on the host, and `docker-compose` reads the compose files on the host, so a tampered base can run code as you | Mitigate: shadows and `diff` show local changes; `MANIFEST` flags edits in `sbx-base/`; a `base_repo` whose repo folder, `.git`, gitdir, or commondir the agent can write is refused; invariant checks run before every `up`; a project that the agent writes in `mnt-workspaces/` or `mnt-home/` is refused | SH-01 to SH-07, MF-01, CM-01, CM-09, SY-02, IV-01, AD-93 |
| B2 | Spoofing: a forged server gets a token, or answers the agent, once the proxy opens the TLS connection itself | Mitigate: the image has `squid-openssl`, which refuses a certificate of an unknown CA or for another host name; a live test checks both | AD-95, `tests/live/proxy-image.bats` |
| B2 | Information disclosure, elevation of privilege: the agent reaches the host, the LAN, or a host that is not allowed through the proxy, with an IP address, an allowed name that points to a private address, or another name in TLS or `Host` than in `CONNECT` | Mitigate, once the `squid.conf` of the proxy image is in use: only names of the list on port 443 with TLS, no private address, and the rules apply again to each decrypted request; a live test checks each case | AD-99, `tests/live/squid-conf.bats` |
| B2 | Information disclosure: the log of the proxy, which decrypts the traffic, holds logins | Mitigate: no headers and no query string in the log; the file is in memory | AD-99 |
| B4 | Tampering: the proxy uses other hosts than the user set, because a file is not mounted at the place that Squid reads | Mitigate: another path or format needs a new major version of the image; `sbxctr` checks each entry, as Squid ignores a wrong one | AD-99 |
| B3 | Information disclosure: the agent gets a token that the proxy holds, or gets it sent to another host, once tokens are in use | Mitigate: the tokens reach the proxy through a pipe into a volume in memory, which only the proxy mounts, read-only; the helper gives a token only for the exact host name, refuses a file with a bad line, and never prints a value; a `squid.conf` with tokens refuses requests without TLS first | AD-95 |
| B4 | Tampering: a tag in the registry moves, so a container starts another image without notice | Mitigate: `IMAGES.lock` pins each published image to a digest, except a service whose `pull_policy` asks for a moving tag (IL-03); `update` reports a new one and asks before it writes it; the registry itself stays trusted (TM-05) | IM-05, CM-05, AD-85 |
| B4 | Tampering: names, paths, and TOML values that the agent wrote become part of a command on the host | Mitigate: `sbxctr` runs every program with an argument list, never through a shell, and puts `--` or a fixed prefix before names (AD-88); a printed command to paste quotes them; `unsafe` Rust is forbidden | AD-88, AD-70 |
| B4 | Tampering: names that the agent chose send escape sequences to the host terminal | Mitigate: messages and status lines print `?` for a control character | WS-04 |
| All | Elevation of privilege: Linux capabilities in the agent | Mitigate: `cap_drop: ALL`, an empty `cap_add`, and `no-new-privileges` | IV-01, `sbx-base/compose.yaml` |
| All | Denial of service inside the container (CPU, disk, a fetch that fails) | Accept | – |

## TM-05 – Out of scope (trusted by assumption)

- you, the host, the kernel, and the container runtime; container escapes through their bugs
- setups you build by hand on the host, for example symlinks inside a `.git` folder, `git-new-workdir` copies, or compose shadows that add mounts or volumes
- `up --unsafe`, which you choose knowingly (IV-04)
- the sources you choose: `base_repo` and `base_ref`, GHCR, and the base images
- the build of `sbxctr`: the crates in `Cargo.lock`, the Rust toolchain, and the GitHub release; `Cargo.lock` pins each crate by hash, `cargo deny` reports known advisories, and `SHA256SUMS` finds a broken download, not a forged release
- code that you push, merge, or publish after your own review
- side channels between containers on the same host

## TM-06 – Triage of review findings

Apply these steps to each security finding:
1. Can the agent (TM-03) cause it across a boundary of TM-01 without a precondition from TM-05?
   - no: out of scope; close it with a reference to TM-05, and add a docs note when users could build the setup by mistake
2. If yes: rate it with SSVC (Stakeholder-specific Vulnerability Categorization), using the CISA decision table `data/csv/cisa/cisa_coordinator_2_0_3.csv` of [CERTCC/SSVC](https://github.com/CERTCC/SSVC)
   - decision points: Exploitation (none, public PoC, active), Automatable (yes, no), Technical Impact (partial, total), and Mission and Well-Being Impact (low, medium, high)
   - outcome act or attend: fix it in the current change
   - outcome track or track\*: fix it when a TM-04 rule promises the opposite, else add a `docs/tech-debt.md` entry with the SSVC path and a CVSS vector
3. Record the response of TM-04: mitigate, eliminate, transfer, or accept

Examples from PR #52:
- a local `base_repo` that is a `git worktree` of a repo in `mnt-workspaces/`: in scope, and SY-02 promised to refuse it, so it was fixed
- a local `base_repo` with symlinked `refs/` inside `.git`: needs a hand-made setup (TM-05), so it is out of scope ([TD-21](tech-debt.md#td-21--local-base_repo-with-symlinked-refs-or-objects-inside-git))

## TM-07 – Review (did we do a good enough job)

- Check this file when a boundary, a service, a mount, or a credential path changes
- A change that adds a boundary or an asset updates TM-01 to TM-04 in the same pull request
