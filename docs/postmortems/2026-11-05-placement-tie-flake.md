# 2026-11-05 Placement tie decided by random node id

- **Severity**: caught in development (1–2 of 3 full runs failed)
- **Commits**: `01ffb6d`

## What happened
Remote tests passed alone and failed intermittently in the full suite.

## Root cause
Two nodes scored equally; the winner depended on sort order of random node ids, so the polling node sometimes lost to one that never asked.

## Fix
The polling node wins ties. Full suite ran 5× clean.

## Rules adopted
- Equal candidates are chosen deterministically; tests drive time through the injected clock.
