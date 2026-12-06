# Dev FAQ – agent sandbox (phase 1, Podman focus)

Sources: this repository (`sbxctr.sh`, compose files, `templates/`, `broker/`), `handover-secure-container-env.md`, `docs/spec-gh-token-broker.md`, and the Docker, Podman, and Git docs linked below.
Statements marked "unverified" or "untested" have not been run.

## Layout

**Why is the project folder usually named `_<name>`? Where does the name come from?**
- The folder that holds the file `sbxctr.toml` is the project root; `sbxctr.sh` derives the name and all paths from it (AD-19, AD-20, and AD-28 in `arch-decisions.md`)
- `<name>` is the root folder name without one leading `_`; `_foo` and `foo` both give `foo`; it must match `^[a-z][a-z0-9-]{0,39}$`
- `init --name` creates `<code dir>/_<name>`; `init --dir` accepts a last component with or without `_`; `init --here` uses the current folder
- `sandbox`, `worktrees`, `mounts`, and `sandbox-local` are reserved: the repo folder `<name>/` would collide with these folders, and with `_sandbox` the agent would get the sandbox folder as its writable repo
- `<name>` is the compose project name, the repo folder name, and the repo path `/workspaces/<name>` in the container
- The `_` keeps the project folder apart from the repo folder `<name>/` inside it
- A wrong project folder name stops `pm`, `config`, `exec`, `update`, and the top-level commands; `init`, `install`, `completion`, `help`, `-h`, and `-v` work anywhere (`config keys` needs no project either)

**Where can I run `sbxctr` from? What does the version warning mean?**
- From any folder at or below a folder that holds `sbxctr.toml`: the command walks up from the current folder (`pwd -P`) to the first such folder
- It never uses the location of the script, so `./sbxctr.sh` in one project's `sandbox/` works on project B when the current folder is inside B
- It then uses that project's compose files, templates, and tests; the code of the commands is its own
- Without a marker: `no project root found: no sbxctr.toml in <folder> or above; run '<command> init --here' ...`; run `init --here` in the project folder of an existing project, or `cd` into a project
- It reads the `VERSION` line of the project copy (never runs it) and warns `installed sbxctr.sh version <n> is older than the project copy version <m> ...` when its own version is lower and both versions are plain numbers; tagged versions are not compared
- Fix: run `<project folder>/sandbox/sbxctr.sh install --force`
- The installed copy `<dir>/sbxctr.sh` is a copy, not a link, so `git pull` in `sandbox/` does not update it; `sbxctr` and the aliases are symlinks to the copy (AD-14, AD-30)
- Nested projects: the nearest `sbxctr.toml` above the current folder wins

**What does `sbxctr.toml` in the project folder hold?**
- It is the root marker and the project config file; `init` and `config gen --project` write it from one template
- It is TOML, like the user config file, and the same parser reads both; neither is sourced (AD-20)
- Both files may hold every section; the key table says which files and sections allow a key (AD-29)
- Precedence: command-line option, environment variable `SBXCTR_<KEY>`, project file, user file, default; within a file `[container.<c>]`, `[container]`, `[general]`
- The user file is `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`; `sbxctr.conf` and `.sbxctr` are ignored (AD-28)

**Which commands read the config files?**
- Every command that needs a setting: `init`, `pm`, `config`, `exec`, `update`, `install`, the top-level commands, and the completion commands; `config keys` and `config gen --user` do not need a project
- v4 read the user file only in `init` and the completion commands; AD-15 changed that
- The user file sets `code_dir`, `sandbox_url`, `aliases`, `install_dir`, and `runtime`; it never sets the project name or the paths
- `complete_names` is now `aliases`; an old `complete_names` line is an unknown key (warning, skipped)
- `./sbxctr.sh config gen --user` writes a file with every section and key commented out; `config keys` lists each key with its files, sections, and default; `config show` shows the effective values and their origin

