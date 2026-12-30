import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/board_shortcut_isolation_scope.dart';
import '../../../../core/widgets/completion_popup.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/shortcut_keycap.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../state/quick_search_results.dart';
import '../../state/shell_layout_cubit.dart';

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
  bool _archiveOwnerActive = false;

  String _query = '';
  final ValueNotifier<int> _selectedIndexNotifier = ValueNotifier<int>(0);
  int _scrollRequestSeq = 0;
  List<QuickSearchItem> _currentItems = const [];

  String? _cachedQuery;
  String? _cachedActiveWorkLabel;
  List<TicketSummary>? _cachedTickets;
  List<PlanSummary>? _cachedPlans;
  List<DeliverableView>? _cachedDeliverables;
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
  }

  void _setArchiveSearchActive(bool active) {
    if (_archiveOwnerActive == active) return;
    _archiveOwnerActive = active;
    _boardCubit?.setArchiveViewActive(active, owner: _archiveViewOwner);
  }

  @override
  void dispose() {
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

  String _activeWorkLabel(String? boardViewMode) {
    if (boardViewMode == null) return '工作';
    return switch (boardViewMode) {
      'plans' => '计划',
      'artifacts' => '产物库',
      'list' => '列表',
      'deps' => '依赖拓扑',
      _ => '看板',
    };
  }

  List<QuickSearchItem> _resolveItems({
    required String query,
    required String activeWorkLabel,
    required List<TicketSummary> tickets,
    required List<PlanSummary> plans,
    required List<DeliverableView> deliverables,
    required List<QuickSearchCommand> commands,
  }) {
    final cached = _cachedItems;
    if (cached != null &&
        _cachedQuery == query &&
        _cachedActiveWorkLabel == activeWorkLabel &&
        identical(_cachedTickets, tickets) &&
        identical(_cachedPlans, plans) &&
        identical(_cachedDeliverables, deliverables) &&
        (identical(_cachedCommands, commands) ||
            listEquals(_cachedCommands, commands))) {
      return cached;
    }
    final computed = buildQuickSearchItems(
      query: query,
      tickets: tickets,
      plans: plans,
      deliverables: deliverables,
      commands: commands,
      activeWorkTargetLabel: activeWorkLabel,
    );
    _cachedQuery = query;
    _cachedActiveWorkLabel = activeWorkLabel;
    _cachedTickets = tickets;
    _cachedPlans = plans;
    _cachedDeliverables = deliverables;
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
      QuickSearchCommandId.toggleRightDock => FLucideIcons.panelRight,
      QuickSearchCommandId.newTerminalTab => FLucideIcons.terminal,
      QuickSearchCommandId.focusComposer => FLucideIcons.squarePen,
      QuickSearchCommandId.toggleTheme => FLucideIcons.sunMoon,
      QuickSearchCommandId.toggleSidebar => FLucideIcons.panelLeft,
      QuickSearchCommandId.openSettings => FLucideIcons.settings,
      QuickSearchCommandId.createTicket => FLucideIcons.plus,
      QuickSearchCommandId.showShortcuts => FLucideIcons.keyboard,
    };
  }

  IconData _iconForItem(QuickSearchItem item) {
    return switch (item.kind) {
      QuickSearchResultKind.command =>
        item.command != null
            ? _iconForCommand(item.command!)
            : FLucideIcons.terminal,
      QuickSearchResultKind.ticket => FLucideIcons.ticket,
      QuickSearchResultKind.plan => FLucideIcons.listChecks,
      QuickSearchResultKind.deliverable => FLucideIcons.fileText,
      QuickSearchResultKind.applyToWork => FLucideIcons.search,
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
    final boardViewMode = context.select<ShellLayoutCubit?, String?>(
      (cubit) => cubit?.state.boardViewMode,
    );
    final tickets = context.select<TicketBoardCubit?, List<TicketSummary>>(
      (cubit) => cubit?.state.tickets ?? const [],
    );
    final plans = context.select<PlansBloc?, List<PlanSummary>>(
      (bloc) => bloc?.state.plans ?? const [],
    );
    final (deliverables, loadingDeliverables, deliverablesTruncated) = context
        .select<TicketDetailBloc?, (List<DeliverableView>, bool, bool)>((bloc) {
          final s = bloc?.state;
          return (
            s?.globalDeliverables ?? const [],
            s?.loadingGlobalDeliverables == true,
            s?.globalDeliverablesHasMore == true,
          );
        });

    final activeWorkLabel = _activeWorkLabel(boardViewMode);
    final items = _resolveItems(
      query: _query,
      activeWorkLabel: activeWorkLabel,
      tickets: tickets,
      plans: plans,
      deliverables: deliverables,
      commands: widget.commands,
    );
    final isCommandMode = _query.trimLeft().startsWith('>');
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

          return Align(
            alignment: const Alignment(0, -0.35),
            child: Material(
              type: MaterialType.transparency,
              child: TextFieldTapRegion(
                child: Container(
                  key: const Key('shell.quickSearch.overlay'),
                  width: cardWidth,
                  constraints: BoxConstraints(maxHeight: availableHeight),
                  decoration: BoxDecoration(
                    color: tokens.canvas,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusLg,
                    ),
                    border: Border.all(color: tokens.hairline),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.22),
                        blurRadius: 28,
                        offset: const Offset(0, 12),
                      ),
                    ],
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
                                    ? FLucideIcons.chevronRight
                                    : FLucideIcons.search,
                                size: 16,
                                color: isCommandMode
                                    ? tokens.textPrimary
                                    : tokens.textSecondary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Semantics(
                                  label: '快速搜索工单、计划、产物',
                                  child: FTextField(
                                    key: const Key('shell.quickSearch.input'),
                                    control: FTextFieldControl.managed(
                                      controller: _controller,
                                      onChange: (value) {
                                        final nextQuery = value.text;
                                        _selectedIndexNotifier.value = 0;
                                        setState(() {
                                          _query = nextQuery;
                                        });
                                        final trimmed = nextQuery.trim();
                                        _setArchiveSearchActive(
                                          trimmed.isNotEmpty &&
                                              !trimmed.startsWith('>'),
                                        );
                                        _scrollSelectedIntoView();
                                      },
                                    ),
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
                                  variant: FButtonVariant.ghost,
                                  size: FButtonSizeVariant.xs,
                                  onPress: () {
                                    _controller.clear();
                                    _setArchiveSearchActive(false);
                                    _selectedIndexNotifier.value = 0;
                                    setState(() {
                                      _query = '';
                                    });
                                    _scrollSelectedIntoView();
                                    _inputFocusNode.requestFocus();
                                  },
                                  child: const Icon(FLucideIcons.x, size: 14),
                                ),
                              ] else ...[
                                const SizedBox(width: 6),
                                const ShortcutKeycap(label: 'Esc'),
                              ],
                              const SizedBox(width: 4),
                              AppIconButton(
                                key: const Key('shell.quickSearch.close'),
                                semanticLabel: '关闭快速搜索',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: widget.onDismiss,
                                child: const Icon(
                                  FLucideIcons.xCircle,
                                  size: 14,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(height: 1, color: tokens.hairline),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: maxListHeight),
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
                                                : (deliverablesTruncated
                                                      ? '未找到匹配的工单、计划或产物（产物仅含最近 $loadedDeliverablesCount 条）'
                                                      : '未找到匹配的工单、计划或产物')),
                                      style: theme.typography.body.xs.copyWith(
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
                                          Text(
                                            _sectionLabelFor(items[i].kind),
                                            style: theme.typography.body.xs
                                                .copyWith(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: tokens.textSecondary,
                                                ),
                                          ),
                                          if (items[i].kind ==
                                                  QuickSearchResultKind
                                                      .deliverable &&
                                              loadingDeliverables) ...[
                                            const SizedBox(width: 6),
                                            const SizedBox(
                                              width: 10,
                                              height: 10,
                                              child: ExcludeSemantics(
                                                child: FCircularProgress(),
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
                        Container(height: 1, color: tokens.hairline),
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
                              if (loadingDeliverables) ...[
                                const SizedBox(width: 8),
                                (!hasEntityMatches && _query.trim().isNotEmpty)
                                    ? Text(
                                        '正在加载产物…',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              fontSize: 11,
                                              color: tokens.textSecondary,
                                            ),
                                      )
                                    : SearchResultStatus(
                                        message: '正在加载产物…',
                                        style: theme.typography.body.xs
                                            .copyWith(
                                              fontSize: 11,
                                              color: tokens.textSecondary,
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
    final bg = selected ? tokens.active : Colors.transparent;

    return MouseRegion(
      onHover: (_) => onHover(),
      child: FocusableInteractiveControl(
        key: rowKey,
        onTap: onTap,
        button: true,
        selected: selected,
        borderRadius: BorderRadius.circular(8),
        semanticLabel: item.title,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? tokens.borderSubtle : Colors.transparent,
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
              if (item.badge != null && item.badge!.isNotEmpty) ...[
                const SizedBox(width: 8),
                if (item.kind == QuickSearchResultKind.command)
                  ShortcutKeycap(label: item.badge!, active: selected)
                else
                  FBadge(
                    variant: FBadgeVariant.secondary,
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
