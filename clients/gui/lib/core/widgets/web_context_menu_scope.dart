import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Scopes Flutter Web's native browser context-menu suppression to the subtree
/// wrapped by this widget (for example, a custom `FContextMenu` region).
///
/// Uses a static reference count across all active [WebContextMenuScope]
/// instances so moving the pointer directly between adjacent custom context
/// menu targets does not prematurely re-enable the browser menu, and unmounting
/// a hovered region always restores the native browser context menu.
class WebContextMenuScope extends StatefulWidget {
  final Widget child;

  /// Whether context-menu scoping is active. Defaults to [kIsWeb] so native
  /// desktop and mobile targets incur no overhead.
  final bool enabled;

  const WebContextMenuScope({
    super.key,
    required this.child,
    this.enabled = kIsWeb,
  });

  /// Optional test hook overriding [BrowserContextMenu.disableContextMenu].
  @visibleForTesting
  static Future<void> Function()? debugDisableContextMenuOverride;

  /// Optional test hook overriding [BrowserContextMenu.enableContextMenu].
  @visibleForTesting
  static Future<void> Function()? debugEnableContextMenuOverride;

  /// Current active hover reference count (exposed for testing).
  @visibleForTesting
  static int get debugActiveHoverCount => _activeHoverCount;

  /// Resets static hover count and test overrides between tests.
  @visibleForTesting
  static void debugResetForTesting() {
    _activeHoverCount = 0;
    debugDisableContextMenuOverride = null;
    debugEnableContextMenuOverride = null;
  }

  static int _activeHoverCount = 0;

  static void _acquireSuppression() {
    _activeHoverCount += 1;
    if (_activeHoverCount == 1) {
      final disable =
          debugDisableContextMenuOverride ??
          BrowserContextMenu.disableContextMenu;
      unawaited(disable());
    }
  }

  static void _releaseSuppression() {
    if (_activeHoverCount <= 0) {
      return;
    }
    _activeHoverCount -= 1;
    if (_activeHoverCount == 0) {
      final enable =
          debugEnableContextMenuOverride ??
          BrowserContextMenu.enableContextMenu;
      unawaited(enable());
    }
  }

  @override
  State<WebContextMenuScope> createState() => _WebContextMenuScopeState();
}

class _WebContextMenuScopeState extends State<WebContextMenuScope> {
  bool _isHovered = false;

  void _handleEnter(PointerEnterEvent _) {
    if (!widget.enabled || _isHovered) {
      return;
    }
    _isHovered = true;
    WebContextMenuScope._acquireSuppression();
  }

  void _handleExit(PointerExitEvent _) {
    _releaseIfHovered();
  }

  void _releaseIfHovered() {
    if (!_isHovered) {
      return;
    }
    _isHovered = false;
    WebContextMenuScope._releaseSuppression();
  }

  @override
  void didUpdateWidget(covariant WebContextMenuScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) {
      _releaseIfHovered();
    }
  }

  @override
  void dispose() {
    _releaseIfHovered();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return widget.child;
    }
    return MouseRegion(
      onEnter: _handleEnter,
      onExit: _handleExit,
      child: widget.child,
    );
  }
}
