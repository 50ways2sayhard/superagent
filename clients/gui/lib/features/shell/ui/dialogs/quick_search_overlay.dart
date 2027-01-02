import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/board_shortcut_isolation_scope.dart';
import '../../../../core/widgets/completion_popup.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/shortcut_keycap.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../tickets/state/artifact_search_query.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../state/quick_search_results.dart';
import '../../state/shell_layout_cubit.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Non-destructive modal quick-search overlay aggregating executable commands,
/// tickets, plans, and deliverables across the shell without resetting active
/// view state.
class QuickSearchOverlay extends StatefulWidget {
  final VoidCallback onDismiss;
  final ValueChanged<TicketSummary> onSelectTicket;
  final ValueChanged<PlanSummary> onSelectPlan;
  final ValueChanged<DeliverableView> onSelectDeliverable;
  final ValueChanged<String> onApplyToWorkSearch;
  final List<QuickSearchCommand> commands;
  final ValueChanged<QuickSearchCommand>? onExecuteCommand;

  const QuickSearchOverlay({
    super.key,
    required this.onDismiss,
    required this.onSelectTicket,
    required this.onSelectPlan,
    required this.onSelectDeliverable,
    required this.onApplyToWorkSearch,
    this.commands = const [],
    this.onExecuteCommand,
  });

  @override
  State<QuickSearchOverlay> createState() => _QuickSearchOverlayState();
}

