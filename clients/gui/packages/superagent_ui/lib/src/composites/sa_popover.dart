import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Base class for entries inside [SaMenu].
sealed class SaMenuEntry {
  const SaMenuEntry();
}

/// Hairline divider separating regular and destructive menu items.
class SaMenuDivider extends SaMenuEntry {
  const SaMenuDivider();
}

/// Actionable item inside [SaMenu].
class SaMenuItem extends SaMenuEntry {
  const SaMenuItem({
    required this.label,
    required this.onSelected,
    this.key,
    this.focusNode,
    this.labelWidget,
    this.subtitle,
    this.icon,
    this.trailing,
    this.shortcut,
    this.semanticLabel,
    this.semanticTooltip,
    this.destructive = false,
    this.selected = false,
    this.enabled = true,
  });

  final Key? key;
  final FocusNode? focusNode;
  final String label;
  final Widget? labelWidget;
  final String? subtitle;
  final VoidCallback onSelected;
  final Widget? icon;
  final Widget? trailing;
  final String? shortcut;
  final String? semanticLabel;
  final String? semanticTooltip;
  final bool destructive;
  final bool selected;
  final bool enabled;
}

/// Optional imperative controller for [SaPopover] / [SaMenu].
class SaPopoverController extends ChangeNotifier {
  VoidCallback? _open;
  VoidCallback? _close;
  VoidCallback? _toggle;
  bool _isOpen = false;

  /// Whether the attached popover or menu is currently open.
  bool get isOpen => _isOpen;

  void show() => _open?.call();
  void hide() => _close?.call();
  void toggle() => _toggle?.call();

  void _attach(
    VoidCallback open,
    VoidCallback close,
    VoidCallback toggle, {
    required bool isOpen,
  }) {
    _open = open;
    _close = close;
    _toggle = toggle;
    _isOpen = isOpen;
  }

  void _setOpen(bool value) {
    if (_isOpen == value) return;
    _isOpen = value;
    notifyListeners();
  }

  void _detach() {
    _open = null;
    _close = null;
    _toggle = null;
    _isOpen = false;
  }
}

/// Anchored floating popover matching `docs/components/sapopover_samenu.md`.
///
/// Uses [OverlayPortal] + `240ms easePanel` (reduced motion: `150ms linear`
/// opacity) so the popover never pushes sibling layout.
class SaPopover extends StatefulWidget {
  const SaPopover({
    required this.triggerBuilder,
    required this.contentBuilder,
    this.controller,
    this.triggerFocusNode,
    this.alignEnd = true,
    this.popupGap = 6,
    this.minWidth = 188,
    this.maxWidth,
    this.padding = const EdgeInsets.all(6),
    this.bare = false,
    this.reducedMotionOverride,
    super.key,
  });

  final Widget Function(BuildContext context, bool isOpen, VoidCallback toggle)
  triggerBuilder;
  final Widget Function(BuildContext context, VoidCallback close)
  contentBuilder;
  final SaPopoverController? controller;

  /// Optional focus node attached to the trigger control. When provided,
  /// dismissing the popover with Escape restores keyboard focus to this node
  /// before the overlay portal detaches (pointer-only outside taps do not
  /// steal focus).
  final FocusNode? triggerFocusNode;
  final bool alignEnd;
  final double popupGap;
  final double minWidth;
  final double? maxWidth;
  final EdgeInsetsGeometry padding;

  /// When `true`, renders [contentBuilder] directly without wrapping it in
  /// the default elevated card chrome (useful when the caller provides its own
  /// styled overlay surface).
  final bool bare;
  final bool? reducedMotionOverride;

  @override
  State<SaPopover> createState() => _SaPopoverState();
}

