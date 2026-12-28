# 2026-11-05 Turned-away events left no trace

- **Severity**: design gap (found while writing §17 observability)
- **Commits**: `268a609`, `a9e0b52`

## What happened
ARCHITECTURE §5 required filtered events to be recorded with a reason, but M1 dropped them silently; there was no way to answer "what happened to this webhook, and why".

## Root cause
Observability was planned for M5; state changes had no record of their cause.

## Fix
Append-only `journal` written in the same transaction as each state change, with reason codes; `why` / `trace` / `status` are built on it.

## Rules adopted
- Every state change is journaled in the same transaction, ids and reason codes only.
