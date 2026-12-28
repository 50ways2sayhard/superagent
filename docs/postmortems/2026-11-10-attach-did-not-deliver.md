# 2026-11-10 attach recorded the message but never delivered it

- **Severity**: user-facing
- **Commits**: 440f75e

## What happened

Following up on finished work with a new `ask` opened a new ticket in an
empty workspace, so the worker could not reach the earlier run's artifacts
(`planet.txt` lived in `work/t-67fb7332/`). Routing the follow-up to the old
ticket with `attach` — the mechanism meant for exactly this — did not help
either: the decision wrote an `input` row that was never picked up. On an
idle ticket no assignment was running, so nothing ever called
`startFollowUp`; on an ended ticket the `liveTicket` check dropped the input
entirely.

## Root cause

`applyDecision`'s attach branch only wrote `subscription` + `input` rows.
Delivery (`startFollowUp`) is invoked by `fanOut`/`intoLongLived` and by the
`ended` handler — paths attach never called. The existing test asserted the
`input` row existed, not that a run carried it. `why` also reported attached
triggers as `ignored`, so a `--wait` on the ask looked turned away.

## Fix

`applyDecision` now delivers: subscribe, insert the input, ratchet the data
class, ack the asker, and start a follow-up when no run is active (resuming
the writer's session and workspace); an ended ticket reopens the way
`superagent reply` does, journaled as `ticket.reopened`. `route` rejects
attach to an unknown ticket id, and `why` returns `attached` with the ticket
id. Regression tests in `test/hub/main-session.test.ts`: `attach to an idle
ticket starts a follow-up in the writer session and workspace`, `attach to
an ended ticket takes it up again instead of dropping the message`, `route
rejects attach to a ticket that does not exist`.

## Related paths checked

- `fanOut` / `intoLongLived` already delivered correctly (subscribe + input +
  `startFollowUp` when idle); attach now shares that behavior.
- `superagent reply` / `reopen` already reopen ended tickets; attach matches.
- A related ask with no explicit ticket reference still opens a new ticket by
  design (§6.1: attach only on explicit reference) — out of scope.

## Rules adopted

- A routing decision that targets an existing Ticket is not done until the
  message can wake a run: subscription + input row + `startFollowUp` when
  nothing is active; a stored row alone is not delivery.