class _SaPopoverState extends State<SaPopover>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  final OverlayPortalController _overlayCtrl = OverlayPortalController();
  final FocusNode _overlayFocus = FocusNode();
  final Object _tapGroup = Object();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: SaMotion.disclosure,
    reverseDuration: SaMotion.navRow,
  )..addStatusListener(_onStatus);

  bool _isOpen = false;
  double _anchorTop = 0;
  double _anchorBottom = 0;

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_isOpen && mounted) {
      if (_overlayCtrl.isShowing) _overlayCtrl.hide();
    }
  }

  void _measure() {
    final ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      final pos = ro.localToGlobal(Offset.zero);
      _anchorTop = pos.dy;
      _anchorBottom = pos.dy + ro.size.height;
    }
  }

  void _syncDurations() {
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );
    _anim.duration = reduced ? SaMotion.reducedMotion : SaMotion.disclosure;
    _anim.reverseDuration = reduced ? SaMotion.reducedMotion : SaMotion.navRow;
  }

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(_open, _close, _toggle, isOpen: _isOpen);
  }

  @override
  void didUpdateWidget(SaPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach();
      widget.controller?._attach(_open, _close, _toggle, isOpen: _isOpen);
    }
  }

  void _open() {
    if (!mounted) return;
    _measure();
    _syncDurations();
    setState(() => _isOpen = true);
    widget.controller?._setOpen(true);
    if (!_overlayCtrl.isShowing) _overlayCtrl.show();
    _anim.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isOpen) _overlayFocus.requestFocus();
    });
  }

  void _close({bool restoreFocus = false}) {
    if (!mounted) return;
    if (restoreFocus) {
      final node = widget.triggerFocusNode;
      if (node != null && node.canRequestFocus) {
        node.requestFocus();
      }
    } else if (_overlayFocus.hasFocus) {
      _overlayFocus.unfocus(disposition: UnfocusDisposition.scope);
    }
    _syncDurations();
    if (_isOpen) setState(() => _isOpen = false);
    widget.controller?._setOpen(false);
    if (_overlayCtrl.isShowing) {
      if (_anim.status == AnimationStatus.dismissed) {
        _overlayCtrl.hide();
      } else {
        _anim.reverse();
      }
    }
  }

  void _toggle() => _isOpen ? _close() : _open();

  @override
  void dispose() {
    widget.controller?._detach();
    _anim.removeStatusListener(_onStatus);
    _anim.dispose();
    _overlayFocus.dispose();
    if (_overlayCtrl.isShowing) _overlayCtrl.hide();
    super.dispose();
  }

  Widget _buildOverlay(BuildContext context) {
    final t = context.saTokens;
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );
    final mediaH = MediaQuery.sizeOf(context).height;
    final spaceBelow = math.max(
      0.0,
      mediaH - _anchorBottom - widget.popupGap - 12,
    );
    final spaceAbove = math.max(0.0, _anchorTop - widget.popupGap - 12);
    final fullHeightAnchor = spaceBelow < 140 && spaceAbove < 140;
    final openAbove =
        !fullHeightAnchor && spaceBelow < 220 && spaceAbove > spaceBelow;

    final targetAnchor = fullHeightAnchor
        ? (widget.alignEnd ? Alignment.centerLeft : Alignment.centerRight)
        : openAbove
        ? (widget.alignEnd ? Alignment.topRight : Alignment.topLeft)
        : (widget.alignEnd ? Alignment.bottomRight : Alignment.bottomLeft);
    final followerAnchor = fullHeightAnchor
        ? (widget.alignEnd ? Alignment.centerRight : Alignment.centerLeft)
        : openAbove
        ? (widget.alignEnd ? Alignment.bottomRight : Alignment.bottomLeft)
        : (widget.alignEnd ? Alignment.topRight : Alignment.topLeft);
    final followerOffset = fullHeightAnchor
        ? Offset(widget.alignEnd ? -widget.popupGap : widget.popupGap, 0)
        : Offset(0, openAbove ? -widget.popupGap : widget.popupGap);
    final maxPopupHeight = fullHeightAnchor
        ? math.max(120.0, mediaH - 24.0)
        : math.max(120.0, openAbove ? spaceAbove : spaceBelow);

    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: targetAnchor,
      followerAnchor: followerAnchor,
      offset: followerOffset,
      child: TapRegion(
        groupId: _tapGroup,
        child: Align(
          alignment: followerAnchor,
          child: AnimatedBuilder(
            animation: _anim,
            builder: (context, child) {
              final raw = _anim.value;
              final op = (reduced ? SaMotion.linear : SaMotion.easeOutCubic)
                  .transform(raw)
                  .clamp(0.0, 1.0);
              final geo = reduced ? 1.0 : SaMotion.easePanel.transform(raw);
              final slideY = reduced
                  ? 0.0
                  : (openAbove ? 6.0 * (1.0 - geo) : -6.0 * (1.0 - geo));
              return IgnorePointer(
                ignoring: !_isOpen,
                child: Opacity(
                  opacity: op,
                  child: Transform.translate(
                    offset: Offset(0, slideY),
                    child: child,
                  ),
                ),
              );
            },
            child: Focus(
              focusNode: _overlayFocus,
              autofocus: true,
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  _close(restoreFocus: true);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: widget.maxWidth != null
                      ? math.min(widget.minWidth, widget.maxWidth!)
                      : widget.minWidth,
                  maxWidth: widget.maxWidth ?? double.infinity,
                  maxHeight: maxPopupHeight,
                ),
                child: widget.bare
                    ? SingleChildScrollView(
                        child: widget.contentBuilder(context, _close),
                      )
                    : Container(
                        padding: widget.padding,
                        decoration: BoxDecoration(
                          color: t.overlayBg,
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusDefault,
                          ),
                          boxShadow: t.overlayShadow,
                        ),
                        foregroundDecoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusDefault,
                          ),
                          border: Border.all(color: t.overlayBorder),
                        ),
                        child: SingleChildScrollView(
                          child: widget.contentBuilder(context, _close),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) {
        if (_isOpen) _close();
      },
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _overlayCtrl,
          overlayChildBuilder: _buildOverlay,
          child: widget.triggerBuilder(context, _isOpen, _toggle),
        ),
      ),
    );
  }
}

