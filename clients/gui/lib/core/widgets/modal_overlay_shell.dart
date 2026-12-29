import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'board_shortcut_isolation_scope.dart';
import 'focusable_interactive_control.dart';

/// Builder callback provided to [ModalOverlayShell.overlayBuilder] that wraps
/// the interactive overlay content in the shell's focus scope and Escape
/// dismissal handler.
typedef ModalOverlayFocusTrapBuilder = Widget Function(Widget child);

/// Shared overlay shell that manages focus containment, background blocking,
/// pointer-only scrim dismissal, Escape key dismissal, and focus restoration.
///
/// Centralizes WCAG 2.2 SC 2.4.3 (Focus Order), SC 2.1.1 (Keyboard), and
/// SC 2.4.11 (Focus Not Obscured) invariants for in-tree overlays:
/// - When [active] and [blockBackground] are `true`, wraps [child] in
///   [ExcludeSemantics], [IgnorePointer], and
///   `Focus(canRequestFocus: false, descendantsAreFocusable: false)`.
/// - When [showScrim] is `true`, renders the backdrop scrim as a pointer-only
///   dismiss layer wrapped in [ExcludeSemantics] and [ExcludeFocus] so keyboard
///   `Tab` traversal never lands on the scrim.
/// - Captures `FocusManager.instance.primaryFocus` on open, moves focus into an
///   internal [FocusScopeNode], handles `Escape` dismissal, and restores focus
///   on close when [restoreFocusOnClose] is `true` and the opener node is still
///   mounted and focusable.
class _ModalOverlayBackgroundScope extends InheritedWidget {
  final bool blocked;

  const _ModalOverlayBackgroundScope({
    required this.blocked,
    required super.child,
  });

  @override
  bool updateShouldNotify(_ModalOverlayBackgroundScope oldWidget) =>
      oldWidget.blocked != blocked;
}

class ModalOverlayShell extends StatefulWidget {
  /// Returns `true` when an ancestor [ModalOverlayShell] is actively blocking
  /// background interaction (e.g. Quick Search or an overlay Dock pane).
  static bool isBackgroundBlockedOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_ModalOverlayBackgroundScope>();
    return scope?.blocked ?? false;
  }

  final bool active;
  final String debugLabel;
  final VoidCallback? onDismiss;
  final Widget child;
  final Widget? overlay;
  final Widget Function(
    BuildContext context,
    ModalOverlayFocusTrapBuilder wrapFocusTrap,
  )?
  overlayBuilder;
  final bool blockBackground;
  final bool showScrim;
  final Key? scrimKey;
  final Color? scrimColor;
  final bool restoreFocusOnClose;
  final FocusNode? fallbackRestoreFocusNode;
  final bool mountOverlayWhenInactive;
  final Key? stackKey;

  const ModalOverlayShell({
    super.key,
    required this.active,
    required this.debugLabel,
    required this.child,
    this.onDismiss,
    this.overlay,
    this.overlayBuilder,
    this.blockBackground = true,
    this.showScrim = true,
    this.scrimKey,
    this.scrimColor,
    this.restoreFocusOnClose = true,
    this.fallbackRestoreFocusNode,
    this.mountOverlayWhenInactive = false,
    this.stackKey,
  }) : assert(
         overlay != null || overlayBuilder != null,
         'ModalOverlayShell requires either overlay or overlayBuilder.',
       );

  @override
  State<ModalOverlayShell> createState() => _ModalOverlayShellState();
}

class _ModalOverlayShellState extends State<ModalOverlayShell> {
  late final FocusScopeNode _scopeNode = FocusScopeNode(
    debugLabel: widget.debugLabel,
  );
  FocusNode? _previousFocus;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      _capturePreviousFocus();
      _requestScopeFocus();
    }
  }

  @override
  void didUpdateWidget(covariant ModalOverlayShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _capturePreviousFocus();
      _requestScopeFocus();
    } else if (!widget.active && oldWidget.active) {
      _restorePreviousFocusIfNeeded();
    }
  }

  void _capturePreviousFocus() {
    final current = FocusManager.instance.primaryFocus;
    if (current != null &&
        current != _scopeNode &&
        !current.ancestors.contains(_scopeNode)) {
      _previousFocus = current;
    }
  }

  void _requestScopeFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null ||
          (primary != _scopeNode && !primary.ancestors.contains(_scopeNode))) {
        _scopeNode.requestFocus();
      }
    });
  }

  void _restorePreviousFocusIfNeeded() {
    final captured = _previousFocus;
    _previousFocus = null;
    if (!widget.restoreFocusOnClose) return;

    final fallback = widget.fallbackRestoreFocusNode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.active) return;
      FocusNode? target;
      if (captured != null &&
          captured is! FocusScopeNode &&
          captured.context != null &&
          captured.canRequestFocus) {
        target = captured;
      } else if (fallback != null &&
          fallback.context != null &&
          fallback.canRequestFocus) {
        target = fallback;
      } else if (captured != null &&
          captured.context != null &&
          captured.canRequestFocus) {
        target = captured;
      }
      target?.requestFocus();
    });
  }

  @override
  void dispose() {
    _previousFocus = null;
    _scopeNode.dispose();
    super.dispose();
  }

  Widget _wrapFocusTrap(Widget content) {
    final onDismiss = widget.onDismiss;
    Widget inner = FocusScope(
      node: _scopeNode,
      autofocus: widget.active,
      canRequestFocus: widget.active,
      onKeyEvent: onDismiss != null && widget.active
          ? (_, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.escape) {
                onDismiss();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            }
          : null,
      child: content,
    );

    if (onDismiss != null && widget.active) {
      inner = CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): onDismiss,
        },
        child: inner,
      );
    }

    return BoardShortcutIsolationScope(child: inner);
  }

  @override
  Widget build(BuildContext context) {
    final shouldBlock = widget.active && widget.blockBackground;
    final showOverlay = widget.active || widget.mountOverlayWhenInactive;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scrimColor =
        widget.scrimColor ??
        Colors.black.withValues(alpha: isDark ? 0.56 : 0.34);

    final backgroundBlocked =
        shouldBlock || ModalOverlayShell.isBackgroundBlockedOf(context);
    Widget background = widget.child;
    if (widget.blockBackground) {
      background = ExcludeSemantics(
        excluding: shouldBlock,
        child: IgnorePointer(
          ignoring: shouldBlock,
          child: Focus(
            canRequestFocus: false,
            descendantsAreFocusable: !shouldBlock,
            child: _ModalOverlayBackgroundScope(
              blocked: backgroundBlocked,
              child: background,
            ),
          ),
        ),
      );
    }

    return Stack(
      key: widget.stackKey,
      fit: StackFit.passthrough,
      children: [
        background,
        if (showOverlay && widget.showScrim)
          Positioned.fill(
            child: BoardShortcutIsolationScope(
              child: ExcludeSemantics(
                child: ExcludeFocus(
                  child: IgnorePointer(
                    ignoring: !widget.active,
                    child: FocusableInteractiveControl(
                      key: widget.scrimKey,
                      onTap: widget.active ? widget.onDismiss : null,
                      showFocusRing: false,
                      borderRadius: BorderRadius.zero,
                      child: ColoredBox(color: scrimColor),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (showOverlay)
          widget.overlayBuilder != null
              ? widget.overlayBuilder!(context, _wrapFocusTrap)
              : Positioned.fill(child: _wrapFocusTrap(widget.overlay!)),
      ],
    );
  }
}