**Why does `sbxctr.sh` warn that a key is a user setting?**
- `code_dir`, `sandbox_url`, `aliases`, and `install_dir` are user-only keys: only `config.toml` may hold them (AD-29)
- They describe your machine, and `init`, `install`, and `completion` run before or outside a project, so a value in `sbxctr.toml` would never apply
- In `sbxctr.toml` such a key prints `<file>:<n>: '<key>' is a user setting; put it in <user file>` and is skipped; `config validate` reports the same text as an error and exits 1
- Fix: move the line to the user file, whose real path the message shows (`./sbxctr.sh config path --user`)
- `runtime` is the only key that both files may hold
- The checks run in this order, and only the first failed one warns: unknown key, file scope, section
- The env variable `SBXCTR_<KEY>` still works for every key; the scope limits only the files
- `./sbxctr.sh config keys` shows the `files:` line of each key, and `config gen --project` writes only the keys that the project file may hold

**Why can an environment variable not target one container?**
- The env name is `SBXCTR_` plus the key in uppercase; the section is dropped (AD-20)
- `SBXCTR_RUNTIME` therefore overrides `runtime` in every section and for every container
- Use a file to set a key for one container, for example in `[container.agent]`
- This limit may change in a future version

**Why does `sbxctr.sh` stop with `util-linux getopt not found`?**
- Every command parses its options with util-linux `getopt`, and the script checks `getopt -T` first; it must exit with status 4 (AD-27)
- Linux: install the `util-linux` package; it is part of most distributions
- macOS ships BSD `getopt`, which exits with 0: run `brew install gnu-getopt` and put `$(brew --prefix gnu-getopt)/bin` first on `PATH`
- The formula is keg-only, so Homebrew does not link it into `$(brew --prefix)/bin` ([gnu-getopt](https://formulae.brew.sh/formula/gnu-getopt))
- The check runs before `-h` and `-v`, so even `./sbxctr.sh -h` fails without it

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
- `SBXI_NAME` replaces `P` (`SBX_NAME` in v3, `SBXCTR_NAME` in v4; AD-11, AD-21); the fixed paths `../<name>` and `../worktrees` replace `WS`
- A separate `.env` could drift from the folder layout; the derived values cannot
- On Docker you export the variables by hand until `dk` exists (`INSTRUCTIONS.md`, section 11)

**Why does `sbxctr.sh` parse `compose.mounts.yaml` line by line?**
- The host has no YAML parser that `sbxctr.sh` can rely on; it uses Bash and GNU tools only
- It checks only one-line short-syntax entries such as `- "../mounts/.claude:/home/vscode/.claude"`, with an optional mode (`ro`, `rw`, `z`, `Z`, comma-separated) and trailing comment
- It warns about every other line except `services:`, `agent:`, `volumes:`, comments, and blank lines
- In these "loose" lines it still finds `../mounts/<X>` and `/home/vscode/<Y>`: `config mounts --update` treats `X` as listed, and a `Y` that repeats or nests with another target is an error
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
- Line 1 of each template holds a version, for example `# sbxctr-template: 3` (`squid.conf` is at 3, `compose.mounts.yaml` at 1)
- `config validate`, `pm up`, and `config policy` warn when a local file has a lower version or no version line
- `./sbxctr.sh config policy --diff` shows `local/<file>` against `templates/<file>` and writes nothing (see "Why do diffs go from the local file to the template?")
- `./sbxctr.sh update` pulls the sandbox repo and prints the same kind of diff for the templates that changed in the pull; it never edits `local/`
- Merge the changes by hand and set line 1 to the template's version
- Or run `./sbxctr.sh config policy --force`, which saves the old file as `local/<file>.bak-<UTC time>`, and copy your changes back
- For the mounts file, `./sbxctr.sh config mounts --force` also rebuilds it from the new template and the entries of `mounts/`, with the same kind of backup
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
- `<name>.agent`, `<name>.proxy`, and `<name>.socket`, set with `container_name` in `cfg-01-compose.yaml` (AD-17, AD-21)
- A stable name lets you run `podman exec -it <name>.agent claude` and `podman logs <name>.proxy` without `docker-compose` (both untested)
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

**Why do diffs go from the local file to the template?**
- `-` lines show what the template removes from your file, and `+` lines show what it adds; that is the question when you merge a template change (AD-31)
- All four diff paths follow it: `config policy --diff`, `config mounts --diff`, `config gen --diff`, and `update`
- `config policy --diff` used to go from the template to the local file; only this path changed
- A missing local file compares as `/dev/null`, so the whole template shows as `+` lines
- From `sandbox/`, `patch -p1` applies a `config policy` or `update` diff to `local/<file>` because the labels are `a/local/<f>` and `b/templates/<f>`
- Scripts and tests that parse the old direction must change

**How does `sbxctr.sh` decide whether to color a diff?**
- Color is on only when stdout is a terminal (`[ -t 1 ]`) and `NO_COLOR` is unset; an empty `NO_COLOR=` also turns it off
- The script decides once, in its own shell, never inside a `$(...)`: a command substitution would hide the terminal and turn the color off
- So a pipe, a file, a captured run, and a test harness get plain `diff -u` output, byte for byte
- The script never calls `diff --color`: GNU `--color=auto` ignores `NO_COLOR`, and BSD and macOS `auto` also need `COLORTERM`
- One `awk` filter colors every diff: the two header lines bold, `@@` lines cyan, `-` lines red, `+` lines green
- The header rule is positional (the first two lines), so a removed line `-- x` inside a hunk is red, not bold
- Messages of the script (`no differences`, `changed templates:`, and so on) never get color
- To see the color in a script run, use a terminal; to test it, use a pseudo-terminal such as `script` (the `run_in_tty` helper in `tests/sbxctr-helpers.bash`)

**Can I reload Squid with a HUP instead of restarting?**
- Not with `kill -HUP 1` (OPS-01): PID 1 is `bash -c`, not Squid
- Not with `squid -k reconfigure`: `templates/squid.conf` sets `pid_filename none`
- Possible, untested: run `squid -k parse` first, then `exec` into the container and send `kill -HUP` to the PID whose `/proc/<pid>/comm` is `squid`
- Do not use `docker kill --signal`; it counts as a user stop (PIT-17)
- Risk: if an editor replaces `local/squid.conf` with a new file, the single-file bind mount may keep the old content; a restart avoids it
- Restarting is the supported path: `./sbxctr.sh pm proxy-restart` checks the file, then restarts only the proxy

## Podman specifics

**Why does `up` wait for the proxy?**
- Without the wait, `up` returned when the containers started, and the first request of the agent could reach a proxy that does not listen yet; curl then reports `000` (issue #37)
- The proxy healthcheck in `cfg-01-compose.yaml` passes when the socket file exists and port 3128 accepts a connection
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
- `./sbxctr.sh pm` runs `systemctl --user start podman.socket` and sets `DOCKER_HOST` for its own compose calls
- Use `systemctl --user enable --now podman.socket` to start it at login (unverified)
- A `docker context` is an alternative to `DOCKER_HOST` for the `docker` CLI; this setup uses `DOCKER_HOST`
- Contexts: https://docs.docker.com/engine/manage-resources/contexts/

**What does `cfg-01-compose-podman.yaml` override?**
- Nothing; it adds `userns_mode: keep-id:uid=1000,gid=1000` to `agent`
- Files the agent writes in `/workspaces/<name>` belong to the host user
- `socket` and `proxy` keep the default mapping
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
- The macOS setup puts Homebrew bash and the GNU `gnubin` folders (`coreutils`, `findutils`, `gnu-sed`) first on `PATH`, because the macOS prerequisite is that all required tools are on `PATH`
- The install also adds `gnu-getopt` and puts `$(brew --prefix gnu-getopt)/bin` first on `PATH`, because the formula is keg-only and `sbxctr.sh` needs util-linux `getopt` (AD-27)
- `sbxctr.sh` has no macOS support yet (out of scope of the spec)

**How does a PR add a tool its new tests need?**
- Add one line to `tests/deps.tsv`: `name<TAB>apt package<TAB>brew formula`, with `-` for a platform without a package, for example `shellcheck	shellcheck	shellcheck`
- `/gh-test` installs it from the PR's file, so the PR is testable before it merges; the install script itself stays on the default branch
- Only apt and brew packages; each field must match `^[a-z0-9]([a-z0-9+.@-]{0,62}[a-z0-9+])?$` (AD-45, AD-47)
- An invalid line fails the install with `tests/deps.tsv:<line>: <reason>` before any package is installed
- Check a manifest locally: `.github/scripts/gh-test-deps.sh tests/deps.tsv apt`

**Why did a cell time out, and where are the limits?**
- `gh-test-run.sh` gives each cell a budget: Linux unit 7 min, macOS 13 min, podman 4 min (a floor), docker 1 min; one test may take 60 s (`BATS_TEST_TIMEOUT`)
- A timeout fails the cell and adds a `gh-test: ... timed out` line to `bats.tap` or `e2e.log`; the meta key `timeout` names the phase
- The meta keys `bats_seconds` and `e2e_seconds` hold the durations; recompute the limits from them as average plus 20 %, rounded up (AD-46)
- Override for one run with `GH_TEST_RUN_MINUTES`, or the parallel jobs with `GH_TEST_BATS_JOBS`

**Why do the tests run in parallel, and what must a new test respect?**
- bats runs with `--jobs <CPU count>` through GNU `parallel` (AD-50)
- Use a free port, a temporary folder under `$BATS_TEST_TMPDIR`, and no fixed timing between concurrent processes
- Locally: `TMPDIR=/tmp/bt bats --jobs "$(nproc)" tests`; a short `TMPDIR` keeps socket paths under the length limit
- A file that cannot run its tests in parallel sets `BATS_NO_PARALLELIZE_WITHIN_FILE=true`

**What do `doctor-before.txt` and `doctor-after.txt` show?**
- The output of `sbxctr.sh doctor` on the runner before and after the install, in each cell artifact (AD-49)
- They never fail the cell; compare them when the install breaks

**Why do the Linux cells install GNU coreutils?**
- Ubuntu 26.04's uutils `timeout 0` does not forward TERM, so a broker test hangs (TD-10, AD-44)
- The report's tool versions show `coreutils`, `timeout`, and `timeout-path` for each Linux cell

## Testing `sbxctr.sh`

**How do I test `install` and `completion --write` with a plain or a tagged version?**
- The repository script has the plain version `6`, so `install` and `completion --write` run without `--force`; without `--force`, they refuse a tagged version and write nothing (`install: version 7-my_tag is a tagged build; use --force to continue`, exit 1)
- With `--force`, a tagged build installs and replaces existing targets without a backup; the folder and same-file checks still apply
- `--force` also skips the existing-target check (`<target> exists; use --force to replace it`); the bats tests cover that check and the install paths without `--force` on a copy pinned to `VERSION=5` (`plain_version` in `tests/sbxctr.bats`, `setup` in `tests/sbxctr-completion.bats`, `plain_installed` in `tests/sbxctr-help.bats`), so they do not depend on the repository version
- Only the VE-05 tests in `tests/sbxctr.bats` and `tests/sbxctr-completion.bats` run `install` and `completion bash --write` on the repository version
- To test the tagged guard, patch the version in a copy, never in the repository script (`tag_version` in `tests/sbxctr.bats` does this):
  ```bash
  mkdir -p "$TMP/src"
  sed 's/^readonly VERSION=.*$/readonly VERSION=7-my_tag/' sbxctr.sh > "$TMP/src/sbxctr.sh"
  chmod +x "$TMP/src/sbxctr.sh"
  HOME="$TMP/home" SHELL=/bin/bash "$TMP/src/sbxctr.sh" install --install-dir "$TMP/home/bin"
  ```
- The version reader needs the line `readonly VERSION=<n>` or `readonly VERSION=<n>-<tag>` at the start of a line, so the `sed` pattern must keep that form
- Use a tagged value such as `7-my_tag` to test the refusal and the forced install; a plain value such as `5` in a copy tests the "older" warning against the project copy
- Set `HOME` (and `XDG_DATA_HOME`, `BASH_COMPLETION_USER_DIR`, `XDG_CONFIG_HOME` when needed) to a temporary folder, and set `SHELL`, because `install` reads `$SHELL` to pick the completion shell
- The bats tests do the same with `sed -i` on a copy (`tests/sbxctr.bats`, `tests/sbxctr-completion.bats`); on macOS use GNU `sed`, which the `gh-test` setup puts first on `PATH`
- Without `--force`, the tagged guard runs before config is read, so the refusal does not depend on any config file

**How do I keep a new bats test fast?**
- In a `tests/sbxctr*.bats` file, define `setup_file() { fixture_template; }`; `setup_fixture` and `init_fixture` then copy a per-file template instead of building it per test (AD-52)
- Poll in 0.02 s steps and multiply the tries, so the bound stays the same
- Never shorten a window that detects a defect (an expiry, a refresh period, a "no limit" wait); a test may wait for fewer cycles only when the detection margin stays the same
- Test one form per command when the forms share a code path (`X` and `pm X` both reach `pm_exec`)
- Run many calls of a read-only check in one child `bash`, not with `run` in a loop; see the help test H-01 H-03 H-04 H-11

## Shutdown time

**Why does `pm down` take about 16 seconds, and what does `--now` change?**
- Squid waits for `shutdown_lifetime`; the template sets 15 seconds (Squid's default is 30), so `down` takes about 16 seconds for the proxy, plus the other services
- The proxy `stop_grace_period` (45 s) must stay above the lifetime, or the engine kills Squid first
- Existing `local/squid.conf` files keep their old value until you merge the line, set `# sbxctr-template: 4`, and run `pm proxy-restart`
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
- `docker-compose logs broker` needs the full environment of `pm` with the broker on: `cfg-02-broker.yaml` in `COMPOSE_FILE` and all `SBXI_BROKER*`, `SBXI_GH_APPS_*`, and `SBXI_GIT_*` variables (`INSTRUCTIONS.md`, section 7); without them compose stops at the first `:?` check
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
- Recover with `./sbxctr.sh broker-restart`; the agent keeps running and has no token until the broker serves again
- The health check does not restart anything: Podman's `--health-on-failure` defaults to `none` ([podman-run](https://docs.podman.io/en/latest/markdown/podman-run.1.html)); whether rootless Podman runs compose health checks on schedule through `docker-compose` is unverified (FUT-08)

**How do I check that the token works end to end?**
- `./sbxctr.sh broker-check` (also `pm broker-check`) reports the broker state, then runs `gh-token-client check` in the agent; the check goes through the agent's `gh` shim, so it covers agent, socket, token, agent proxy, Squid, and the API (CMD-34, CMD-35)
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
- With `broker = "off"` (default), nothing changes from version 5
- With it on, the key must be decrypted by a person on the host; the prompt comes from `age` on the terminal of `pm up`
- A new or recreated broker repeats the prompt; `pm broker-restart` (or the top-level `broker-restart`) always does, and `pm up` and `pm start` ask only when the broker state needs a key; a `serving` broker is reused with no prompt (AD-38)
- The broker keys live in `config.toml` or `sbxctr.toml` (files `user,project`); a relative `gh_apps_key_file` or `age_identity` resolves against `~/` in the user file and against the project root in the project file (AD-35)
- The broker becomes opt-out later (FUT-04)

## Origin

**Where does this repository come from?**
- It started as the folder `.agent-policy/` of `bugrasan/devcontainer-base-ai` and moved here once, with its history
- The move used `git filter-branch --subdirectory-filter .agent-policy`, so the commit hashes differ from the original repository
- The commits sit on top of this repository's first commit, which added `LICENSE`
- `bugrasan/devcontainer-base-ai` no longer holds the folder; changes happen here
