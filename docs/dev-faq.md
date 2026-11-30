# Dev FAQ – agent sandbox (phase 1, Podman focus)

Sources: this repository (`sbxctr.sh`, compose files, `templates/`, `broker/`), `handover-secure-container-env.md`, `docs/spec-gh-token-broker.md`, and the Docker, Podman, and Git docs linked below.
Statements marked "unverified" or "untested" have not been run.

## Layout

**Why is the project folder usually named `_<name>`? Where does the name come from?**
- The folder that holds the file `.sbxctr` is the project root; `sbxctr.sh` derives the name and all paths from it (AD-19 in `arch-decisions.md`)
- `<name>` is the root folder name without one leading `_`; `_foo` and `foo` both give `foo`; it must match `^[a-z][a-z0-9-]{0,39}$`
- `init --name` creates `<code dir>/_<name>`; `init --dir` accepts a last component with or without `_`
- `sandbox`, `worktrees`, `mounts`, and `sandbox-local` are reserved: the repo folder `<name>/` would collide with these folders, and with `_sandbox` the agent would get the sandbox folder as its writable repo
- `<name>` is the compose project name, the repo folder name, and the repo path `/workspaces/<name>` in the container
- The `_` keeps the project folder apart from the repo folder `<name>/` inside it
- A wrong project folder name stops `pm`, `cf`, and the top-level commands; `init`, `mark`, `install`, `uc`, the completion commands, `-h`, and `-v` work anywhere

**Where can I run `sbxctr` from? What does the version warning mean?**
- From any folder at or below a folder that holds `.sbxctr`: the command walks up from the current folder (`pwd -P`) to the first such folder
- It never uses the location of the script, so `./sbxctr.sh` in one project's `sandbox/` works on project B when the current folder is inside B
- It then uses that project's compose files, templates, and tests; the code of the commands is its own
- Without a marker: `no project root found: no .sbxctr in <folder> or above; run '<command> mark' ...`; run `mark` in the project folder of an existing project, or `cd` into a project
- It reads the `VERSION` line of the project copy (never runs it) and warns `installed sbxctr.sh version <n> is older than the project copy version <m> ...` when its own version is lower
- Fix: run `<project folder>/sandbox/sbxctr.sh install --force`
- The installed copy is a copy, not a link, so `git pull` in `sandbox/` does not update it (AD-14)
- Nested projects: the nearest `.sbxctr` above the current folder wins

**What does `.sbxctr` hold?**
- It is the root marker and the project config file; `init` and `mark` write it from one template
- It uses the syntax of the user config file and the same parser; it is never sourced
- Only `SBXCTR_RUNTIME` is a project key for now; a user key such as `SBXCTR_CODE_DIR` prints a warning and is skipped
- Precedence: command-line option, environment variable, `.sbxctr`, user config file, default

**Which commands read the config file?**
- Every command that needs a setting: `init`, `pm`, `cf`, `install`, the top-level commands, and the completion commands; `uc keys` and `uc gen` do not need it
- v4 read it only in `init` and the completion commands; AD-15 changed that
- The user config file sets `SBXCTR_CODE_DIR`, `SBXCTR_SANDBOX_URL`, `SBXCTR_COMPLETE_NAMES`, `SBXCTR_RUNTIME`, and `SBXCTR_INSTALL_DIR`; it never sets the project name or the paths
- `./sbxctr.sh uc gen` writes a file with all keys commented out; `uc keys` lists them

**Why must the repo folder on the host have the same name as its mount in the container?**
- With relative paths, `worktrees/<id>/.git` holds `gitdir: ../../<name>/.git/worktrees/<id>`, and `<name>/.git/worktrees/<id>/gitdir` points back the same way (checked with Git 2.56)
- These links resolve only if `<name>/` and `worktrees/` are siblings with the same names on both sides (G-03 in the layout spec)
- `init` therefore clones the repo into `_<name>/<name>/`, and compose mounts it at `/workspaces/<name>`
- Absolute links (the Git default) break in the container, because host paths differ from container paths

