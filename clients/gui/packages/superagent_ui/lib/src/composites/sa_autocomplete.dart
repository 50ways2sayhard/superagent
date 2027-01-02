import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../atoms/sa_quiet_tag.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Vertical placement strategy for the [SaAutocomplete] floating panel.
enum SaAutocompletePlacement { auto, above, below }

/// Descriptor for a single completion option inside [SaAutocomplete].
@immutable
class SaAutocompleteOption {
  const SaAutocompleteOption({
    required this.title,
    required this.token,
    this.description,
    this.monoDescription = false,
    this.icon,
    this.iconInCircle = false,
    this.showTokenTag,
    this.trailing,
    this.count,
    this.appendSpace,
    this.keywords = const <String>[],
  });

  /// Primary human-readable label (e.g. `@superagent`, `@Coder`, or `状态`).
  final String title;

  /// Query token inserted into the input (e.g. `@superagent`, `status:`).
  final String token;

  /// Optional helper description rendered beneath the title row.
  final String? description;

  /// Renders [description] in monospace (useful for filesystem paths or IDs).
  final bool monoDescription;

  /// Optional leading icon widget (inherits `IconTheme` color and size).
  final Widget? icon;

  /// Wraps [icon] inside a subtle circular container (matches role rows).
  final bool iconInCircle;

  /// Whether to show [token] as a muted inline tag beside [title].
  ///
  /// Defaults to `true` when [token] differs from [title].
  final bool? showTokenTag;

  /// Optional trailing pill/badge widget (e.g. `角色`, `待确认`, `● 负责人: Coder`).
  final Widget? trailing;

  /// Optional tabular count aligned to the trailing edge (used when [trailing]
  /// is null).
  final int? count;

  /// Whether inserting [token] appends a trailing space.
  ///
  /// Defaults to `false` for prefix tokens ending with `:` and `true` otherwise.
  final bool? appendSpace;

  /// Extra search keywords matched by the default filter.
  final List<String> keywords;

  bool get shouldShowTokenTag => showTokenTag ?? (token != title);
  bool get shouldAppendSpace => appendSpace ?? !token.endsWith(':');

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (title.toLowerCase().contains(q)) return true;
    if (token.toLowerCase().contains(q)) return true;
    if (description != null && description!.toLowerCase().contains(q)) {
      return true;
    }
    return keywords.any((k) => k.toLowerCase().contains(q));
  }
}

/// Visual group of [SaAutocompleteOption]s inside the floating panel.
@immutable
class SaAutocompleteGroup {
  const SaAutocompleteGroup({required this.items, this.label});

  final String? label;
  final List<SaAutocompleteOption> items;
}

/// Pure `widgets.dart` autocomplete input with a compact unified header,
/// floating overlay panel that automatically picks **above** or **below**
/// based on available viewport space, full keyboard navigation
/// (`↑`/`↓`/`Tab`/`Enter`/`Esc`), and optional `-` negation preservation.
class SaAutocomplete extends StatefulWidget {
  const SaAutocomplete({
    required this.groups,
    this.optionsBuilder,
    this.controller,
    this.focusNode,
    this.hint = '搜索或输入 @ 指定角色、项目或筛选条件…',
    this.headerTitle = '筛选条件',
    this.headerIcon,
    this.headerHint = '↑ ↓ 选择 · Tab / Enter 补全 · Esc 关闭',
    this.footerHint,
    this.emptyText = '没有匹配项',
    this.leading,
    this.trailing,
    this.placement = SaAutocompletePlacement.auto,
    this.maxDropdownHeight = 340,
    this.popupGap = 6,
    this.openOnFocus = true,
    this.showClearButton = true,
    this.reducedMotionOverride,
    this.onChanged,
    this.onSubmitted,
    this.onSelected,
    super.key,
  });

  /// Default grouped options used when [optionsBuilder] is omitted.
  final List<SaAutocompleteGroup> groups;

