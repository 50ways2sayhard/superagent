# 2026-12-10 Conversation list jump/bounce, position reset, and runaway trackpad fling

- **Severity**: user-facing
- **Commits**: (pending user confirmation)

## What happened
Users on macOS observed three intermittent conversation-list scroll defects across Main Session, Ticket Detail, Plan Conversation, and Right Panel task chat:
1. **Jump + macOS bounce**: Entering or re-entering a conversation triggered a violent downward jump and macOS `BouncingScrollPhysics` rubber-band overscroll.
2. **Position reset**: Returning to a conversation that was previously scrolled to the bottom or mid-list often landed back at the top (`pixels == 0`).
3. **Runaway small gestures**: A light macOS trackpad gesture occasionally scrolled past large stretches of conversation.

Two earlier incremental patches (`6d3b30e`, `307f214`) attempted to work around ticket re-entry on top of the forward-anchored (`reverse: false`) list and had to be reverted (`f8404c6`).

## Root cause
1. **Forward (`reverse: false`) list fighting bottom-anchored chat**:
   - Opening a conversation relied on up to 8 post-frame `jumpTo(maxScrollExtent)` loops against a cold `_measuredExtents` map (`120px` default vs `400–1500px` Markdown bubbles), causing visible multi-frame downward jumps and upward `RenderSliverList` dead-reckoning `scrollOffsetCorrection` jumps.
2. **Out-of-range `initialPixels` on empty/loading frames + `BouncingScrollPhysics` first-frame `goBallistic(0.0)`**:
   - `TicketDetailBloc._openTicket` emitted empty lists (`isLoading: true`) when switching tickets, and `TicketConversationView` / `RightPanelTaskDetail` still mounted `LazyConversationList` (often mixing in 1–2 `roleNotes` from `MainSessionState`).
   - `PersistentScrollController` restored saved `initialPixels` (e.g. `8000`) against `maxScrollExtent = 0`. On Flutter's first layout frame (`haveDimensions == false`), `ScrollPosition.applyContentDimensions` skips `correctForNewDimensions` and calls `applyNewDimensions() -> goBallistic(0.0)`, launching a violent macOS spring bounce back to `0` while `_recordOffset()` overwrote the saved offset with `0`.
3. **Cross-slot `oldPosition` absorption**:
   - `PlanConversationTab` and `RightPanelTaskDetail` did not key `LazyConversationList` by `ValueKey(_slotId)`, and `PersistentScrollController.createScrollPosition` passed `oldPosition` to `ScrollPositionWithSingleContext`, which called `absorb(oldPosition)` and copied the previous slot's `pixels` and active scroll animation while ignoring the new slot's `initialPixels`.
4. **Desktop trackpad momentum amplification**:
   - Flutter's macOS default `_bouncingDesktopPhysics` uses iOS touchscreen `carriedMomentum` (`0.000816 * |v|^1.967`, capped at `40,000 px/s`) and `maxFlingVelocity = 64,000 px/s`, amplifying residual bounce velocity or small consecutive trackpad swipes into multi-page jumps.
5. **Diverging hardcoded thresholds**:
   - `_isNearBottom` used `48.0`, unread clearing used `24.0`, and scroll-to-bottom pill used `120.0`, causing inconsistent follow/unread decisions.

## Fix
- **Unified constants & desktop scroll physics** (`clients/gui/lib/features/shell/widgets/common/chat_scroll_constants.dart`):
  - Consolidated all scroll thresholds and timings into `ChatScrollConstants` (`atBottomTolerance = 24.0`, `showScrollToBottomThreshold = 200.0`, `loadMoreThreshold = 200.0`, `headerHairlineThreshold = 4.0`, `defaultItemExtent = 120.0`, `desktopMaxFlingVelocity = 8000.0`, `jumpTargetAlignment = 0.8`).
  - Added `ConversationScrollPhysics` for macOS (`carriedMomentum => 0.0`, `maxFlingVelocity => 8000.0`).
