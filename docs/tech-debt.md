# Tech debt – agent sandbox

These entries are known design limits of `sbxctr.sh` and the agent image.
They are not workarounds for upstream defects, so no upstream issue exists.

## TD-01 – Docker UID remap changes owners only under `/home/vscode`

- `Dockerfile.agent` remaps `vscode` to `AGENT_UID` and `AGENT_GID` and runs `chown -R` on `/home/vscode` only
- Files elsewhere in the image that belong to UID 1000 keep that owner, so the remapped user may lose write access to them
- Untested: no container engine was available
- Decision: [AD-05](arch-decisions.md#ad-05--docker-uid-mapping-via-build-arguments-that-remap-vscode)

## TD-02 – the mounts parser checks only one-line short-syntax entries

- `sbxctr.sh` reads `local/compose.mounts.yaml` line by line, without a YAML parser
- It checks only lines of the form `- "../mounts/<S>:/home/vscode/<T>"`, with an optional mode and trailing comment
- It warns about other lines, and compose applies them unchecked, for example long-syntax mounts or extra settings
- In those lines it only finds `../mounts/<X>` and `/home/vscode/<Y>` by pattern: `--update` adds no duplicate of `X`, and a repeated or nested `Y` is an error
- The checks ignore commented entry lines; `config mounts` uses them only to find a line to uncomment
- Decision: [AD-02](arch-decisions.md#ad-02--localcomposemountsyaml-as-a-compose-override-with-one-line-entries)

## TD-03 – local copies of templates need a manual merge

- `init` and `config policy` copy `templates/squid.conf` and `templates/compose.mounts.yaml` into `local/` once and never merge later template changes
- A version line on line 1 only reports outdated copies; `config policy --diff` shows the change (`update` diffs the templates changed by a pull), and the user merges it by hand or overwrites with `config policy --force`
- After a manual merge, the user must also update the version line, or the warning stays
- Decision: [AD-06](arch-decisions.md#ad-06--templates-seeded-into-a-committed-but-ignored-local-with-fixed-paths)

## TD-04 – fixed container names allow one project per name and one container per service

- `cfg-01-compose.yaml` sets `container_name` to `<name>.<service>`
- Compose does not scale a service beyond one container when `container_name` is set; it reports an error ([Compose services](https://docs.docker.com/reference/compose-file/services/#container_name))
- Two project folders with the same `<name>`, for example in two code folders, cannot run at the same time: they share the container names, and the compose project name `<name>`, which also names the network and the volume
- How compose reports the clash is untested
- Workaround for the user: give the second project another name (`init --name`)
- Decision: [AD-17](arch-decisions.md#ad-17--containers-named-nameservice-and-a-minimal-socket-owner-image)

## TD-05 – `socket-owner` uses an unpinned image tag

- `cfg-01-compose.yaml` pulls `docker.io/library/debian:trixie-slim` by tag at `pm up`, without the proxy
- The container runs as root with `CHOWN`, so a changed image runs with those rights
- Fix: pin a digest (`debian:trixie-slim@sha256:<digest>`) and update it on purpose
- Decision: [AD-17](arch-decisions.md#ad-17--containers-named-nameservice-and-a-minimal-socket-owner-image)

## TD-06 – `gh-test-install.sh` runs the unpinned Homebrew installer

- On Linux podman cells without `brew`, the script runs the Homebrew `install.sh` from the `HEAD` of its repository
- A changed installer runs with `sudo` rights on the runner
- The spec requires the latest Homebrew, so a pin needs a deliberate update
- Fix: pin a commit of `Homebrew/install` and update it on purpose
- Decision: [AD-26](arch-decisions.md#ad-26--manual-pr-test-matrix-on-github-hosted-runners)
