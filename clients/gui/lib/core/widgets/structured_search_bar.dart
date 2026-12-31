import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../search/structured_search_query.dart';
import '../theme/app_visual_tokens.dart';
import 'app_icon_button.dart';
import 'completion_popup.dart';
import 'layout_primitives.dart';

/// Text controller that renders inline GitHub Issues–style syntax highlighting
/// for `key:value` qualifiers, `-key:value` negations, and quoted phrases while
/// keeping a strict 1:1 character mapping and IME composing underline intact.
class StructuredQueryEditingController extends TextEditingController {
  StructuredSearchSchema schema;

  StructuredQueryEditingController({required this.schema, super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final baseStyle = style ?? DefaultTextStyle.of(context).style;
    final raw = text;
    if (raw.isEmpty) {
      return TextSpan(style: baseStyle, text: '');
    }

    final tokens = context.visualTokens;
    final parsed = StructuredSearchQuery.parse(raw, schema);

    final composingValid =
        withComposing &&
        value.isComposingRangeValid &&
        !value.composing.isCollapsed;
    final compStart = composingValid
        ? value.composing.start.clamp(0, raw.length)
        : -1;
    final compEnd = composingValid
        ? value.composing.end.clamp(compStart, raw.length)
        : -1;

    final positiveBg = tokens.statusInfoSurface;
    final positiveKeyStyle = baseStyle.copyWith(
      color: tokens.link,
      fontWeight: FontWeight.w400,
      backgroundColor: positiveBg,
    );
    final positiveValStyle = baseStyle.copyWith(
      color: tokens.link,
      fontWeight: FontWeight.w600,
      backgroundColor: positiveBg,
    );
    final positiveIncompleteStyle = baseStyle.copyWith(
      color: tokens.link,
      fontWeight: FontWeight.w600,
    );

    final negatedKeyStyle = baseStyle.copyWith(
      color: tokens.dangerText,
      fontWeight: FontWeight.w400,
      backgroundColor: tokens.dangerSurface,
    );
    final negatedValStyle = baseStyle.copyWith(
      color: tokens.dangerText,
      fontWeight: FontWeight.w600,
      backgroundColor: tokens.dangerSurface,
    );
    final negatedIncompleteStyle = baseStyle.copyWith(
      color: tokens.dangerText,
      fontWeight: FontWeight.w600,
    );
    final negatedTextStyle = baseStyle.copyWith(
      color: tokens.dangerText,
      backgroundColor: tokens.dangerSurface,
    );
    final quotedTextStyle = baseStyle.copyWith(backgroundColor: tokens.active);

    final children = <InlineSpan>[];

    void emitSlice(int start, int end, TextStyle sliceStyle) {
      if (start >= end) return;
      if (!composingValid || end <= compStart || start >= compEnd) {
        children.add(
          TextSpan(text: raw.substring(start, end), style: sliceStyle),
        );
        return;
      }
      if (start < compStart) {
        children.add(
          TextSpan(text: raw.substring(start, compStart), style: sliceStyle),
        );
      }
      final midStart = start > compStart ? start : compStart;
      final midEnd = end < compEnd ? end : compEnd;
      if (midStart < midEnd) {
        children.add(
          TextSpan(
            text: raw.substring(midStart, midEnd),
            style: sliceStyle.copyWith(decoration: TextDecoration.underline),
          ),
        );
      }
      if (compEnd < end) {
        children.add(
          TextSpan(text: raw.substring(compEnd, end), style: sliceStyle),
        );
      }
    }

    var cursor = 0;
    for (final token in parsed.tokens) {
      if (token.start > cursor) {
        emitSlice(cursor, token.start, baseStyle);
      }
      if (token.kind == StructuredTokenKind.qualifier &&
          token.colonIndex != null) {
        final keyEnd = (token.colonIndex! + 1).clamp(token.start, token.end);
        if (token.hasValue) {
          emitSlice(
            token.start,
            keyEnd,
            token.negated ? negatedKeyStyle : positiveKeyStyle,
          );
          emitSlice(
            keyEnd,
            token.end,
            token.negated ? negatedValStyle : positiveValStyle,
          );
        } else {
          emitSlice(
            token.start,
            token.end,
            token.negated ? negatedIncompleteStyle : positiveIncompleteStyle,
          );
        }
      } else if (token.negated && token.term.isNotEmpty) {
        emitSlice(token.start, token.end, negatedTextStyle);
      } else if (token.isQuoted) {
        emitSlice(token.start, token.end, quotedTextStyle);
      } else {
        emitSlice(token.start, token.end, baseStyle);
      }
      cursor = token.end;
    }

    if (cursor < raw.length) {
      emitSlice(cursor, raw.length, baseStyle);
    }

    return TextSpan(style: baseStyle, children: children);
  }
}

IconData defaultStructuredQualifierIcon(String qualifierKey) =>
    switch (qualifierKey) {
      'type' || 'kind' => LucideIcons.layers,
      'project' || 'repo' => LucideIcons.folderGit2,
      'role' => LucideIcons.user,
      'is' => LucideIcons.sparkles,
      'has' => LucideIcons.link,
      'plan' => LucideIcons.listChecks,
      'ticket' => LucideIcons.ticket,
      'status' || 'phase' => LucideIcons.circleDot,
      'scope' => LucideIcons.folder,
      'target' => LucideIcons.wrench,
      'trust' => LucideIcons.shieldAlert,
      'horizon' => LucideIcons.clock,
      'bind' => LucideIcons.sparkles,
      'capability' => LucideIcons.cpu,
      'transport' => LucideIcons.plug,
      'access' => LucideIcons.shieldAlert,
      'source' => LucideIcons.inbox,
      'install' => LucideIcons.plug,
      'owner' => LucideIcons.user,
      'branch' => LucideIcons.gitBranch,
      'collaboration' => LucideIcons.users,
      'provider' => LucideIcons.cloud,
      'worker' || 'executor' || 'agent' => LucideIcons.cpu,
      'skill' => LucideIcons.sparkles,
      'mcp' => LucideIcons.plug,
      'satisfies' => LucideIcons.award,
      'event' => LucideIcons.webhook,
      _ => LucideIcons.slidersHorizontal,
    };

/// Reusable GitHub Issues–style structured search and filter bar with inline
/// qualifier syntax highlighting, anchored `FPortal` autocomplete, keyboard
/// navigation, and synchronized editable/removable qualifier pills.
class StructuredSearchBar extends StatefulWidget {
  final String query;
  final StructuredSearchSchema schema;
  final StructuredSearchFacets facets;
  final ValueChanged<String> onQueryChanged;
  final String hint;
  final Key? fieldKey;
  final Key? clearButtonKey;
  final Key? filterToggleKey;
  final Key? suggestionsKey;
  final Key? activeFiltersKey;
  final String suggestionKeyPrefix;
  final String chipKeyPrefix;
  final FocusNode? focusNode;
  final String? shortcutHint;
  final Widget Function(
    BuildContext context,
    StructuredSuggestion item,
    bool highlighted,
  )?
  suggestionLeadingBuilder;
  final IconData Function(String qualifierKey)? qualifierIconBuilder;
  final bool showActiveChips;
  final double maxPopoverHeight;

