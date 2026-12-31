# Dev FAQ – agent sandbox (phase 1, Podman focus)

Sources: this repository (`src/`, `sbx-base/`, `images/`, `.github/`), `handover-secure-container-env.md`, `docs/spec-gh-token-broker.md`, and the Docker, Podman, and Git docs linked below.
Statements marked "unverified" or "untested" have not been run.

## Layout

**Where does the project name come from, and why not from the folder name?**
- `[project] name` in `sbxctr.toml` is the only source; `init` always writes it (AD-78 in `arch-decisions.md`, WS-07 in `spec-layout-v2.md`)
- It matches `^[a-z0-9][a-z0-9_-]{0,30}$`, the Compose rule for project names with at most 31 characters
- A project can be moved, renamed, or published without losing its name, because the folder name does not matter
- The project name and the repo folders in `mnt-workspaces/` are independent; no project name is reserved, but a repo folder cannot be `worktrees`
- `init` creates `<code dir>/<name>`; `--here` uses the current folder, and `--dir` a folder of your choice
- The name has no environment variable: one left over in a shell would point `up` or `down` in every project at the containers of one
- Without a valid name, the commands that act on containers stop; `update`, `config show`, `config path`, `config gen`, and `config keys` still work

**Why does `sbxctr` stop with `the name '<name>' is in use by <folder>`?**
- Compose tells projects apart only by name, so `up` in a second folder of the same name would replace the containers of the first
- `sbxctr` reads the folder from the label `com.docker.compose.project.working_dir` of the containers, and stops when it is another folder that still exists (CM-11 in `spec-layout-v2.md`)
- A copied project folder keeps the name of the original; set another `[project] name` in the copy
- TD-22 in `tech-debt.md` lists the edge cases that the check does not cover

**Where can I run `sbxctr` from?**
- From any folder at or below a folder that holds `sbxctr.toml`: the command walks up from the current folder (`pwd -P`) to the first such folder
- It never uses its own location; a project holds no copy of `sbxctr` (`docs/spec-layout-v2.md`, CM-01)
- It then uses that project's base files (`sbx-base/`, or a shadow in `sbx-local/`); the code of the commands is its own
- Without a marker: `no project root found: no sbxctr.toml in <folder> or above; run '<command> init --here' ...`; run `init --here` in the project folder of an existing project, or `cd` into a project
- The installed copy `<dir>/sbxctr.sh` is a copy, not a link; `sbxctr` and the aliases are symlinks to the copy (AD-14, AD-30)
- To update it, download the release asset of your platform and run `./sbxctr install --force`
- A `MANIFEST` of a newer format stops it with `... install a newer sbxctr.sh` (AD-55)
- Nested projects: the nearest `sbxctr.toml` above the current folder wins; one in `mnt-workspaces/` or `mnt-home/` of another project is refused, because the agent can write there (AD-93)

**What does `sbxctr.toml` in the project folder hold?**
- It is the root marker and the project config file; `init` and `config gen --project` write it from one template
- It is TOML, like the user config file, and the same parser reads both; neither is sourced (AD-20)
- The section says the scope: `[user]` only in the user file; `[project]`, `[agent]`, `[proxy]`, and `[broker]` in both files, as defaults in the user file and overrides in `sbxctr.toml` (AD-74)
- Every key belongs to exactly one section; `config keys` prints the section and the files of each key
- Precedence: command-line option, environment variable, project file, user file, default; each file is read in the one section of the key, with no fallback
- The user file is `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`; `sbxctr.conf` and `.sbxctr` are ignored (AD-28)

**Which commands read the config files?**
- Every command that needs a setting: `init`, `pm`, `config`, `exec`, `update`, `install`, the top-level commands, and the completion commands; `config keys` and `config gen --user` do not need a project
- v4 read the user file only in `init` and the completion commands; AD-15 changed that
- The user file holds `[user]` (`code_dir`, `install_dir`, `aliases`, `hints`) and defaults for the other sections, such as `runtime`, `base_repo`, `base_image`, and the broker keys; it never sets the project name or the paths
- `complete_names` is now `aliases`; an old `complete_names` line is an unknown key (warning, skipped)
- `sbxctr config gen --user` writes a file with every section and key commented out; `config keys` lists each key with its files, sections, and default; `config show` shows the effective values and their origin

**Why does `sbxctr.sh` warn that `[user]` or a key belongs elsewhere?**
- `[user]` holds `code_dir`, `install_dir`, `aliases`, and `hints`; only `config.toml` may hold it (AD-74)
- These keys describe your machine, and `init`, `install`, and `completion` run before or outside a project, so a value in `sbxctr.toml` would never apply
- `[user]` in `sbxctr.toml` prints `<file>:<n>: [user] is allowed in the user file only` once, and its keys are skipped
- A key under the wrong section prints `<file>:<n>: '<key>' is not a key of [<this section>]`, with the right section in the hint, and is skipped, for example `base_ref` under `[agent]`
- Fix: move the line to the file and section that the message names; `sbxctr config path --user` prints the real path of the user file
- `[project] name`, `[agent] working_dir`, and `[broker] gh_apps_token_repos` are project-only keys; in the user file, `working_dir` for example prints `<file>:<n>: 'working_dir' is a project setting; put it in the sbxctr.toml of the project` and is skipped
- The scope limits only the files: an env variable overrides both, but `name` and `gh_apps_token_repos` have none
- `sbxctr config keys` shows the `section:` and `files:` lines of each key, and `config gen --project` writes only the keys that the project file may hold

