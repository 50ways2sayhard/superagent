# 2026-12-08 Plan conversation missed Main Session prompts & lost plan-channel context

- **Severity**: user-facing
- **Commits**: (pending user commit)

## What happened
When the user sent `@plan:inbox-test 随便在方案上改点啥？` from Main Session, Coder's reply appeared in the Plan's「对话」Tab (`GET /api/v1/conversation?to=plan:3`), but the user's own prompt was missing from the Plan's conversation stream. Furthermore, follow-up turns sent inside the Plan channel did not surface that Plan channel's history in Router's `evalContext.recentConversation`, nor did subsequent Plan tickets receive recent Plan conversation turns in `planContextItemsForTicket` / `ticketContext`.

## Root cause
1. `conversationToFilter('plan:<planId>')` in `src/hub/clients/gui-source.ts` only matched `json_extract(body, '$.to') = 'plan:<planId>'`. Main-session `person` messages routed to a Plan ticket (via `/plan`, `@plan:<slug>`, `revise_plan`, or `reply`) were stored with `to: undefined` (`main`) and later bound via `attachPersonTicketId(db, triggerId, ticketId)`, so they were excluded from `to=plan:<planId>` queries.
2. `buildRecentConversation` in `src/hub/session/engine.ts` hard-coded `WHERE (json_extract(body, '$.to') IS NULL OR json_extract(body, '$.to') = 'main')`, ignoring `trigger.meta.to` when evaluating messages sent from a Plan channel.
3. `planContextItemsForTicket` (`src/hub/plans.ts`) and `ticketContext` (`src/hub/roles.ts`) injected the Plan document and prerequisite deliverables, but not recent turns from `plan:<planId>`'s conversation.

## Fix
- **`src/hub/clients/gui-source.ts`**:
  - Updated `conversationToFilter('plan:<planId>')` to also match `speaker = 'person'` rows whose `ticketId` belongs to `planId` (`ticket.plan_id = planId` or `plan.planning_ticket_id`), unifying Main-Session-originated prompts with Plan-channel messages without duplicating rows and immediately backfilling existing history.
  - Added `planIdForTicket` and updated `attachPersonTicketId` (plus single-subscriber direct fan-out in `src/hub/engine/intake.ts`) to emit `hub.changed` (`kind: 'conversation', to: 'plan:<planId>', planId`) when a `main`-originated `person` message binds to a Plan ticket.
- **`src/hub/session/engine.ts`**: Updated `buildRecentConversation` to accept `targetTo` (passed from `trigger.meta.to` in `evalContext`) and query using `conversationToFilter(scope)` so Router sees full Plan-channel history (including Main-Session prompts bound to that Plan).
- **`src/hub/plans.ts` & `src/hub/roles.ts`**: Added `Recent Plan Conversation` context injection into `planContextItemsForTicket` (step/rework tickets) and `planConversationContextItem` for `mode: 'plan'` revision tickets (excluding the current ticket's own entries, flowing only via `ContextItem` / `context.json` / `ticket_context`, never into prompts).
- **Regression test**: `test/hub/plans.test.ts` (`Main Session prompts routed to a Plan appear in plan:<id> conversation and propagate to Router and Role context`).

## Related paths checked
- `src/hub/engine/eval.ts` (`attach` and `accept` call sites of `attachPersonTicketId`)
- `src/hub/session/engine.ts` (`revisePlan` call site of `attachPersonTicketId`)
- `src/hub/engine/intake.ts` (live subscriber fan-out for direct replies to plan tickets)
- `clients/gui/lib/features/shell/widgets/stages/plan_conversation_tab.dart` (already renders `item.isPerson` cleanly)

## Rules adopted
- A Plan's conversation stream (`to=plan:<planId>`) must include both explicit `to = 'plan:<planId>'` entries and `person` messages routed to any ticket of that Plan (emitting `hub.changed` on bind), and both Router `buildRecentConversation` (when `trigger.meta.to` is `plan:<planId>`) and Role/Worker `ContextItem` builders (`planContextItemsForTicket` / `planConversationContextItem`) must read that unified Plan conversation stream.
