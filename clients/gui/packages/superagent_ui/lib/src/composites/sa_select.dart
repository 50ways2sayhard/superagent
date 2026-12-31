import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Option item for [SaSelect].
@immutable
class SaSelectOption<T> {
  const SaSelectOption({
    required this.value,
    required this.label,
    this.leading,
  });

  final T value;
  final String label;
  final Widget? leading;
}

/// Compact single-select dropdown matching `docs/components/saselect.md`.
///
/// Trigger height `32px`, floating elevated overlay auto-flips above/below,
/// trailing `check` icon on the selected option, keyboard `↑`/`↓`/`Enter`/`Esc`.
class SaSelect<T> extends StatefulWidget {
  const SaSelect({
    required this.options,
    required this.value,
    required this.onChanged,
    this.placeholder = '请选择…',
    this.enabled = true,
    this.reducedMotionOverride,
    super.key,
  });

  final List<SaSelectOption<T>> options;
  final T? value;
  final ValueChanged<T> onChanged;
  final String placeholder;
  final bool enabled;
  final bool? reducedMotionOverride;

  @override
  State<SaSelect<T>> createState() => _SaSelectState<T>();
}

class _SaSelectState<T> extends State<SaSelect<T>>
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
  int _activeIndex = 0;
  double _anchorWidth = 180;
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
    final idx = widget.options.indexWhere((o) => o.value == widget.value);
    setState(() {
      _isOpen = true;
      _activeIndex = idx >= 0 ? idx : 0;
    });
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

  @override
  void dispose() {
    _anim.removeStatusListener(_onStatus);
    _anim.dispose();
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
    final spaceBelow = math.max(0.0, mediaH - _anchorBottom - 18);
    final spaceAbove = math.max(0.0, _anchorTop - 18);
    final openAbove = spaceBelow < 180 && spaceAbove > spaceBelow;
    final maxH = math.min(
      260.0,
      math.max(96.0, openAbove ? spaceAbove : spaceBelow),
    );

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
                if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                  return KeyEventResult.ignored;
                }
                if (event.logicalKey == LogicalKeyboardKey.escape) {
                  _close();
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                    widget.options.isNotEmpty) {
                  setState(
                    () => _activeIndex =
                        (_activeIndex + 1) % widget.options.length,
                  );
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
                    widget.options.isNotEmpty) {
                  setState(
                    () => _activeIndex =
                        (_activeIndex - 1 + widget.options.length) %
                        widget.options.length,
                  );
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.enter &&
                    widget.options.isNotEmpty) {
                  final opt = widget.options[_activeIndex];
                  _close();
                  widget.onChanged(opt.value);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Container(
                width: _anchorWidth,
                constraints: BoxConstraints(maxHeight: maxH),
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: t.overlayBg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  boxShadow: t.overlayShadow,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  border: Border.all(color: t.overlayBorder),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (var i = 0; i < widget.options.length; i++)
                        _SaSelectRow<T>(
                          option: widget.options[i],
                          selected: widget.options[i].value == widget.value,
                          highlighted: i == _activeIndex,
                          onHover: () => setState(() => _activeIndex = i),
                          onTap: () {
                            final val = widget.options[i].value;
                            _close();
                            widget.onChanged(val);
                          },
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
    final selectedIdx = widget.options.indexWhere(
      (o) => o.value == widget.value,
    );
    final selected = selectedIdx >= 0 ? widget.options[selectedIdx] : null;
    final borderColor = _isOpen
        ? t.primary
        : (_hovered && widget.enabled ? t.outline : t.overlayBorder);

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
          child: Semantics(
            button: true,
            enabled: widget.enabled,
            label: selected?.label ?? widget.placeholder,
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
                    height: 32,
                    padding: const EdgeInsets.symmetric(
                      horizontal: SaTokens.spaceSm + 2,
                    ),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                      border: Border.all(color: borderColor),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        Expanded(
                          child: Row(
                            children: <Widget>[
                              if (selected?.leading != null) ...<Widget>[
                                IconTheme(
                                  data: IconThemeData(
                                    color: t.onSurfaceVariant,
                                    size: 14,
                                  ),
                                  child: selected!.leading!,
                                ),
                                const SizedBox(width: 6),
                              ],
                              Expanded(
                                child: Text(
                                  selected?.label ?? widget.placeholder,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textHeightBehavior:
                                      SaTypography.textHeightBehavior,
                                  style: SaTypography.bodySm.copyWith(
                                    color: selected != null
                                        ? t.onSurface
                                        : t.outline,
                                  ),
                                ),
                              ),
                            ],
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
  }
}

class _SaSelectRow<T> extends StatelessWidget {
  const _SaSelectRow({
    required this.option,
    required this.selected,
    required this.highlighted,
    required this.onHover,
    required this.onTap,
  });

  final SaSelectOption<T> option;
  final bool selected;
  final bool highlighted;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final bg = (selected || highlighted)
        ? t.overlaySelectedBg
        : t.overlaySelectedBg.withValues(alpha: 0);

    return Semantics(
      selected: selected,
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => onHover(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: SaMotion.navRow,
            curve: SaMotion.linear,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(SaTokens.radiusSm),
            ),
            child: Row(
              children: <Widget>[
                if (option.leading != null) ...<Widget>[
                  IconTheme(
                    data: IconThemeData(color: t.onSurfaceVariant, size: 14),
                    child: option.leading!,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    option.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textHeightBehavior: SaTypography.textHeightBehavior,
                    style: SaTypography.bodySm.copyWith(
                      color: t.onSurface,
                      fontWeight: selected
                          ? SaTypography.weightMedium
                          : SaTypography.weightRegular,
                    ),
                  ),
                ),
                if (selected) ...<Widget>[
                  const SizedBox(width: 8),
                  SaIcon(SaIconKind.check, size: 14, color: t.onSurface),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