**How are the environment names of the keys formed?**
- A unique key has the env name `SBXCTR_` plus the key in uppercase, for example `SBXCTR_BASE_REF` and `SBXCTR_PROXY_TIMEOUT` (`docs/spec-toml-config.md`, S13.3)
- A key that exists in more than one section adds the section: `SBXCTR_AGENT_BUILD`, `SBXCTR_PROXY_BUILD`, and `SBXCTR_BROKER_PULL_POLICY`
- So do names that are not specific on their own: `enabled` is `SBXCTR_BROKER_ENABLED`, and `working_dir` is `SBXCTR_AGENT_WORKING_DIR`
- `image` has no `SBXCTR_` name; its variable is `SBX_AGENT_IMAGE`, `SBX_PROXY_IMAGE`, or `SBX_BROKER_IMAGE`
- `[project] name` and `[broker] gh_apps_token_repos` have no env name, because an exported variable would apply to every project (AD-78, AD-80)
- `config keys` prints the env name of each key

**Why is `sbxctr` a Rust program, and where is the old script?**
- It was a Bash script of 6677 lines until version 8; the port keeps the commands, texts, files, and exit codes (AD-88)
- `sbxctr.sh` stays in the repository as the reference until version 10.0.0 is released; `docs/port-map.md` lists where each function went
- The host needs no `getopt`, `jq`, `sha256sum`, or GNU tools any more

**Why is `mnt-workspaces/` mounted as one folder?**
- With relative paths, `mnt-workspaces/worktrees/<repo>/<branch>/.git` holds `gitdir: ../../../<repo>/.git/worktrees/<id>`, and `<repo>/.git/worktrees/<id>/gitdir` points back the same way
- These links resolve only if the repos and `worktrees/` keep their places on both sides; one bind mount of `mnt-workspaces/` at `/workspaces` keeps them (AD-53)
- A repo cloned into `mnt-workspaces/` later appears at `/workspaces/<repo>` with no compose change
- Absolute links (the Git default) break in the container, because host paths differ from container paths

