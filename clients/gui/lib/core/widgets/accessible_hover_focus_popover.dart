import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Preferred side on which [AccessibleHoverFocusPopover] anchors its overlay
/// relative to the trigger widget.
enum AccessiblePopoverPlacement { top, bottom, left, right }

/// Coordinates a group of [AccessibleHoverFocusPopover] instances so that at
/// most one popover in the group is visible at a time and all popovers can be
/// dismissed together (for example, when activating a trigger).
class AccessiblePopoverGroup {
  _AccessibleHoverFocusPopoverState? _active;

  void _activate(_AccessibleHoverFocusPopoverState next) {
    if (_active != null && _active != next) {
      _active!._hideImmediately(markDismissed: false);
    }
    _active = next;
  }

  void _deactivate(_AccessibleHoverFocusPopoverState state) {
    if (_active == state) {
      _active = null;
    }
  }

  /// Immediately hides whichever popover in this group is currently open.
  void hideAll() {
    _active?._hideImmediately(markDismissed: false);
    _active = null;
  }
}

/// Shared WCAG 2.2 SC 1.4.13 compliant hover-and-focus popover helper.
///
/// Opens an [OverlayPortal] when its trigger is hovered or focused, keeps the
/// overlay visible when the pointer moves onto the overlay surface, and
/// dismisses the overlay on `Escape` without moving focus or pointer.
///
/// `Escape` is only intercepted while this popover is actively open, so outer
/// dialogs and shortcuts remain unaffected when no popover is visible.
class AccessibleHoverFocusPopover extends StatefulWidget {
  final bool triggerHovered;
  final bool triggerFocused;
  final WidgetBuilder overlayBuilder;
  final Widget child;
  final AccessiblePopoverGroup? group;
  final AccessiblePopoverPlacement placement;
  final double spacing;
  final double edgeMargin;
  final double estimatedWidth;
  final double estimatedHeight;
  final Duration closeDelay;
  final VoidCallback? onDismissed;

  const AccessibleHoverFocusPopover({
    super.key,
    required this.triggerHovered,
    required this.triggerFocused,
    required this.overlayBuilder,
    required this.child,
    this.group,
    this.placement = AccessiblePopoverPlacement.bottom,
    this.spacing = 10,
    this.edgeMargin = 12,
    this.estimatedWidth = 300,
    this.estimatedHeight = 140,
    this.closeDelay = const Duration(milliseconds: 140),
    this.onDismissed,
  });

  @override
  State<AccessibleHoverFocusPopover> createState() =>
      _AccessibleHoverFocusPopoverState();
}