class _QuickSearchOverlayState extends State<QuickSearchOverlay> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _inputFocusNode = FocusNode(
    debugLabel: 'shell.quickSearch.input',
    onKeyEvent: _handleInputKeyEvent,
  );
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  final Object _archiveViewOwner = Object();
  TicketBoardCubit? _boardCubit;
  TicketDetailBloc? _detailBloc;
  bool _archiveOwnerActive = false;
  bool _hasDispatchedRemoteSearch = false;

  String _query = '';
  final ValueNotifier<int> _selectedIndexNotifier = ValueNotifier<int>(0);
  int _scrollRequestSeq = 0;
  List<QuickSearchItem> _currentItems = const [];

  String? _cachedQuery;
  String? _cachedActiveWorkLabel;
  List<TicketSummary>? _cachedTickets;
  List<PlanSummary>? _cachedPlans;
  List<DeliverableView>? _cachedDeliverables;
  List<DeliverableView>? _cachedRemoteDeliverables;
  List<QuickSearchCommand>? _cachedCommands;
  List<QuickSearchItem>? _cachedItems;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _inputFocusNode.canRequestFocus) {
        _inputFocusNode.requestFocus();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextBoard = context.read<TicketBoardCubit?>();
    if (!identical(_boardCubit, nextBoard)) {
      if (_archiveOwnerActive) {
        _boardCubit?.setArchiveViewActive(false, owner: _archiveViewOwner);
        nextBoard?.setArchiveViewActive(true, owner: _archiveViewOwner);
      }
      _boardCubit = nextBoard;
    }
    _detailBloc = context.read<TicketDetailBloc?>();
  }

  void _setArchiveSearchActive(bool active) {
    if (_archiveOwnerActive == active) return;
    _archiveOwnerActive = active;
    _boardCubit?.setArchiveViewActive(active, owner: _archiveViewOwner);
  }

  void _syncRemoteDeliverableSearch(
    String rawQuery, {
    bool immediate = false,
    bool force = false,
  }) {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty || trimmed.startsWith('>')) {
      if (_hasDispatchedRemoteSearch) {
        _hasDispatchedRemoteSearch = false;
        _detailBloc?.add(const DeliverableSearchCleared());
      }
      return;
    }
    final parsed = parseArtifactSearchQuery(trimmed);
    final remoteQuery = extractDeliverableRemoteSearchQuery(parsed);
    if (remoteQuery == null) {
      if (_hasDispatchedRemoteSearch) {
        _hasDispatchedRemoteSearch = false;
        _detailBloc?.add(const DeliverableSearchCleared());
      }
      return;
    }
    _hasDispatchedRemoteSearch = true;
    _detailBloc?.add(
      DeliverableSearchChanged(
        query: remoteQuery,
        immediate: immediate,
        force: force,
      ),
    );
  }

  @override
  void dispose() {
    if (_hasDispatchedRemoteSearch) {
      _hasDispatchedRemoteSearch = false;
      _detailBloc?.add(const DeliverableSearchCleared());
    }
    _setArchiveSearchActive(false);
    _selectedIndexNotifier.dispose();
    _controller.dispose();
    _scrollController.dispose();
    _inputFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleInputKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      widget.onDismiss();
      return KeyEventResult.handled;
    }
    if (_currentItems.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      final current = _selectedIndexNotifier.value.clamp(
        0,
        _currentItems.length - 1,
      );
      _selectedIndexNotifier.value = (current + 1) % _currentItems.length;
      _scrollSelectedIntoView();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      final current = _selectedIndexNotifier.value.clamp(
        0,
        _currentItems.length - 1,
      );
      _selectedIndexNotifier.value =
          (current - 1 + _currentItems.length) % _currentItems.length;
      _scrollSelectedIntoView();
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        event is KeyDownEvent) {
      final hasModifier =
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed ||
          HardwareKeyboard.instance.isAltPressed ||
          HardwareKeyboard.instance.isShiftPressed;
      if (!hasModifier) {
        final idx = _selectedIndexNotifier.value.clamp(
          0,
          _currentItems.length - 1,
        );
        _activateItem(_currentItems[idx]);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _scrollSelectedIntoView() {
    final seq = ++_scrollRequestSeq;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || seq != _scrollRequestSeq || _currentItems.isEmpty) return;
      final idx = _selectedIndexNotifier.value.clamp(
        0,
        _currentItems.length - 1,
      );
      final key = _itemKeys[_currentItems[idx].id];
      scrollCompletionItemIntoView(
        scrollController: _scrollController,
        selectedIndex: idx,
        itemCount: _currentItems.length,
        itemContext: key?.currentContext,
        edgePadding: 6.0,
      );
    });
  }

  void _activateItem(QuickSearchItem item) {
    switch (item.kind) {
      case QuickSearchResultKind.command:
        final command = item.command;
        if (command != null) {
          widget.onExecuteCommand?.call(command);
        }
      case QuickSearchResultKind.ticket:
        final ticket = item.ticket;
        if (ticket != null) widget.onSelectTicket(ticket);
      case QuickSearchResultKind.plan:
        final plan = item.plan;
        if (plan != null) widget.onSelectPlan(plan);
      case QuickSearchResultKind.deliverable:
        final deliverable = item.deliverable;
        if (deliverable != null) widget.onSelectDeliverable(deliverable);
      case QuickSearchResultKind.applyToWork:
        widget.onApplyToWorkSearch(_query.trim());
    }
  }

  String _activeWorkLabel({
    required NavSection? section,
    required String? boardViewMode,
  }) {
    if (section == NavSection.artifacts) {
      return '产物';
    }
    if (section == NavSection.plans) {
      return '计划';
    }
    if (boardViewMode == null) return '任务';
    return switch (boardViewMode) {
      'plans' => '计划',
      'artifacts' => '产物',
      'list' => '列表',
      'deps' => '计划',
      _ => '看板',
    };
  }

  List<QuickSearchItem> _resolveItems({
    required String query,
    required String activeWorkLabel,
    required List<TicketSummary> tickets,
    required List<PlanSummary> plans,
    required List<DeliverableView> deliverables,
    required List<DeliverableView> remoteDeliverables,
    required List<QuickSearchCommand> commands,
  }) {
    final cached = _cachedItems;
    if (cached != null &&
        _cachedQuery == query &&
        _cachedActiveWorkLabel == activeWorkLabel &&
        identical(_cachedTickets, tickets) &&
        identical(_cachedPlans, plans) &&
        identical(_cachedDeliverables, deliverables) &&
        (identical(_cachedRemoteDeliverables, remoteDeliverables) ||
            listEquals(_cachedRemoteDeliverables, remoteDeliverables)) &&
        (identical(_cachedCommands, commands) ||
            listEquals(_cachedCommands, commands))) {
      return cached;
    }
    final computed = buildQuickSearchItems(
      query: query,
      tickets: tickets,
      plans: plans,
      deliverables: deliverables,
      remoteDeliverables: remoteDeliverables,
      commands: commands,
      activeWorkTargetLabel: activeWorkLabel,
    );
    _cachedQuery = query;
    _cachedActiveWorkLabel = activeWorkLabel;
    _cachedTickets = tickets;
    _cachedPlans = plans;
    _cachedDeliverables = deliverables;
    _cachedRemoteDeliverables = remoteDeliverables;
    _cachedCommands = commands;
    _cachedItems = computed;
    return computed;
  }

  Key _keyForItem(QuickSearchItem item) {
    return switch (item.kind) {
      QuickSearchResultKind.command => Key(
        'shell.quickSearch.item.command.${item.command!.id.key}',
      ),
      QuickSearchResultKind.ticket => Key(
        'shell.quickSearch.item.ticket.${item.ticket!.id}',
      ),
      QuickSearchResultKind.plan => Key(
        'shell.quickSearch.item.plan.${item.plan!.id}',
      ),
      QuickSearchResultKind.deliverable => Key(
        'shell.quickSearch.item.deliverable.${item.deliverable!.reportId}',
      ),
      QuickSearchResultKind.applyToWork => const Key(
        'shell.quickSearch.applyToWork',
      ),
    };
  }

  IconData _iconForCommand(QuickSearchCommand command) {
    return switch (command.id) {
      QuickSearchCommandId.toggleRightDock => LucideIcons.panelRight,
      QuickSearchCommandId.newTerminalTab => LucideIcons.terminal,
      QuickSearchCommandId.openPreviewTab => LucideIcons.globe,
      QuickSearchCommandId.focusComposer => LucideIcons.squarePen,
      QuickSearchCommandId.toggleTheme => LucideIcons.sunMoon,
      QuickSearchCommandId.toggleSidebar => LucideIcons.panelLeft,
      QuickSearchCommandId.openSettings => LucideIcons.settings,
      QuickSearchCommandId.createTicket => LucideIcons.plus,
      QuickSearchCommandId.showShortcuts => LucideIcons.keyboard,
    };
  }

  IconData _iconForItem(QuickSearchItem item) {
    return switch (item.kind) {
      QuickSearchResultKind.command =>
        item.command != null
            ? _iconForCommand(item.command!)
            : LucideIcons.terminal,
      QuickSearchResultKind.ticket => LucideIcons.ticket,
      QuickSearchResultKind.plan => LucideIcons.listChecks,
      QuickSearchResultKind.deliverable => LucideIcons.fileText,
      QuickSearchResultKind.applyToWork => LucideIcons.search,
    };
  }

  String _sectionLabelFor(QuickSearchResultKind kind) {
    return switch (kind) {
      QuickSearchResultKind.command => '命令',
      QuickSearchResultKind.ticket => '工单',
      QuickSearchResultKind.plan => '计划',
      QuickSearchResultKind.deliverable => '产物',
      QuickSearchResultKind.applyToWork => '快捷操作',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final navSlice = context.select<ShellLayoutCubit?, (NavSection?, String?)>(
      (cubit) => (cubit?.state.section, cubit?.state.boardViewMode),
    );
    final section = navSlice.$1;
    final boardViewMode = navSlice.$2;
    final tickets = context.select<TicketBoardCubit?, List<TicketSummary>>(
      (cubit) => cubit?.state.tickets ?? const [],
    );
    final plans = context.select<PlansBloc?, List<PlanSummary>>(
      (bloc) => bloc?.state.plans ?? const [],
    );
    final isCommandMode = _query.trimLeft().startsWith('>');
    final trimmedQuery = _query.trim();
    final remoteQuery = (isCommandMode || trimmedQuery.isEmpty)
        ? null
        : extractDeliverableRemoteSearchQuery(
            parseArtifactSearchQuery(trimmedQuery),
          );
    final (
      deliverables,
      loadingDeliverables,
      deliverablesTruncated,
      searchingDeliverables,
      deliverableSearchError,
      remoteDeliverables,
    ) = context.select<
      TicketDetailBloc?,
      (List<DeliverableView>, bool, bool, bool, String?, List<DeliverableView>)
    >((bloc) {
      final s = bloc?.state;
      final remoteMatchesActiveQuery =
          remoteQuery != null &&
          s?.deliverableSearchQuery == remoteQuery &&
          s?.deliverableSearchProject == null;
      return (
        s?.globalDeliverables ?? const <DeliverableView>[],
        s?.loadingGlobalDeliverables == true,
        s?.globalDeliverablesHasMore == true,
        remoteQuery != null &&
            (!remoteMatchesActiveQuery || s?.searchingDeliverables == true),
        remoteMatchesActiveQuery ? s?.deliverableSearchError : null,
        remoteMatchesActiveQuery
            ? (s?.deliverableSearchResults ?? const <DeliverableView>[])
            : const <DeliverableView>[],
      );
    });

    final activeWorkLabel = _activeWorkLabel(
      section: section,
      boardViewMode: boardViewMode,
    );
    final items = _resolveItems(
      query: _query,
      activeWorkLabel: activeWorkLabel,
      tickets: tickets,
      plans: plans,
      deliverables: deliverables,
      remoteDeliverables: remoteDeliverables,
      commands: widget.commands,
    );
    _currentItems = items;
    final activeIds = {for (final item in items) item.id};
    _itemKeys.removeWhere((id, _) => !activeIds.contains(id));
    final safeIndex = items.isEmpty
        ? 0
        : _selectedIndexNotifier.value.clamp(0, items.length - 1);
    if (_selectedIndexNotifier.value != safeIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final clamped = _currentItems.isEmpty
            ? 0
            : _selectedIndexNotifier.value.clamp(0, _currentItems.length - 1);
        if (_selectedIndexNotifier.value != clamped) {
          _selectedIndexNotifier.value = clamped;
        }
      });
      if (items.isNotEmpty) {
        _scrollSelectedIntoView();
      }
    }
    final loadedDeliverablesCount = deliverables.length;
    final hasEntityMatches = items.any(
      (i) => i.kind != QuickSearchResultKind.applyToWork,
    );

    final mediaSize = MediaQuery.sizeOf(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final cardWidth = math.max(0.0, math.min(mediaSize.width - 32.0, 620.0));

    return BoardShortcutIsolationScope(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final boundedHeight = constraints.hasBoundedHeight
              ? math.min(
                  constraints.maxHeight,
                  mediaSize.height - viewInsets.vertical,
                )
              : mediaSize.height - viewInsets.vertical;
          final availableHeight = math.max(0.0, boundedHeight - 16.0);
          const reservedChromeHeight = 116.0;
          const minListHeight = 88.0;
          final maxListHeight = math.max(
            minListHeight,
            math.min(
              math.min(availableHeight * 0.56, 440.0),
              availableHeight - reservedChromeHeight,
            ),
          );

          final popupColors = CompletionPopupColors.of(context);
          return Align(
            alignment: const Alignment(0, -0.35),
            child: Semantics(
              role: SemanticsRole.dialog,
              container: true,
              explicitChildNodes: true,
              scopesRoute: true,
              namesRoute: true,
              label: '快速搜索',
              child: Material(
                type: MaterialType.transparency,
                child: TextFieldTapRegion(
                  child: Container(
                    key: const Key('shell.quickSearch.overlay'),
                    width: cardWidth,
                    constraints: BoxConstraints(maxHeight: availableHeight),
                    decoration: BoxDecoration(
                      color: popupColors.surface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusLg,
                      ),
                      boxShadow: tokens.popoverShadow,
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusLg,
                      ),
                      border: Border.all(color: popupColors.border),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SingleChildScrollView(
                      primary: false,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
                            child: Row(
                              children: [
                                Icon(
                                  isCommandMode
                                      ? LucideIcons.chevronRight
                                      : LucideIcons.search,
                                  size: 16,
                                  color: isCommandMode
                                      ? tokens.textPrimary
                                      : tokens.textSecondary,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Semantics(
                                    label: '快速搜索工单、计划、产物',
                                    child: SaTextField(
                                      key: const Key('shell.quickSearch.input'),
                                      controller: _controller,
                                      onChanged: (value) {
                                        final nextQuery = value;
                                        _selectedIndexNotifier.value = 0;
                                        setState(() {
                                          _query = nextQuery;
                                        });
                                        final trimmed = nextQuery.trim();
                                        _setArchiveSearchActive(
                                          trimmed.isNotEmpty &&
                                              !trimmed.startsWith('>'),
                                        );
                                        _syncRemoteDeliverableSearch(nextQuery);
                                        _scrollSelectedIntoView();
                                      },
                                      focusNode: _inputFocusNode,
                                      autofocus: true,
                                      hint: '输入 > 执行命令，或搜索工单、计划、产物…',
                                    ),
                                  ),
                                ),
                                if (_query.isNotEmpty) ...[
                                  const SizedBox(width: 4),
                                  AppIconButton(
                                    key: const Key('shell.quickSearch.clear'),
                                    semanticLabel: '清空搜索',
                                    variant: SaButtonVariant.ghost,
                                    size: SaButtonSize.xs,
                                    onPress: () {
                                      _controller.clear();
                                      _setArchiveSearchActive(false);
                                      _syncRemoteDeliverableSearch('');
                                      _selectedIndexNotifier.value = 0;
                                      setState(() {
                                        _query = '';
                                      });
                                      _scrollSelectedIntoView();
                                      _inputFocusNode.requestFocus();
                                    },
                                    child: const Icon(LucideIcons.x, size: 14),
                                  ),
                                ] else ...[
                                  const SizedBox(width: 6),
                                  const ShortcutKeycap(label: 'Esc'),
                                ],
                                const SizedBox(width: 4),
                                AppIconButton(
                                  key: const Key('shell.quickSearch.close'),
                                  semanticLabel: '关闭快速搜索',
                                  variant: SaButtonVariant.ghost,
                                  size: SaButtonSize.xs,
                                  onPress: widget.onDismiss,
                                  child: const Icon(
                                    LucideIcons.xCircle,
                                    size: 14,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Container(height: 1, color: popupColors.divider),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: maxListHeight,
                            ),
                            child: SingleChildScrollView(
                              key: const Key('shell.quickSearch.resultsScroll'),
                              controller: _scrollController,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (deliverableSearchError != null &&
                                      !isCommandMode)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        10,
                                        6,
                                        10,
                                        4,
                                      ),
                                      child: Container(
                                        key: const Key(
                                          'shell.quickSearch.deliverableSearchError',
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 7,
                                        ),
                                        decoration: BoxDecoration(
                                          color: tokens.statusWarningSurface,
                                          borderRadius: BorderRadius.circular(
                                            AppVisualTokens.radiusSm,
                                          ),
                                          border: Border.all(
                                            color: tokens.statusWarningBorder,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              LucideIcons.triangleAlert,
                                              size: 13,
                                              color: tokens.statusWarning,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                '产物正文搜索失败（已显示本地结果）：$deliverableSearchError',
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.typography.body.xs
                                                    .copyWith(
                                                      fontSize: 11,
                                                      color:
                                                          tokens.statusWarning,
                                                    ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            SaButton.custom(
                                              key: const Key(
                                                'shell.quickSearch.deliverableSearchRetry',
                                              ),
                                              variant: SaButtonVariant.outline,
                                              size: SaButtonSize.xs,
                                              mainAxisSize: MainAxisSize.min,
                                              onPressed: () =>
                                                  _syncRemoteDeliverableSearch(
                                                    _query,
                                                    immediate: true,
                                                    force: true,
                                                  ),
                                              child: const Text('重试'),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  if (!hasEntityMatches &&
                                      _query.trim().isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        10,
                                        10,
                                        10,
                                        6,
                                      ),
                                      child: SearchResultStatus(
                                        message: isCommandMode
                                            ? '未找到匹配的命令'
                                            : (loadingDeliverables
                                                  ? '未找到匹配的工单或计划，正在加载产物…'
                                                  : (searchingDeliverables
                                                        ? '正在搜索产物正文…'
                                                        : (deliverableSearchError !=
                                                                  null
                                                              ? '未找到匹配的本地工单、计划或产物'
                                                              : (remoteQuery !=
                                                                        null
                                                                    ? '未找到匹配的工单、计划或产物（已包含产物正文搜索）'
                                                                    : (deliverablesTruncated
                                                                          ? '未找到匹配的工单、计划或产物（产物仅含最近 $loadedDeliverablesCount 条）'
                                                                          : '未找到匹配的工单、计划或产物'))))),
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              color: tokens.textSecondary,
                                            ),
                                      ),
                                    ),
                                  for (var i = 0; i < items.length; i++) ...[
                                    if (i == 0 ||
                                        items[i].kind != items[i - 1].kind)
                                      Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          10,
                                          i == 0 ? 4 : 10,
                                          10,
                                          4,
                                        ),
                                        child: Row(
                                          children: [
                                            SemanticHeading(
                                              level: 3,
                                              child: Text(
                                                _sectionLabelFor(items[i].kind),
                                                style: theme.typography.body.xs
                                                    .copyWith(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color:
                                                          tokens.textSecondary,
                                                    ),
                                              ),
                                            ),
                                            if (items[i].kind ==
                                                    QuickSearchResultKind
                                                        .deliverable &&
                                                (loadingDeliverables ||
                                                    searchingDeliverables)) ...[
                                              const SizedBox(width: 6),
                                              const SizedBox(
                                                width: 10,
                                                height: 10,
                                                child: ExcludeSemantics(
                                                  child: SaSpinner(
                                                    size: SaSpinnerSize.sm,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ValueListenableBuilder<int>(
                                      valueListenable: _selectedIndexNotifier,
                                      builder: (context, selectedIndex, _) {
                                        final effectiveIndex = items.isEmpty
                                            ? 0
                                            : selectedIndex.clamp(
                                                0,
                                                items.length - 1,
                                              );
                                        return _QuickSearchResultRow(
                                          key: _itemKeys.putIfAbsent(
                                            items[i].id,
                                            () => GlobalKey(),
                                          ),
                                          rowKey: _keyForItem(items[i]),
                                          item: items[i],
                                          icon: _iconForItem(items[i]),
                                          selected: i == effectiveIndex,
                                          onHover: () {
                                            if (_selectedIndexNotifier.value !=
                                                i) {
                                              _selectedIndexNotifier.value = i;
                                            }
                                          },
                                          onTap: () => _activateItem(items[i]),
                                        );
                                      },
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          Container(height: 1, color: popupColors.divider),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '↑↓ 选择 · Enter 执行 · Esc 关闭',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 11,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                                if (loadingDeliverables ||
                                    searchingDeliverables) ...[
                                  const SizedBox(width: 8),
                                  (!hasEntityMatches &&
                                          _query.trim().isNotEmpty)
                                      ? Text(
                                          searchingDeliverables
                                              ? '正在搜索产物正文…'
                                              : '正在加载产物…',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.typography.body.xs
                                              .copyWith(
                                                fontSize: 11,
                                                color: tokens.textSecondary,
                                              ),
                                        )
                                      : SearchResultStatus(
                                          message: searchingDeliverables
                                              ? '正在搜索产物正文…'
                                              : '正在加载产物…',
                                          style: theme.typography.body.xs
                                              .copyWith(
                                                fontSize: 11,
                                                color: tokens.textSecondary,
                                              ),
                                        ),
                                ] else if (!isCommandMode &&
                                    remoteQuery != null &&
                                    deliverableSearchError == null) ...[
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      '已包含产物正文搜索',
                                      key: const Key(
                                        'shell.quickSearch.bodySearchCoverage',
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.typography.body.xs.copyWith(
                                        fontSize: 11,
                                        color: tokens.textSecondary,
                                      ),
                                    ),
                                  ),
                                ] else if (!isCommandMode &&
                                    deliverablesTruncated) ...[
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      '产物仅含最近 $loadedDeliverablesCount 条',
                                      key: const Key(
                                        'shell.quickSearch.deliverablesTruncated',
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.typography.body.xs.copyWith(
                                        fontSize: 11,
                                        color: tokens.textSecondary,
                                      ),
                                    ),
                                  ),
                                ] else if (cardWidth >= 360) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    'SuperAgent Palette',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: buildMonoTextStyle(
                                      fontSize: 11,
                                      color: tokens.textTertiary,
                                    ),
                                  ),
                                ],
                              ],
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
        },
      ),
    );
  }
}

class _QuickSearchResultRow extends StatelessWidget {
  final Key rowKey;
  final QuickSearchItem item;
  final IconData icon;
  final bool selected;
  final VoidCallback onHover;
  final VoidCallback onTap;

  const _QuickSearchResultRow({
    super.key,
    required this.rowKey,
    required this.item,
    required this.icon,
    required this.selected,
    required this.onHover,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final popupColors = CompletionPopupColors.of(context);
    final bg = selected ? popupColors.selectedFill : Colors.transparent;

    return MouseRegion(
      onHover: (_) => onHover(),
      child: FocusableInteractiveControl(
        key: rowKey,
        onTap: onTap,
        button: true,
        selected: selected,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        semanticLabel: item.title,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            border: Border.all(
              color: selected ? popupColors.selectedBorder : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? theme.colors.primary : tokens.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    if (item.subtitle != null && item.subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        item.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (item.matchedByBody) ...[
                const SizedBox(width: 8),
                Container(
                  key: Key('${item.id}.bodyMatch'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.statusInfoSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusFull,
                    ),
                    border: Border.all(color: tokens.statusInfoBorder),
                  ),
                  child: Text(
                    '正文匹配',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 10.5,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                      color: tokens.statusInfo,
                    ),
                  ),
                ),
              ],
              if (item.badge != null && item.badge!.isNotEmpty) ...[
                const SizedBox(width: 8),
                if (item.kind == QuickSearchResultKind.command)
                  ShortcutKeycap(label: item.badge!, active: selected)
                else
                  SaBadge.custom(
                    variant: SaBadgeVariant.neutral,
                    child: Text(item.badge!),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
