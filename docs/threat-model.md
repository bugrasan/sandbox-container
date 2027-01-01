# Threat model – agent sandbox

This file says what the sandbox defends against, and what it does not.
It is the yardstick for security findings from reviews, human or automated ([AD-76](arch-decisions.md#ad-76--a-threat-model-as-the-yardstick-for-review-findings)).
It follows the four questions of the [Threat Modeling Manifesto](https://www.threatmodelingmanifesto.org/), as summarized in the [OWASP Threat Modeling Cheat Sheet](https://raw.githubusercontent.com/OWASP/CheatSheetSeries/master/cheatsheets/Threat_Modeling_Cheat_Sheet.md):
what are we working on, what can go wrong, what are we going to do about it, and did we do a good enough job.
There is no single industry standard for threat models; the cheat sheet says so too.

## TM-01 – System (what are we working on)

Components:
- the host: you, the `sbxctr` binary and the programs it runs (`git`, `podman`, `systemctl`), and the project folder (`docs/spec-layout-v2.md`, LY)
- `agent`: the container the AI agent works in
- `proxy`: Squid with the list of the allowed hosts, the only way out to the network; the user can open it for all public hosts (AD-112). It decrypts the traffic of the agent with the CA of AD-98, and holds its rules in its image (AD-99); it adds the logins of the user to requests of the agent (AD-102)

Trust boundaries:
- B1 agent ↔ host files: the bind mounts `mnt-workspaces/` at `/workspaces` and the `mnt-home/` entries (WS-01, WS-06), the certificate of the CA, read-only (AD-98), and the copies that `keep` writes to `sbx-keep/`, which the agent never sees (KP)
- B2 agent ↔ network: the agent and its proxy share an internal network per project, without a way out and without name resolution; only the proxy also has a network with internet access (AD-100)
- B3 agent ↔ credentials: the proxy holds the enabled credentials of the user, in memory, and the key of the CA (AD-98); the agent gets dummy values only (AD-102)
- B4 agent-writable data ↔ sandbox config: `sbx-local/`, `sbxctr.toml`, the user config, the files that `allowed_hosts_file` and `squid_file` name, and the credential files with their scripts (AD-102) and the repository that they come from (AD-108)
- B5 agent ↔ agents of other projects on the shared proxy (AD-103): each has a network of its own, and the proxy is in all of them

## TM-02 – Assets

- host files outside the mounts, and the rights of the host user
- credentials: SSH keys, also the login key of an agent in a microVM (AD-110), and those in the copies in `sbx-keep/`
- the credentials of the user for the proxy (AD-102): encrypted in the `age` file, and in plain text in the memory of the proxy while it runs
- the key of the CA in `~/.config/sbxctr/ca/` (AD-98). Its worth is low: only the agents trust this CA, and their traffic to the proxy holds no real credential, as the proxy adds it behind them. It would be high if you added the CA to the trust store of the host or of a browser, so do not
- your Git identity on the host (name and email)
- the network policy: no host is reachable until the user opens it, with `allowed_hosts` or an enabled credential file (AD-104), or opens all of them (AD-112); for the shared proxy it is the same for all projects, and only the user file sets it
- the sandbox config, because it defines the walls of TM-04

## TM-03 – Attacker

The agent is untrusted.
A prompt injection, for example in a README, an issue, or a web page it reads, can steer it.
It can:
- read and write everything below its mounts, including the Git data of the repos in `mnt-workspaces/`
- run any code in the container as its user
- send requests through the proxy
- wait until you run `sbxctr` later, for example `up`, `keep`, or `cred install`

## TM-04 – Threats and responses (what can go wrong, and what we do about it)

Each threat uses a STRIDE category; each response is mitigate, eliminate, transfer, or accept.

| Boundary | Threat (STRIDE) | Response | Rules |
|---|---|---|---|
| B1 | Tampering: the agent writes files that define the sandbox | Mitigate: `sbx-local/`, `sbxctr.toml`, and the user config are never mounted into the agent; the settings of the containers come from no file; `up` refuses a mount folder that leads to them | LY-05, IV-01, IV-03 |
| B1 | Tampering: the agent prepares files, names, or symlinks that `keep` copies to the host | Mitigate: only paths you name, into a new folder that is never mounted; `sbxctr` follows no symlink of a copy; the printed steps never copy into an existing entry of `mnt-home/`, where a symlink of the agent could lead `cp` outside the project. Accept: symlinks, setuid files, and size inside a copy, because the agent can create the same in `mnt-workspaces/` | KP-08 to KP-13 |
| B2 | Information disclosure: the agent sends data to any host | Mitigate: the network of the agent has no way out; Squid allows only the hosts of the list, and none is open by default. Accept: an open host, such as `github.com`, can receive any data | IV-01, IV-07, CT-08, AD-99, AD-104 |
| B2 | Information disclosure: with an open proxy, a prompt injection sends code and secrets to any public host | Accept: you open it, with `allow_all_hosts` or `proxy-restart --allow-all-hosts`, and with the shared proxy for all projects. `up`, `start`, `ps`, and `proxy-restart` warn while it is open, and the log has every request | AD-112 |
| B2 | Elevation of privilege: the proxy is open although you do not want it | Mitigate: a wrong value of `allow_all_hosts` is an error, and no environment variable sets it; the image is closed. A project with a list of its own does not take the key from the user file. The open mode of `proxy-restart` is a label of the container: a stopped one never opens the next, `start` refuses it, and Podman does not start it after a reboot | AD-112, `tests/sbxctr-proxy.bats`, `tests/sbxctr-shared.bats` |
| B2 | Information disclosure, elevation of privilege: the agent reaches the host, the LAN, or another agent | Mitigate: one internal network per project, also with the shared proxy; Squid denies private, loopback, and link-local addresses, also in the open mode and for an IP address in the URL. A LAN host is reachable only with an own `squid_file`. Accept: your computer or a device of your LAN counts as a public host at a public address; a name that changes its address during a connection, see TD-28 | CT-08, AD-99, AD-112, `tests/live/squid-conf.bats` |
| B2 | Spoofing: another container of the host uses the proxy and its credentials | Mitigate: the way out of the proxy has `isolate=strict`, and only the agents that use it are in its internal networks, one in each. Programs of the host user stay trusted (TM-05) | CT-08, IV-07 |
| B5 | Information disclosure, elevation of privilege: an agent reaches the agent of another project through the shared proxy, or sees its requests | Mitigate: the proxy forwards no packets (`ip_forward=0`); Squid refuses private addresses and its status pages, in the closed mode every IP address, and stores no answers; the agent cannot change its routes. The log shows the hosts of all projects, to you only | SP-10, AD-99, AT-21 to AT-23, `tests/live/shared-proxy.bats` |
| B5 | Elevation of privilege: the settings of one project open the proxy for all | Mitigate: only the user file, which no agent can write, sets them; a project that tries it gets an error | SP-02, LY-05 |
| B5 | Elevation of privilege: an agent uses what the shared proxy allows for another project: its hosts and its credentials | Accept: this is what `shared` means, and the documents say it; a project that needs other rights takes `mode = "dedicated"` | AD-103 |
| B5 | Information disclosure: the credentials of the user reach a project that has its own proxy, or its own secret reaches the shared one | Mitigate: such a project uses only files in its `sbx-local/`, unless it names others itself; the user file does not count for it. `start` refuses a proxy of the other mode | SP-04, SP-12 |
| B5 | Denial of service: one agent uses up the connections or the speed of the shared proxy | Accept | – |
| B1 | Denial of service: the agent holds up `up`, or fills the memory of the host, with a command that `sbxctr` runs in it, for example `git` or the script of a credential, or with a repo that `git` reads on the host | Mitigate: these commands have limits for time and output, and then `up` warns and goes on; the number of repos does not change the limit. Not for `exec`, which you start and can end | TK-11, WS-04, AD-115 |
| B1 | Information disclosure: the agent learns your Git name and email | Mitigate: they are shared only with `[agent] git_author = "host"`, which you choose; the default is `none` | WS-08 |
| B4 | Tampering, elevation of privilege: agent-written data becomes sandbox config | Eliminate: no file of a repository runs on the host, and a project holds no base files (AD-109). Mitigate: a `repo` of `cred install` whose repo folder, `.git`, gitdir, or commondir an agent can write, also that of another project, is refused; a project that the agent writes in `mnt-workspaces/` or `mnt-home/` is refused | CM-01, SY-02, IV-01, AD-93, AD-109 |
| B2 | Spoofing: a forged server gets a credential, or answers the agent, once the proxy opens the TLS connection itself | Mitigate: the image has `squid-openssl`, which refuses a certificate of an unknown CA or for another host name; a live test checks both | AD-95, `tests/live/proxy-image.bats` |
| B2 | Information disclosure, elevation of privilege: the agent reaches the host, the LAN, or a host that is not allowed through the proxy, with an IP address, an allowed name that points to a private address, or another name in TLS or `Host` than in `CONNECT` | Mitigate: only names of the list on port 443 with TLS, no private address, and the rules apply again to each decrypted request; a live test checks each case | AD-99, `tests/live/squid-conf.bats` |
| B2 | Information disclosure: the log of the proxy, which decrypts the traffic, holds logins | Mitigate: no headers and no query string in the log; the file is in memory | AD-99 |
| B4 | Tampering: the proxy uses other hosts than the user set, because a file is not mounted at the place that Squid reads | Mitigate: another path or format needs a new major version of the image; `sbxctr` checks each entry, as Squid ignores a wrong one, and a wrong value stops `up`. The list of the image is empty, so a mount that misses its place opens nothing; `sbxctr` always mounts its own list, as an older image still has default hosts | AD-99, AD-104 |
| B4 | Tampering, elevation of privilege: the agent changes the list of hosts or the Squid rules | Mitigate: `sbx-local/` is never mounted into the agent; a file of yours in `mnt-home/` or `mnt-workspaces/`, also behind a symlink, is refused | AD-99, LY-05 |
| B3 | Information disclosure: the agent reads a credential that the proxy holds | Mitigate: the credentials reach the proxy through a pipe into a volume in memory, which only the proxy mounts, read-only; `sbxctr` refuses a volume of another kind. The agent has a dummy, no message and no log shows a secret, and a live test searches the environment, the command lines, and the files of the agent | AD-95, AD-102, `tests/live/credentials.bats` |
| B3 | Information disclosure: the agent gets a credential sent to another host, with other names in `CONNECT`, TLS, `Host`, or the URL, or without TLS | Mitigate: the helper gives a credential only when all names are the same exact host of the list; Squid refuses requests without TLS, a second `CONNECT` in a tunnel, and `TRACE`, which a server can answer with all headers; a live test tries each way between two allowed hosts. In the open mode, the host gets no credential on a port other than 443, whether `CONNECT` or the request names it | AD-102, AD-112, `tests/live/squid-conf.bats` |
| B3 | Elevation of privilege: the agent uses a credential for all that it allows | Accept: this is the purpose. Use one with few rights; the one of `claude setup-token` cannot start Remote Control or read the connectors of claude.ai. With a token for GitHub, the agent can push code, and write to pull requests in your name; code that it pushes can run in GitHub Actions. The documents name the few rights that `git` and `gh` need, each with a token of its own, and advise a protected main branch. A token for Copilot or a key for OpenRouter costs money when the agent uses it; the documents advise a token with `Copilot Requests` only, and a credit limit | AD-102, AD-104, AD-114 |
| B3 | Information disclosure: the agent sends data out with a login of its own, for example an API key of somebody else at `api.anthropic.com` | Mitigate: the proxy removes `Authorization` and `X-Api-Key` of the agent for all hosts. Accept: a login in another header, in the URL, or in the body passes; in the open mode, these two headers pass as well, except to a host with a credential of yours, by the name of the request or of its tunnel | AD-102, AD-112 |
| B3 | Elevation of privilege: the agent still uses a credential, or reaches a host, after `cred disable` | Mitigate: `cred disable` makes the running proxy new at once, without the login and without its hosts, which also ends open connections. `cred cleanup` does the same for a credential whose file is gone. Accept: after "no", or in a script without `--yes`, it stays until then, with a warning. A project with its own proxy whose `folder` names the files of the user needs its own `up` | AD-104, TK-20, TK-25 |
| B3 | Denial of service: the proxy has no credential, for example after a reboot | Mitigate: it refuses the request with a message that names `sbxctr up`, and does not pass it on without a login | AD-102 |
| B4 | Tampering: a credential file or a script from somebody else sends a secret to a wrong host, or attacks the project | Mitigate: a file opens only the hosts that it names, and only after you enable it; `cred install`, `cred enable`, and `cred list` show them, and `install` shows the whole file, with its variables, and the whole script, without characters that could hide text. It cannot hold a Squid rule, or replace a variable of `sbxctr`; a script runs only in the agent, without the secret, and `up` refuses one that is executable on the host. Accept: an enabled file sends its secret to the hosts that it names, so look at them first, most of all at those of `credentials-contrib/`, which nobody of the project checks. They get a name and a secret of their own, so that none gets the secret of a file with the same name; a script can do in the agent what the agent can do, so read it first | AD-102, AD-104, AD-108, TK-03, TK-11, TK-15, TK-22, TK-23 |
| B4 | Information disclosure: the agent, or another user of the host, gets the key of the CA | Mitigate: the agent cannot mount the folder of the user config, which holds the CA; only you can enter `ca/` (mode `0700`), and `sbxctr` refuses it when others can. The file with the key has mode `0644`, which is no leak behind this folder: the proxy, another user on the host, must read it through its mount. The agent mounts only the file with the certificate, and `up` checks the mounts of each new container. With a stolen key, somebody could read the traffic between an agent and its proxy, which has no real token; `config ca --replace` ends that | LY-05, IV-02, CF-77, AD-98, `tests/live/ca.bats` |
| B4 | Tampering: a tag in the registry moves, so a container starts another image without notice | Mitigate: `IMAGES.lock` pins each published image to a digest, except a service whose `pull_policy` asks for a moving tag (IL-03); `update` reports a new one and asks before it writes it. No lock pins the image of the shared proxy: it changes only with a pull, for which `update` and `up` ask (IM-17); the registry itself stays trusted (TM-05) | IM-05, IM-17, CM-05, AD-85 |
| B4 | Tampering: names, paths, and TOML values that the agent wrote become part of a command on the host | Mitigate: `sbxctr` runs every program with an argument list, never through a shell, and puts `--` or a fixed prefix before names (AD-88); a printed command to paste quotes them; `unsafe` Rust is forbidden | AD-88, AD-70 |
| B4 | Tampering: names that the agent chose send escape sequences to the host terminal | Mitigate: messages and status lines print `?` for a control character | WS-04 |
| All | Elevation of privilege: Linux capabilities in the agent | Mitigate: all capabilities dropped and `no-new-privileges`, for both containers | IV-01 |
| All | Elevation of privilege: Podman makes a container without a setting that was asked for, for example through `containers.conf` or a changed default | Mitigate: `sbxctr` compares `podman inspect` with its settings, also the mounts, before the container gets its name and can start | IV-02 |
| All | Elevation of privilege: a container runs with less isolation than the user asked for, because the runtime is missing or Podman ignores it | Mitigate: `up` and `start` stop without the runtime; `sbxctr` compares the runtime in `podman inspect` before the first start, and looks at the main process after each start; a wrong value in the config is an error, never the default | IS-01 to IS-05, AD-106 |
| B2 | Elevation of privilege: a way out of a proxy in a microVM gives the rights of the host user, as this proxy has the user ID of the one who can open `/dev/kvm` | Accept: the VM is between them. The process of the VM has no capabilities, sees only the read-only root of the container and its mounts, and is in the networks of the proxy only | IS-08, AD-107 |
| B2 | Information disclosure: `passt`, which gives a microVM its network card, opens a way to the host or to other networks | Mitigate: it runs in the network namespace of the container, without the way to the host that it has by default (`--no-map-gw` of `crun`); a live test checks the host, the internet, and the other agents for each pair | AD-107, `tests/live/isolation.bats` |
| B2 | Spoofing, elevation of privilege: somebody else logs in to the `sshd` of an agent in a microVM | Mitigate: only the login key of the project opens it, and its private half never leaves `sbx-local/`, which no agent sees; no port is open on the host, and only the proxy of the agent is in its network. `sshd` runs as the user of the agent, never in a container or in gVisor | IS-12, AD-110, `tests/live/isolation.bats` |
| B1 | Elevation of privilege, information disclosure: the agent, which controls its `sshd`, attacks the `ssh` program of the host, or gets something from it | Mitigate: `ssh` reads no config of yours, offers no other key and no SSH agent, forwards nothing, and has limits for time and size where nobody is at the terminal; of the host key, only a valid key gets into `known_hosts`. Accept: a bug in the `ssh` program (TM-05) | IS-12, EX-12, AD-110 |
| B1 | Denial of service, spoofing: the agent stops or replaces its `sshd`, or reads its own host key | Accept: it is its own VM; `attach` still works. Each container has its own host key, so it is worth nothing for another one | AD-110 |
| All | Elevation of privilege: an agent in a microVM gets root in the VM, where `no-new-privileges` and the empty set of capabilities do not apply | Accept: it is root of its own VM only; on the host, the process of the VM keeps the walls of IV-01 | AD-107 |
| B4 | Information disclosure: the terminal of an agent in a microVM is written to the journal of the host | Mitigate: this container has no log | IS-08 |
| B5 | Denial of service: a new agent interrupts the others, as a shared proxy in gVisor must be made new for it | Accept: only you can start one, and `up` asks first | SP-13 |
| B2 | Elevation of privilege: a way out of the proxy, which the agent can talk to | Mitigate: no capabilities, a read-only root, and a UID that has no rights on the host. Accept: the rest needs a bug of TM-05 | IV-01 |
| All | Denial of service inside the container (CPU, disk, a fetch that fails) | Accept | – |

## TM-05 – Out of scope (trusted by assumption)

- you, the host, the kernel, and the container runtime; container escapes through their bugs. With `isolation = "gvisor"`, a way out needs a bug in gVisor, and then one in the few functions of the kernel that it uses (AD-106). With `isolation = "microvm"`, it needs a bug in the kernel of the VM for more rights there, and then one in KVM, `libkrun`, or `passt` (AD-107)
- the rules in your own `squid_file`
- setups you build by hand on the host, for example symlinks inside a `.git` folder, or `git-new-workdir` copies
- the sources you choose: `repo` and `branch` of `cred install`, GHCR, and the base images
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
- a local repository to fetch from that is a `git worktree` of a repo in `mnt-workspaces/`: in scope, and SY-02 promised to refuse it, so it was fixed
- one with symlinked `refs/` inside `.git`: needs a hand-made setup (TM-05), so it is out of scope ([TD-21](tech-debt.md#td-21--local-repo-of-cred-install-with-symlinked-refs-or-objects-inside-git))

## TM-07 – Review (did we do a good enough job)

- Check this file when a boundary, a service, a mount, or a credential path changes
- A change that adds a boundary or an asset updates TM-01 to TM-04 in the same pull request