  const StructuredSearchBar({
    super.key,
    required this.query,
    required this.schema,
    required this.facets,
    required this.onQueryChanged,
    this.hint = '搜索或输入筛选条件…',
    this.fieldKey,
    this.clearButtonKey,
    this.filterToggleKey,
    this.suggestionsKey,
    this.activeFiltersKey,
    this.suggestionKeyPrefix = 'structuredSearch.suggestion',
    this.chipKeyPrefix = 'structuredSearch.chip',
    this.focusNode,
    this.shortcutHint,
    this.suggestionLeadingBuilder,
    this.qualifierIconBuilder,
    this.showActiveChips = true,
    this.maxPopoverHeight = 310,
  });

  @override
  State<StructuredSearchBar> createState() => _StructuredSearchBarState();
}

class _StructuredSearchBarState extends State<StructuredSearchBar> {
  late final StructuredQueryEditingController _controller;
  FocusNode? _ownedFocusNode;
  FocusNode? _boundFocusNode;
  FocusOnKeyEventCallback? _prevExternalOnKeyEvent;

  final OverlayPortalController _portalController = OverlayPortalController();
  final LayerLink _portalLink = LayerLink();
  final ScrollController _popupScrollController = ScrollController();
  double _anchorWidth = 280;
  double _anchorTop = 0;
  double _anchorBottom = 0;
  final Object _tapGroupId = Object();
  final Map<String, GlobalKey> _itemKeys = {};

