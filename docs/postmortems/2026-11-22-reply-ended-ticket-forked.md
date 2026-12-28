# 2026-11-22 replying to an ended ticket forked a new topic instead of reopening

- **Severity**: user-facing
- **Commits**: (pending)

## What happened
In the GUI main session (Router view), clicking the Reply button on a message belonging to an ended ticket and sending a follow-up message opened a brand-new ticket/topic instead of reopening and continuing on the original ticket.

## Root cause
1. In [`clients/gui/lib/features/shell/lobe_shell_view.dart`](../../clients/gui/lib/features/shell/lobe_shell_view.dart), `shouldDefaultFork` returned `true` whenever `t.phase == TicketPhase.ended`. That pre-selected `新建任务 (Fork)` (`isFork: true`) on `_ComposerReplyTarget`, causing `_sendMessage()` to dispatch `ConnectionAskSubmitted(..., fork: true)` (`/api/v1/instruct` with `fork: true`) rather than `ConnectionReplySubmitted(..., reopen: true)` (`/api/v1/reopen`).
2. Existing test coverage (`'Telegram-style quote reply supports hybrid same-ticket/fork routing and linked-list quotes'` in [`clients/gui/test/widget_test.dart`](../../clients/gui/test/widget_test.dart)) explicitly asserted `新建任务 (Fork)` when quoting an ended ticket (`T-202`) and cancelled without ever exercising `reopen`.
3. Related edge cases found during inspection:
   - `_CenterStagePaneState.didUpdateWidget` did not reset `_replyTarget` when switching chat slots (`prevSlot != nextSlot`).
   - `resolvedPersonTicketIds` only matched active `history` entries, leaving ended `person` bubbles without `item.ticketId` unresolved when quoted.
   - `ConnectionBloc._onReplySubmitted` did not clear `_finalActivityPolled` for a reopened ticket.
   - `ROUTES.reopen` in [`src/hub/clients/http.ts`](../../src/hub/clients/http.ts) hardcoded a `cli:` fallback thread when a ticket from another source had no `cli:`/`gui:` subscription, dropping GUI quote metadata.
   - `closeTicket` in [`src/hub/engine/assignments.ts`](../../src/hub/engine/assignments.ts) did not clear an in-flight `review_cycle:<ticketId>`, which could leave a ticket closed mid-review stuck in `working` after reopen.

## Fix
- Changed `shouldDefaultFork` in [`clients/gui/lib/features/shell/lobe_shell_view.dart`](../../clients/gui/lib/features/shell/lobe_shell_view.dart) so an ended ticket's latest turn defaults to `false` (continue/reopen on the original ticket, labeled `重开并继续`), while superseded earlier turns of multi-turn tickets continue to default to Fork (still toggleable).
- Cleared `_replyTarget` on chat slot switches (`prevSlot != nextSlot`) and resolved ended `routerHistory` person bubbles into `resolvedPersonTicketIds`.
- Removed reopened `ticketId` from `_finalActivityPolled` in [`clients/gui/lib/features/connect/connection_bloc.dart`](../../clients/gui/lib/features/connect/connection_bloc.dart).
- Preserved `gui:` thread prefix on `ROUTES.reopen` when `replyToId` is provided ([`src/hub/clients/http.ts`](../../src/hub/clients/http.ts)) and cleared in-flight `review_cycle:<ticketId>` inside `closeTicket` ([`src/hub/engine/assignments.ts`](../../src/hub/engine/assignments.ts)).
- Regression tests added/updated in [`clients/gui/test/widget_test.dart`](../../clients/gui/test/widget_test.dart) and [`test/hub/client-api.test.ts`](../../test/hub/client-api.test.ts).

## Related paths checked
- Ticket Detail composer (`_sendMessage()` when `!conn.isRouterMode && selected != null`) already passed `reopen: selected.phase == TicketPhase.ended`.
- `eval.ts` `attach` branch already reopened ended tickets when explicit `attach` was routed (and `fork: true` continues to convert `attach` to `accept`).
- CLI `superagent reply` / `superagent reopen` already reopen ended tickets and resume the worker session (`test/e2e/control.test.ts`).

## Rules adopted
- Replying to an ended ticket's latest message in the main session defaults to reopening and continuing that ticket (`reopen`), reserving Fork-by-default for superseded earlier turns or explicit user toggles.
