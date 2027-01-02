import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Placement direction for [SaTooltip].
enum SaTooltipPlacement { top, bottom, left, right }

/// Lightweight tooltip bubble matching `docs/components/satooltip.md`.
///
/// Triggered on both hover and focus, renders via [OverlayPortal] with
/// [IgnorePointer] so the bubble never intercepts cursor events, and animates
/// opacity over `140ms linear`.
class SaTooltip extends StatefulWidget {
  const SaTooltip({
    required this.message,
    required this.child,
    this.shortcut,
    this.placement = SaTooltipPlacement.top,
    this.gap = 8,
    this.reducedMotionOverride,
    super.key,
  });

  final String message;
  final Widget child;
  final String? shortcut;
  final SaTooltipPlacement placement;
  final double gap;
  final bool? reducedMotionOverride;

  @override
  State<SaTooltip> createState() => _SaTooltipState();
}

class _SaTooltipState extends State<SaTooltip>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  final OverlayPortalController _overlayCtrl = OverlayPortalController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: SaMotion.navRow,
  )..addStatusListener(_onStatus);

  bool _hovered = false;
  bool _focused = false;
  bool _longPressed = false;
  SaTooltipPlacement? _effectivePlacement;
  bool get _visible => _hovered || _focused || _longPressed;

  void _measurePlacement() {
    if (!mounted) return;
    final ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) {
      _effectivePlacement = widget.placement;
      return;
    }
    final topLeft = ro.localToGlobal(Offset.zero);
    final bottomRight = topLeft + Offset(ro.size.width, ro.size.height);
    final media = MediaQuery.of(context);
    final spaceAbove = topLeft.dy - media.padding.top;
    final spaceBelow =
        media.size.height - media.padding.bottom - bottomRight.dy;
    final spaceLeft = topLeft.dx - media.padding.left;
    final spaceRight = media.size.width - media.padding.right - bottomRight.dx;

    const minV = 44.0;
    const minH = 96.0;
    _effectivePlacement = switch (widget.placement) {
      SaTooltipPlacement.top =>
        spaceAbove < minV && spaceBelow > spaceAbove
            ? SaTooltipPlacement.bottom
            : SaTooltipPlacement.top,
      SaTooltipPlacement.bottom =>
        spaceBelow < minV && spaceAbove > spaceBelow
            ? SaTooltipPlacement.top
            : SaTooltipPlacement.bottom,
      SaTooltipPlacement.left =>
        spaceLeft < minH && spaceRight > spaceLeft
            ? SaTooltipPlacement.right
            : SaTooltipPlacement.left,
      SaTooltipPlacement.right =>
        spaceRight < minH && spaceLeft > spaceRight
            ? SaTooltipPlacement.left
            : SaTooltipPlacement.right,
    };
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_visible && mounted) {
      if (_overlayCtrl.isShowing) _overlayCtrl.hide();
    }
  }

  void _syncVisibility() {
    if (!mounted) return;
    _anim.duration = SaMotion.opacityDuration(
      context,
      SaMotion.navRow,
      reducedOverride: widget.reducedMotionOverride,
    );
    if (_visible) {
      _measurePlacement();
      if (!_overlayCtrl.isShowing) _overlayCtrl.show();
      _anim.forward();
    } else if (_overlayCtrl.isShowing) {
      if (_anim.status == AnimationStatus.dismissed) {
        _overlayCtrl.hide();
      } else {
        _anim.reverse();
      }
    }
  }

  @override
  void dispose() {
    _anim.removeStatusListener(_onStatus);
    _anim.dispose();
    if (_overlayCtrl.isShowing) _overlayCtrl.hide();
    super.dispose();
  }

  Widget _buildBubble(BuildContext context) {
    final t = context.saTokens;
    final placement = _effectivePlacement ?? widget.placement;
    final (targetAnchor, followerAnchor, offset) = switch (placement) {
      SaTooltipPlacement.top => (
        Alignment.topCenter,
        Alignment.bottomCenter,
        Offset(0, -widget.gap),
      ),
      SaTooltipPlacement.bottom => (
        Alignment.bottomCenter,
        Alignment.topCenter,
        Offset(0, widget.gap),
      ),
      SaTooltipPlacement.left => (
        Alignment.centerLeft,
        Alignment.centerRight,
        Offset(-widget.gap, 0),
      ),
      SaTooltipPlacement.right => (
        Alignment.centerRight,
        Alignment.centerLeft,
        Offset(widget.gap, 0),
      ),
    };

    final bg = t.isDark ? t.surfaceContainerHigh : t.primary;
    final fg = t.isDark ? t.onSurface : t.onPrimary;
    final kbdBg = t.isDark ? const Color(0x1AFFFFFF) : const Color(0x26FFFFFF);

    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: targetAnchor,
      followerAnchor: followerAnchor,
      offset: offset,
      child: IgnorePointer(
        child: FadeTransition(
          opacity: _anim,
          child: Align(
            alignment: followerAnchor,
            child: Semantics(
              label: widget.message,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                  border: t.isDark ? Border.all(color: t.overlayBorder) : null,
                  boxShadow: t.isDark
                      ? const <BoxShadow>[
                          BoxShadow(
                            color: Color(0xD9000000),
                            blurRadius: 24,
                            offset: Offset(0, 10),
                          ),
                        ]
                      : const <BoxShadow>[
                          BoxShadow(
                            color: Color(0x26000000),
                            blurRadius: 12,
                            offset: Offset(0, 4),
                          ),
                        ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      widget.message,
                      maxLines: 1,
                      softWrap: false,
                      textHeightBehavior: SaTypography.textHeightBehavior,
                      style: SaTypography.labelSm.copyWith(color: fg),
                    ),
                    if (widget.shortcut != null) ...<Widget>[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: kbdBg,
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusXs,
                          ),
                        ),
                        child: Text(
                          widget.shortcut!,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.monoSm.copyWith(
                            fontSize: 10,
                            height: 1.0,
                            color: fg,
                          ),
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

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _overlayCtrl,
        overlayChildBuilder: _buildBubble,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (f) {
            if (_focused != f) {
              _focused = f;
              _syncVisibility();
            }
          },
          child: MouseRegion(
            onEnter: (_) {
              _hovered = true;
              _syncVisibility();
            },
            onExit: (_) {
              _hovered = false;
              _longPressed = false;
              _syncVisibility();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onLongPress: () {
                _longPressed = !_longPressed;
                _syncVisibility();
              },
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
