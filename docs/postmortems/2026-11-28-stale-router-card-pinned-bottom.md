# 2026-11-28 Stale failed RouterHistory card pinned to the bottom of main session

- **Severity**: user-facing
- **Commits**: pending user confirmation

## What happened
A two-day-old `eval_failed` (HTTP 429) prompt from `11-26 22:12` remained pinned at the very bottom (newest position) of the main-session conversation stream, below all newer `11-28` messages.

## Root cause
Two-part root cause:
1. **Dual source of truth for settled non-ticket failures**: Hub already persists `eval_failed` (`eval.ts`) and `not_allowlisted` (`intake.ts`) into the `conversation` SQLite table as `router` (`status: 'failed'`) bubbles, yet GUI's local `SharedPreferences` `routerHistory` also persisted and kept `ticketId == null && outcomeError != null` entries forever (`RouterSync.reconcile` and `pollHistory` never pruned them, and `buildRouterTimelinePlan` kept them in `activeHistory`).
2. **Unconditional bottom fallback**: Once newer messages pushed the original `person` bubble out of the lazy-loaded tail window, `matchedPersonForHistoryEntry` returned `null` and `buildRouterTimelinePlan` fell back to `maxConvId + 1 + m.index` — pinning the orphaned local card at the bottom after every newer message.

## Fix
- **Hub single source of truth**:
  - Exposed `triggerId` on `/api/v1/conversation` items (`src/hub/clients/gui-source.ts` + `ConversationItemView.triggerId`).
  - Recorded human `ignore` and `stop` routing decisions in `conversation` as `router` (`status: 'dropped'`) bubbles (`src/hub/engine/eval.ts`).
- **GUI `routerHistory` lifecycle**:
  - `MainSessionBloc._persistRouterHistory()` no longer persists settled non-ticket failures (`ticketId == null && outcomeError != null`).
  - `RouterSync.reconcile()` drops any stored or newly-resolved settled non-ticket failure on connect so legacy `SharedPreferences` entries are cleaned up automatically.
  - `MainSessionBloc._onAskSubmitted()` and `_onPolled()` immediately drop settled non-ticket failures from `routerHistory` once Hub `conversation` carries the matching `router` (`failed`/`dropped`) bubble (with a same-tick conversation catch-up pull on `historyPoll.newError != null`).
  - Styled `router` `status == 'failed'` bubbles distinctly in `ConversationBubble`.
- **Chronological fallback & exact matching**:
  - `matchedPersonForHistoryEntry` matches by exact `triggerId` before falling back to text.
  - `buildRouterTimelinePlan` positions any remaining unmatched in-memory entries chronologically by timestamp (never unconditionally assigning `maxConvId + 1`), without needing `hasMoreOlder` special-case clipping.
- Added backend and GUI regression tests in `test/hub/client-api.test.ts`, `clients/gui/test/blocs_test.dart`, and `clients/gui/test/shell_helpers_test.dart`.

## Related paths checked
- `TicketConversationView` orders its timeline directly by `at` from Hub `inputs`/`messages`/`activity` and does not use `routerHistory`.

## Rules adopted
- Hub `conversation` is the single source of truth for all settled main-session outcomes (including `eval_failed`, `not_allowlisted`, `ignore`, and `stop`); local `routerHistory` must never persist settled non-ticket failures and must prune them on reconcile or once Hub emits the `router` failure/dropped bubble, while any unmatched in-flight entry still positions by timestamp rather than unconditionally using `maxConvId + 1`.
