# 2026-11-05 Retry would resume a session that never existed

- **Severity**: near miss (found while adding run archives)
- **Commits**: `9cb4c6d`

## What happened
When the agent process failed at once (e.g. not logged in), the Runner treated the adapter's synthesized `error` event as the agent having taken the prompt. The retry then `--resume`d a session that was never created, and would fail forever against a real CLI.

## Root cause
"First event seen" was the acceptance signal, and synthesized errors are events.

## Fix
Errors do not mark acceptance. Hub-level regression test: an agent that fails before starting is retried fresh; confirmed red without the fix.

## Related paths checked
Restart reconciliation and follow-ups already resume only `accepted` sessions.

## Rules adopted
- Acceptance only on real agent events; resume only accepted sessions.