/// Anchored action menu built on [SaPopover] matching
/// `docs/components/sapopover_samenu.md`.
class SaMenu extends StatelessWidget {
  const SaMenu({
    this.entries = const <SaMenuEntry>[],
    this.entriesBuilder,
    required this.triggerBuilder,
    this.controller,
    this.triggerFocusNode,
    this.alignEnd = true,
    this.popupGap = 6,
    this.minWidth = 200,
    this.maxWidth,
    this.reducedMotionOverride,
    super.key,
  });

  final List<SaMenuEntry> entries;

  /// Optional lazy builder invoked when the menu opens.
  final List<SaMenuEntry> Function(BuildContext context)? entriesBuilder;
  final Widget Function(BuildContext context, bool isOpen, VoidCallback toggle)
  triggerBuilder;
  final SaPopoverController? controller;
  final FocusNode? triggerFocusNode;
  final bool alignEnd;
  final double popupGap;
  final double minWidth;
  final double? maxWidth;
  final bool? reducedMotionOverride;

  @override
  Widget build(BuildContext context) {
    return SaPopover(
      controller: controller,
      triggerFocusNode: triggerFocusNode,
      alignEnd: alignEnd,
      popupGap: popupGap,
      minWidth: minWidth,
      maxWidth: maxWidth,
      reducedMotionOverride: reducedMotionOverride,
      triggerBuilder: triggerBuilder,
      contentBuilder: (ctx, close) => _SaMenuList(
        entries: entriesBuilder != null ? entriesBuilder!(ctx) : entries,
        onClose: close,
      ),
    );
  }
}

class _SaMenuList extends StatefulWidget {
  const _SaMenuList({required this.entries, required this.onClose});

  final List<SaMenuEntry> entries;
  final VoidCallback onClose;

  @override
  State<_SaMenuList> createState() => _SaMenuListState();
}

class _SaMenuListState extends State<_SaMenuList> {
  int _activeIndex = -1;

  List<SaMenuItem> get _actionItems => widget.entries
      .whereType<SaMenuItem>()
      .where((e) => e.enabled)
      .toList(growable: false);