  StructuredSuggestionState _suggestionState = StructuredSuggestionState.empty;
  int _selectedIndex = 0;
  bool _hasKeyboardSelection = false;
  bool _pendingPopupScroll = false;
  String _lastKnownText = '';
  TextSelection _lastKnownSelection = const TextSelection.collapsed(offset: 0);
  bool _suppressSync = false;

  FocusNode get _focusNode => _boundFocusNode!;

  @override
  void initState() {
    super.initState();
    _controller = StructuredQueryEditingController(
      schema: widget.schema,
      text: widget.query,
    );
    _lastKnownText = widget.query;
    _lastKnownSelection = _controller.selection;
    _bindFocusNode(widget.focusNode);
    _controller.addListener(_handleControllerChange);
  }

  void _bindFocusNode(FocusNode? external) {
    if (external != null) {
      _boundFocusNode = external;
      _prevExternalOnKeyEvent = external.onKeyEvent;
      external.onKeyEvent = _chainedKeyEvent;
      external.addListener(_handleFocusChange);
    } else {
      final owned = FocusNode(
        debugLabel: 'StructuredSearchBar',
        onKeyEvent: _handleKeyEvent,
      );
      _ownedFocusNode = owned;
      _boundFocusNode = owned;
      _prevExternalOnKeyEvent = null;
      owned.addListener(_handleFocusChange);
    }
  }

  void _unbindFocusNode() {
    final bound = _boundFocusNode;
    if (bound == null) return;
    bound.removeListener(_handleFocusChange);
    if (bound == _ownedFocusNode) {
      _ownedFocusNode?.dispose();
      _ownedFocusNode = null;
    } else {
      bound.onKeyEvent = _prevExternalOnKeyEvent;
    }
    _boundFocusNode = null;
    _prevExternalOnKeyEvent = null;
  }

  KeyEventResult _chainedKeyEvent(FocusNode node, KeyEvent event) {
    final handled = _handleKeyEvent(node, event);
    if (handled == KeyEventResult.handled) return handled;
    final prev = _prevExternalOnKeyEvent;
    if (prev != null) return prev(node, event);
    return KeyEventResult.ignored;
  }

  @override
  void didUpdateWidget(covariant StructuredSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      _unbindFocusNode();
      _bindFocusNode(widget.focusNode);
    }
    if (oldWidget.schema != widget.schema) {
      _controller.schema = widget.schema;
    }
    if (oldWidget.facets != widget.facets && _portalController.isShowing) {
      _refreshSuggestions(resetSelection: false);
    }
    if (widget.query != _controller.text) {
      _suppressSync = true;
      _controller.value = TextEditingValue(
        text: widget.query,
        selection: TextSelection.collapsed(offset: widget.query.length),
      );
      _lastKnownText = widget.query;
      _lastKnownSelection = _controller.selection;
      _suppressSync = false;
      if (widget.query.isEmpty) {
        _closePopover();
      } else if (_portalController.isShowing) {
        _refreshSuggestions(resetSelection: true);
      }
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChange);
    _unbindFocusNode();
    _controller.dispose();
    _popupScrollController.dispose();
    super.dispose();
  }

