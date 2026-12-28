# 2026-11-04 Comment text was spliced into agent prompts

- **Severity**: design violation (found reviewing agent-autoloop)
- **Commits**: `8e22bd1`

## What happened
`promptFor` and follow-up fan-out pasted GitHub comment bodies straight into the agent prompt, against ARCHITECTURE §1 principle 2 (external text never widens authority).

## Root cause
The first implementation optimised for a working loop; no test pinned the principle.

## Fix
Message text goes to the per-run `context.json`; the prompt names the file and states it is data from other people. Test sends an injection attempt and asserts it is absent from the prompt.

## Rules adopted
- Prompts carry only ids, links our code built, and Source-written guidance.
