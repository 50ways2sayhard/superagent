# 2026-12-18 Quiet Mode fold bar expanded one-way with no way to collapse back

- **Severity**: user-facing
- **Commits**: the commit that adds this record

## What happened

In the Main Session conversation stream with Quiet Mode enabled, tapping the inline fold bar (`已折叠 2 条后台动态 / 历史过程` · `展开`) expanded the two folded background bubbles inline, after which the fold bar disappeared completely — leaving no control on the timeline to fold those entries back without toggling global Quiet Mode off and back on.

## Root cause

1. `foldQuietTimelineEntries` in `clients/gui/lib/features/main_session/ui/router_timeline_builder.dart` replaced the `QuietFoldTimelineEntry` placeholder with `out.addAll(run)` once `expandedFoldIds.contains(foldId)`, removing the toggle control from the rendered timeline.
2. `_buildQuietFoldChip` in `clients/gui/lib/features/main_session/ui/router_conversation_view.dart` only executed `_expandedFoldIds.add(fold.foldId)` and only rendered a collapsed `"展开"` label.
3. Existing tests did not exercise tapping the inline fold chip end to end:
   - `clients/gui/test/shell_helpers_test.dart` (`foldQuietTimelineEntries folds >= 2 consecutive quiet entries, leaves single quiet entry unfolded, and expands by foldId`) asserted that `expandedFoldIds` replaced the fold entry with raw entries (`length == 7`) and never re-folded.
   - `clients/gui/test/widget_test.dart` (`Quiet mode folds consecutive background bubbles, toggle expands them, and InlineQuestionCard supports snooze/unsnooze`) only tapped the header `shell.header.quietModeToggle` switch rather than tapping `shell.quietFold.fold:2:3`.

## Fix

- **`router_timeline_builder.dart`**:
  - Added `enum QuietFoldKind { collapsed, expandedHeader, expandedFooter }` on `QuietFoldTimelineEntry`. When `expandedFoldIds` contains `foldId`, `foldQuietTimelineEntries` now emits `[expandedHeader, ...entries, expandedFooter]` so the group remains bounded and reversible while keeping `LazyConversationList` item-level virtualization intact.
  - Added `routerTimelineSortKey(RouterTimelineEntry)` (`sortId * 4 + slot`) so `expandedHeader` (`+0`), `ConversationTimelineEntry` (`+1`), `collapsed`/`expandedFooter` (`+2`), and `RouterHistoryTimelineEntry` (`+3`) occupy collision-free monotonic slots in `_measuredExtents` and `ChatPaginationAnchor`.
- **`router_conversation_view.dart`**:
  - Replaced one-way `_expandedFoldIds.add` with `_toggleQuietFold(fold.foldId)`.
  - Updated `_buildQuietFoldChip` to render both collapsed (`已折叠 N 条后台动态 / 历史过程` · `展开`) and expanded header (`已展开 N 条后台动态 / 历史过程` · `收起`) states on `Key('shell.quietFold.<foldId>')`, plus `_buildQuietFoldFooter` (`Key('shell.quietFold.footer.<foldId>')`, `收起 N 条后台动态` hairline divider inside a local `Material(type: MaterialType.transparency)`) so users can collapse from either end even in long reverse-scrolled timelines.
  - Guarded `_resolveLoadedTarget` and `_handleJumpToMessage` with `e.isCollapsed` so jumping to a target inside an already-expanded fold lands on the message bubble rather than `expandedHeader`.
- **Regression tests**:
  - `clients/gui/test/shell_helpers_test.dart`: `foldQuietTimelineEntries folds >= 2 consecutive quiet entries, leaves single quiet entry unfolded, and expands by foldId` (verifies header/footer emission, re-folding, and strictly increasing `routerTimelineSortKey`).
  - `clients/gui/test/widget_test.dart`: `Quiet mode fold bar toggles expand and collapse symmetrically from header and footer` (verifies expand → collapse via header, expand → collapse via footer, and hiding both bars when Quiet Mode is turned off).

## Related paths checked

Audited all `展开` controls across `clients/gui/lib/`:
- `clients/gui/lib/features/conversation/ui/activity_widgets.dart` (`_showAllLive` / `_expanded` toggle `'收起'` ↔ `'展开详情'` / `'展开全部'`) — symmetric.
- `clients/gui/lib/features/conversation/ui/main_session_progress.dart` (`_expandedOlderLive` / `expanded` toggle `'收起早期步骤'` / `'收起完整内容'`) — symmetric.
- `clients/gui/lib/features/conversation/ui/child_report_receipt_tile.dart` (`_expanded` toggles `chevronUp`/`chevronDown` in place) — symmetric.
- `clients/gui/lib/features/tickets/ui/inspector/execution_log_dialog.dart` (`_expandedRunSteps` toggles `'收起步骤明细'` ↔ `'展开步骤明细'`) — symmetric.
- `clients/gui/lib/features/shell/ui/center/center_stage_header.dart` (`mainSessionQuietMode` global header toggle) — symmetric.

## Rules adopted

- Every inline fold/expand control in a conversation timeline must stay symmetrically reversible (`expand ↔ collapse` from the same bar and from a bottom boundary when items expand inside a virtualized `reverse: true` list), use collision-free `sortKeyOf` slots, and have widget-test coverage tapping the control in both directions.