  int _currentCaretOffset() {
    final sel = _controller.selection;
    if (!sel.isValid) return _controller.text.length;
    return sel.extentOffset.clamp(0, _controller.text.length);
  }

  StructuredSuggestionState _computeCurrentSuggestions() =>
      computeStructuredSuggestions(
        _controller.text,
        _currentCaretOffset(),
        widget.schema,
        widget.facets,
      );

  void _openPopover({bool hasKeyboardSelection = false}) {
    final next = _computeCurrentSuggestions();
    if (next.isEmpty) {
      _closePopover();
      return;
    }
    setState(() {
      _suggestionState = next;
      _selectedIndex = 0;
      _hasKeyboardSelection = hasKeyboardSelection;
    });
    if (!_portalController.isShowing) {
      _portalController.show();
    }
    _scrollSelectedIntoView();
  }

  void _closePopover() {
    if (_portalController.isShowing) {
      _portalController.hide();
    }
    if (_suggestionState.isNotEmpty || _hasKeyboardSelection) {
      setState(() {
        _suggestionState = StructuredSuggestionState.empty;
        _selectedIndex = 0;
        _hasKeyboardSelection = false;
      });
    }
  }

  void _refreshSuggestions({required bool resetSelection}) {
    final next = _computeCurrentSuggestions();
    if (next.isEmpty) {
      _closePopover();
      return;
    }
    setState(() {
      _suggestionState = next;
      if (resetSelection) {
        _selectedIndex = 0;
        _hasKeyboardSelection = false;
      } else {
        _selectedIndex = _selectedIndex.clamp(0, next.items.length - 1);
      }
    });
    if (!_portalController.isShowing) {
      _portalController.show();
    }
    if (resetSelection) {
      _scrollSelectedIntoView();
    }
  }

  void _handleFocusChange() {
    if (!_focusNode.hasFocus) {
      _closePopover();
    }
  }

  void _handleControllerChange() {
    if (_suppressSync) return;
    final newText = _controller.text;
    final newSelection = _controller.selection;
    final textChanged = newText != _lastKnownText;
    final prevText = _lastKnownText;
    final selectionChanged = newSelection != _lastKnownSelection;
    _lastKnownText = newText;
    _lastKnownSelection = newSelection;

    if (textChanged) {
      widget.onQueryChanged(newText);
      if (prevText.isNotEmpty && newText.isEmpty) {
        _closePopover();
        return;
      }
      final next = _computeCurrentSuggestions();
      if (next.isNotEmpty && _focusNode.hasFocus) {
        setState(() {
          _suggestionState = next;
          _selectedIndex = 0;
          _hasKeyboardSelection = false;
        });
        if (!_portalController.isShowing) {
          _portalController.show();
        }
      } else {
        _closePopover();
      }
      return;
    }

    if (selectionChanged && _portalController.isShowing) {
      _refreshSuggestions(resetSelection: true);
    }
  }

  void _handleFieldTap() {
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
    _openPopover();
  }

  void _handleFilterToggle() {
    if (_portalController.isShowing) {
      _closePopover();
      return;
    }
    final text = _controller.text;
    var caret = _currentCaretOffset();
    if (text.isNotEmpty) {
      final parsed = StructuredSearchQuery.parse(text, widget.schema);
      var inQualifier = false;
      for (final t in parsed.tokens) {
        if (t.kind == StructuredTokenKind.qualifier &&
            t.start <= caret &&
            caret <= t.end) {
          inQualifier = true;
          break;
        }
      }
      if (!inQualifier && !text.endsWith(' ')) {
        _suppressSync = true;
        final nextText = '$text ';
        _controller.value = TextEditingValue(
          text: nextText,
          selection: TextSelection.collapsed(offset: nextText.length),
        );
        _lastKnownText = nextText;
        _lastKnownSelection = _controller.selection;
        _suppressSync = false;
        widget.onQueryChanged(nextText);
      } else if (caret < 0 || caret > text.length) {
        caret = text.length;
        _suppressSync = true;
        _controller.selection = TextSelection.collapsed(offset: caret);
        _lastKnownSelection = _controller.selection;
        _suppressSync = false;
      }
    }
    _focusNode.requestFocus();
    _openPopover();
  }

