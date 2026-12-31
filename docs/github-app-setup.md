# GitHub App setup for the token broker

> **Version 10 only:** `sbxctr` 11 has no token broker (AD-97).

One-time setup for the token broker (`[broker] enabled = "on"`; see `INSTRUCTIONS.md`, section 12).
You register one GitHub App, install it on your repos, and keep its private key encrypted on the host.
One app serves all your projects.
The setup takes effort once.
After that, each project needs its repos in the app's installation and two keys in its `sbxctr.toml` (section 7).

Statements marked "unverified" have not been checked against GitHub or run.
No GitHub App was registered while this guide was written.

## What you need

- A GitHub account that owns the app, or an organization where you may register apps ([Registering a GitHub App](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app))
- Owner or admin rights where you install the app (installing on an organization may need an organization owner; unverified)
- On the host: `age` ([age](https://github.com/FiloSottile/age)), `openssl`, and a terminal for the passphrase or YubiKey prompt
- Optional: a YubiKey and `age-plugin-yubikey` ([age-plugin-yubikey](https://github.com/str4d/age-plugin-yubikey))
- `sbxctr doctor` checks the host tools (`INSTRUCTIONS.md`, section 12)

## 1. Register the app

1. Open the registration page of the account that should own the app:
   - personal account: <https://github.com/settings/apps/new>
   - organization: `https://github.com/organizations/<org>/settings/apps/new` (replace `<org>`)
2. Or use the menus: click your profile picture, then **Settings**; for an organization, click **Your organizations**, then **Settings** next to it; then **Developer settings**, **GitHub Apps**, and **New GitHub App** ([Registering a GitHub App](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/registering-a-github-app))
3. Fill in the form:
   - **GitHub App name**: unique on GitHub, at most 34 characters, for example `agent-token-broker`
   - **Homepage URL**: any URL you own; the repo URL or your account URL works
   - **Webhook**, **Active**: clear the box; the broker only authenticates
   - **Where can this GitHub App be installed?**: **Only on this account**
4. Set the permissions of section 2, then click **Create GitHub App**

## 2. Permissions

Set the maximum that agents may ever need.
A token can ask for less than this, never more.
`gh_apps_token_perms` picks what each project requests (`INSTRUCTIONS.md`, section 12).

| Permission (repository) | Access | Why |
|---|---|---|
| Metadata | Read | Set automatically; most repository read endpoints need it |
| Contents | Read and write | `git clone`, `git fetch`, and `git push` over HTTPS |
| Pull requests | Read and write | Open and update pull requests |
| Issues | Read and write | Read and comment on issues |
| Actions | Read | Recommended; read workflow runs |
| Checks | Read | Recommended; read check runs |
| Commit statuses | Read | Recommended; read commit statuses |

- Leave everything else at **No access**; do not add Workflows (see "Workflows permission")
- The REST endpoints behind Metadata, Contents, Pull requests, Issues, Actions, Checks, and Commit statuses are listed in [Permissions required for GitHub Apps](https://docs.github.com/en/rest/authentication/permissions-required-for-github-apps)
- The default `gh_apps_token_perms` is `contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read`
- Unverified: whether `gh pr checks` and `gh run view` need more than the read permissions above (FUT-07 in [`spec-gh-token-broker.md`](spec-gh-token-broker.md))
- GitHub returns `403` when an app calls an endpoint without the needed permission, and the `X-Accepted-GitHub-Permissions` response header names what the endpoint needs ([Choosing permissions for a GitHub App](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app))
- Permissions are per category, not per API call: `contents:write` allows every Contents endpoint

## Workflows permission

Pushes that change files under `.github/workflows/` need the Workflows repository permission, in addition to Contents ([Choosing permissions for a GitHub App](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app), "Choosing permissions for Git access").
It is off by default.
Why: workflow files run in GitHub Actions with the repository's secrets, so an agent that can change them can change what CI does with those secrets.
Without it, a push that touches `.github/workflows/` fails; the exact error text is unverified (FUT-07).

Add it only for a project that needs it:

1. Open the app's settings: **Settings**, **Developer settings**, **GitHub Apps**, **Edit** next to the app
2. Open **Permissions & events** (exact tab name unverified), set **Workflows** to **Read and write**, and save
3. Accept the new permission on each installation
   - GitHub prompts the owner of each account where the app is installed to approve it; until then the installation keeps the old permissions ([Choosing permissions for a GitHub App](https://docs.github.com/en/apps/creating-github-apps/registering-a-github-app/choosing-permissions-for-a-github-app), "About changes to permissions")
4. Add `workflows:write` to `gh_apps_token_perms` in `[broker]` of that project's `sbxctr.toml` only, for example:

   ```toml
   [broker]
   gh_apps_token_perms = "contents:write,pull_requests:write,issues:write,actions:read,checks:read,statuses:read,workflows:write"
   ```

5. Restart the broker: `sbxctr pm broker-restart` (it asks for the key again)

A branch ruleset (below) lets you review such a change in a pull request before it reaches the default branch.

## 3. Install the app

1. On the app's settings page, click **Install App**, then **Install** next to the account ([Installing your own GitHub App](https://docs.github.com/en/apps/using-github-apps/installing-your-own-github-app))
2. Choose **Only select repositories** and pick the repos agents may touch
3. Click **Install**

- Every project's repo must be in this selection; the broker cannot mint a token for a repo outside it
- To add a project later, edit the installation and add its repo
- GitHub documents that the app always has at least read-only access to all public repositories ([Installing your own GitHub App](https://docs.github.com/en/apps/using-github-apps/installing-your-own-github-app))

## 4. Note the client ID and the installation ID

- Client ID: on the app's settings page (**General**, **About**; exact place unverified); it typically starts with `Iv` (unverified)
  - Use the client ID, not the app ID
- Installation ID: the number in the URL of the installation's settings page, for example `https://github.com/settings/installations/<id>` (URL form unverified)

Put both into your user config file (section 6).

## 5. Create and protect the private key

1. On the app's settings page, open **Credentials**, then **Key pairs**, and click **New key**; the menu names match the cited page, checked on 2026-11-30 ([Managing private keys for GitHub Apps](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/managing-private-keys-for-github-apps))
2. Your browser downloads a PEM file
   - GitHub keeps only the public half; the download is the only copy
   - The file name varies; adjust the paths below
3. Encrypt it at once with `age`, then delete the plain file
4. Check that the encrypted file decrypts to a valid key: `age -d ~/.config/sbxctr/gh-app.pem.age | openssl pkey -noout`; it prints nothing and exits 0 when the key is valid
5. Never commit the key, and never keep a plain copy

Private keys do not expire; delete a lost or compromised key in the same settings page after you create a new one ([Managing private keys for GitHub Apps](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/managing-private-keys-for-github-apps)).

### Option A: passphrase

```bash
( umask 077
  mkdir -p ~/.config/sbxctr
  age -p -o ~/.config/sbxctr/gh-app.pem.age ~/Downloads/<app-name>.<date>.private-key.pem )
rm ~/Downloads/<app-name>.<date>.private-key.pem
```

- `age -p` prompts for a passphrase; decryption detects it automatically ([age](https://github.com/FiloSottile/age))
- `rm` does not erase data from a drive; unverified for your file system and drive
- Leave `age_identity` empty; `pm up` then asks for the passphrase on the host terminal

### Option B: YubiKey

Untested: the commands below are not run against a YubiKey yet; run them once and confirm that `age -d -i <identity file>` decrypts the result before you delete the PEM file.

```bash
age-plugin-yubikey --generate --name sbxctr
age-plugin-yubikey --identity --slot <slot> > ~/.config/sbxctr/yubikey-identity.txt
age-plugin-yubikey --list > ~/.config/sbxctr/yubikey-recipients.txt
age -R ~/.config/sbxctr/yubikey-recipients.txt \
  -o ~/.config/sbxctr/gh-app.pem.age ~/Downloads/<app-name>.<date>.private-key.pem
rm ~/Downloads/<app-name>.<date>.private-key.pem
```

- The `--list` output has comment lines; `age -R` reads them as comments (unverified)
- The flags come from the plugin's README; check `age-plugin-yubikey --help` for your version ([age-plugin-yubikey](https://github.com/str4d/age-plugin-yubikey))
- `--list` prints the recipients of all connected YubiKeys; the YubiKey identity file only tells `age` which key to use
- Decryption needs `age-plugin-yubikey` on `PATH` and the identity file passed to `age -d -i`; `sbxctr.sh` does this when `age_identity` points to the file
- `pm up` then asks for the YubiKey PIN and touch on the host
- The YubiKey path is untested here
- The key is still decrypted into the memory of the host `age` process and the broker; the YubiKey only unlocks the file and does not sign for GitHub (YubiKey signing is future work, FUT-02)
- Keep a second recipient or an offline backup of the key; a lost YubiKey makes the file unreadable

## 6. Config keys of the app

Set these in `[broker]` of the user file `${XDG_CONFIG_HOME:-~/.config}/sbxctr/config.toml`, since one app serves all projects:

```toml
[broker]
gh_apps_client_id = "Iv1.xxxxxxxxxxxx"
gh_apps_installation_id = 12345678
gh_apps_key_file = "~/.config/sbxctr/gh-app.pem.age"
# Option B only
age_identity = "~/.config/sbxctr/yubikey-identity.txt"
```

- `gh_apps_key_file` defaults to `~/.config/sbxctr/gh-app.pem.age`
- `broker_key_timeout` (default 120 s) sets how long the broker waits for the key; it also bounds each wait of `pm up`, `pm start`, and `pm broker-restart`
- `broker_max_runtime` (default `4h`; `0` for no limit) and `broker_revoke_grace` (default `600` s) belong in `[broker]` too; set them in the user file for all projects or in a project's `sbxctr.toml` (`INSTRUCTIONS.md`, section 12)
- A project file may set all of these keys too (files `user,project`); it beats the user file (`INSTRUCTIONS.md`, section 1)
- A relative `gh_apps_key_file` or `age_identity` resolves against `~/` in the user file and against the project root in the project file; use `~/` or an absolute path to be explicit

## 7. Turn the broker on for a project

1. Set these keys in the project's `sbxctr.toml`; both are required:

   ```toml
   [broker]
   enabled = "on"
   gh_apps_token_repos = "repo1,repo2"
   ```

   - `gh_apps_token_repos` lists the repos that the token may reach: comma-separated names with no owner, all in the app's installation (section 3)
   - It works only in the project file and has no environment variable, so a token never covers repos that you did not choose for this project
   - `enabled = "on"` in the user file turns the broker on for all projects; each of them then needs its own `gh_apps_token_repos`
2. Optional: set `gh_apps_token_perms` in `[broker]` to change what the token may do (section 2)
3. Optional: set the Git identity for the agent's commits, which does not depend on the broker:

   ```toml
   [agent]
   git_author = "app"
   git_app_name = "<name>"
   git_app_email = "<email>"
   ```

   - `"app"` uses the two `git_app_*` keys, `"host"` your global Git identity on the host, and `"none"` (default) sets nothing
   - Details: `INSTRUCTIONS.md`, "Git identity of the agent"

## Branch ruleset for agentic development (recommended)

The broker limits what a token can reach, not what the agent does with it.
A ruleset on the default branch keeps a mistaken or injected agent from rewriting history or merging its own work.
GitHub's page is [Creating rulesets for a repository](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository).

Availability: rulesets exist in public repositories with GitHub Free, and in public and private repositories with GitHub Pro, GitHub Team, and GitHub Enterprise Cloud ([About rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets)).

Steps:

1. In the repository, open **Settings**
2. Under **Code, planning, and automation**, click **Rulesets**, then **New ruleset**, then **New branch ruleset**
3. Enter a ruleset name, and keep the enforcement status **Active**
4. Under **Target branches**, add the default branch
5. Under **Branch protections**, select these rules ([Available rules for rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets)):
   - **Restrict deletions**
   - **Block force pushes**
   - **Require a pull request before merging**, with **Required approvals** set to 1 (the setting name follows the rules page; the field label is unverified)
6. Do not add the GitHub App to the bypass list
7. Optional: add the repository admin role to the bypass list and set **For pull requests only**, so you open a pull request even when you bypass
8. Click **Create**

- The ruleset applies to every token, including the broker's; the agent pushes a branch and opens a pull request, and you merge it
- Do not select **Require signed commits**: the agent cannot sign, so its pushes would fail
  - With the rule on, contributors and bots can push only signed and verified commits ([Available rules for rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets))
- Target only the default branch, so the agent can still push its own branches

## Check the setup

1. `sbxctr doctor` shows the host tools
2. `sbxctr pm up` prompts for the key and starts the agent only after the broker holds it
3. In the agent: `gh-token-client token | cut -c1-4` prints `ghs_`
4. `sbxctr broker-check` reports the broker state and tests the token, the installation's repos, and each configured repo through `gh` in the agent
5. In the agent: `git ls-remote https://github.com/<owner>/<repo>.git` works for an installed repo (untested)

Troubleshooting is in `INSTRUCTIONS.md`, "Troubleshooting".
