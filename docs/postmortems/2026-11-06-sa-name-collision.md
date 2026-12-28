# 2026-11-06 `sa` collides with /usr/sbin/sa

- **Severity**: user-facing
- **Commits**: `4e0e1d9`

## What happened
The client command `sa` resolved to the system process-accounting tool `/usr/sbin/sa`.

## Root cause
The name was picked without checking PATH or common system tools.

## Fix
Renamed to `superagent` everywhere (binary, scripts, hints, docs, tests).

## Rules adopted
- Check a command name against the user's PATH and system tools before choosing it.