**Why do relative worktrees need Git 2.48 or later on the host and in the image?**
- Git 2.48 added relative worktree links and a repository extension that protects them from older Git ([Git 2.48 release notes](https://raw.githubusercontent.com/git/git/master/Documentation/RelNotes/2.48.0.adoc))
- Setting `worktree.useRelativePaths` to `true` implies `extensions.relativeWorktrees` and makes the repository incompatible with older Git ([git-worktree](https://git-scm.com/docs/git-worktree))
- A relative worktree sets `extensions.relativeWorktrees` and `core.repositoryformatversion=1`; extensions need version 1 ([extensions](https://raw.githubusercontent.com/git/git/master/Documentation/config/extensions.adoc))
- Git that does not know an extension of a version 1 repository must not operate on it ([repository-version](https://raw.githubusercontent.com/git/git/master/Documentation/technical/repository-version.adoc))
- So an older Git on either side refuses the whole repository, not only the worktree
- `up` sets `worktree.useRelativePaths` in the agent (AD-69); see "How is the Git version checked?" for the warnings

**Where did `.env`, `P`, and `WS` go?**
- `sbxctr.sh` reads the name from `sbxctr.toml`, derives the paths from the project folder, and exports them before each compose call (AD-01, AD-78)
- `SBXI_NAME` replaces `P` (`SBX_NAME` in v3, `SBXCTR_NAME` in v4; AD-11, AD-21); the mount of `../mnt-workspaces` replaces `WS`
- A separate `.env` could drift from the folder layout; the derived paths cannot
- On Docker you export the variables by hand until `dk` exists (`INSTRUCTIONS.md`, section 11)

**Why does `sbxctr` parse `compose.mounts.yaml` line by line?**
- `config mounts` edits single lines of the file and keeps your comments, and the commented examples are part of the format
- It checks only one-line short-syntax entries such as `- "../mnt-home/.claude:/home/vscode/.claude"`, with an optional mode (`ro`, `rw`, `z`, `Z`, comma-separated) and trailing comment
- It warns about every other line except `services:`, `agent:`, `volumes:`, comments, and blank lines
- In these "loose" lines it still finds `../mnt-home/<X>` and `/home/vscode/<Y>`: `config mounts --update` treats `X` as listed, and a `Y` that repeats or nests with another target is an error
- Compose still applies the unchecked lines, so long-syntax mounts work but skip the checks (AD-02, TD-02 in `tech-debt.md`)

**What are `sbx-base/` and `sbx-local/`?**
- `sbx-base/` is a read-only copy of the repo folders `sbx-base/` and `images/` at one commit of `base_repo`, with a `MANIFEST` of sha256 hashes; `init` and `update` fetch it with Git (AD-54, AD-71)
- `sbx-local/<f>` replaces `sbx-base/<f>` as a whole when `sbx-local/SHADOWS` has a record for it, as `/etc/` replaces `/usr/lib/` in systemd; there is no merge
- `update` replaces `sbx-base/` and never touches `sbx-local/`, so your changes survive every update
- Neither folder is mounted into the agent, so the agent cannot rewrite its own policy (LY-05 in `spec-layout-v2.md`); the invariant checks of `up` refuse a compose config that mounts them (AD-56)
- `sbx-base/` can be committed with the project; `sbx-local/` holds your changes

**How do I update a shadow after the base changed?**
- `update` prints a `Stale` warning line for each shadow that became stale; `up` refuses to start with a stale shadow unless `[project] stale_shadow = "warn"`
- `sbxctr diff <f>` prints a 3-way merge of `sbx-local/<f>`, its ancestor in `sbx-local/.ancestor/`, and the new `sbx-base/<f>`, with `git merge-file`; it works offline
- Merge by hand, then run `sbxctr shadow --ack <f>`, which records the current base file as the new ancestor
- This replaces the template version lines and `config policy` of version 6 (AD-63)
- Run `sbxctr proxy-restart` after a change to `sbx-local/squid.conf`

**How is the Git version checked?**
- Relative worktrees need Git 2.48 or later on the host and in the agent image
- `init` runs `git --version` on the machine it runs on, which is usually the host, and prints the warning line `! git  Outdated  <version> is older than 2.48; ...` below 2.48
- `up` checks the host Git before it sets `worktree.useRelativePaths`; below 2.48 it sets nothing and warns once
- `pm up` runs `git --version` in the agent container after the start and warns below 2.48; if the call fails, it prints `warning: could not check Git in the agent`
- Neither check changes the exit code
- `pm test` also warns on an old Git in the agent (AT-L5)

**Why does `up` set `worktree.useRelativePaths` in the agent?**
- With absolute links, a worktree's `.git` file names a host path that does not exist in the container, so Git fails there
- Git in the container also sees the host worktrees as deleted; `git worktree prune` or automatic cleanup removes their administrative files ([git-worktree.adoc](https://raw.githubusercontent.com/git/git/master/Documentation/git-worktree.adoc))
- `up` sets it after the agent has started, for each repo in `mnt-workspaces/` that lacks it, so a repo cloned later gets it too; `init` no longer sets it on the host (AD-69)
- `[project] relative_worktrees = "off"` turns it off, and `init --no-relative-worktrees` writes that line

**Which Git identity does the agent use, and where does it start?**
- `[agent] git_author` is `none` by default: `sbxctr` does not touch the agent's Git config, so the agent cannot commit until a repo or a mounted Git config has an identity
- With `host` or `app`, `up` runs `git config --global` in the agent; an identity in a repo's own `.git/config` wins (AD-79)
- It does not depend on the broker: a token authenticates pushes, while the identity only creates commits
- `sbxctr` uses no `GIT_AUTHOR_*` variables, because they would override the identity of every repo
- Without `[agent] working_dir`, the agent starts in the working directory of its image, `/home/vscode` for the published image

## Volumes and the socket

**Why is there a `socket` container?**
- Squid runs as UID 13 and must create `/run/egress/http.sock` in the `egress` named volume
- A fresh named volume is root-owned, and Docker has no `:U` volume option
- `socket` is a one-shot root helper (only `CHOWN`, no network) that runs `chown 13:13 /run/egress`
- It uses the small `docker.io/library/debian:trixie-slim` image, because it only runs `chown`; before v5 it used the agent image, which `agent` now builds alone (AD-17)
- `proxy` waits for it through `depends_on` with `service_completed_successfully`
- On Podman, `:U` may make it unnecessary (unverified, AT-26)

**Is the socket created on the host? How does `socket` touch `proxy`?**
- The socket lives in the `egress` named volume, in the engine's storage area, not in the project folder
- `socket` never enters the proxy container; it mounts the same volume and changes the ownership of the volume's root directory
- Containers share the volume, not each other's filesystems

**Can other UID 13 processes write to the socket?**
- Any process that can reach the socket can connect, because `socat` creates it with `mode=666`
- Replacing or deleting it needs write access to the directory
- Only `proxy` and `socket` mount the volume read-write; `agent` mounts it `:ro`
- Risk: a future container that mounts `egress` read-write and runs as UID 13

**Named volume vs. bind mount vs. anonymous volume?**
- Named volume: engine-managed storage, referenced by name, kept until removed
- Bind mount: a host path you choose, visible on the host; `mnt-workspaces/` and the home mounts are bind mounts
- Anonymous volume: a named volume with a random name, from `VOLUME` in a Dockerfile or `-v /path`
- Bind mounts can hold Unix sockets on Linux; named volumes avoid the host path and ownership problem (my reasoning; macOS file-share limits are unverified)

**What does "survives `down` unless you use `-v`" mean?**
- `docker compose down` removes containers and networks but keeps named volumes
- `down -v` also deletes the named volumes declared in the compose file
- A stale `http.sock` can remain after a plain `down`; `socat` uses `unlink-early` to replace it
- `sbxctr pm down` runs `down -v`; bind mounts such as `mnt-home/` are never deleted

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
- `<name>.agent`, `<name>.proxy`, and `<name>.socket`, set with `container_name` in `compose.yaml` (AD-17, AD-21)
- A stable name lets you run `podman exec -it <name>.agent claude` and `podman logs <name>.proxy` without `docker-compose` (both untested)
- The network and the volume keep the compose names: `<name>_default` and `<name>_egress`; `container_name` does not rename them
- `container_name` allows one container per service, so `--scale` fails ([Compose services](https://docs.docker.com/reference/compose-file/services/#container_name)); see TD-04 in `tech-debt.md`

## Operations

**Why are the placeholder ACLs in `sbx-base/squid.conf` commented out together with their references?**
- `acl project` and `acl lan` are examples; the base file must parse as is, and with all examples enabled
- Squid 6.13 stops when a line names an ACL that has no active `acl` line: `squid -k parse` prints `ERROR: ACL not found: project` and `FATAL: Bungled ... line <n>` (checked locally with Squid 6.13)
- So the base file comments out each placeholder together with every line that names it: the long `acl allowlist` line and `http_access allow lan`
- When you enable an example, enable or remove its references in the same edit; `pm proxy-restart` parses the file first and restarts nothing on an error

**How do I open up the proxy, and what does it cost?**
- `squid.conf` has two commented examples: "Open up the proxy (a)" allows all hosts except a deny list, and "(b)" disables filtering
- Both need `http_access deny !allowlist` and `http_access allow allowlist` commented out, and both keep `http_access deny private`
- Both still allow only CONNECT to port 443; a comment below (b) names the two lines to comment out for other ports and plain HTTP
- The file and both examples parse with `squid -k parse` (checked locally with Squid 6.13; AD-18)
- Cost: the agent can send data to any public host, so a prompt injection can leak code and secrets; the private-range deny still blocks the local network
- Edit a shadow (`sbxctr shadow squid.conf`), then run `sbxctr proxy-restart`

**Why do diffs go from the current file to the new result?**
- `-` lines show what the new result removes from your file, and `+` lines show what it adds; that is the question before you write (AD-31)
- `config mounts --diff` and `config gen --diff` follow it
- A missing file compares as `/dev/null`, so the whole result shows as `+` lines
- `diff <f>` is different: it prints a 3-way merge with Git's conflict markers, not a unified diff
- Scripts and tests that parse the diff direction must follow it

**How does `sbxctr.sh` decide whether to color a diff or a status line?**
- Color is on only when the stream has the terminal form (`--console`, OUT-04), is a terminal (`[ -t 1 ]` or `[ -t 2 ]`), and `NO_COLOR` is unset; an empty `NO_COLOR=` also turns it off
- One function, `con_color <1|2>`, answers this for stdout and for stderr
- For a diff, the script decides once, in its own shell, never inside a `$(...)`: a command substitution would hide the terminal and turn the color off
- So a pipe, a file, a captured run, and a test harness get plain `diff -u` output, byte for byte
- The script never calls `diff --color`: GNU `--color=auto` ignores `NO_COLOR`, and BSD and macOS `auto` also need `COLORTERM`
- One `awk` filter colors every diff: the two header lines bold, `@@` lines cyan, `-` lines red, `+` lines green
- The header rule is positional (the first two lines), so a removed line `-- x` inside a hunk is red, not bold
- Status lines (OUT-01 in `docs/spec-cli.md`, AD-77) use the same function; `✔` is green, `!` yellow, `✘` red, and `-` plain
- `--console tty` in a pipe gives glyphs, columns, and the width limit of 120 columns, but no color; `--console plain` on a terminal gives no color either
- Other messages of the script (`no differences`, label lines, command blocks) never get color; `hint:` is cyan under the same test for its stream
- To see the color in a script run, use a terminal; to test it, use a pseudo-terminal such as `script` (the `run_in_tty` helper in `tests/sbxctr-helpers.bash`)

**Can I reload Squid with a HUP instead of restarting?**
- Not with `kill -HUP 1` (OPS-01): PID 1 is `bash -c`, not Squid
- Not with `squid -k reconfigure`: `sbx-base/squid.conf` sets `pid_filename none`
- Possible, untested: run `squid -k parse` first, then `exec` into the container and send `kill -HUP` to the PID whose `/proc/<pid>/comm` is `squid`
- Do not use `docker kill --signal`; it counts as a user stop (PIT-17)
- Risk: if an editor replaces `sbx-local/squid.conf` with a new file, the single-file bind mount may keep the old content; a restart avoids it
- Restarting is the supported path: `sbxctr proxy-restart` checks the file, then restarts only the proxy

**Why does `keep` not pause or stop the container?**
- A pause gives no consistent copy: a program that is in the middle of a write stays there, with half of its data in the file
- A `keep` that is killed after the pause would leave the container paused
- A stop deletes the files in a `tmpfs`, such as `/tmp` of `proxy` and `broker`
- A stop also interrupts a running agent session, so you decide when: `keep` only warns, and `sbxctr stop` before `keep` gives a consistent copy (AD-87)

**Why does `keep` copy to a staging folder first?**
- `podman cp` that fails leaves a partial copy, so a folder in `sbx-keep/` without `.partial.` in its name is always complete (KP-10, KP-11)
- `podman cp` can also exit 0 and copy nothing, so `keep` checks that each copy exists (checked with Podman 6.2.1 and a symlink to `/proc`)

## Podman specifics

**Why does `up` wait for the proxy?**
- Without the wait, `up` returned when the containers started, and the first request of the agent could reach a proxy that does not listen yet; curl then reports `000` (issue #37)
- The proxy healthcheck in `compose.yaml` passes when the socket file exists and port 3128 accepts a connection
- `up` and `start` poll it for at most `proxy_timeout` seconds (default 60), with the broker on or off
- The agent keeps `condition: service_started`, since compose waits on the health without a bound
- Open point: the wait uses `podman healthcheck run`; a Docker runtime needs its own variant, for example `docker inspect --format '{{.State.Health.Status}}'` (unverified)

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
- `sbxctr pm` runs `systemctl --user start podman.socket` and sets `DOCKER_HOST` for its own compose calls
- Use `systemctl --user enable --now podman.socket` to start it at login (unverified)
- A `docker context` is an alternative to `DOCKER_HOST` for the `docker` CLI; this setup uses `DOCKER_HOST`
- Contexts: https://docs.docker.com/engine/manage-resources/contexts/

**What does `compose.podman.yaml` override?**
- Nothing; it adds `userns_mode: keep-id:uid=1000,gid=1000` to `agent`
- Files the agent writes in `/workspaces` belong to the host user
- `socket` and `proxy` keep the default mapping
- `sbxctr pm` adds it to `COMPOSE_FILE` and sets `AGENT_UID` and `AGENT_GID` to 1000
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
- `images/agent/Dockerfile` sets `SUDO_FORCE_REMOVE=yes` for this step; the image must ship without sudo (HRD-02)

**Why does `docker-compose exec proxy bash` fail with "failed to connect to the docker API at unix:///var/run/docker.sock"?**
- `DOCKER_HOST` is not set in that shell, and rootless Podman has no `/var/run/docker.sock`
- `sbxctr.sh` sets `DOCKER_HOST` only for its own calls, not for your shell
- Run `systemctl --user start podman.socket` and `export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock`
- Add the export to `~/.bashrc` to keep it

**Why does `mount` in a container show my host username and home directory?**
- It prints the root overlay options (`lowerdir`, `upperdir`, `workdir`), which are host paths in Podman's storage under `~/.local/share/containers/storage`
- Only path metadata leaks; the container cannot reach those paths (no capabilities, no-new-privileges)
- No container option hides it; a neutral `graphroot` or a dedicated host user would (untested, optional item in the README Todo)

## Testing a pull request on GitHub

**How do I start a test run for a pull request?**
- Comment `/gh-test` on the PR to run the default cells: `linux-amd64:unit` (bats) plus `linux-amd64:podman` and `linux-arm64:podman` (end-to-end)
- Comment `/gh-test linux-arm64:podman` to run that single cell
- Words combine as a union: `/gh-test linux-arm64 podman` runs `linux-amd64:podman`, `linux-arm64:podman`, and `linux-arm64:docker`
- The unit cells (`linux-amd64:unit`, `macos`) run bats only; the podman and docker cells run the end-to-end test only (AD-51)
- Or open the Actions tab, pick `gh-test`, choose "Run workflow", and fill in `pr` (the PR number) and `cells`
- For a PR against `feat/rust-port`, use this second way and pick the branch `feat/rust-port`, or run `gh workflow run gh-test.yaml --ref feat/rust-port -f pr=<n> -f cells=default`; a comment runs the scripts of `main`, which do not build the Rust binary (AD-96)
- The comment must start with `/gh-test` as its first word; `/gh-testing` does nothing
- Selection words are in `INSTRUCTIONS.md`, "Testing a pull request on GitHub"

**Who may start a run?**
- A comment starts a run only when its author is the owner, a member, or a collaborator; other comments are ignored
- The author must also have admin, maintain, or write permission on the repository; otherwise the job summary notes the refusal and no test runs
- `workflow_dispatch` needs write access to the repository
- The PR must be open and come from a branch of this repository; fork PRs are refused
- The workflow file must exist on the default branch

**How do I read the report?**
- The bot posts one comment and updates it: first a `pending` note, then a table with one row per cell
- Columns: status (`pass`, `fail`, `not implemented`, `error`, `no result`), tests, failed, skipped, and e2e; `–` marks a column that does not apply to the cell kind
- `error` means the install step failed or bats produced no output; `no result` means the cell left no result
- A `<details>` block under the table lists up to 20 failing test names per failing cell
- The block "tool versions" lists the versions each cell used; compare them when a run breaks without a code change
- The full logs are in the run linked in the comment; the commit status `gh-test` shows the overall result

**Why does macOS have no Podman or Docker?**
- arm64 macOS runners have no nested virtualization, so no container engine can start a VM
- The macOS cell runs bats only
- The macOS setup puts Homebrew bash and the GNU `gnubin` folders (`coreutils`, `findutils`, `gnu-sed`) first on `PATH`, because the tests and `sbxctr.sh`, the reference, need them
- The install also adds `gnu-getopt` and puts `$(brew --prefix gnu-getopt)/bin` first on `PATH`, because the formula is keg-only and `sbxctr.sh` needs util-linux `getopt` (AD-27)

**How does a PR add a tool its new tests need?**
- Add one line to `tests/deps.tsv`: `name<TAB>apt package<TAB>brew formula`, with `-` for a platform without a package, for example `shellcheck	shellcheck	shellcheck`
- `/gh-test` installs it from the PR's file, so the PR is testable before it merges; the install script itself stays on the default branch
- Only apt and brew packages; each field must match `^[a-z0-9]([a-z0-9+.@-]{0,62}[a-z0-9+])?$` (AD-45, AD-47)
- An invalid line fails the install with `tests/deps.tsv:<line>: <reason>` before any package is installed
- Check a manifest locally: `.github/scripts/gh-test-deps.sh tests/deps.tsv apt`

**Why did a cell time out, and where are the limits?**
- `gh-test-run.sh` gives each cell a budget: Linux unit 9 min, macOS 16 min, podman 6 min (an estimate until the first run with the tests of the proxy image), docker 1 min; one test may take 60 s (`BATS_TEST_TIMEOUT`)
- A timeout fails the cell and adds a `gh-test: ... timed out` line to `bats.tap` or `e2e.log`; the meta key `timeout` names the phase
- The meta keys `bats_seconds` and `e2e_seconds` hold the durations; recompute the limits from them as average plus 20 %, rounded up (AD-46)
- Override for one run with `GH_TEST_RUN_MINUTES`, or the parallel jobs with `GH_TEST_BATS_JOBS`

**Why do the tests run in parallel, and what must a new test respect?**
- bats runs with `--jobs <CPU count>` through GNU `parallel` (AD-50)
- Use a free port, a temporary folder under `$BATS_TEST_TMPDIR`, and no fixed timing between concurrent processes
- Locally: `TMPDIR=/tmp/bt bats --jobs "$(nproc)" tests`; a short `TMPDIR` keeps socket paths under the length limit
- A file that cannot run its tests in parallel sets `BATS_NO_PARALLELIZE_WITHIN_FILE=true`

**Which tests use real containers?**
- `tests/live/` runs `sbxctr` with a real Podman; `bats tests` does not include this folder, because a machine without Podman cannot run it
- It runs the program that `SBXCTR_BIN` names, by default the binary of the bats suite (`target/bats/sbxctr`)
- Run it with `bats --jobs 4 tests/live` as a normal user, not as root; a missing or unsupported Podman (`PODMAN_MIN` in `src/images.rs`) or a missing image fails the run; only a test that is exempt on macOS is skipped there
- All tests of `keep` are there, and those of the proxy image (`proxy-image.bats`, AD-95): it builds the image, or tests the one that `SBX_PROXY_IMAGE` names, and needs `curl`, `openssl`, `python3`, and network for the images
- `ca.bats` (AD-98) checks the CA of `config ca` with the published images of proxy and agent, or those that `SBX_PROXY_IMAGE` and `SBX_AGENT_IMAGE` name; it needs `openssl` and network for the images, also for one of Red Hat
- Only the proxy image: `bats tests/live/proxy-image.bats`; `bats tests/proxy-image.bats` tests its token helper without a container
- `/gh-test podman` runs it on the Podman cells
- macOS is exempt in `gh-test`; `docs/spec-gh-test.md` (G9) has the list and the reason

**How do I run the container tests by hand on a Mac?**
- Only on Apple silicon, with the tools of `INSTRUCTIONS.md` (macOS), `bats-core` from Homebrew, and a running Podman machine
- In the repository folder, build the program first: `cargo build --profile bats --features test-hooks --locked`
- Then: `{ sw_vers; podman version; bats tests/live; } 2>&1 | tee live-macos.log`
- Report the file `live-macos.log`; it holds the versions and the output of each failed test
- These tests have not run on a Mac yet, so a failure can also come from the test itself

**What do the other tests check?**
- The other tests of `sbxctr` replace `podman` with a script, so they check the calls and messages of `sbxctr`, not the behavior of Podman

**What do `doctor-before.txt` and `doctor-after.txt` show?**
- The output of `sbxctr doctor` on the runner before and after the install, in each cell artifact (AD-49)
- They never fail the cell; compare them when the install breaks

**Why do the Linux cells install GNU coreutils?**
- Ubuntu 26.04's uutils `timeout 0` does not forward TERM, so a broker test hangs (TD-10, AD-44)
- The report's tool versions show `coreutils`, `timeout`, and `timeout-path` for each Linux cell

## Testing `sbxctr`

**How do I run the tests?**
- `cargo test` runs the unit tests, and `cargo clippy --all-targets --all-features -- -D warnings` the lints
- `bats --jobs "$(nproc)" tests` runs the suite, which is the specification; it first builds `target/bats/sbxctr` with `cargo` (`tests/setup_suite.bash`)
- `SBXCTR_BIN=<path>` runs the same tests against another program, for example `SBXCTR_BIN=$PWD/sbxctr.sh` for the Bash script; it names a build with the feature `test-hooks` or that script
- The tests keep temporary files for each test, so set `TMPDIR` to a folder on disk when `/tmp` is small

**What does the feature `test-hooks` do?**
- It lets the tests set the version (`SBXCTR_TEST_VERSION`), move `/proc` and `/sys` (`SBXCTR_ROOT`), use stubs for the clock, `sleep`, and `uname`, and call the image check alone (`__check-images`)
- A release build has none of this

**How do I test `install` and `completion --write` with a plain or a tagged version?**
- A release has a plain version such as `10.0.0`, so `install` and `completion --write` run without `--force`; between releases the repository has a tagged version such as `10.0.0-dev`, which needs `--force`; without it, they refuse and write nothing (`install: version 7-my_tag is a tagged build; use --force to continue`, exit 1)
- With `--force`, a tagged build installs and replaces existing targets without a backup; the folder and same-file checks still apply
- In a bats test, `set_version <version>` of `tests/sbxctr-helpers.bash` sets the version, and `repo_version` gives the version of the repository back
- By hand, with a test build:
  ```bash
  SBXCTR_TEST_VERSION=8-my_tag HOME="$TMP/home" SHELL=/bin/bash target/bats/sbxctr install --install-dir "$TMP/home/bin"
  ```
- Set `HOME` (and `XDG_DATA_HOME`, `BASH_COMPLETION_USER_DIR`, `XDG_CONFIG_HOME` when needed) to a temporary folder, and set `SHELL`, because `install` reads `$SHELL` to pick the completion shell

**How do I keep a new bats test fast?**
- In a `tests/sbxctr*.bats` file, define `setup_file() { fixture_template; }`; `setup_fixture` and `init_fixture` then copy a per-file template instead of building it per test (AD-52)
- Poll in 0.02 s steps and multiply the tries, so the bound stays the same
- Never shorten a window that detects a defect (an expiry, a refresh period, a "no limit" wait); a test may wait for fewer cycles only when the detection margin stays the same
- Test one form per command when the forms share a code path (`X` and `pm X` both reach `pm_exec`)
- Run many calls of a read-only check in one child `bash`, not with `run` in a loop; see the help test H-01 H-03 H-04 H-11

## Shutdown time

**Why does `pm down` take about 16 seconds, and what does `--now` change?**
- Squid waits for `shutdown_lifetime`; `sbx-base/squid.conf` sets 15 seconds (Squid's default is 30), so `down` takes about 16 seconds for the proxy, plus the other services
- The proxy `stop_grace_period` (45 s) must stay above the lifetime, or the engine kills Squid first
- A shadow `sbx-local/squid.conf` keeps its own value; after a change, run `sbxctr proxy-restart`
- `pm down --now` runs `down -v --timeout <n>` (`down_now_timeout`, default 3); the timeout is per container and replaces every stop grace period, including the broker's, so token revocation and a graceful Squid exit are not guaranteed

## Token broker

**Where is the GitHub App key?**
- On the host, as an `age`-encrypted file (default `~/.config/sbxctr/gh-app.pem.age`); setup in `github-app-setup.md`
- When the broker needs a key (state `none`, `init`, `waiting`, or `stale`), `age -d` decrypts it on the host and pipes it into `broker-load-key` in the broker (AD-34, AD-38)
- In the broker it lives in the unexported shell variable `APP_KEY` of `gh-app-token`, in memory only
- It is never in a host file, a container file, an environment variable, a command line, `podman inspect`, or the Podman secret store (KEY-09 in `spec-gh-token-broker.md`)
- On the host, the stream passes through the `age`, `docker-compose`, and Podman service processes (untested, FUT-07)
- The client `gh-token-client` waits 10 s for the broker; `GH_BROKER_TIMEOUT` overrides it
- The agent container never gets it, not even a path

**Why a FIFO, and why does the key not touch a file?**
- `broker-entrypoint` creates `/tmp/key/key.fifo` before `gh-app-token` starts; a FIFO is a named pipe and stores no data on the filesystem
- `broker-load-key` waits up to 30 s for the FIFO, then copies stdin into it with `cat`; `gh-app-token` reads it once and removes the FIFO
- Signing uses `openssl dgst -sha256 -sign <(printf '%s\n' "$APP_KEY")`; the key passes through a `/dev/fd` pipe (tested with OpenSSL 3.5 in the script tests)
- Options that leave a file (Podman secrets, a tmpfs file) are rejected in AD-34
- Memory can still be swapped to disk (TD-07)
- Ctrl-C or TERM during the key load stops the broker, so no broker keeps waiting for a key; `gh-app-token` itself gives up after `broker_key_timeout` seconds (exit code 3)

**Why does the broker run as UID 10015?**
- The agent is 1000 and Squid is 13; a different UID keeps files and log lines on shared volumes attributable to one service (BR-06)
- `socket` sets the owner of `/run/broker` to 10015:10015

**How do I see the broker logs?**
- `podman logs <name>.broker` (untested)
- `docker-compose logs broker` needs the full environment of `pm` with the broker on: `compose.broker.yaml` in `COMPOSE_FILE` and all `SBXI_BROKER*` and `SBXI_GH_APPS_*` variables (`INSTRUCTIONS.md`, section 7); without them compose stops at the first `:?` check
- The proxy log shows the broker's requests under the broker listener (port 3129); read it with `logs proxy`
- The broker prints errors such as an invalid key (exit code 3) to its log; it never prints the key or a token (unverified)

**How are tokens revoked?**
- `gh-app-token run` attempts to revoke its tokens when the wrapped command ends, on `TERM` and `INT`, at the maximum runtime (`broker_max_runtime`, default 4 h), and when the token expires without a refresh (BR-73, BR-74)
- On refresh, the old token stays valid for `broker_revoke_grace` seconds (default 600; range 60 to 3600 − `broker_refresh` − 60), then a background job revokes it; the next refresh still comes after `broker_refresh` seconds (BR-75)
- The grace exists because the agent's `gh` reads the token once when a command starts; a longer `gh` command across a refresh gets `401` after the grace
- After a delayed refresh the grace is cut so that the old token is revoked one minute before it expires (OPEN-01); a failed revoke call cannot be guaranteed away (LIM-03)
- `pm stop` and `pm down` stop the agent first, then the broker (which revokes), then the proxy, so the revoke call still has a route (BR-08)
- After a `SIGKILL` or a stop that takes more than 60 s, tokens stay valid until their hour ends (LIM-03)
- A stop during a refresh still writes the new token, so cleanup attempts to revoke it
- Stop and expiry cleanup attempts to revoke the current token and every outstanding old token at once
- `stop_grace_period` of the broker is 60 s; each revoke during cleanup has a 10 s limit, so both revokes fit

**Which states does the broker have, and what does `pm up` do in each?**
- `none` (not running), `init`, `waiting`, `minting`, `serving`, and `stale` (CMD-31); the broker writes `init`, `waiting`, `minting`, and `serving` to `/tmp/broker/state`, and `broker-health` decides `stale`
- `up` and `start` load the key in `none`, `init`, and `waiting`, recreate and load in `stale`, wait in `minting`, and do nothing in `serving`; the table is in `INSTRUCTIONS.md`, section 12
- Why not recreate the broker on every `up` and `start` (S2)? That prompts every time; AD-39 keeps S2 as the alternative and names the triggers for a switch: state detection keeps failing, or the number of states grows

**What happens when a refresh keeps failing, or the maximum runtime ends?**
- The broker fails closed and does not restart: compose uses `restart: "no"`, and a restart could not supply the key anyway (AD-34)
- No refresh by one minute before the token expires: the broker stops serving, attempts to revoke, removes the socket, exits 1, and prints `gh-app-token: token expired without refresh; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'` (BR-73)
- Maximum runtime: exit 124 and `gh-app-token: max runtime <value> reached; run 'sbxctr.sh broker-restart [--max-runtime=<duration>]'` (BR-74)
- Recover with `sbxctr broker-restart`; the agent keeps running and has no token until the broker serves again
- The health check does not restart anything: Podman's `--health-on-failure` defaults to `none` ([podman-run](https://docs.podman.io/en/latest/markdown/podman-run.1.html)); whether rootless Podman runs compose health checks on schedule through `docker-compose` is unverified (FUT-08)

**How do I check that the token works end to end?**
- `sbxctr broker-check` (also `pm broker-check`) reports the broker state, then runs `gh-token-client check` in the agent; the check goes through the agent's `gh` shim, so it covers agent, socket, token, agent proxy, Squid, and the API (CMD-34, CMD-35)
- It shows the token prefix and length only, lists the installation's repos, checks each repo in `gh_apps_token_repos`, and exits 1 on a failure or when the agent does not run
- It loads no key and restarts nothing

**What do `--max-runtime` and `--revoke-grace` change?**
- They override `broker_max_runtime` and `broker_revoke_grace` for the broker run that `up`, `start`, or `broker-restart` starts; precedence is option, `SBXCTR_<KEY>`, project file, user file, default (CFG-23)
- They are not written to a file and never change GitHub's one-hour token life
- A reused running broker keeps its old values; the command warns and names `broker-restart`

**Why do my own `gh` credentials bypass the broker?**
- The broker only controls the token that `git` and `gh` get from the socket; it cannot block other credentials in the agent
- A home mount of `.config/gh` or `.config` brings `~/.config/gh/hosts.yml` into the agent, and `gh` can use that login instead; `config validate` warns about these targets (CMD-20)
- `~/.gitconfig` and `.git/config` in the agent can add credential helpers after the system level (TD-08)
- Harnesses with their own GitHub sign-in (Copilot, Claude) do not use the broker token (LIM-06)
- Fix: do not mount `.config/gh`; the broker is the only GitHub credential the agent should have

**Why does the agent's `git push` fail for `.github/workflows/`?**
- The app lacks the Workflows permission, which is off on purpose; see `github-app-setup.md`, "Workflows permission"

**Why is the broker opt-in, and why does `pm up` ask for a passphrase?**
- With `[broker] enabled = "off"` (default), nothing changes from version 5
- With it on, the key must be decrypted by a person on the host; the prompt comes from `age` on the terminal of `pm up`
- A new or recreated broker repeats the prompt; `pm broker-restart` (or the top-level `broker-restart`) always does, and `pm up` and `pm start` ask only when the broker state needs a key; a `serving` broker is reused with no prompt (AD-38)
- `gh_apps_token_repos` is required and lives only in `[broker]` of `sbxctr.toml`, so a token never covers repos that nobody chose for this project (AD-80)
- The other broker keys live in `[broker]` of `config.toml` or `sbxctr.toml` (files `user,project`); a relative `gh_apps_key_file` or `age_identity` resolves against `~/` in the user file and against the project root in the project file (AD-35)
- The broker becomes opt-out later (FUT-04)

## Releases and images

**How is a release made?**
- Set `version` in `Cargo.toml`, for example to `10.0.0`, run `cargo check` to update `Cargo.lock`, and add the changes to `CHANGELOG.md`; then push the tag `10.0.0`, which must equal the version, without a `v` (AD-94)
- Between releases, the version is that of the next release with `-dev`, for example `10.0.0-dev`; do not push a tag for it, as the release workflow accepts only `<major>.<minor>.<patch>`
- `.github/workflows/release.yaml` runs on the tag: it fails unless each built binary prints the version of the tag and its commit
- It creates the GitHub release with one binary for each target and `SHA256SUMS` (RL-01 to RL-03); projects fetch the base files from Git, not from the release (AD-67)
- The default `base_ref` of `sbxctr` is its own release tag, so the program and the base come from the same release (AD-71)
- Until the tag exists, a dev build fails with `ref '<VERSION>' not found in <url>`; set `base_ref`, for example to `main` or a commit

**How do I bump an image version?**
- Each image has its own semantic version in `images/<image>/VERSION`, starting at `1.0.0` (AD-57)
- Any change to the files of an image needs a higher `VERSION` in the same PR; `.github/scripts/image-checks.sh` fails the `images.yaml` checks otherwise (RL-07)
- The files of an image are `images/<image>/**`; `images/broker/gh-token-client` also goes into the agent image, so a change to it bumps both `agent` and `broker` (RL-05, RL-09)
- A patch or minor bump needs nothing else: CI publishes `:X.Y.Z`, `:X.Y`, `:X`, and a dated tag, and projects on `:X` get it at their next pull
- A major bump also changes the major in the default of `sbx-base/compose.yaml` or `sbx-base/compose.broker.yaml`, for example `ghcr.io/bugrasan/sbx-agent:2`; the check fails when the two differ, and projects get the new major with the next base snapshot
- Check a range locally: `.github/scripts/image-checks.sh <base sha> <head sha>`
- Images are published from `main` and from `feat/rust-port`; an image that changes on `feat/rust-port` gets a new major version, else it is built but not published, because `main` owns the tags of its major (AD-96)
- A newly published image stays private until the owner sets it to public in the package settings on GHCR, after its first CI run; GHCR package visibility is set by the owner, not by CI

**How do I test a change of the base files locally?**
- Commit the change in your checkout; the fetch sees committed content only, and a local commit is enough (AD-67)
- Point a test project at the checkout, in its `sbxctr.toml`:
  ```toml
  [project]
  base_repo = "~/code/sandbox-container"
  base_ref = "<branch>"
  ```
- Or create the project with `init --base-repo ~/code/sandbox-container --base-ref <branch>`
- `sbxctr update` fetches the newest commit of the branch; the base version is `<branch>+<short sha>`
- The checkout must not lie inside `mnt-workspaces/` or `mnt-home/` of the project, because the agent can write there (AD-75)

**How do I test a pull request branch?**
- Set the branch as `base_ref`: `base_ref = "<branch>"` with the default `base_repo`, since the branch lives in this repository
- Or use a local checkout of the branch as `base_repo`, as in the previous answer
- `base_ref` also takes a full ref such as `refs/pull/123/head`, or a full 40-hex commit hash for a fixed state; a partial hash is refused
- `sbxctr update` follows a branch; a commit hash gets the same snapshot again
- To test the images of the branch too, build them locally (next answer); `/gh-test` does both for you (`docs/spec-gh-test.md`, G5)

**How do I build the images locally?**
- Set `build` in the section of each image, in `sbxctr.toml`:
  ```toml
  [agent]
  build = "sbx-base/images/agent"

  [proxy]
  build = "sbx-base/images/proxy"
  ```
- `sbx-base/images/` comes with every fetch, so this builds the images of the fetched commit; the build context is `sbx-base/` (BI-01 in `spec-layout-v2.md`)
- `sbxctr build` (or `build --pull`) builds them, tagged `localhost/sbx-<image>:<name>-<version>` unless `image` is set; then run `sbxctr up` and `sbxctr test`
- `sbxctr up --build` builds and starts in one step
- A service with `build` never uses `sbx-local/IMAGES.lock`, and `sbxctr update` shows it as `Skipped`; with Podman, `sbxctr` builds with `DOCKER_BUILDKIT=0` (AD-72)

**Why does `acceptance.sh` live in `sbx-base/`?**
- `test` must run the checks that match the compose files of the project's snapshot, and a project has no clone of this repository (AD-60)
- As a base file it comes with every snapshot, and the `MANIFEST` hash covers it
- A project can shadow it like every base file, for example to add a check for its own hosts

## Security reviews

**How are security findings from reviews triaged?**
- Against `docs/threat-model.md`: a finding that needs a setup from TM-05 (out of scope) is closed with a reference to it
- Other findings get an SSVC rating (TM-06): act or attend means a fix in the same pull request, track means a `docs/tech-debt.md` entry
- AD-76 in `docs/arch-decisions.md` records this rule

## Origin

**Where does this repository come from?**
- It started as the folder `.agent-policy/` of `bugrasan/devcontainer-base-ai` and moved here once, with its history
- The move used `git filter-branch --subdirectory-filter .agent-policy`, so the commit hashes differ from the original repository
- The commits sit on top of this repository's first commit, which added `LICENSE`
- `bugrasan/devcontainer-base-ai` no longer holds the folder; changes happen here
