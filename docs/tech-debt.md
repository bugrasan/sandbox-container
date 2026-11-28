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
- Decision: [AD-02](arch-decisions.md#ad-02--localcomposemountsyaml-as-a-compose-override-with-one-line-entries)
