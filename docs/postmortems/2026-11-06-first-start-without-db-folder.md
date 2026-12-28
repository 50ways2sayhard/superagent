# 2026-11-06 First start failed: "unable to open database file"

- **Severity**: user-facing
- **Commits**: `b9b684f`

## What happened
Following the documented start steps with `SA_DB=~/superagent/hub.db` failed on the first command.

## Root cause
`~/superagent/` did not exist and SQLite does not create parent folders. Tests always used existing temp dirs. A quoted `~` would also stay literal.

## Fix
`openStore` creates the parent folder; hub paths expand `~`. Regression test opens a db under a missing nested folder.

## Related paths checked
Workspace, run archive, skill cache and credentials writers already `mkdir -p`.

## Rules adopted
- Paths from config or env may not exist yet and may hold a literal `~`.
