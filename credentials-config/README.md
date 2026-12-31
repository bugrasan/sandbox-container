# Credential files

Each credential is a file `<name>.toml`, and optionally a script `<name>` that runs in the agent.
They hold no secrets.

Copy the ones you need to `~/.config/sbxctr/credentials.available/`, then run `sbxctr cred enable <name>` and `sbxctr cred set <name>`.
`INSTRUCTIONS.md`, section 8, has the steps and the format.

| Name | Login |
|---|---|
| `claude` | Claude Code with a Claude subscription, token of `claude setup-token` |

The scripts must not be executable: they run in the agent, never on the host.
