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
    this.key,
    this.labelWidget,
    this.subtitle,
    this.subtitleWidget,
    this.leading,
    this.trailing,
    this.keywords = const <String>[],
  });

  final T value;
  final String label;
  final Key? key;
  final Widget? labelWidget;
  final String? subtitle;
  final Widget? subtitleWidget;
  final Widget? leading;
  final Widget? trailing;
  final List<String> keywords;

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (label.toLowerCase().contains(q)) return true;
    if (subtitle != null && subtitle!.toLowerCase().contains(q)) return true;
    return keywords.any((k) => k.toLowerCase().contains(q));
  }
}

/// Compact single-select dropdown matching `docs/components/saselect.md`.
///
/// Trigger height `32px`, floating elevated overlay auto-flips above/below,
/// trailing `check` icon on the selected option, keyboard `↑`/`↓`/`Enter`/`Esc`,
/// optional clear button and inline search filter.
class SaSelect<T> extends StatefulWidget {
  const SaSelect({
    required this.options,
    required this.value,
    ValueChanged<T>? onChanged,
    this.onChangedNullable,
    this.placeholder = '请选择…',
    this.labelWidget,
    this.descriptionWidget,
    this.semanticLabel,
    this.format,
    this.clearable = false,
    this.searchable = false,
    this.searchHint = '搜索选项…',
    this.emptyText = '暂无匹配项',
    this.searchFilter,
    this.enabled = true,
    this.focusNode,
    this.reducedMotionOverride,
    super.key,
    // ignore: prefer_initializing_formals
  }) : _onChanged = onChanged;

  final List<SaSelectOption<T>> options;
  final T? value;
  final ValueChanged<T>? _onChanged;

  /// Nullable change callback used by clearable selects or lifted state.
  final ValueChanged<T?>? onChangedNullable;
  final String placeholder;
  final Widget? labelWidget;
  final Widget? descriptionWidget;
  final String? semanticLabel;
  final String Function(T value)? format;
  final bool clearable;
  final bool searchable;
  final String searchHint;
  final String emptyText;

  /// Optional custom search matcher receiving `(option, query)`.
  final bool Function(SaSelectOption<T> option, String query)? searchFilter;
  final bool enabled;
  final FocusNode? focusNode;
  final bool? reducedMotionOverride;

  void _emit(T? next) {
    if (onChangedNullable != null) {
      onChangedNullable!(next);
    } else if (next != null) {
      _onChanged?.call(next);
    }
  }

  @override
  State<SaSelect<T>> createState() => _SaSelectState<T>();
}

