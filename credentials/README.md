# Credential files

**No secrets are stored here.**
Each file `<name>.toml` opens hosts for the agent, with or without a login; some have a script `<name>` that runs in the agent.

```bash
sbxctr cred install              # list the files
sbxctr cred install <name>       # show one, ask for its secret, and enable it
sbxctr up
```

`INSTRUCTIONS.md`, section 8, has the steps, the rights that the tokens need, and the format.

| Name | Login |
|---|---|
| `claude` | Claude Code with a Claude subscription, token of `claude setup-token` |
| `claude-api-key` | Claude Code with an API key; not together with `claude` |
| `github-git` | `git` over HTTPS with GitHub, fine-grained token |
| `github-api` | `gh` and the API of GitHub, fine-grained token of its own |
| `github-copilot` | GitHub Copilot CLI, fine-grained token of its own, also of another account |
| `openrouter` | OpenRouter, for agents such as pi or Hermes, API key |

| Name | Opens hosts without a login |
|---|---|
| `claude-no-cred` | Updates of Claude Code |
| `github-no-cred` | Downloads of releases and source archives; `gh release download` needs it |
| `npm-no-cred` | Packages of npm |
| `vscode-no-cred` | Extensions of VS Code |

Files of the community are in [`credentials-contrib/`](../credentials-contrib/README.md).

The scripts must not be executable: they run in the agent, never on the host.
