# 2026-12-28 Quick Search scroll-into-view and unfocused Cmd+K

- **Severity**: user-facing
- **Commits**: (uncommitted working tree fix)

## What happened
1. In the global Quick Search overlay (`Cmd+K`), pressing `↑`/`↓` (especially upward navigation, wrap-around, or after typing/clearing a query) could leave the selected item scrolled outside the visible list viewport.
2. Pressing `Cmd+K` only opened Quick Search when a text input was focused; once focus left inputs (e.g., after clicking outside `WorkbenchComposer` or any `FTextField`), `Cmd+K` and other shell shortcuts stopped responding until an input was focused again.

## Root cause
1. **Quick Search (`clients/gui/lib/features/shell/ui/dialogs/quick_search_overlay.dart`)**:
   - `_scrollSelectedIntoView()` passed `ScrollPositionAlignmentPolicy.keepVisibleAtEnd` to `Scrollable.ensureVisible`, which in Flutter only scrolls downward (`if (target < pixels) target = pixels;`) and never scrolls upward when the selection moves above the viewport top.
   - The results list used a virtualized `ListView(shrinkWrap: true)` without a `ScrollController`, so off-screen items beyond `cacheExtent` had `GlobalKey.currentContext == null` and never scrolled on wrap-around.
   - Query changes and the Clear button reset `_selectedIndex = 0` without scrolling back to the top.
   - `_QuickSearchResultRow` used `MouseRegion(onEnter: ...)`, firing synthetic `PointerEnterEvent`s during scrolling under a stationary cursor and stealing `_selectedIndex`.
   - Non-interactive regions inside the overlay were outside `TextFieldTapRegion`, so clicking them triggered `FTextField`'s default `onTapOutside` (`unfocus()`), detaching keyboard handling from `_inputFocusNode`.
2. **Global shortcuts (`clients/gui/lib/features/shell/ui/lobe_shell_view.dart`)**:
   - `_ShellShortcutsScope` (`CallbackShortcuts`) wrapped a plain `Focus(autofocus: true, canRequestFocus: true)` with no descendant `FocusScope`.
   - When `WorkbenchComposer` (`onTapOutside: (_) => _composerFocus.unfocus()`) or any `FTextField` called `FocusNode.unfocus(disposition: UnfocusDisposition.scope)`, Flutter cleared the enclosing `ModalRoute._scopeNode._focusedChildren` and parked `primaryFocus` on `ModalRoute._scopeNode` above `_ShellShortcutsScope`, so `CallbackShortcuts` never received subsequent key events.
   - Existing widget tests triggered `Cmd+K` either right after pumping the shell (while `autofocus` kept focus inside `_ShellShortcutsScope`) or while a text field/terminal was focused, never after an `unfocus()`.

## Fix
- **`quick_search_overlay.dart`**:
  - Added a `ScrollController` and sequence-guarded post-frame callback reusing `scrollCompletionItemIntoView` (`core/widgets/completion_popup.dart`) for bidirectional scrolling and wrap-around.
  - Replaced `ListView(shrinkWrap: true)` with `SingleChildScrollView` + `Column` (at most 25 rows) so every item's `GlobalKey.currentContext` remains mounted.
  - Reset scroll via `_scrollSelectedIntoView()` on `ArrowUp`/`ArrowDown`, query change, clear button press, and clamped item-list shrinks.
  - Wrapped the overlay card inside `TextFieldTapRegion` (keeping the scrim outside) so interior clicks preserve input focus.
  - Switched `_QuickSearchResultRow` from `MouseRegion(onEnter: ...)` to `MouseRegion(onHover: ...)` so scrolling under a stationary cursor does not hijack selection.
- **`lobe_shell_view.dart`**:
  - Added `_shellFocusScopeNode` (`FocusScope`) directly inside `_ShellShortcutsScope` (with an `initState` post-frame focus guard when mounting on the current route) so descendant `unfocus()` parks focus inside the shortcuts scope instead of escaping to `ModalRoute._scopeNode`.
  - Converted `_ShellShortcutsScope` to a `StatefulWidget` owning a `FocusNode` and a route-aware `FocusManager.instance.addLateKeyEventHandler` (checking `!mounted || _shortcutsFocusNode.hasFocus || !_isCurrentRoute`, caching `_isCurrentRoute` via `ModalRoute.isCurrentOf(context) ?? true` in `didChangeDependencies`) while preserving `terminalActive` gating.
- **Regression tests** (`clients/gui/test/work_stage_consolidation_test.dart`):
  - `quick-search scrolls bidirectionally, handles wrap-around, resets scroll on query/clear, keeps focus on interior tap, and ignores stationary cursor during scroll`.
  - `Cmd+K works with no input focused, after composer unfocus, when focus escapes to route/root scope, and stays blocked behind modal dialogs`.

## Related paths checked
- `clients/gui/lib/core/widgets/structured_search_bar.dart` and `clients/gui/lib/features/shell/ui/center/composer_mentions.dart`: already reuse `scrollCompletionItemIntoView`.
- `clients/gui/lib/features/plans/ui/plan_detail_view.dart`: local Escape `CallbackShortcuts` only for an open sheet drawer (not global).
- `clients/gui/lib/features/terminal/ui/terminal_tab.dart`: F6 handler gated on `_focusNode.hasFocus`.

## Rules adopted
- Keyboard-navigable result popups/overlays must reuse `scrollCompletionItemIntoView` with a `ScrollController`, wrap the card body (not the scrim) in `TextFieldTapRegion`, and use `MouseRegion(onHover: ...)` rather than `onEnter` so scrolling under a stationary cursor never hijacks keyboard selection.
- Shell-level shortcut scopes must enclose a `FocusScope` (so descendant `unfocus()` never parks focus above the shortcut listener) and pair it with a route-aware `FocusManager.instance.addLateKeyEventHandler` guarded by `!_shortcutsFocusNode.hasFocus && _isCurrentRoute` (caching `ModalRoute.isCurrentOf(context)` in `didChangeDependencies`).
