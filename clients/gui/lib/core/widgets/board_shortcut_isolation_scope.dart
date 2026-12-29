import 'package:flutter/widgets.dart';

/// Marks a widget subtree (such as modal overlays, drawers, dialogs, or the
/// embedded terminal) where board-level single-key shortcuts (`X`, `Cmd/Ctrl+A`,
/// `Esc`) must not fire.
///
/// Uses an [InheritedWidget] rather than [FocusNode.debugLabel] so isolation
/// works identically in release builds (where `debugLabel` is always `null`).
class BoardShortcutIsolationScope extends InheritedWidget {
  const BoardShortcutIsolationScope({super.key, required super.child});

  /// Returns `true` when [context] lies within a [BoardShortcutIsolationScope].
  static bool isIsolated(BuildContext? context) {
    if (context == null) return false;
    return context
            .getElementForInheritedWidgetOfExactType<
              BoardShortcutIsolationScope
            >() !=
        null;
  }

  @override
  bool updateShouldNotify(BoardShortcutIsolationScope oldWidget) => false;
}