class _SaSelectState<T> extends State<SaSelect<T>>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  final OverlayPortalController _overlayCtrl = OverlayPortalController();
  final Object _tapGroup = Object();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final FocusNode _overlayFocus = FocusNode();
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

  List<SaSelectOption<T>> _filteredOptions() {
    final q = _searchCtrl.text;
    if (!widget.searchable || q.trim().isEmpty) return widget.options;
    final matcher = widget.searchFilter;
    return widget.options
        .where((o) => matcher != null ? matcher(o, q) : o.matches(q))
        .toList(growable: false);
  }

  void _open() {
    if (!widget.enabled || !mounted) return;
    _measure();
    _syncDurations();
    _searchCtrl.clear();
    final idx = widget.options.indexWhere((o) => o.value == widget.value);
    setState(() {
      _isOpen = true;
      _activeIndex = idx >= 0 ? idx : 0;
    });
    if (!_overlayCtrl.isShowing) _overlayCtrl.show();
    _anim.forward();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isOpen) return;
      if (widget.searchable) {
        _searchFocus.requestFocus();
      } else {
        _overlayFocus.requestFocus();
      }
    });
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
    _searchCtrl.dispose();
    _searchFocus.dispose();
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
    final spaceBelow = math.max(0.0, mediaH - _anchorBottom - 18);
    final spaceAbove = math.max(0.0, _anchorTop - 18);
    final openAbove = spaceBelow < 180 && spaceAbove > spaceBelow;
    final maxH = math.min(
      300.0,
      math.max(96.0, openAbove ? spaceAbove : spaceBelow),
    );
    final visible = _filteredOptions();
    final safeActive = visible.isEmpty
        ? 0
        : _activeIndex.clamp(0, visible.length - 1);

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
              focusNode: _overlayFocus,
              autofocus: !widget.searchable,
              onKeyEvent: (_, event) {
                if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                  return KeyEventResult.ignored;
                }
                if (event.logicalKey == LogicalKeyboardKey.escape) {
                  _close();
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                    visible.isNotEmpty) {
                  setState(
                    () => _activeIndex = (safeActive + 1) % visible.length,
                  );
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
                    visible.isNotEmpty) {
                  setState(
                    () => _activeIndex =
                        (safeActive - 1 + visible.length) % visible.length,
                  );
                  return KeyEventResult.handled;
                }
                if (event.logicalKey == LogicalKeyboardKey.enter &&
                    visible.isNotEmpty) {
                  final opt = visible[safeActive];
                  _close();
                  widget._emit(opt.value);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Container(
                width: math.max(_anchorWidth, 160),
                constraints: BoxConstraints(maxHeight: maxH),
                decoration: BoxDecoration(
                  color: t.overlayBg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  boxShadow: t.overlayShadow,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  border: Border.all(color: t.overlayBorder),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (widget.searchable)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(color: t.outlineVariant),
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              SaIcon(
                                SaIconKind.search,
                                size: 13,
                                color: t.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: EditableText(
                                  controller: _searchCtrl,
                                  focusNode: _searchFocus,
                                  autofocus: true,
                                  style: SaTypography.bodySm.copyWith(
                                    color: t.onSurface,
                                  ),
                                  cursorColor: t.primary,
                                  backgroundCursorColor: t.surfaceContainerHigh,
                                  onChanged: (_) {
                                    setState(() => _activeIndex = 0);
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      Flexible(
                        child: visible.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 14,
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
                                padding: const EdgeInsets.all(4),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: <Widget>[
                                    for (var i = 0; i < visible.length; i++)
                                      _SaSelectRow<T>(
                                        key: visible[i].key,
                                        option: visible[i],
                                        selected:
                                            visible[i].value == widget.value,
                                        highlighted: i == safeActive,
                                        onHover: () =>
                                            setState(() => _activeIndex = i),
                                        onTap: () {
                                          final val = visible[i].value;
                                          _close();
                                          widget._emit(val);
                                        },
                                      ),
                                  ],
                                ),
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
    final selectedIdx = widget.options.indexWhere(
      (o) => o.value == widget.value,
    );
    final selected = selectedIdx >= 0 ? widget.options[selectedIdx] : null;
    final displayText = widget.value != null
        ? (widget.format?.call(widget.value as T) ??
              selected?.label ??
              widget.placeholder)
        : widget.placeholder;
    final hasValue = widget.value != null;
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
            label: widget.semanticLabel ?? displayText,
            child: Opacity(
              opacity: widget.enabled ? 1.0 : SaTokens.opacityDisabled,
              child: Focus(
                focusNode: widget.focusNode,
                canRequestFocus: widget.enabled,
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
                                    displayText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textHeightBehavior:
                                        SaTypography.textHeightBehavior,
                                    style: SaTypography.bodySm.copyWith(
                                      color: hasValue ? t.onSurface : t.outline,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (widget.clearable &&
                              hasValue &&
                              widget.enabled) ...<Widget>[
                            const SizedBox(width: 4),
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => widget._emit(null),
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: SaIcon(
                                  SaIconKind.close,
                                  size: 13,
                                  color: t.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: SaTokens.spaceSm - 2),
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

class _SaSelectRow<T> extends StatelessWidget {
  const _SaSelectRow({
    required this.option,
    required this.selected,
    required this.highlighted,
    required this.onHover,
    required this.onTap,
    super.key,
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
            constraints: const BoxConstraints(minHeight: 32),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      if (option.labelWidget != null)
                        DefaultTextStyle.merge(
                          style: SaTypography.bodySm.copyWith(
                            color: t.onSurface,
                            fontWeight: selected
                                ? SaTypography.weightMedium
                                : SaTypography.weightRegular,
                          ),
                          child: option.labelWidget!,
                        )
                      else
                        Text(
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
                      if (option.subtitleWidget != null)
                        DefaultTextStyle.merge(
                          style: SaTypography.labelSm.copyWith(
                            color: t.onSurfaceVariant,
                            fontWeight: SaTypography.weightRegular,
                          ),
                          child: option.subtitleWidget!,
                        )
                      else if (option.subtitle != null)
                        Text(
                          option.subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.labelSm.copyWith(
                            color: t.onSurfaceVariant,
                            fontWeight: SaTypography.weightRegular,
                          ),
                        ),
                    ],
                  ),
                ),
                if (option.trailing != null) ...<Widget>[
                  const SizedBox(width: 8),
                  option.trailing!,
                ],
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
