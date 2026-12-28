# 2026-11-06 First real run: the agent never saw the task

- **Severity**: user-facing (first run with a real Claude Code)
- **Commits**: `1759893`

## What happened
`superagent ask "write hello.py" --wait` ended `person/blocked`. The agent reported: the request is in `~/.superagent/work/.runs/A-…/context.json`, "which is outside this session's allowed directory", and the empty, non-git working directory left "nothing to change or push".

## Root cause
1. The context file lives in the run archive, outside the agent's workspace. Headless Claude Code cannot ask for permission to read it. Every test used fake agents that never enforce permissions.
2. The prompt hard-coded the GitHub workflow ("push to a branch and open a pull request") and showed internal `superagent://` refs, though the task came from the CLI. The Engine still carried GitHub assumptions after the Source split.

## Fix
- Claude Code gets `--add-dir <run archive dir>`; test asserts the flag.
- `Trigger.guidance`: each Source states how its work is done; GitHub asks for a branch + PR, the CLI for work in place. Tests on both.
- Also: `ask --wait` now prints which agent / profile / node took the ticket.

## Related paths checked
Codex sandbox restricts writes, not reads; pi has no such restriction: no change. Not verified with real CLIs yet.

## Rules adopted
- Anything the agent must read is inside its workspace or explicitly granted.
- Delivery workflow comes from `Trigger.guidance`.
- Adapter behaviour is verified against a named CLI version; fakes alone do not prove it.