**Why do relative worktrees need Git 2.48 or later on the host and in the image?**
- Git 2.48 added relative worktree links and a repository extension that protects them from older Git ([Git 2.48 release notes](https://raw.githubusercontent.com/git/git/master/Documentation/RelNotes/2.48.0.adoc))
- Setting `worktree.useRelativePaths` to `true` implies `extensions.relativeWorktrees` and makes the repository incompatible with older Git ([git-worktree](https://git-scm.com/docs/git-worktree))
- A relative worktree sets `extensions.relativeWorktrees` and `core.repositoryformatversion=1`; extensions need version 1 ([extensions](https://raw.githubusercontent.com/git/git/master/Documentation/config/extensions.adoc))
- Git that does not know an extension of a version 1 repository must not operate on it ([repository-version](https://raw.githubusercontent.com/git/git/master/Documentation/technical/repository-version.adoc))
- So an older Git on either side refuses the whole repository, not only the worktree
- `init` sets `worktree.useRelativePaths` (AD-10); see "How is the Git version checked?" for the warnings

**Where did `.env`, `P`, and `WS` go?**
- `sbxctr.sh` derives the name and the paths from the project folder and exports them before each compose call (AD-01)
- `SBXCTR_NAME` replaces `P` (`SBX_NAME` in v3, AD-11); the fixed paths `../<name>` and `../worktrees` replace `WS`
- A separate `.env` could drift from the folder layout; the derived values cannot
- On Docker you export the variables by hand until `dk` exists (`INSTRUCTIONS.md`, section 11)

**Why does `sbxctr.sh` parse `compose.mounts.yaml` line by line?**
- The host has no YAML parser that `sbxctr.sh` can rely on; it uses Bash and GNU tools only
- It checks only one-line short-syntax entries such as `- "../mounts/.claude:/home/vscode/.claude"`, with an optional mode (`ro`, `rw`, `z`, `Z`, comma-separated) and trailing comment
- It warns about every other line except `services:`, `agent:`, `volumes:`, comments, and blank lines
- In these "loose" lines it still finds `../mounts/<X>` and `/home/vscode/<Y>`: `cf mounts --update` treats `X` as listed, and a `Y` that repeats or nests with another target is an error
- Compose still applies the unchecked lines, so long-syntax mounts work but skip the checks (AD-02, TD-02 in `tech-debt.md`)

**Why are the files in `sandbox/local/` ignored by Git, and what is `sandbox-local`?**
- `local/` holds the per-project files `squid.conf` and `compose.mounts.yaml`, seeded from `templates/` (AD-03, AD-06)
- Ignoring them keeps `git pull` in `sandbox/` free of conflicts and keeps project data out of the sandbox repo
- `sandbox-local` is a relative symlink in the project folder, so you find these files next to `mounts/`
- Re-cloning `sandbox/` deletes them; back them up first

**Why is `local/` committed with only `.gitkeep`?**
- The folder must exist in every clone: compose mounts `./local/squid.conf`, and `sbxctr.sh` never creates `local/` (AD-06)
- Git tracks files, not folders, so the empty `.gitkeep` keeps the folder in the repository
- `.gitignore` holds `/local/*` and `!/local/.gitkeep`
- `/local/` would not work: Git cannot re-include a file if a parent directory of that file is excluded ([gitignore.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/gitignore.adoc))
- `/local/*` excludes the entries inside `local/`, not the folder itself, so the `!` line can re-include `.gitkeep`
- A leading `/` anchors the pattern to the folder of the `.gitignore` file; without it the pattern would also match a `local/` folder deeper in the tree, for example under `tests/` ([gitignore.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/gitignore.adoc))
- A missing `local/` is restored with `git checkout -- local`

**How do I update local files after a template change?**
- Line 1 of each template holds a version, for example `# sbxctr-template: 2` (`squid.conf` is at 2, `compose.mounts.yaml` at 1)
- `cf check`, `pm up`, and `cf local` warn when a local file has a lower version or no version line
- `./sbxctr.sh cf local --diff` shows `templates/<file>` against `local/<file>` and writes nothing
- Merge the changes by hand and set line 1 to the template's version
- Or run `./sbxctr.sh cf local --force`, which saves the old file as `local/<file>.bak-<UTC time>`, and copy your changes back
- For the mounts file, `./sbxctr.sh cf mounts --force` also rebuilds it from the new template and the entries of `mounts/`, with the same kind of backup
- Run `./sbxctr.sh pm proxy-restart` after a change to `local/squid.conf`

**How is the Git version checked?**
- Relative worktrees need Git 2.48 or later on the host and in the agent image
- `init` runs `git --version` on the machine it runs on, which is usually the host, and warns below 2.48
- `pm up` runs `git --version` in the agent container after the start and warns below 2.48; if the call fails, it prints `warning: could not check Git in the agent`
- Neither check changes the exit code
- `pm test` also warns on an old Git in the agent (AT-L5)

**Why does `init` set `worktree.useRelativePaths`?**
- With absolute links, a worktree's `.git` file names a host path that does not exist in the container, so Git fails there
- Git in the container also sees the host worktrees as deleted; `git worktree prune` or automatic cleanup removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))
- `--no-relative-worktrees` skips the setting (AD-10)

## Volumes and the socket

**Why is there a `socket-owner` container?**
- Squid runs as UID 13 and must create `/run/egress/http.sock` in the `egress` named volume
- A fresh named volume is root-owned, and Docker has no `:U` volume option
- `socket-owner` is a one-shot root helper (only `CHOWN`, no network) that runs `chown 13:13 /run/egress`
- It uses the small `docker.io/library/debian:trixie-slim` image, because it only runs `chown`; before v5 it used the agent image, which `agent` now builds alone (AD-17)
- `egress-proxy` waits for it through `depends_on` with `service_completed_successfully`
- On Podman, `:U` may make it unnecessary (unverified, AT-26)

**Is the socket created on the host? How does `socket-owner` touch `egress-proxy`?**
- The socket lives in the `egress` named volume, in the engine's storage area, not in the project folder
- `socket-owner` never enters the proxy container; it mounts the same volume and changes the ownership of the volume's root directory
- Containers share the volume, not each other's filesystems

**Can other UID 13 processes write to the socket?**
- Any process that can reach the socket can connect, because `socat` creates it with `mode=666`
- Replacing or deleting it needs write access to the directory
- Only `egress-proxy` and `socket-owner` mount the volume read-write; `agent` mounts it `:ro`
- Risk: a future container that mounts `egress` read-write and runs as UID 13

**Named volume vs. bind mount vs. anonymous volume?**
- Named volume: engine-managed storage, referenced by name, kept until removed
- Bind mount: a host path you choose, visible on the host; the repo, `worktrees/`, and the home mounts are bind mounts
- Anonymous volume: a named volume with a random name, from `VOLUME` in a Dockerfile or `-v /path`
- Bind mounts can hold Unix sockets on Linux; named volumes avoid the host path and ownership problem (my reasoning; macOS file-share limits are unverified)

**What does "survives `down` unless you use `-v`" mean?**
- `docker compose down` removes containers and networks but keeps named volumes
- `down -v` also deletes the named volumes declared in the compose file
- A stale `http.sock` can remain after a plain `down`; `socat` uses `unlink-early` to replace it
- `./sbxctr.sh pm down` runs `down -v`; bind mounts such as `mounts/` are never deleted

**What is the difference between `pm stop` and `pm down`?**
- `pm stop` runs `compose stop`: the containers stay, stopped, and so do the network and the `egress` volume
- `pm start` runs `compose start` and starts those containers again; it creates nothing and applies no changed compose file or local file
- `pm down` runs `down -v`: it removes the containers, the network, and the `egress` volume; the next `pm up` creates them again
- Use `pm stop` and `pm start` for a pause, and `pm down` then `pm up` after a change that needs new containers
- Bind mounts and files in the repo are never affected

**Do Docker and Podman support tmpfs-backed named volumes?**
- Yes, through the `local` driver: `--opt type=tmpfs --opt device=tmpfs --opt o=size=100m,uid=1000`
  - Docker: https://docs.docker.com/reference/cli/docker/volume/create/
  - Podman: https://docs.podman.io/en/latest/markdown/podman-volume-create.1.html
- Podman documents mount options other than `uid`/`gid` as needing root privileges, so rootless may fail (unverified)
- Tracked as a phase 2 todo in `README.md`

## Containers

**How are the containers named, and why?**
- `<name>.agent`, `<name>.egress-proxy`, and `<name>.socket-owner`, set with `container_name` in `cfg-01-compose.yaml` (AD-17)
- A stable name lets you run `podman exec -it <name>.agent claude` and `podman logs <name>.egress-proxy` without `docker-compose` (both untested)
- The network and the volume keep the compose names: `<name>_default` and `<name>_egress`; `container_name` does not rename them
- `container_name` allows one container per service, so `--scale` fails ([Compose services](https://docs.docker.com/reference/compose-file/services/#container_name)); see TD-04 in `tech-debt.md`
- A v4 project has the old names; `pm down` and `pm up --build` recreate the containers with the new ones (`INSTRUCTIONS.md`, "Upgrade a v4 project folder")

## Operations

**Why are the placeholder ACLs in `templates/squid.conf` commented out together with their references?**
- `acl project` and `acl lan` are examples; the template must parse as is, and with all examples enabled
- Squid 6.13 stops when a line names an ACL that has no active `acl` line: `squid -k parse` prints `ERROR: ACL not found: project` and `FATAL: Bungled ... line <n>` (checked locally with Squid 6.13)
- So the template comments out each placeholder together with every line that names it: the long `acl allowlist` line and `http_access allow lan`
- When you enable an example, enable or remove its references in the same edit; `pm proxy-restart` parses the file first and restarts nothing on an error

**How do I open up the proxy, and what does it cost?**
- Template version 2 has two commented examples: "Open up the proxy (a)" allows all hosts except a deny list, and "(b)" disables filtering
- Both need `http_access deny !allowlist` and `http_access allow allowlist` commented out, and both keep `http_access deny private`
- Both still allow only CONNECT to port 443; a comment below (b) names the two lines to comment out for other ports and plain HTTP
- The template and both examples parse with `squid -k parse` (checked locally with Squid 6.13); an existing local copy has version 1 and counts as outdated (AD-18)
- Cost: the agent can send data to any public host, so a prompt injection can leak code and secrets; the private-range deny still blocks the local network
- After the edit, `./sbxctr.sh pm proxy-restart`

**Can I reload Squid with a HUP instead of restarting?**
- Not with `kill -HUP 1` (OPS-01): PID 1 is `bash -c`, not Squid
- Not with `squid -k reconfigure`: `templates/squid.conf` sets `pid_filename none`
- Possible, untested: run `squid -k parse` first, then `exec` into the container and send `kill -HUP` to the PID whose `/proc/<pid>/comm` is `squid`
- Do not use `docker kill --signal`; it counts as a user stop (PIT-17)
- Risk: if an editor replaces `local/squid.conf` with a new file, the single-file bind mount may keep the old content; a restart avoids it
- Restarting is the supported path: `./sbxctr.sh pm proxy-restart` checks the file, then restarts only the proxy

## Podman specifics

**Why `http_proxy = false` in `containers.conf`?**
- `podman run` copies the host's proxy variables into containers, which could let the agent bypass Squid (PIT-01, HRD-05)
- docker-compose has no `--http-proxy=false` flag, so the handover uses the config setting
- The compose file already sets all proxy variables explicitly, so it is probably defense in depth (precedence unverified)
- Cost: no container gets your host proxy, for example during builds

**Why does Docker not need it?**
- Docker injects proxy variables only from `proxies` in `~/.docker/config.json`: https://docs.docker.com/engine/cli/proxy/
- If you set `proxies`, the same bypass risk applies

**Is docker-compose a Podman binary?**
- No, it is Docker's own Compose tool
- It talks to Podman through the API socket via `DOCKER_HOST`
- `podman compose` is a thin wrapper that runs `docker-compose` or `podman-compose`: https://docs.podman.io/en/latest/markdown/podman-compose.1.html

**Why start `podman.socket`? Is it related to `docker context`?**
- Podman has no daemon; docker-compose needs an API endpoint
- `podman.socket` is a socket-activated, opt-in systemd unit; the service starts on the first connection and exits after idle time: https://docs.podman.io/en/latest/markdown/podman-system-service.1.html
- `./sbxctr.sh pm` runs `systemctl --user start podman.socket` and sets `DOCKER_HOST` for its own compose calls
- Use `systemctl --user enable --now podman.socket` to start it at login (unverified)
- A `docker context` is an alternative to `DOCKER_HOST` for the `docker` CLI; this setup uses `DOCKER_HOST`
- Contexts: https://docs.docker.com/engine/manage-resources/contexts/

**What does `cfg-01-compose-podman.yaml` override?**
- Nothing; it adds `userns_mode: keep-id:uid=1000,gid=1000` to `agent`
- Files the agent writes in `/workspaces/<name>` belong to the host user
- `socket-owner` and `egress-proxy` keep the default mapping
- `./sbxctr.sh pm` adds it to `COMPOSE_FILE` and sets `AGENT_UID` and `AGENT_GID` to 1000
- Agent access to a socket owned by a subuid is untested (AT-26, OPEN-21)

**How different are the files with podman-compose?**
- The podman-compose source handles the keys used here (checked, not run)
- Expect `_` in the names of networks and volumes unless `x-podman: name_separator_compat: true` is set; container names come from `container_name` (AD-17)
- No `podman.socket` or `DOCKER_HOST` needed; `http_proxy = false` is still needed
- The pod and `network_mode: none` interaction is unverified (EV-13, PIT-12)
- `sbxctr.sh` supports only docker-compose; podman-compose needs manual exports as on Docker (untested)

## Build and run issues (Podman)

**Why does the agent image build fail at `apt-get purge -y sudo`?**
- The `sudo` pre-removal script refuses to run when no root password is set, so `apt-get` exits with code 100
- `Dockerfile.agent` sets `SUDO_FORCE_REMOVE=yes` for this step; the image must ship without sudo (HRD-02)

**Why does `docker-compose exec egress-proxy bash` fail with "failed to connect to the docker API at unix:///var/run/docker.sock"?**
- `DOCKER_HOST` is not set in that shell, and rootless Podman has no `/var/run/docker.sock`
- `sbxctr.sh` sets `DOCKER_HOST` only for its own calls, not for your shell
- Run `systemctl --user start podman.socket` and `export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock`
- Add the export to `~/.bashrc` to keep it

**Why does `mount` in a container show my host username and home directory?**
- It prints the root overlay options (`lowerdir`, `upperdir`, `workdir`), which are host paths in Podman's storage under `~/.local/share/containers/storage`
- Only path metadata leaks; the container cannot reach those paths (no capabilities, no-new-privileges)
- No container option hides it; a neutral `graphroot` or a dedicated host user would (untested, optional item in the README Todo)

## Token broker

**Where is the GitHub App key?**
- On the host, as an `age`-encrypted file (default `~/.config/sbxctr/gh-app.pem.age`); setup in `github-app-setup.md`
- At `pm up`, `age -d` decrypts it on the host and pipes it into `broker-load-key` in the broker (AD-22)
- In the broker it lives in the unexported shell variable `APP_KEY` of `gh-app-token`, in memory only
- It is never in a host file, a container file, an environment variable, a command line, `podman inspect`, or the Podman secret store (KEY-09 in `spec-gh-token-broker.md`)
- On the host, the stream passes through the `age`, `docker-compose`, and Podman service processes (untested, FUT-07)
- The client `gh-token-client` waits 10 s for the broker; `GH_BROKER_TIMEOUT` overrides it
- The agent container never gets it, not even a path

**Why a FIFO, and why does the key not touch a file?**
- `broker-entrypoint` creates `/tmp/key/key.fifo` before `gh-app-token` starts; a FIFO is a named pipe and stores no data on the filesystem
- `broker-load-key` waits up to 30 s for the FIFO, then copies stdin into it with `cat`; `gh-app-token` reads it once and removes the FIFO
- Signing uses `openssl dgst -sha256 -sign <(printf '%s\n' "$APP_KEY")`; the key passes through a `/dev/fd` pipe (tested with OpenSSL 3.5 in the script tests)
- Options that leave a file (Podman secrets, a tmpfs file) are rejected in AD-22
- Memory can still be swapped to disk (TD-06)

**Why does the broker run as UID 10015?**
- The agent is 1000 and Squid is 13; a different UID keeps files and log lines on shared volumes attributable to one service (BR-06)
- `socket-owner` sets the owner of `/run/broker` to 10015:10015

**How do I see the broker logs?**
- `docker-compose logs token-broker` with the same environment as `pm` (`DOCKER_HOST`, `SBXCTR_NAME`, `COMPOSE_FILE`; see `INSTRUCTIONS.md`, section 7), or `podman logs <name>.token-broker` (untested)
- The proxy log shows the broker's requests under the broker listener (port 3129); read it with `logs egress-proxy`
- The broker prints errors such as an invalid key (exit code 3) to its log; it never prints the key or a token (unverified)

**How are tokens revoked?**
- `gh-app-token run` revokes its token when the wrapped command ends, on `TERM` and `INT`, and at the maximum runtime (`SBXCTR_GH_MAX_RUNTIME`, default 4 h)
- On refresh, the old token stays valid for 60 s, then it is revoked
- `pm stop` and `pm down` stop the agent first, then the broker (which revokes), then the proxy, so the revoke call still has a route (BR-08)
- After a `SIGKILL` or a stop that takes more than 60 s, tokens stay valid until their hour ends (LIM-03)
- A stop during a refresh still writes the new token, so cleanup revokes it
- `stop_grace_period` of the broker is 60 s; each revoke during cleanup has a 10 s limit, so both revokes fit

**Why do my own `gh` credentials bypass the broker?**
- The broker only controls the token that `git` and `gh` get from the socket; it cannot block other credentials in the agent
- A home mount of `.config/gh` or `.config` brings `~/.config/gh/hosts.yml` into the agent, and `gh` can use that login instead; `cf check` warns about these targets (CMD-20)
- `~/.gitconfig` and `.git/config` in the agent can add credential helpers after the system level (TD-07)
- Harnesses with their own GitHub sign-in (Copilot, Claude) do not use the broker token (LIM-06)
- Fix: do not mount `.config/gh`; the broker is the only GitHub credential the agent should have

**Why does the agent's `git push` fail for `.github/workflows/`?**
- The app lacks the Workflows permission, which is off on purpose; see `github-app-setup.md`, "Workflows permission"

**Why is the broker opt-in, and why does `pm up` ask for a passphrase?**
- With `SBXCTR_GH_BROKER=off` (default), nothing changes from version 5
- With it on, the key must be decrypted by a person on the host; the prompt comes from `age` on the terminal of `pm up`
- Every broker start repeats the prompt: `pm up`, `pm start`, and `pm broker-restart`
- The broker becomes opt-out later (FUT-04)

## Origin

**Where does this repository come from?**
- It started as the folder `.agent-policy/` of `bugrasan/devcontainer-base-ai` and moved here once, with its history
- The move used `git filter-branch --subdirectory-filter .agent-policy`, so the commit hashes differ from the original repository
- The commits sit on top of this repository's first commit, which added `LICENSE`
- `bugrasan/devcontainer-base-ai` no longer holds the folder; changes happen here