- **Bottom-anchored `reverse: true` `LazyConversationList`** (`lazy_conversation_list.dart`):
  - Anchored initial load directly at `minScrollExtent` on Frame 1 (eliminating the 8-frame `jumpTo` loop and opacity mask) with `_TopAlignedReverseScrollView` / `_RenderTopAlignedReverseViewport` top-aligning short conversations (`totalExtent < viewportExtent`) and collapsing spurious scrollability.
  - Kept newly arriving items after anchor in the reverse sliver below `_centerKey` so background pushes never displace a reading user, while older history grows upward in the forward direction without `scrollOffsetCorrection`.
  - Moved `_measuredExtents` cache into `ChatScrollCoordinator` per slot (invalidated on width change).
- **Semantic bookmarks & silent first-frame clamp** (`persistent_scroll_controller.dart`):
  - Persisted `ChatScrollBookmark(pixels, pinnedToBottom)` only when `hasContentDimensions` is true.
  - Passed `oldPosition: null` across slot switches and post-unmount remounts to prevent cross-slot absorption — with a narrow exception only when `ScrollableState._updatePosition` synchronously detaches and recreates on the same controller while a scroll/animation (`oldPosition.isScrollingNotifier.value`, e.g. `Scrollable.ensureVisible`) is actively in flight (tracked via `WeakReference` + microtask clear so detached positions are never retained) — and silently clamped out-of-range initial pixels (or snapped `pinnedToBottom` to `minScrollExtent`) inside `applyContentDimensions` before `goBallistic(0.0)` can run.
- **Ticket snapshot cache & loading gates** (`ticket_detail_bloc.dart`, `ticket_conversation_view.dart`, `right_panel_task_detail.dart`, `plan_conversation_tab.dart`):
  - Added a 30-ticket LRU stale-while-revalidate snapshot cache in `TicketDetailBloc` (cleared on disconnect).
  - Gated `TicketConversationView` and `RightPanelTaskDetail` on empty `isLoading` so partial `roleNotes` never mount `LazyConversationList` or seed anchors prematurely, keyed `LazyConversationList` with `ValueKey(_slotId)`, and fixed `PlanConversationTab`'s `Object.hash` live-activity follow check.
- **Regression tests**:
  - `shell_helpers_test.dart`: `ConversationScrollPhysics`, `PersistentScrollController` no-absorb + macOS silent first-frame clamp, and `LazyConversationList` short-chat top alignment.
  - `blocs_test.dart`: `TicketDetailBloc` stale-while-revalidate snapshot cache on re-entry and reset clear.
  - `widget_test.dart`: macOS ticket re-entry preserving mid-list position without `outOfRange` bounce, pinned-to-bottom following new messages on re-entry, and independent `RightPanelTaskDetail` slot offsets.

## Related paths checked
- `RouterConversationView`, `TicketConversationView`, `PlanConversationTab`, `RightPanelTaskDetail`, `CenterStagePane` header hairline, and `ConversationMinimap` active-turn tracking were all updated to support `AxisDirection.up` (`reverse: true`) consistently.
- Non-conversation `PersistentScrollController` callers (`LeftSidebarPane`, `RightInspectorPane`) keep `reverseAnchored: false` while benefiting from `oldPosition: null` and silent first-frame clamping.

## Rules adopted
- Conversation lists use bottom-anchored (`reverse: true`) layout with top-aligned short-content handling, unified thresholds in `ChatScrollConstants`, and `ConversationScrollPhysics` on macOS (`carriedMomentum = 0`, capped `maxFlingVelocity`); never rely on multi-frame `jumpTo(maxScrollExtent)` loops to land at the bottom.
- `PersistentScrollController` passes `oldPosition: null` across slot switches and unmounts (paired with `ValueKey(slotId)` on swappable conversation lists) — preserving `oldPosition` only during a synchronous same-controller `ScrollableState._updatePosition` rebuild while `oldPosition.isScrollingNotifier.value` is actively true (tracked via `WeakReference` + microtask clear so detached positions are never retained) — persists semantic `ChatScrollBookmark` only when `hasContentDimensions` is true, and silently clamps out-of-range initial pixels on the first `applyContentDimensions` pass before `goBallistic(0.0)` can trigger a macOS bounce.
- Switching tickets serves cached `TicketDetailBloc` snapshots stale-while-revalidate and gates initial loading before mounting `LazyConversationList`, so empty or partial `roleNotes` loading frames never overwrite scroll bookmarks or pagination anchors.