class _AccessibleHoverFocusPopoverState
    extends State<AccessibleHoverFocusPopover> {
  final OverlayPortalController _portalController = OverlayPortalController();
  final GlobalKey _triggerKey = GlobalKey(
    debugLabel: 'accessiblePopoverTrigger',
  );

  bool _localTriggerHovered = false;
  bool _overlayHovered = false;
  bool _dismissed = false;
  bool _escapeHandlerRegistered = false;
  Rect? _triggerRect;
  Timer? _closeTimer;

  bool get _isOpen => _portalController.isShowing;

  bool get _effectiveTriggerHovered =>
      widget.triggerHovered || _localTriggerHovered;

  bool get _effectiveTriggerActive =>
      _effectiveTriggerHovered || widget.triggerFocused;

  bool get _isInBuildPhase =>
      SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks;

  void _runOutsideBuild(VoidCallback action) {
    if (_isInBuildPhase) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) action();
      });
    } else {
      action();
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.triggerHovered || widget.triggerFocused) {
      _runOutsideBuild(() {
        if (widget.triggerHovered || widget.triggerFocused) {
          _openOverlay();
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant AccessibleHoverFocusPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group != widget.group) {
      oldWidget.group?._deactivate(this);
      if (_isOpen) {
        widget.group?._activate(this);
      }
    }

    final newlyHovered = !oldWidget.triggerHovered && widget.triggerHovered;
    final newlyFocused = !oldWidget.triggerFocused && widget.triggerFocused;
    if (newlyHovered || newlyFocused) {
      _dismissed = false;
    }

    final triggerActive = _effectiveTriggerActive;
    if (!triggerActive && !_overlayHovered) {
      _dismissed = false;
    }

    if (triggerActive && !_dismissed) {
      _cancelCloseTimer();
      _runOutsideBuild(() {
        if (_effectiveTriggerActive && !_dismissed) {
          _openOverlay();
        }
      });
    } else if (!triggerActive && !_overlayHovered && _isOpen) {
      _scheduleClose();
    }
  }

  @override
  void dispose() {
    _cancelCloseTimer();
    _unregisterEscapeHandler();
    widget.group?._deactivate(this);
    super.dispose();
  }

  void _cancelCloseTimer() {
    _closeTimer?.cancel();
    _closeTimer = null;
  }

  void _registerEscapeHandler() {
    if (_escapeHandlerRegistered) return;
    _escapeHandlerRegistered = true;
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
  }

  void _unregisterEscapeHandler() {
    if (!_escapeHandlerRegistered) return;
    _escapeHandlerRegistered = false;
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!_isOpen || !mounted) return false;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _hideImmediately(markDismissed: true);
      widget.onDismissed?.call();
      return true;
    }
    return false;
  }

  Rect? _measureTriggerRect() {
    final renderBox =
        _triggerKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.attached || !renderBox.hasSize) {
      return null;
    }
    final offset = renderBox.localToGlobal(Offset.zero);
    return offset & renderBox.size;
  }

  void _openOverlay() {
    if (!mounted) return;
    final rect = _measureTriggerRect();
    if (rect == null) return;
    widget.group?._activate(this);
    final rectChanged = _triggerRect != rect;
    _triggerRect = rect;
    if (!_portalController.isShowing) {
      _portalController.show();
      _registerEscapeHandler();
      setState(() {});
    } else if (rectChanged) {
      setState(() {});
    }
  }

  void _scheduleClose() {
    if (widget.closeDelay <= Duration.zero) {
      _runOutsideBuild(() => _hideImmediately(markDismissed: false));
      return;
    }
    _cancelCloseTimer();
    _closeTimer = Timer(widget.closeDelay, () {
      _closeTimer = null;
      if (!mounted) return;
      if (!_effectiveTriggerActive && !_overlayHovered) {
        _hideImmediately(markDismissed: false);
      }
    });
  }

  void _hideImmediately({required bool markDismissed}) {
    _cancelCloseTimer();
    _unregisterEscapeHandler();
    widget.group?._deactivate(this);
    _overlayHovered = false;
    if (markDismissed) {
      _dismissed = true;
    }
    if (!mounted) return;
    if (_isInBuildPhase) {
      _runOutsideBuild(() {
        if (_portalController.isShowing) {
          _portalController.hide();
        }
        if (mounted) {
          setState(() => _triggerRect = null);
        }
      });
      return;
    }
    if (_portalController.isShowing) {
      _portalController.hide();
    }
    setState(() {
      _triggerRect = null;
    });
  }

  void _setLocalTriggerHovered(bool hovered) {
    if (_localTriggerHovered == hovered) return;
    _localTriggerHovered = hovered;
    if (hovered) {
      _dismissed = false;
      _cancelCloseTimer();
      _runOutsideBuild(() {
        if (_effectiveTriggerActive && !_dismissed) {
          _openOverlay();
        }
      });
    } else {
      if (!_effectiveTriggerActive && !_overlayHovered) {
        _dismissed = false;
        if (_isOpen) {
          _scheduleClose();
        }
      }
    }
  }

  void _setOverlayHovered(bool hovered) {
    if (_overlayHovered == hovered) return;
    _overlayHovered = hovered;
    if (hovered) {
      _cancelCloseTimer();
    } else if (!_effectiveTriggerActive) {
      _scheduleClose();
    }
  }

  Widget _buildOverlay(BuildContext context) {
    final rect = _triggerRect ?? _measureTriggerRect();
    if (rect == null) return const SizedBox.shrink();

    final screenSize = MediaQuery.sizeOf(context);
    final margin = widget.edgeMargin;
    final spacing = widget.spacing;
    final estW = widget.estimatedWidth;
    final estH = widget.estimatedHeight;

    final maxLeft = (screenSize.width - estW - margin).clamp(
      margin,
      double.infinity,
    );
    final maxTop = (screenSize.height - estH - margin).clamp(
      margin,
      double.infinity,
    );

    late double left;
    late double top;
    switch (widget.placement) {
      case AccessiblePopoverPlacement.left:
        left = (rect.left - estW - spacing).clamp(margin, maxLeft);
        top = (rect.center.dy - estH * 0.4).clamp(margin, maxTop);
      case AccessiblePopoverPlacement.right:
        left = (rect.right + spacing).clamp(margin, maxLeft);
        top = (rect.center.dy - estH * 0.4).clamp(margin, maxTop);
      case AccessiblePopoverPlacement.top:
        left = (rect.center.dx - estW / 2).clamp(margin, maxLeft);
        final preferredTop = rect.top - estH - spacing;
        top = preferredTop >= margin
            ? preferredTop.clamp(margin, maxTop)
            : (rect.bottom + spacing).clamp(margin, maxTop);
      case AccessiblePopoverPlacement.bottom:
        left = (rect.center.dx - estW / 2).clamp(margin, maxLeft);
        final preferredTop = rect.bottom + spacing;
        top = preferredTop <= maxTop
            ? preferredTop.clamp(margin, maxTop)
            : (rect.top - estH - spacing).clamp(margin, maxTop);
    }

    return Positioned(
      left: left,
      top: top,
      child: MouseRegion(
        onEnter: (_) => _setOverlayHovered(true),
        onExit: (_) => _setOverlayHovered(false),
        child: widget.overlayBuilder(context),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget trigger = MouseRegion(
      opaque: false,
      onEnter: (_) => _setLocalTriggerHovered(true),
      onExit: (_) => _setLocalTriggerHovered(false),
      child: KeyedSubtree(key: _triggerKey, child: widget.child),
    );
    if (_isOpen) {
      trigger = Actions(
        actions: <Type, Action<Intent>>{
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              _hideImmediately(markDismissed: true);
              widget.onDismissed?.call();
              return null;
            },
          ),
        },
        child: trigger,
      );
    }
    return OverlayPortal(
      controller: _portalController,
      overlayChildBuilder: _buildOverlay,
      child: trigger,
    );
  }
}
