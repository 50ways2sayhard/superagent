# 2026-11-16 user-initiated ticket ended immediately on ready and hid Router close actions

- **Severity**: user-facing
- **Commits**: (pending)

## What happened
When a user initiated a ticket from the Router (or CLI/GitHub without a PR), the ticket transitioned to `ended` immediately as soon as the worker reported `status: 'ready'`. On the GUI's main session (Router) card, the ticket was already marked `已结束` the moment the reply arrived, so the close action (`满意，结束工单`) never appeared, and there was no button on the card header to end an active session.

## Root cause
1. `applyReport` in [`src/hub/engine/reports.ts`](../../src/hub/engine/reports.ts) called `endTicket(c, ticketId, 'ready')` for every non-`longLived` ticket without an open PR, including user-initiated (`mandate.strength === 'explicit'`) tickets.
2. In [`clients/gui/lib/features/connect/connection_bloc.dart`](../../clients/gui/lib/features/connect/connection_bloc.dart), `_onActivityPolled` did not refresh `state.tickets` when a router-history entry resolved its `ticketId` after the initial 250ms `ask` wait, and skipped polling ended entries whenever `replyPreview != null` (even when `replyPreview` was still the initial `"On it — tracking as ..."` acknowledgement).
3. `_RouterHistoryCard` in [`clients/gui/lib/features/shell/lobe_shell_view.dart`](../../clients/gui/lib/features/shell/lobe_shell_view.dart) only rendered a close button inside the post-reply action bar (`!isWorking && !isEnded`), which was hidden both while the ticket was working and after the Hub auto-ended the ticket on `ready`.
4. Existing widget tests mocked the post-run ticket phase as `TicketPhase.personReview` directly on `FakeTransport`, masking the fact that the real Hub returned `ended`.

## Fix
- [`src/hub/engine/reports.ts`](../../src/hub/engine/reports.ts): only auto-end on `ready` (without open PRs) when `!longLived && strength !== 'explicit'`; user-initiated tickets remain in `person/review` until the user closes them or all followed PRs close.
- [`src/hub/clients/http.ts`](../../src/hub/clients/http.ts): `unsent()` also checks for undelivered `relay_deadline` effects so `updates` does not report `settled` before the main session relay delivers the reply.
- [`clients/gui/lib/features/shell/lobe_shell_view.dart`](../../clients/gui/lib/features/shell/lobe_shell_view.dart) & [`clients/gui/lib/features/connect/connection_bloc.dart`](../../clients/gui/lib/features/connect/connection_bloc.dart): add `结束会话` (`shell.routerCloseTicket.<id>`) to the Router card header whenever the ticket is open (`!isEnded`), refresh `tickets()` when a polled router entry resolves an unknown `ticketId`, and do not treat the `"On it..."` ack as the final reply of an ended ticket.
- Regression coverage in `test/hub/hub.test.ts` (`ready without a PR on a user-initiated ticket stays open for the person until they close it`) and `clients/gui/test/widget_test.dart` (`shell.routerCloseTicket.T-103` & `shell.routerSatisfied.T-103`).

## Related paths checked
- Rule-initiated (`inferred`) `per_run` tickets (cron, internal `emit`) still auto-end on `ready`; `long_lived` rule tickets still return to `idle`.
- Tickets with bound GitHub PRs still auto-end with `pulls_closed` when all followed PRs close.
- Tickets reporting `dropped` still end immediately.

## Rules adopted
- A user-initiated (`explicit`) ticket without an open PR stays in `person/review` when the worker reports `ready` and ends only when the user closes it (or its bound PRs close); only `inferred` per-run tickets auto-end on `ready`.