  /// Optional callback returning filtered groups for the current active token
  /// (already stripped of any leading `-` negation sign).
  final List<SaAutocompleteGroup> Function(String activeToken, String fullText)?
  optionsBuilder;

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String hint;
  final String headerTitle;
  final Widget? headerIcon;

  /// Right-aligned keyboard shortcut hint shown in the unified header bar.
  final String? headerHint;

  /// Optional secondary footer bar hint (omitted by default for compactness).
  final String? footerHint;

  final String emptyText;
  final Widget? leading;
  final Widget? trailing;

  /// Automatic or forced vertical opening direction.
  final SaAutocompletePlacement placement;

  final double maxDropdownHeight;
  final double popupGap;
  final bool openOnFocus;
  final bool showClearButton;
  final bool? reducedMotionOverride;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<SaAutocompleteOption>? onSelected;

  @override
  State<SaAutocomplete> createState() => _SaAutocompleteState();
}

class _SaAutocompleteState extends State<SaAutocomplete>
    with SingleTickerProviderStateMixin {
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _overlayCtrl = OverlayPortalController();
  final ScrollController _scrollCtrl = ScrollController();
  final Object _tapRegionGroup = Object();

  late final AnimationController _panelAnim = AnimationController(
    vsync: this,
    duration: SaMotion.disclosure,
    reverseDuration: SaMotion.navRow,
  )..addStatusListener(_onPanelAnimStatus);

  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;
  ScrollPosition? _ancestorScrollPosition;
  bool _focused = false;
  bool _hovered = false;
  bool _isOpen = false;
  int _activeIndex = 0;
  double _anchorWidth = 0;
  double _anchorTop = 0;
  double _anchorBottom = 0;
  List<GlobalKey> _itemKeys = <GlobalKey>[];

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());
  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focusNode.onKeyEvent = _handleKeyEvent;
    _focusNode.addListener(_onFocusChange);
    _controller.addListener(_onTextChange);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextPos = Scrollable.maybeOf(context)?.position;
    if (_ancestorScrollPosition != nextPos) {
      _ancestorScrollPosition?.removeListener(_onAncestorScroll);
      _ancestorScrollPosition = nextPos;
      _ancestorScrollPosition?.addListener(_onAncestorScroll);
    }
  }

  @override
  void didUpdateWidget(SaAutocomplete oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      final prev = oldWidget.focusNode ?? _ownedFocusNode;
      prev?.removeListener(_onFocusChange);
      if (prev != null && prev.onKeyEvent == _handleKeyEvent) {
        prev.onKeyEvent = null;
      }
      _focusNode.onKeyEvent = _handleKeyEvent;
      _focusNode.addListener(_onFocusChange);
      _focused = _focusNode.hasFocus;
    }
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _ownedController)?.removeListener(_onTextChange);
      _controller.addListener(_onTextChange);
    }
  }

  @override
  void dispose() {
    _ancestorScrollPosition?.removeListener(_onAncestorScroll);
    _panelAnim.removeStatusListener(_onPanelAnimStatus);
    _panelAnim.dispose();
    if (_overlayCtrl.isShowing) {
      _overlayCtrl.hide();
    }
    _focusNode.removeListener(_onFocusChange);
    if (_focusNode.onKeyEvent == _handleKeyEvent) {
      _focusNode.onKeyEvent = null;
    }
    _controller.removeListener(_onTextChange);
    _ownedFocusNode?.dispose();
    _ownedController?.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onAncestorScroll() {
    if (!_isOpen || !mounted) return;
    _measureAnchor();
    if (_overlayCtrl.isShowing) {
      _overlayCtrl.show();
    }
  }

  (int start, int end, bool negated, String token) _activeTokenSlice() {
    final text = _controller.text;
    final sel = _controller.selection;
    final cursor = sel.isValid
        ? sel.extentOffset.clamp(0, text.length)
        : text.length;

    var start = cursor;
    while (start > 0 && !_isWhitespace(text.codeUnitAt(start - 1))) {
      start--;
    }
    var end = cursor;
    while (end < text.length && !_isWhitespace(text.codeUnitAt(end))) {
      end++;
    }
    final raw = text.substring(start, end);
    if (raw.startsWith('-')) {
      return (start, end, true, raw.substring(1));
    }
    return (start, end, false, raw);
  }

  bool _isWhitespace(int codeUnit) =>
      codeUnit == 0x20 || codeUnit == 0x09 || codeUnit == 0x0A;

  List<SaAutocompleteGroup> _resolvedGroups() {
    final (_, _, _, token) = _activeTokenSlice();
    if (widget.optionsBuilder != null) {
      return widget.optionsBuilder!(token, _controller.text)
          .where((g) => g.items.isNotEmpty)
          .toList(growable: false);
    }
    final filtered = <SaAutocompleteGroup>[];
    for (final group in widget.groups) {
      final matches = group.items
          .where((item) => item.matches(token))
          .toList(growable: false);
      if (matches.isNotEmpty) {
        filtered.add(SaAutocompleteGroup(label: group.label, items: matches));
      }
    }
    return filtered;
  }

  List<SaAutocompleteOption> _flatten(List<SaAutocompleteGroup> groups) =>
      <SaAutocompleteOption>[for (final g in groups) ...g.items];

  void _syncItemKeys(int count) {
    if (_itemKeys.length != count) {
      _itemKeys = List<GlobalKey>.generate(count, (_) => GlobalKey());
    }
  }

  void _measureAnchor() {
    final ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      final topLeft = ro.localToGlobal(Offset.zero);
      _anchorWidth = ro.size.width;
      _anchorTop = topLeft.dy;
      _anchorBottom = topLeft.dy + ro.size.height;
    }
  }

  void _onPanelAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_isOpen && mounted) {
      if (_overlayCtrl.isShowing) {
        _overlayCtrl.hide();
      }
    }
  }

  void _syncAnimDurations() {
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );
    _panelAnim.duration = reduced
        ? SaMotion.reducedMotion
        : SaMotion.disclosure;
    _panelAnim.reverseDuration = reduced
        ? SaMotion.reducedMotion
        : SaMotion.navRow;
  }

  void _openDropdown() {
    if (!mounted) return;
    _measureAnchor();
    _syncAnimDurations();
    if (!_isOpen) {
      setState(() {
        _isOpen = true;
        _activeIndex = 0;
      });
    }
    if (!_overlayCtrl.isShowing) {
      _overlayCtrl.show();
    }
    _panelAnim.forward();
  }

  void _closeDropdown() {
    if (!mounted) return;
    _syncAnimDurations();
    if (_isOpen) {
      setState(() => _isOpen = false);
    }
    if (_overlayCtrl.isShowing) {
      if (_panelAnim.status == AnimationStatus.dismissed) {
        _overlayCtrl.hide();
      } else {
        _panelAnim.reverse();
      }
    }
  }

  void _onFocusChange() {
    final hasFocus = _focusNode.hasFocus;
    if (!mounted) return;
    setState(() => _focused = hasFocus);
    if (hasFocus && widget.openOnFocus) {
      _openDropdown();
    } else if (!hasFocus) {
      _closeDropdown();
    }
  }

  void _onTextChange() {
    if (!mounted) return;
    _measureAnchor();
    final flat = _flatten(_resolvedGroups());
    _syncItemKeys(flat.length);
    setState(() {
      if (_activeIndex >= flat.length) {
        _activeIndex = flat.isEmpty ? 0 : flat.length - 1;
      }
    });
    if (_focused && !_isOpen && widget.openOnFocus) {
      _openDropdown();
    }
    if (_overlayCtrl.isShowing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _overlayCtrl.isShowing) _overlayCtrl.show();
      });
    }
  }

  void _moveSelection(int delta) {
    final flat = _flatten(_resolvedGroups());
    if (flat.isEmpty) return;
    _syncItemKeys(flat.length);
    final next = (_activeIndex + delta + flat.length) % flat.length;
    setState(() => _activeIndex = next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || next >= _itemKeys.length) return;
      final itemCtx = _itemKeys[next].currentContext;
      if (itemCtx != null) {
        Scrollable.ensureVisible(
          itemCtx,
          duration: SaMotion.resizeHandle,
          curve: SaMotion.linear,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    });
  }

  void _acceptOption(SaAutocompleteOption option) {
    final (start, end, negated, _) = _activeTokenSlice();
    final text = _controller.text;
    final prefix = negated ? '-' : '';
    final suffix = option.shouldAppendSpace ? ' ' : '';
    final replacement = '$prefix${option.token}$suffix';
    final nextText = text.replaceRange(start, end, replacement);
    final nextOffset = start + replacement.length;

    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    widget.onChanged?.call(nextText);
    widget.onSelected?.call(option);

    setState(() => _activeIndex = 0);
    _focusNode.requestFocus();
    _openDropdown();
  }

  void _clearInput() {
    _controller.clear();
    widget.onChanged?.call('');
    setState(() => _activeIndex = 0);
    _focusNode.requestFocus();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_isOpen) {
        _closeDropdown();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (!_isOpen) {
        _openDropdown();
      } else {
        _moveSelection(1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (!_isOpen) {
        _openDropdown();
      } else {
        _moveSelection(-1);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab && _isOpen) {
      final flat = _flatten(_resolvedGroups());
      if (flat.isNotEmpty) {
        _acceptOption(flat[_activeIndex.clamp(0, flat.length - 1)]);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.enter) {
      if (_isOpen) {
        final flat = _flatten(_resolvedGroups());
        if (flat.isNotEmpty) {
          _acceptOption(flat[_activeIndex.clamp(0, flat.length - 1)]);
          return KeyEventResult.handled;
        }
      }
      widget.onSubmitted?.call(_controller.text);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  double _estimateContentHeight(List<SaAutocompleteGroup> groups) {
    if (groups.isEmpty) return 56;
    var h = 16.0; // vertical padding
    for (var gi = 0; gi < groups.length; gi++) {
      if (gi > 0) h += 13.0;
      if (groups[gi].label != null) h += 24.0;
      for (final item in groups[gi].items) {
        h += item.description != null ? 58.0 : 40.0;
      }
    }
    return math.min(h, widget.maxDropdownHeight);
  }

  (bool openAbove, double listMaxH) _resolvePlacement(
    BuildContext context,
    List<SaAutocompleteGroup> groups,
  ) {
    final media = MediaQuery.of(context);
    final viewportH = media.size.height;
    final edgeMargin = 12.0;
    final headerH = 38.0;
    final footerH = widget.footerHint != null ? 32.0 : 0.0;
    final chromeH = headerH + footerH;

    final spaceBelow = math.max(
      0.0,
      viewportH -
          media.viewInsets.bottom -
          media.padding.bottom -
          _anchorBottom -
          widget.popupGap -
          edgeMargin,
    );
    final spaceAbove = math.max(
      0.0,
      _anchorTop - media.padding.top - widget.popupGap - edgeMargin,
    );
    final desiredTotal = chromeH + _estimateContentHeight(groups);

    final openAbove = switch (widget.placement) {
      SaAutocompletePlacement.above => true,
      SaAutocompletePlacement.below => false,
      SaAutocompletePlacement.auto =>
        spaceBelow >= desiredTotal
            ? false
            : (spaceAbove >= desiredTotal ? true : spaceAbove > spaceBelow),
    };

    final available = openAbove ? spaceAbove : spaceBelow;
    final listMaxH = math.min(
      widget.maxDropdownHeight,
      math.max(96.0, available - chromeH),
    );
    return (openAbove, listMaxH);
  }

  Widget _buildOverlay(BuildContext context) {
    final t = context.saTokens;
    final groups = _resolvedGroups();
    final flat = _flatten(groups);
    _syncItemKeys(flat.length);
    _measureAnchor();

    final (openAbove, listMaxH) = _resolvePlacement(context, groups);
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );
    final outerRadius = BorderRadius.circular(SaTokens.radiusMd);
    final innerRadius = BorderRadius.circular(SaTokens.radiusMd - 1);

    // Elevate the floating panel using shared overlay tokens.
    final panelBg = t.overlayBg;
    final panelChromeBg = t.isDark
        ? t.surfaceContainerHighest
        : t.surfaceContainerLow;
    final panelBorder = t.overlayBorder;
    final panelDivider = t.isDark
        ? t.onSurface.withValues(alpha: 0.10)
        : t.outlineVariant;
    final panelShadows = t.isDark
        ? <BoxShadow>[
            const BoxShadow(color: Color(0x0FFFFFFF), spreadRadius: 1),
            BoxShadow(
              color: const Color(0xD9000000),
              blurRadius: 42,
              offset: Offset(0, openAbove ? -12 : 18),
            ),
          ]
        : t.overlayShadow;

    var flatIndex = 0;

    return CompositedTransformFollower(
      link: _layerLink,
      showWhenUnlinked: false,
      targetAnchor: openAbove ? Alignment.topLeft : Alignment.bottomLeft,
      followerAnchor: openAbove ? Alignment.bottomLeft : Alignment.topLeft,
      offset: Offset(0, openAbove ? -widget.popupGap : widget.popupGap),
      child: TapRegion(
        groupId: _tapRegionGroup,
        child: Align(
          alignment: openAbove ? Alignment.bottomLeft : Alignment.topLeft,
          child: AnimatedBuilder(
            animation: _panelAnim,
            builder: (context, child) {
              final raw = _panelAnim.value;
              final opacityCurve = reduced
                  ? SaMotion.linear
                  : SaMotion.easeOutCubic;
              final geoCurve = SaMotion.easePanel;
              final opacity = opacityCurve.transform(raw).clamp(0.0, 1.0);
              final geo = reduced ? 1.0 : geoCurve.transform(raw);
              final slideY = reduced
                  ? 0.0
                  : (openAbove ? 6.0 * (1.0 - geo) : -6.0 * (1.0 - geo));
              final scale = reduced ? 1.0 : (0.98 + 0.02 * geo);
              return IgnorePointer(
                ignoring: !_isOpen,
                child: Opacity(
                  opacity: opacity,
                  child: Transform.translate(
                    offset: Offset(0, slideY),
                    child: Transform.scale(
                      scale: scale,
                      alignment: openAbove
                          ? Alignment.bottomLeft
                          : Alignment.topLeft,
                      child: child,
                    ),
                  ),
                ),
              );
            },
            child: Container(
              key: ValueKey<String>(
                openAbove
                    ? 'sa_autocomplete_panel_above'
                    : 'sa_autocomplete_panel_below',
              ),
              width: _anchorWidth > 0 ? _anchorWidth : 360,
              decoration: BoxDecoration(
                color: panelBg,
                borderRadius: outerRadius,
                boxShadow: panelShadows,
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: outerRadius,
                border: Border.all(color: panelBorder),
              ),
              child: ClipRRect(
                borderRadius: innerRadius,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    // Unified compact header (title left, keyboard hint right)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: panelChromeBg,
                        border: Border(bottom: BorderSide(color: panelDivider)),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          Flexible(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                IconTheme(
                                  data: IconThemeData(
                                    color: t.onSurface,
                                    size: 14,
                                  ),
                                  child:
                                      widget.headerIcon ??
                                      SaIcon(
                                        SaIconKind.listFilter,
                                        size: 14,
                                        color: t.onSurface,
                                      ),
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    widget.headerTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textHeightBehavior:
                                        SaTypography.textHeightBehavior,
                                    style: SaTypography.labelMd.copyWith(
                                      color: t.onSurface,
                                      fontWeight: SaTypography.weightSemibold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (widget.headerHint != null) ...<Widget>[
                            const SizedBox(width: 12),
                            Flexible(
                              child: Text(
                                widget.headerHint!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                textHeightBehavior:
                                    SaTypography.textHeightBehavior,
                                style: SaTypography.bodySm.copyWith(
                                  color: t.onSurfaceVariant,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    // Options
                    if (flat.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 20,
                        ),
                        child: Text(
                          widget.emptyText,
                          style: SaTypography.bodySm.copyWith(
                            color: t.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: listMaxH),
                        child: SingleChildScrollView(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              for (
                                var gi = 0;
                                gi < groups.length;
                                gi++
                              ) ...<Widget>[
                                if (gi > 0)
                                  Container(
                                    height: 1,
                                    margin: const EdgeInsets.symmetric(
                                      vertical: 6,
                                      horizontal: 6,
                                    ),
                                    color: t.outlineVariant,
                                  ),
                                if (groups[gi].label != null)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      8,
                                      4,
                                      8,
                                      6,
                                    ),
                                    child: Text(
                                      groups[gi].label!,
                                      textHeightBehavior:
                                          SaTypography.textHeightBehavior,
                                      style: SaTypography.labelSm.copyWith(
                                        color: t.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                for (final item in groups[gi].items)
                                  () {
                                    final idx = flatIndex++;
                                    final active = idx == _activeIndex;
                                    return _AutocompleteRow(
                                      key: _itemKeys[idx],
                                      option: item,
                                      active: active,
                                      onHover: () {
                                        if (_activeIndex != idx) {
                                          setState(() => _activeIndex = idx);
                                        }
                                      },
                                      onTap: () => _acceptOption(item),
                                    );
                                  }(),
                              ],
                            ],
                          ),
                        ),
                      ),
                    // Optional footer hint
                    if (widget.footerHint != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: panelChromeBg,
                          border: Border(top: BorderSide(color: panelDivider)),
                        ),
                        child: Text(
                          widget.footerHint!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.bodySm.copyWith(
                            color: t.onSurfaceVariant,
                            fontSize: 11.5,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final isEmpty = _controller.text.isEmpty;
    final borderColor = _focused
        ? t.primary
        : _hovered
        ? t.outline
        : t.outlineVariant;

    return TapRegion(
      groupId: _tapRegionGroup,
      onTapOutside: (_) {
        if (_isOpen) _closeDropdown();
        if (_focusNode.hasFocus) _focusNode.unfocus();
      },
      child: CompositedTransformTarget(
        link: _layerLink,
        child: OverlayPortal(
          controller: _overlayCtrl,
          overlayChildBuilder: _buildOverlay,
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.hasBoundedWidth) {
                _anchorWidth = constraints.maxWidth;
              }
              return MouseRegion(
                cursor: SystemMouseCursors.text,
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _focusNode.requestFocus();
                    if (!_isOpen) _openDropdown();
                  },
                  child: AnimatedContainer(
                    duration: SaMotion.navRow,
                    curve: SaMotion.linear,
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(
                        SaTokens.radiusDefault,
                      ),
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        SaTokens.radiusDefault,
                      ),
                      border: Border.all(color: borderColor, width: 1.0),
                    ),
                    child: Row(
                      children: <Widget>[
                        IconTheme(
                          data: IconThemeData(
                            color: _focused ? t.onSurface : t.onSurfaceVariant,
                            size: 15,
                          ),
                          child:
                              widget.leading ??
                              const SaIcon(SaIconKind.search, size: 15),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Stack(
                            alignment: Alignment.centerLeft,
                            children: <Widget>[
                              if (isEmpty)
                                IgnorePointer(
                                  child: Text(
                                    widget.hint,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textHeightBehavior:
                                        SaTypography.textHeightBehavior,
                                    style: SaTypography.bodyMd.copyWith(
                                      color: t.outline,
                                    ),
                                  ),
                                ),
                              EditableText(
                                controller: _controller,
                                focusNode: _focusNode,
                                maxLines: 1,
                                style: SaTypography.bodyMd.copyWith(
                                  color: t.onSurface,
                                ),
                                cursorColor: t.primary,
                                backgroundCursorColor:
                                    t.surfaceContainerHighest,
                                selectionColor: t.primary.withValues(
                                  alpha: 0.22,
                                ),
                                onChanged: (v) {
                                  widget.onChanged?.call(v);
                                },
                              ),
                            ],
                          ),
                        ),
                        if (!isEmpty && widget.showClearButton) ...<Widget>[
                          const SizedBox(width: 4),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: _clearInput,
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: SaIcon(
                                  SaIconKind.close,
                                  size: 14,
                                  color: t.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (widget.trailing != null) ...<Widget>[
                          const SizedBox(width: 4),
                          IconTheme(
                            data: IconThemeData(
                              color: t.onSurfaceVariant,
                              size: 15,
                            ),
                            child: widget.trailing!,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AutocompleteRow extends StatelessWidget {
  const _AutocompleteRow({
    required this.option,
    required this.active,
    required this.onHover,
    required this.onTap,
    super.key,
  });

  final SaAutocompleteOption option;
  final bool active;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final activeBg = t.overlaySelectedBg;
    final bg = active ? activeBg : activeBg.withValues(alpha: 0);
    final activeBorder = t.overlaySelectedBorder;
    final border = active ? activeBorder : activeBorder.withValues(alpha: 0);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: SaMotion.navRow,
          curve: SaMotion.linear,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(SaTokens.radiusSm),
            border: Border.all(color: border),
          ),
          child: Row(
            children: <Widget>[
              if (option.icon != null) ...<Widget>[
                if (option.iconInCircle)
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: active
                          ? (t.isDark ? t.surfaceContainerHigh : t.surface)
                          : t.surfaceContainerHigh,
                      shape: BoxShape.circle,
                      border: t.isDark
                          ? Border.all(
                              color: t.onSurface.withValues(alpha: 0.08),
                            )
                          : null,
                    ),
                    alignment: Alignment.center,
                    child: IconTheme(
                      data: IconThemeData(color: t.onSurfaceVariant, size: 14),
                      child: option.icon!,
                    ),
                  )
                else
                  SizedBox(
                    width: 28,
                    child: Center(
                      child: IconTheme(
                        data: IconThemeData(
                          color: active ? t.onSurface : t.onSurfaceVariant,
                          size: 16,
                        ),
                        child: option.icon!,
                      ),
                    ),
                  ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          option.title,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.labelLg.copyWith(
                            color: t.onSurface,
                            fontWeight: SaTypography.weightMedium,
                          ),
                        ),
                        if (option.shouldShowTokenTag)
                          SaQuietTag(
                            label: option.token,
                            variant: SaQuietTagVariant.muted,
                            mono: true,
                          ),
                      ],
                    ),
                    if (option.description != null) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        option.description!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textHeightBehavior: SaTypography.textHeightBehavior,
                        style:
                            (option.monoDescription
                                    ? SaTypography.monoSm
                                    : SaTypography.bodySm)
                                .copyWith(color: t.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
              if (option.trailing != null) ...<Widget>[
                const SizedBox(width: 12),
                option.trailing!,
              ] else if (option.count != null) ...<Widget>[
                const SizedBox(width: 12),
                Text(
                  '${option.count}',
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
    );
  }
}
