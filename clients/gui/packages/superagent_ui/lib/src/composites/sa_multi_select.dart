import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../base/sa_checkbox.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Pure `widgets.dart` multi-select dropdown backed by [OverlayPortal] and
/// [SaCheckbox] rows, matching the elevated monochrome `SaTokens` surface.
class SaMultiSelect<T> extends StatefulWidget {
  const SaMultiSelect({
    required this.items,
    required this.selectedValues,
    required this.onChanged,
    this.labelWidget,
    this.descriptionWidget,
    this.hintWidget,
    this.emptyText = '暂无可选项',
    this.semanticLabel,
    this.enabled = true,
    this.reducedMotionOverride,
    super.key,
  });

  /// Display-label → value map matching `FMultiSelect.items` ergonomics.
  final Map<String, T> items;
  final Set<T> selectedValues;
  final ValueChanged<Set<T>> onChanged;
  final Widget? labelWidget;
  final Widget? descriptionWidget;
  final Widget? hintWidget;
  final String emptyText;
  final String? semanticLabel;
  final bool enabled;
  final bool? reducedMotionOverride;

  @override
  State<SaMultiSelect<T>> createState() => _SaMultiSelectState<T>();
}

class _SaMultiSelectState<T> extends State<SaMultiSelect<T>>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  final OverlayPortalController _overlayCtrl = OverlayPortalController();
  final Object _tapGroup = Object();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: SaMotion.disclosure,
    reverseDuration: SaMotion.navRow,
  )..addStatusListener(_onStatus);

  bool _isOpen = false;
  bool _hovered = false;
  double _anchorWidth = 220;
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
      _anchorWidth = ro.size.width;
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

  void _open() {
    if (!widget.enabled || !mounted) return;
    _measure();
    _syncDurations();
    setState(() => _isOpen = true);
    if (!_overlayCtrl.isShowing) _overlayCtrl.show();
    _anim.forward();
  }

  void _close() {
    if (!mounted) return;
    _syncDurations();
    if (_isOpen) setState(() => _isOpen = false);
    if (_overlayCtrl.isShowing) {
      if (_anim.status == AnimationStatus.dismissed) {
        _overlayCtrl.hide();
      } else {
        _anim.reverse();
      }
    }
  }

  void _toggle() => _isOpen ? _close() : _open();

  void _toggleValue(T value) {
    final next = Set<T>.from(widget.selectedValues);
    if (!next.remove(value)) {
      next.add(value);
    }
    widget.onChanged(next);
  }

  @override
  void dispose() {
    _anim.removeStatusListener(_onStatus);
    _anim.dispose();
    if (_overlayCtrl.isShowing) _overlayCtrl.hide();
    super.dispose();
  }

  String _summaryText() {
    final labels = <String>[];
    for (final entry in widget.items.entries) {
      if (widget.selectedValues.contains(entry.value)) {
        labels.add(entry.key);
      }
    }
    if (labels.isEmpty) return '';
    if (labels.length <= 2) return labels.join('、');
    return '${labels.take(2).join('、')} 等 ${labels.length} 项';
  }

  Widget _buildOverlay(BuildContext context) {
    final t = context.saTokens;
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );
    final mediaH = MediaQuery.sizeOf(context).height;
    final spaceBelow = math.max(0.0, mediaH - _anchorBottom - 18);
    final spaceAbove = math.max(0.0, _anchorTop - 18);
    final openAbove = spaceBelow < 180 && spaceAbove > spaceBelow;
    final maxH = math.min(
      260.0,
      math.max(96.0, openAbove ? spaceAbove : spaceBelow),
    );
    final entries = widget.items.entries.toList(growable: false);

    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: openAbove ? Alignment.topLeft : Alignment.bottomLeft,
      followerAnchor: openAbove ? Alignment.bottomLeft : Alignment.topLeft,
      offset: Offset(0, openAbove ? -6 : 6),
      child: TapRegion(
        groupId: _tapGroup,
        child: Align(
          alignment: openAbove ? Alignment.bottomLeft : Alignment.topLeft,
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
              autofocus: true,
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  _close();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Container(
                width: _anchorWidth,
                constraints: BoxConstraints(maxHeight: maxH),
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: t.overlayBg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  boxShadow: t.overlayShadow,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  border: Border.all(color: t.overlayBorder),
                ),
                child: entries.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 12,
                        ),
                        child: Text(
                          widget.emptyText,
                          textAlign: TextAlign.center,
                          style: SaTypography.bodySm.copyWith(
                            color: t.onSurfaceVariant,
                          ),
                        ),
                      )
                    : SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            for (final entry in entries)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 5,
                                ),
                                child: SaCheckbox(
                                  value: widget.selectedValues.contains(
                                    entry.value,
                                  ),
                                  label: entry.key,
                                  onChanged: (_) => _toggleValue(entry.value),
                                ),
                              ),
                          ],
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
    final t = context.saTokens;
    final summary = _summaryText();
    final borderColor = _isOpen
        ? t.primary
        : (_hovered && widget.enabled ? t.outline : t.overlayBorder);

    final trigger = TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) {
        if (_isOpen) _close();
      },
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _overlayCtrl,
          overlayChildBuilder: _buildOverlay,
          child: Semantics(
            button: true,
            enabled: widget.enabled,
            label: widget.semanticLabel,
            child: Opacity(
              opacity: widget.enabled ? 1.0 : SaTokens.opacityDisabled,
              child: MouseRegion(
                cursor: widget.enabled
                    ? SystemMouseCursors.click
                    : SystemMouseCursors.basic,
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.enabled ? _toggle : null,
                  child: AnimatedContainer(
                    duration: SaMotion.navRow,
                    curve: SaMotion.linear,
                    constraints: const BoxConstraints(minHeight: 34),
                    padding: const EdgeInsets.symmetric(
                      horizontal: SaTokens.spaceSm + 2,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                      border: Border.all(color: borderColor),
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: summary.isNotEmpty
                              ? Text(
                                  summary,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textHeightBehavior:
                                      SaTypography.textHeightBehavior,
                                  style: SaTypography.bodySm.copyWith(
                                    color: t.onSurface,
                                  ),
                                )
                              : DefaultTextStyle.merge(
                                  style: SaTypography.bodySm.copyWith(
                                    color: t.outline,
                                  ),
                                  child:
                                      widget.hintWidget ?? const Text('请选择…'),
                                ),
                        ),
                        const SizedBox(width: SaTokens.spaceSm),
                        SaIcon(
                          SaIconKind.chevronDown,
                          size: 15,
                          color: t.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.labelWidget == null && widget.descriptionWidget == null) {
      return trigger;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.labelWidget != null) ...<Widget>[
          DefaultTextStyle.merge(
            style: SaTypography.labelSm.copyWith(color: t.onSurface),
            child: widget.labelWidget!,
          ),
          const SizedBox(height: 6),
        ],
        trigger,
        if (widget.descriptionWidget != null) ...<Widget>[
          const SizedBox(height: 4),
          DefaultTextStyle.merge(
            style: SaTypography.bodySm.copyWith(
              fontSize: 11.5,
              color: t.onSurfaceVariant,
            ),
            child: widget.descriptionWidget!,
          ),
        ],
      ],
    );
  }
}
