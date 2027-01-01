# Credential files of the community

**No secrets are stored here.** These files come from people outside of the project, who look after them themselves.
They are checked for their format only, not for what they do.

Look at a file before you install it:
- its hosts are open for the agent while it is enabled, and a file with a login sends your secret there
- its script runs in the agent, where it can read and change your files

```bash
sbxctr cred install --contrib            # list the files
sbxctr cred install --contrib <name>     # show one, ask, and install it
```

On your computer, such a file is named `<name>-contrib`, and has a secret of its own.
So it never gets the one of a file from `credentials/` with the same name.

## Add a file

- One file `<name>.toml`, and a script `<name>` only when a variable is not enough; the format is in `INSTRUCTIONS.md`, section 8
- `<name>` has at most 23 characters: small letters, digits, `-`, and `_`
- Comments in the file say what it is for, which secret it needs, and with which rights
- The script must not be executable, must work when it runs again, and must contain no secret
