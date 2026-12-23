# Repository instructions

## Code review
- Run code review with Claude Code's `/code-review` agent.
- Review only the actual implemented changes (the diff).
- Perform a maximum of two review rounds.
- Triage security findings against `docs/threat-model.md` (TM-06):
  - a finding that needs a precondition from TM-05 (out of scope) is closed with a reference to TM-05
  - other findings get an SSVC rating: act or attend means a fix in the same change, track means a `docs/tech-debt.md` entry with the SSVC path and a CVSS vector
- A change to a trust boundary, service, mount, or credential path updates `docs/threat-model.md` in the same pull request (TM-07)

## Testing
- Run only the tests newly created for the requested code changes.
- Run the full test suite only when the user explicitly requests it.