  void _handleClearAll() {
    _suppressSync = true;
    _controller.value = TextEditingValue.empty;
    _lastKnownText = '';
    _lastKnownSelection = _controller.selection;
    _suppressSync = false;
    widget.onQueryChanged('');
    _closePopover();
  }

  void _applySuggestion(StructuredSuggestion item) {
    final next = applyStructuredSuggestion(
      _controller.text,
      _suggestionState,
      item,
      widget.schema,
    );
    _suppressSync = true;
    _controller.value = TextEditingValue(
      text: next.text,
      selection: TextSelection.collapsed(offset: next.cursorOffset),
    );
    _lastKnownText = next.text;
    _lastKnownSelection = _controller.selection;
    _suppressSync = false;
    widget.onQueryChanged(next.text);

    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }

    if (item.closeAfterApply) {
      _closePopover();
    } else {
      _refreshSuggestions(resetSelection: true);
    }
  }

  void _removeToken(StructuredQueryToken token) {
    final nextText = removeStructuredToken(_controller.text, token);
    _suppressSync = true;
    _controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
    _lastKnownText = nextText;
    _lastKnownSelection = _controller.selection;
    _suppressSync = false;
    widget.onQueryChanged(nextText);
    if (_portalController.isShowing) {
      if (nextText.isEmpty) {
        _closePopover();
      } else {
        _refreshSuggestions(resetSelection: true);
      }
    }
  }

  void _editToken(StructuredQueryToken token) {
    _focusNode.requestFocus();
    _suppressSync = true;
    _controller.selection = TextSelection.collapsed(offset: token.end);
    _lastKnownSelection = _controller.selection;
    _suppressSync = false;
    _openPopover();
  }

  GlobalKey _keyForSuggestion(String id) =>
      _itemKeys.putIfAbsent(id, () => GlobalKey());

  void _scrollSelectedIntoView() {
    if (_pendingPopupScroll) return;
    _pendingPopupScroll = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingPopupScroll = false;
      if (!mounted ||
          !_portalController.isShowing ||
          _suggestionState.isEmpty) {
        return;
      }
      final idx = _selectedIndex.clamp(0, _suggestionState.items.length - 1);
      final key = _itemKeys[_suggestionState.items[idx].id];
      scrollCompletionItemIntoView(
        scrollController: _popupScrollController,
        selectedIndex: idx,
        itemCount: _suggestionState.items.length,
        itemContext: key?.currentContext,
      );
    });
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final composing = _controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    final logicalKey = event.logicalKey;
    if (_portalController.isShowing && _suggestionState.isNotEmpty) {
      final count = _suggestionState.items.length;
      if (logicalKey == LogicalKeyboardKey.arrowDown) {
        setState(() {
          _selectedIndex = (_selectedIndex + 1) % count;
          _hasKeyboardSelection = true;
        });
        _scrollSelectedIntoView();
        return KeyEventResult.handled;
      }
      if (logicalKey == LogicalKeyboardKey.arrowUp) {
        setState(() {
          _selectedIndex = (_selectedIndex - 1 + count) % count;
          _hasKeyboardSelection = true;
        });
        _scrollSelectedIntoView();
        return KeyEventResult.handled;
      }
      if (logicalKey == LogicalKeyboardKey.tab) {
        _applySuggestion(_suggestionState.items[_selectedIndex]);
        return KeyEventResult.handled;
      }
      if (logicalKey == LogicalKeyboardKey.enter ||
          logicalKey == LogicalKeyboardKey.numpadEnter) {
        if (_suggestionState.mode == StructuredSuggestionMode.qualifierValues ||
            _hasKeyboardSelection) {
          _applySuggestion(_suggestionState.items[_selectedIndex]);
        } else {
          _closePopover();
        }
        return KeyEventResult.handled;
      }
      if (logicalKey == LogicalKeyboardKey.escape) {
        _closePopover();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (logicalKey == LogicalKeyboardKey.arrowDown) {
      final next = _computeCurrentSuggestions();
      if (next.isNotEmpty) {
        _openPopover(hasKeyboardSelection: true);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  IconData _iconForQualifier(String key) {
    final builder = widget.qualifierIconBuilder;
    if (builder != null) return builder(key);
    return defaultStructuredQualifierIcon(key);
  }

  Widget _buildSuggestionRow(
    BuildContext context,
    StructuredSuggestion item,
    bool highlighted,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final customLeadingBuilder = widget.suggestionLeadingBuilder;
    final leading = customLeadingBuilder != null
        ? customLeadingBuilder(context, item, highlighted)
        : Icon(
            _iconForQualifier(item.qualifierKey),
            size: 13.5,
            color: item.negated
                ? tokens.dangerText
                : (highlighted ? theme.colors.primary : tokens.textSecondary),
          );

    return KeyedSubtree(
      key: _keyForSuggestion(item.id),
      child: CompletionPopupRow(
        itemKey: Key('${widget.suggestionKeyPrefix}.${item.id}'),
        selected: highlighted,
        onTap: () => _applySuggestion(item),
        child: Row(
          children: [
            SizedBox(width: 18, child: Center(child: leading)),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 12,
                            fontWeight: item.selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: item.selected
                                ? theme.colors.primary
                                : tokens.textPrimary,
                          ),
                        ),
                      ),
                      if (item.syntaxBadge != null) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: item.negated
                                ? tokens.dangerSurface
                                : tokens.softCard,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radius2xs,
                            ),
                          ),
                          child: Text(
                            item.syntaxBadge!,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 10.5,
                              color: item.negated
                                  ? tokens.dangerText
                                  : tokens.textTertiary,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (item.subtitle != null &&
                      item.subtitle!.trim().isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      item.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 10.5,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (item.selected) ...[
              const SizedBox(width: 6),
              Icon(LucideIcons.check, size: 13, color: theme.colors.primary),
            ],
            if (item.count != null) ...[
              const SizedBox(width: 6),
              Text(
                '${item.count}',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: tokens.textTertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSuggestionPopover(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final state = _suggestionState;
    if (state.isEmpty) return const SizedBox.shrink();

    final activeKey = state.activeQualifierKey;
    final String headerTitle;
    final IconData headerIcon;
    if (state.mode == StructuredSuggestionMode.qualifierValues &&
        activeKey != null) {
      final spec = widget.schema.specForKey(activeKey);
      final label = spec?.label ?? activeKey;
      final prefix = state.negated ? '-' : '';
      headerIcon = _iconForQualifier(activeKey);
      headerTitle = '选择$label · $prefix$activeKey:';
    } else if (state.negated) {
      headerIcon = LucideIcons.slidersHorizontal;
      headerTitle = '排除条件 (-)';
    } else {
      headerIcon = LucideIcons.slidersHorizontal;
      headerTitle = '筛选条件';
    }

    final qualifierItems = <int>[];
    final quickItems = <int>[];
    for (var i = 0; i < state.items.length; i++) {
      if (state.items[i].kind == StructuredSuggestionKind.quickFilter) {
        quickItems.add(i);
      } else {
        qualifierItems.add(i);
      }
    }
    final showSectionHeaders =
        qualifierItems.isNotEmpty && quickItems.isNotEmpty;

    return TapRegion(
      groupId: _tapGroupId,
      child: CompletionPopupSurface(
        containerKey: widget.suggestionsKey,
        borderRadius: AppVisualTokens.radiusMd,
        header: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 8, 6),
          child: Row(
            children: [
              Icon(
                headerIcon,
                size: 12.5,
                color: state.negated ? tokens.dangerText : theme.colors.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              if (_controller.text.isNotEmpty)
                CompactInteractiveChip(
                  key: const Key('structuredSearch.popoverClearAll'),
                  borderRadius: BorderRadius.circular(
                    AppVisualTokens.radius2xs,
                  ),
                  semanticLabel: '清空',
                  onTap: _handleClearAll,
                  builder: (context, hovered, _) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: hovered ? tokens.hover : Colors.transparent,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radius2xs,
                      ),
                    ),
                    child: Text(
                      '清空',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        body: Flexible(
          child: SingleChildScrollView(
            controller: _popupScrollController,
            padding: const EdgeInsets.all(4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showSectionHeaders)
                  const CompletionPopupSectionHeader(label: '筛选条件'),
                for (final idx in qualifierItems)
                  _buildSuggestionRow(
                    context,
                    state.items[idx],
                    idx == _selectedIndex,
                  ),
                if (showSectionHeaders)
                  const CompletionPopupSectionHeader(
                    label: '快捷筛选',
                    showTopDivider: true,
                  ),
                for (final idx in quickItems)
                  _buildSuggestionRow(
                    context,
                    state.items[idx],
                    idx == _selectedIndex,
                  ),
              ],
            ),
          ),
        ),
        footer: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            '↑↓ 选择 · Tab / Enter 补全 · - 排除 · Esc 关闭',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.typography.body.xs.copyWith(
              fontSize: 10.5,
              color: tokens.textTertiary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveQualifierChip(
    BuildContext context,
    StructuredQueryToken token,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final qualKey = token.qualifierKey;
    final spec = qualKey != null ? widget.schema.specForKey(qualKey) : null;
    final prefix = token.negated ? '排除 ' : '';
    final keyLabel = spec?.label ?? token.canonicalKeyName;
    final formatter = spec?.displayValueFormatter;
    final displayValue = formatter != null
        ? token.values.map(formatter).join(', ')
        : token.values.join(', ');
    final chipBg = token.negated
        ? tokens.dangerSurface
        : tokens.statusInfoSurface;
    final textColor = token.negated ? tokens.dangerText : tokens.link;

    return Material(
      type: MaterialType.transparency,
      child: Container(
        key: Key('${widget.chipKeyPrefix}.${token.rawText}'),
        decoration: BoxDecoration(
          color: chipBg,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
          border: Border.all(
            color: token.negated ? tokens.alertBorder : tokens.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CompactInteractiveChip(
              key: Key('${widget.chipKeyPrefix}.${token.rawText}.edit'),
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(AppVisualTokens.radiusFull),
              ),
              semanticLabel: '编辑筛选 $prefix$keyLabel: $displayValue',
              onTap: () => _editToken(token),
              builder: (context, hovered, _) => Container(
                constraints: const BoxConstraints(
                  minWidth: AppVisualTokens.minTargetSize,
                  minHeight: AppVisualTokens.minTargetSize,
                ),
                alignment: Alignment.center,
                padding: const EdgeInsets.fromLTRB(8, 0, 4, 0),
                decoration: BoxDecoration(
                  color: hovered ? tokens.hover : Colors.transparent,
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(AppVisualTokens.radiusFull),
                  ),
                ),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$prefix$keyLabel: ',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w400,
                          color: textColor,
                        ),
                      ),
                      TextSpan(
                        text: displayValue,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: textColor,
                        ),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            AppIconButton.compact(
              key: Key('${widget.chipKeyPrefix}.${token.rawText}.remove'),
              semanticLabel: '移除筛选 $prefix$keyLabel: $displayValue',
              showTooltip: false,
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(AppVisualTokens.radiusFull),
              ),
              padding: const EdgeInsets.fromLTRB(2, 0, 7, 0),
              onPress: () => _removeToken(token),
              child: Icon(LucideIcons.x, size: 10, color: textColor),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final parsed = StructuredSearchQuery.parse(_controller.text, widget.schema);
    final activeQualifiers = parsed.activeQualifiers;
    final shortcutHint = widget.shortcutHint;

    return CompositedTransformTarget(
      link: _portalLink,
      child: OverlayPortal(
        controller: _portalController,
        overlayChildBuilder: (overlayCtx) {
          final ro = context.findRenderObject();
          if (ro is RenderBox && ro.hasSize) {
            final pos = ro.localToGlobal(Offset.zero);
            _anchorWidth = ro.size.width;
            _anchorTop = pos.dy;
            _anchorBottom = pos.dy + ro.size.height;
          }
          final mediaH = MediaQuery.sizeOf(overlayCtx).height;
          final spaceBelow = (mediaH - _anchorBottom - 18).clamp(0.0, mediaH);
          final spaceAbove = (_anchorTop - 18).clamp(0.0, mediaH);
          final openAbove =
              spaceBelow < widget.maxPopoverHeight && spaceAbove > spaceBelow;
          final maxH = (openAbove ? spaceAbove : spaceBelow).clamp(
            96.0,
            widget.maxPopoverHeight,
          );
          return CompositedTransformFollower(
            link: _portalLink,
            showWhenUnlinked: false,
            targetAnchor: openAbove ? Alignment.topLeft : Alignment.bottomLeft,
            followerAnchor: openAbove
                ? Alignment.bottomLeft
                : Alignment.topLeft,
            offset: Offset(0, openAbove ? -6 : 6),
            child: Align(
              alignment: openAbove ? Alignment.bottomLeft : Alignment.topLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: _anchorWidth,
                  maxWidth: _anchorWidth,
                  maxHeight: maxH,
                ),
                child: _buildSuggestionPopover(overlayCtx),
              ),
            ),
          );
        },
        child: TapRegion(
          groupId: _tapGroupId,
          onTapOutside: (_) => _closePopover(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                label: widget.hint.trim().isNotEmpty ? widget.hint : '搜索与筛选',
                child: SaTextField(
                  key: widget.fieldKey,
                  focusNode: _focusNode,
                  groupId: _tapGroupId,
                  controller: _controller,
                  hint: widget.hint,
                  onTap: _handleFieldTap,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  leading: Icon(
                    LucideIcons.search,
                    size: 14,
                    color: parsed.hasActiveFilters
                        ? theme.colors.primary
                        : theme.colors.mutedForeground,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_controller.text.isNotEmpty)
                        AppIconButton.compact(
                          key: widget.clearButtonKey,
                          semanticLabel: '清空搜索与筛选',
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          padding: const EdgeInsets.all(5),
                          onPress: _handleClearAll,
                          child: Icon(
                            LucideIcons.x,
                            size: 13,
                            color: theme.colors.mutedForeground,
                          ),
                        )
                      else if (shortcutHint != null && shortcutHint.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(right: 2),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.hover,
                              borderRadius: BorderRadius.circular(
                                AppVisualTokens.radius2xs,
                              ),
                              border: Border.all(color: tokens.borderSubtle),
                            ),
                            child: Text(
                              shortcutHint,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 10,
                                color: theme.colors.mutedForeground,
                                height: 1.1,
                              ),
                            ),
                          ),
                        ),
                      AppIconButton.compact(
                        key: widget.filterToggleKey,
                        semanticLabel: '筛选条件',
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        padding: const EdgeInsets.all(5),
                        onPress: _handleFilterToggle,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Icon(
                              LucideIcons.slidersHorizontal,
                              size: 13,
                              color:
                                  _portalController.isShowing ||
                                      activeQualifiers.isNotEmpty
                                  ? theme.colors.primary
                                  : theme.colors.mutedForeground,
                            ),
                            if (activeQualifiers.isNotEmpty)
                              Positioned(
                                right: -2,
                                top: -2,
                                child: Container(
                                  width: 5,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    color: theme.colors.primary,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.showActiveChips && activeQualifiers.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  key: widget.activeFiltersKey,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final token in activeQualifiers)
                      _buildActiveQualifierChip(context, token),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
