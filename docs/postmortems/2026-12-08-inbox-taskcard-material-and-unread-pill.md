# 2026-12-08 InlineTaskCard missing Material ancestor & full-width/bogus unread pill

- **Severity**: user-facing
- **Commits**: (pending user commit)

## What happened
In a real macOS GUI session after receiving a Coder task summary card in Main Session:
1. Inside `InlineTaskCard`, a red Flutter `ErrorWidget` rendered: `No Material widget found. _InkResponseStateWidget widgets require a Material widget ancestor within the closest LookupBoundary.`
2. Above the composer, a full-width white `"有 1 条新通知 ↓"` bar stretched across the entire center pane instead of a compact floating pill.
3. `"有 1 条新通知 ↓"` appeared even when the newly arrived reply was already visible on screen with nothing below the viewport to scroll to.

## Root cause
1. **Missing `Material` ancestor**: `ShellScreen` uses Forui's `FScaffold` (which does not insert a `Material` widget). `InlineTaskCard` (`clients/gui/lib/features/shell/widgets/workbench/conversation_bubble.dart`) rendered a bare `InkWell` for `card.links` chips. Existing widget tests passed `links: const []`, so the `if (card.links.isNotEmpty)` branch was never exercised inside `SuperAgentGuiApp` / `FScaffold`.
2. **Full-width pill expansion**: `_ScrollToBottomButton` (`clients/gui/lib/features/shell/widgets/center/center_stage_pane.dart`) set `width: showCountPill ? null : 34` while keeping `alignment: Alignment.center` on the same `Container`. In Flutter, `Container` with `width: null` and non-null `alignment` wraps its child in `Align(widthFactor: null)`, expanding to the parent's full `maxWidth`.
3. **Unconditional unread pill**: `ChatScrollCoordinator.didUpdate` (`clients/gui/lib/features/shell/widgets/center/chat_scroll_coordinator.dart`) unconditionally incremented `_unreadNewCount` on any non-person item without checking post-layout scroll metrics, so a downward `"有 N 条新通知 ↓"` jump pill appeared even when the new message fit completely within the viewport (`maxScrollExtent - pixels <= 24`). In addition, `handleScrollNotification` checked `maxScrollExtent <= 0` instead of `maxScrollExtent <= minScrollExtent` (unsafe for bidirectional `LazyConversationList` where `minScrollExtent < 0`).

## Fix
- **`clients/gui/lib/features/shell/widgets/workbench/conversation_bubble.dart`**: Wrapped `InlineTaskCard` link chips in `Material(type: MaterialType.transparency, ...)` (and only attached `InkWell` for valid `@plan:` or `http(s)://` targets so non-URL links never crash `launchUrl`).
- **`clients/gui/lib/features/shell/widgets/stages/plan_conversation_tab.dart`**: Added a local transparent `Material` around the ticket chip `InkWell` as well.
- **`clients/gui/lib/features/shell/widgets/center/center_stage_pane.dart`**: Set `alignment: showCountPill ? null : Alignment.center` on `_ScrollToBottomButton`'s `Container` so the `"有 N 条新通知 ↓"` pill shrink-wraps tightly around its content.
- **`clients/gui/lib/features/shell/widgets/center/chat_scroll_coordinator.dart`**: Deferred background unread counting to a coalesced post-frame check that inspects `maxScrollExtent > minScrollExtent` and `maxScrollExtent - pixels > 24.0`, suppressing the downward jump pill when the new message is already completely visible; updated `handleScrollNotification` to use `maxScrollExtent > minScrollExtent` and clear unread state when a viewport stops overflowing.
- **Regression test**: `clients/gui/test/plans_test.dart` now populates `TaskCardMeta.links` inside `SuperAgentGuiApp` (`FScaffold`), asserts `"有 1 条新通知"` does not appear when a background push fits inside the viewport, and asserts on an overflowing scrolled-up viewport that `"有 1 条新通知"` appears with compact width (`< 240px`) and clears on tap.

## Related paths checked
Audited all `InkWell` and Material ink widgets across `clients/gui/lib/features/shell/widgets/{workbench,center}/` and `plan_conversation_tab.dart`:
- `active_plans_composer_strip.dart` and `workbench_composer.dart` already wrap their `InkWell`s in `Material`.
- `router_history_bubbles.dart` shares `InlineTaskCard` and is fixed together.
- `plan_conversation_tab.dart` was wrapped in a local transparent `Material`.

## Rules adopted
- Any `InkWell` or Material ink widget rendered inside the Forui `FScaffold` shell must have an explicit local `Material(type: MaterialType.transparency)` ancestor, and card widget tests must exercise optional chip branches inside `SuperAgentGuiApp` / `FScaffold`.
- Floating pill `Container`s with `width: null` must not set `alignment: Alignment.center` (which expands them to full viewport width); unread `"有 N 条新通知 ↓"` pills in `ChatScrollCoordinator` must confirm post-layout that content actually extends below the viewport (`maxScrollExtent > minScrollExtent && maxScrollExtent - pixels > 24`).
