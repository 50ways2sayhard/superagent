# 2026-11-10 a ticket waiting on a person read as idle and sank in status

- **Severity**: user-facing
- **Commits**: 440f75e

## What happened

A worker that asked a question (`waiting` report) left its ticket in phase
`idle`. `superagent status` only lists `person/*` phases as
`ticket_needs_person`, so a ticket literally waiting for a person's answer
was invisible on the health board: the question was sent once to the
channel, then the ticket sank.

## Root cause

`phaseOf` mapped every `waiting` report to `idle`; the spec's `person/answer`
phase (§7.1, "有 Attention") was never implemented. `idle` also covers
`waiting` reports that carry `later` — a self-scheduled wake that genuinely
needs no one — so "asking a person" and "parked on a timer" were conflated.

## Fix

`phaseOf` returns `person/answer` for a latest `waiting` report unless the
report carries `later` (that stays `idle`). `status` then lists it via the
`person/*` prefix as `ticket_needs_person`; `--wait` still settles on it and
the exit code is unchanged. Deviation recorded in ARCHITECTURE §14.4.
Regression: the waiting test in `test/hub/hub.test.ts` asserts
`person/answer` plus a `ticket_needs_person` status item; the client-api
follow-up test asserts the new phase.

## Related paths checked

- `ready` / `blocked` / `failed` already map to `person/*`; `person/answer`
  joins them under the same prefix handling (status, `settled`, CLI exit
  code).
- `waiting` + `later` stays `idle` (internal.test.ts reminder tests, e2e m4).
- Long-lived tickets (`ready` → `idle`) and ended-assignment `idle`
  unaffected.

## Rules adopted

- Any state where nothing moves until a person acts must carry a `person/*`
  phase; `idle` is only for states that can wake on their own.