  void _move(int delta) {
    final actions = _actionItems;
    if (actions.isEmpty) return;
    setState(() {
      if (_activeIndex < 0) {
        _activeIndex = delta > 0 ? 0 : actions.length - 1;
      } else {
        _activeIndex = (_activeIndex + delta + actions.length) % actions.length;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final actions = _actionItems;
    var actionIdx = 0;

    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          _move(1);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          _move(-1);
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter &&
            _activeIndex >= 0 &&
            _activeIndex < actions.length) {
          final item = actions[_activeIndex];
          widget.onClose();
          item.onSelected();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final entry in widget.entries)
              switch (entry) {
                SaMenuDivider() => Container(
                  height: 1,
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  color: t.isDark ? const Color(0x1AFFFFFF) : t.outlineVariant,
                ),
                SaMenuItem() => () {
                  final currentIdx = entry.enabled ? actionIdx++ : -1;
                  return _SaMenuItemRow(
                    item: entry,
                    active: entry.enabled && currentIdx == _activeIndex,
                    onHover: entry.enabled
                        ? () => setState(() => _activeIndex = currentIdx)
                        : null,
                    onTap: () {
                      widget.onClose();
                      entry.onSelected();
                    },
                  );
                }(),
              },
          ],
        ),
      ),
    );
  }
}

class _SaMenuItemRow extends StatelessWidget {
  const _SaMenuItemRow({
    required this.item,
    required this.active,
    required this.onHover,
    required this.onTap,
  });

  final SaMenuItem item;
  final bool active;
  final VoidCallback? onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final highlighted = active || item.selected;
    final bg = highlighted
        ? t.overlaySelectedBg
        : t.overlaySelectedBg.withValues(alpha: 0);
    final fg = item.destructive ? t.error : t.onSurface;
    final iconColor = item.destructive
        ? t.error
        : (highlighted ? t.onSurface : t.onSurfaceVariant);

    return Semantics(
      label: item.semanticLabel ?? item.label,
      tooltip: item.semanticTooltip,
      button: true,
      enabled: item.enabled,
      selected: item.selected,
      child: Opacity(
        opacity: item.enabled ? 1.0 : SaTokens.opacityDisabled,
        child: Focus(
          focusNode: item.focusNode,
          canRequestFocus: item.enabled,
          child: MouseRegion(
            cursor: item.enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            onEnter: onHover != null ? (_) => onHover!() : null,
            child: GestureDetector(
              key: item.key,
              behavior: HitTestBehavior.opaque,
              onTap: item.enabled ? onTap : null,
              child: AnimatedContainer(
                duration: SaMotion.navRow,
                curve: SaMotion.linear,
                constraints: const BoxConstraints(minHeight: 32),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                ),
                child: Row(
                  children: <Widget>[
                    if (item.icon != null) ...<Widget>[
                      IconTheme(
                        data: IconThemeData(color: iconColor, size: 15),
                        child: item.icon!,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (item.labelWidget != null)
                            DefaultTextStyle.merge(
                              style: SaTypography.bodySm.copyWith(color: fg),
                              child: item.labelWidget!,
                            )
                          else
                            Text(
                              item.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textHeightBehavior:
                                  SaTypography.textHeightBehavior,
                              style: SaTypography.bodySm.copyWith(color: fg),
                            ),
                          if (item.subtitle != null)
                            Text(
                              item.subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textHeightBehavior:
                                  SaTypography.textHeightBehavior,
                              style: SaTypography.labelSm.copyWith(
                                color: t.onSurfaceVariant,
                                fontWeight: SaTypography.weightRegular,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (item.trailing != null) ...<Widget>[
                      const SizedBox(width: 10),
                      item.trailing!,
                    ],
                    if (item.shortcut != null) ...<Widget>[
                      const SizedBox(width: 16),
                      Text(
                        item.shortcut!,
                        textHeightBehavior: SaTypography.textHeightBehavior,
                        style: SaTypography.monoSm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
