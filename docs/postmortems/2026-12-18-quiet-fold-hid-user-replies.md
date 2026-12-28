# 2026-12-18 Quiet Mode collapsed direct role replies to user messages

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

In the Main Session conversation stream with Quiet Mode enabled by default, consecutive completed Role replies (`Developer` on `T-db943440`, 14:26 and 14:29) that directly answered the user's Main Session prompt (14:25) and in-ticket follow-up were collapsed right beneath the user's question into `已折叠 2 条后台动态 / 历史过程`.

## Root cause

1. In Hub (`src/hub/orchestration/roles.ts` and `src/hub/engine/reports.ts`), Role and Worker TaskCard replies relayed to Main Session are written with `origin: 'forwarded'` and `status: 'ready'` (plus `originMeta.answersTo` when answering a person prompt), and ordinary tickets auto-end into `phase: ended`.
2. In `clients/gui/lib/features/main_session/ui/router_timeline_builder.dart`, `isQuietCollapsibleTimelineEntry` folded every `ConversationOrigin.forwarded` entry whose matched ticket was inactive or `status == 'ready'`, without checking whether the entry answered a human message (`originMeta.answersTo`, `quote`, human-initiated `gui`/`cli` ticket `source`, or `hasPersonTurnOnTicket`).
3. Existing tests (`clients/gui/test/shell_helpers_test.dart` and `clients/gui/test/widget_test.dart`) only constructed synthetic `forwarded` `TaskCard` items without `answersTo`, `source: 'gui'`, or an originating `person` turn on the ticket (`hasPersonTurnOnTicket`), so they tested autonomous task completions rather than real direct replies to a user's question.

## Fix

- **`clients/gui/lib/features/main_session/ui/router_timeline_builder.dart`**:
  - Added `hasPersonTurnOnTicket` (default `false`) on `ConversationTimelineEntry`, populated in `buildRouterTimelinePlan` from `personsForTicket.isNotEmpty`.
  - Added `_isDirectReplyToPerson(ConversationTimelineEntry entry)`: returns `true` when `originMeta?.answersTo != null` or `entry.quote != null`, or (when not a plan step) `matchedTicket?.source` is `'gui'` or `'cli'`, or `entry.hasPersonTurnOnTicket` is `true`.
  - Updated the `ConversationOrigin.forwarded` branch in `isQuietCollapsibleTimelineEntry` to return `false` when `_isDirectReplyToPerson(entry)` holds, while keeping `isSupersededPlanCard`, `childReport`, `system`, and autonomous `cron`/`github`/plan-step completions (without `answersTo`) collapsible.
- **Regression tests**:
  - `clients/gui/test/shell_helpers_test.dart`: `Quiet folding never collapses forwarded replies to person messages while still folding autonomous background completions`.
  - `clients/gui/test/widget_test.dart`: `Quiet mode keeps direct role replies to user messages visible instead of folding them`.

## Related paths checked

- `clients/gui/lib/features/plans/ui/plan_conversation_tab.dart`: `_buildItem` only uses compact receipt spacing (`isCompactReceipt`) for `planChangeReceipt`, `ConversationOrigin.childReport`, and `ConversationOrigin.system`, never `ConversationOrigin.forwarded`.
- `clients/gui/lib/features/conversation/state/conversation_timeline_projector.dart`: ticket detail view renders all Role/Worker replies inline (`origin: ConversationOrigin.direct`) without Quiet folding.

## Rules adopted

- Main Session Quiet folding must never collapse `ConversationOrigin.forwarded` replies that answer a person message (`originMeta.answersTo`, `quote`, non-step `gui`/`cli` ticket source, or `hasPersonTurnOnTicket`), reserving Quiet folding for `child_report`, `system`, superseded plan cards, and autonomous background completions (`cron`, `github`, autonomous plan steps without `answersTo`).
