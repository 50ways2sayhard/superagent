import 'dart:async';
import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/search/structured_search_query.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../plans/ui/dependency_plan_view.dart';
import '../../../plans/ui/plans_stage.dart';
import '../../state/ticket_board_cubit.dart';
import '../../state/ticket_detail_bloc.dart';
import '../../../shell/state/attention_summary.dart';
import '../../state/ticket_search_query.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../shell/ui/ui_action_coordinator.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/board_shortcut_isolation_scope.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/motion_preferences.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../../core/widgets/ticket_worker_chip.dart';
import '../../../../core/widgets/uniform_selection_area.dart';
import '../shared/ticket_actions.dart';
import 'board_create_task_dialog.dart';
import 'deliverables_library_view.dart';
import 'external_issues_drawer.dart';
import 'work_attention_widgets.dart';

/// Unified Work stage (`看板` / `列表` / `计划` / `依赖拓扑`) with shared project
/// scope filters, shared search, Token & Cost visibility toggle, and `+ 新建任务`
/// modal; ticket details open in the unified Right Dock.
class BoardStage extends StatefulWidget {
  const BoardStage({
    super.key,
    required this.board,
    required this.gov,
    required this.scrollController,
    this.plansScrollController,
    this.plans,
    this.detail,
    this.session,
    this.isAdmin = false,
    this.searchFocusNode,
    this.onCitePlanInMainSession,
    this.onDraftPlanInMainSession,
  });

  final TicketBoardState board;
  final GovernanceState gov;
  final ScrollController scrollController;
  final ScrollController? plansScrollController;
  final PlansState? plans;
  final TicketDetailState? detail;
  final MainSessionState? session;
  final bool isAdmin;
  final FocusNode? searchFocusNode;
  final ValueChanged<String>? onCitePlanInMainSession;
  final VoidCallback? onDraftPlanInMainSession;

  @override
  State<BoardStage> createState() => _BoardStageState();
}

class _BoardStageState extends State<BoardStage> {
  final Object _archiveViewOwner = Object();
  ScrollController? _ownedPlansScrollController;
  TicketBoardCubit? _boardCubit;
  ShellLayoutCubit? _layoutCubit;
  StreamSubscription<ShellLayoutState>? _layoutSub;
  bool _bulkActionInProgress = false;
  bool _allowBoardShortcuts = false;
  bool _isCurrentRoute = true;
  List<String> _orderedVisibleTicketIds = const [];
  String? _currentOpenTicketId;

  ScrollController get _plansScrollController =>
      widget.plansScrollController ??
      (_ownedPlansScrollController ??= ScrollController());

  static bool _modeNeedsArchive(String? mode) =>
      mode != 'plans' && mode != 'artifacts';

  void _syncArchiveViewForMode(String? boardViewMode) {
    _boardCubit?.setArchiveViewActive(
      _modeNeedsArchive(boardViewMode),
      owner: _archiveViewOwner,
    );
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addLateKeyEventHandler(_handleBoardKeyEvent);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCurrentRoute = ModalRoute.isCurrentOf(context) ?? true;
    final nextBoardCubit = context.read<TicketBoardCubit?>();
    if (!identical(nextBoardCubit, _boardCubit)) {
      _boardCubit?.setArchiveViewActive(false, owner: _archiveViewOwner);
      _boardCubit = nextBoardCubit;
    }
    final nextLayoutCubit = context.read<ShellLayoutCubit?>();
    if (!identical(nextLayoutCubit, _layoutCubit)) {
      _layoutSub?.cancel();
      _layoutCubit = nextLayoutCubit;
      _layoutSub = nextLayoutCubit?.stream.listen((layoutState) {
        if (!mounted) return;
        _syncArchiveViewForMode(layoutState.boardViewMode);
      });
    }
    _syncArchiveViewForMode(_layoutCubit?.state.boardViewMode);
  }

  @override
  void dispose() {
    _layoutSub?.cancel();
    _layoutSub = null;
    _boardCubit?.setArchiveViewActive(false, owner: _archiveViewOwner);
    FocusManager.instance.removeLateKeyEventHandler(_handleBoardKeyEvent);
    _ownedPlansScrollController?.dispose();
    super.dispose();
  }

  KeyEventResult _handleBoardKeyEvent(KeyEvent event) {
    if (!mounted ||
        !_allowBoardShortcuts ||
        !_isCurrentRoute ||
        event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final primary = FocusManager.instance.primaryFocus;
    final primaryCtx = primary?.context;
    if (BoardShortcutIsolationScope.isIsolated(primaryCtx)) {
      return KeyEventResult.ignored;
    }
    final inTextInput =
        primaryCtx != null &&
        (primaryCtx.widget is EditableText ||
            primaryCtx.findAncestorWidgetOfExactType<EditableText>() != null);
    final inSelectableText =
        primaryCtx != null &&
        (primaryCtx.widget is SelectableText ||
            primaryCtx.findAncestorWidgetOfExactType<SelectableText>() !=
                null ||
            primaryCtx.widget is SelectableRegion ||
            primaryCtx.findAncestorWidgetOfExactType<SelectableRegion>() !=
                null ||
            primaryCtx.widget is UniformSelectionArea ||
            primaryCtx.findAncestorWidgetOfExactType<UniformSelectionArea>() !=
                null);

    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;

    if (key == LogicalKeyboardKey.escape &&
        !inTextInput &&
        widget.board.selectedTicketIds.isNotEmpty) {
      context.read<TicketBoardCubit>().clearTicketSelection();
      return KeyEventResult.handled;
    }

    if (inTextInput || inSelectableText) return KeyEventResult.ignored;

    if (key == LogicalKeyboardKey.keyA &&
        (hw.isMetaPressed || hw.isControlPressed) &&
        !hw.isAltPressed &&
        !hw.isShiftPressed) {
      if (_orderedVisibleTicketIds.isNotEmpty) {
        context.read<TicketBoardCubit>().selectAllVisibleTickets(
          _orderedVisibleTicketIds,
        );
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.keyX &&
        !hw.isMetaPressed &&
        !hw.isControlPressed &&
        !hw.isAltPressed) {
      String? targetId;
      final openId = _currentOpenTicketId;
      if (openId != null && _orderedVisibleTicketIds.contains(openId)) {
        targetId = openId;
      } else {
        final lastId = widget.board.lastToggledTicketId;
        if (lastId != null && _orderedVisibleTicketIds.contains(lastId)) {
          targetId = lastId;
        } else if (_orderedVisibleTicketIds.isNotEmpty) {
          targetId = _orderedVisibleTicketIds.first;
        }
      }
      if (targetId != null) {
        context.read<TicketBoardCubit>().toggleTicketSelection(targetId);
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  void _toggleTicketCardSelection(BuildContext context, TicketSummary ticket) {
    final cubit = context.read<TicketBoardCubit>();
    if (HardwareKeyboard.instance.isShiftPressed) {
      cubit.selectTicketRange(ticket.id, _orderedVisibleTicketIds);
    } else {
      cubit.toggleTicketSelection(ticket.id);
    }
  }

  String _formatBulkFailureReason(
    Map<String, Object> failedErrors, {
    required String fallbackPrefix,
  }) {
    if (failedErrors.isEmpty) return '';
    final uniqueReasons = <String>{
      for (final err in failedErrors.values)
        formatHubError(err, fallbackPrefix: fallbackPrefix),
    };
    return uniqueReasons.join('；');
  }

  Future<void> _runBulkAction(
    BuildContext context, {
    required String actionLabel,
    List<String>? targetIds,
    required Future<BulkTicketActionResult> Function(List<String> ids) action,
    void Function(ActionToastController? toast, BulkTicketActionResult result)?
    onSuccess,
  }) async {
    if (_bulkActionInProgress) return;
    final ids = targetIds ?? widget.board.selectedTicketIds.toList();
    if (ids.isEmpty) return;
    final toast = ActionToastScope.maybeOf(context);
    setState(() => _bulkActionInProgress = true);
    try {
      final result = await action(ids);
      if (!context.mounted) return;
      if (result.isPartialFailure) {
        final reason = _formatBulkFailureReason(
          result.failedErrors,
          fallbackPrefix: '$actionLabel失败',
        );
        toast?.showError(
          '已$actionLabel ${result.succeededCount} 项，${result.failedCount} 项失败：$reason',
        );
      } else if (result.hasFailures) {
        final reason = _formatBulkFailureReason(
          result.failedErrors,
          fallbackPrefix: '$actionLabel失败',
        );
        toast?.showError('$actionLabel失败（${result.failedCount} 项）：$reason');
      } else if (result.succeededCount > 0) {
        if (onSuccess != null) {
          onSuccess(toast, result);
        } else {
          toast?.showInfo('已$actionLabel ${result.succeededCount} 项工单');
        }
      }
    } finally {
      if (mounted) {
        setState(() => _bulkActionInProgress = false);
      }
    }
  }

  Future<void> _bulkCloseSelected(BuildContext context) async {
    if (_bulkActionInProgress) return;
    final ids = widget.board.selectedTicketIds.toList();
    if (ids.isEmpty) return;
    final inProgressCount = ids
        .where((id) => widget.board.summaryById(id)?.phase.isInProgress == true)
        .length;
    if (inProgressCount > 0) {
      final confirmed = await showConfirmActionDialog(
        context,
        title: '确定直接结束运行中的工单？',
        description:
            '所选 ${ids.length} 项工单中有 $inProgressCount 项仍在执行中，结束会直接标记为已完成并停止工作区。确定继续关闭？',
        confirmLabel: '直接结束',
        destructive: true,
      );
      if (!confirmed || !context.mounted) return;
    }
    await _runBulkAction(
      context,
      actionLabel: '关闭',
      targetIds: ids,
      action: (targetIds) =>
          context.read<TicketBoardCubit>().bulkCloseTickets(targetIds),
    );
  }

  Future<void> _bulkArchiveSelected(BuildContext context) async {
    await _runBulkAction(
      context,
      actionLabel: '归档',
      action: (ids) => context.read<TicketBoardCubit>().bulkArchiveTickets(ids),
      onSuccess: (toast, result) {
        toast?.showUndo(
          message: '已归档 ${result.succeededCount} 项工单',
          onUndo: () => _undoBulkArchive(context, result.succeededIds),
        );
      },
    );
  }

  Future<void> _undoBulkArchive(
    BuildContext context,
    List<String> archivedIds,
  ) async {
    if (!mounted || archivedIds.isEmpty) return;
    final toast = ActionToastScope.maybeOf(context);
    final result = await context.read<TicketBoardCubit>().bulkUnarchiveTickets(
      archivedIds,
    );
    if (!context.mounted) return;
    if (result.hasFailures) {
      final reason = _formatBulkFailureReason(
        result.failedErrors,
        fallbackPrefix: '取消归档失败',
      );
      toast?.showError(
        result.isPartialFailure
            ? '已取消归档 ${result.succeededCount} 项，${result.failedCount} 项失败：$reason'
            : '取消归档失败（${result.failedCount} 项）：$reason',
      );
    } else if (result.succeededCount > 0) {
      toast?.showInfo('已取消归档 ${result.succeededCount} 项工单');
    }
  }

  void _onSearchChanged(BuildContext context, String value) {
    context.read<TicketBoardCubit>().searchChanged(value);
  }

  void _openTicket(BuildContext context, TicketSummary t) {
    openTicketInRightPanel(context, t.id);
  }

  void _openPlan(BuildContext context, int planId) {
    context.read<PlansBloc?>()?.add(PlanSelected(planId));
    context.read<ShellLayoutCubit?>()?.openWork(mode: 'plans');
  }

  Future<void> _setTicketSnooze(
    BuildContext context,
    String ticketId,
    Duration? duration,
  ) async {
    final boardCubit = context.read<TicketBoardCubit>();
    final toast = ActionToastScope.maybeOf(context);
    final until = duration == null
        ? null
        : DateTime.now().add(duration).millisecondsSinceEpoch;
    try {
      await boardCubit.setSnooze(
        targetKind: 'ticket',
        targetId: ticketId,
        snoozedUntil: until,
      );
      if (context.mounted) {
        toast?.showInfo(duration == null ? '已恢复提醒' : '已暂缓提醒');
      }
    } catch (e) {
      if (context.mounted) {
        toast?.showError(formatHubError(e, fallbackPrefix: '更新暂缓状态失败'));
      }
    }
  }

  Future<void> _setPlanSnooze(
    BuildContext context,
    int planId,
    Duration? duration,
  ) async {
    final boardCubit = context.read<TicketBoardCubit>();
    final toast = ActionToastScope.maybeOf(context);
    final until = duration == null
        ? null
        : DateTime.now().add(duration).millisecondsSinceEpoch;
    try {
      await boardCubit.setSnooze(
        targetKind: 'plan',
        targetId: '$planId',
        snoozedUntil: until,
      );
      if (context.mounted) {
        toast?.showInfo(duration == null ? '已恢复计划提醒' : '已暂缓计划提醒');
      }
    } catch (e) {
      if (context.mounted) {
        toast?.showError(formatHubError(e, fallbackPrefix: '更新暂缓状态失败'));
      }
    }
  }

  bool _planMatchesWorkFilters(
    PlanSummary p, {
    required StructuredSearchQuery parsedQuery,
    required String? trimmedScope,
    required int nowMs,
  }) {
    if (trimmedScope != null && trimmedScope.isNotEmpty) {
      if ((p.project?.trim() ?? '') != trimmedScope) return false;
    }
    return matchesTicketQueryForPlan(parsedQuery, p, nowMs: nowMs);
  }

  Future<void> _startBacklogTicket(
    BuildContext context,
    TicketSummary t,
  ) async {
    final connBloc = context.read<ConnectionBloc?>();
    final boardCubit = context.read<TicketBoardCubit>();
    final toast = ActionToastScope.maybeOf(context);
    if (connBloc == null || !connBloc.state.isConnected) return;
    try {
      await boardCubit.startBacklogTicket(t.id);
      toast?.showInfo('已启动任务「${t.displayTitle}」');
    } catch (e) {
      toast?.showError(formatHubError(e, fallbackPrefix: '启动任务失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final layoutSlice = context.select(
      (ShellLayoutCubit c) => (
        boardViewMode: c.state.boardViewMode,
        boardShowTokens: c.state.boardShowTokens,
        snoozedTicketsExpanded: c.state.snoozedTicketsExpanded,
      ),
    );
    final viewMode = switch (layoutSlice.boardViewMode) {
      'list' => 'list',
      'plans' => 'plans',
      'deps' => 'deps',
      'artifacts' => 'artifacts',
      _ => 'kanban',
    };
    final showTokens = layoutSlice.boardShowTokens;
    final isPlansOrArtifacts = viewMode == 'plans' || viewMode == 'artifacts';
    final selectedTicketId = widget.detail != null
        ? widget.detail!.openTicketId
        : context.select((TicketDetailBloc? b) => b?.state.openTicketId);
    final plansDrilldown = widget.plans != null
        ? (
            selectedPlanId: widget.plans!.selectedPlanId,
            hasDetail: widget.plans!.detail != null,
          )
        : context.select((PlansBloc? b) {
            if (viewMode != 'plans' || b == null) return null;
            return (
              selectedPlanId: b.state.selectedPlanId,
              hasDetail: b.state.detail != null,
            );
          });
    final plansAttentionSlice = widget.plans != null
        ? (
            plans: widget.plans!.plans,
            deletedPlanIds: widget.plans!.deletedPlanIds,
            pendingHumanQuestionCounts:
                widget.plans!.pendingHumanQuestionCounts,
          )
        : context.select((PlansBloc? b) {
            if (isPlansOrArtifacts || b == null) return null;
            return (
              plans: b.state.plans,
              deletedPlanIds: b.state.deletedPlanIds,
              pendingHumanQuestionCounts: b.state.pendingHumanQuestionCounts,
            );
          });
    final attentionConversationItems = widget.session != null
        ? widget.session!.conversationItems
        : context.select((MainSessionBloc? b) {
            if (isPlansOrArtifacts || b == null) {
              return const _BoardAttentionConversationSlice([]);
            }
            return _BoardAttentionConversationSlice.from(
              b.state.conversationItems,
            );
          }).items;
    final board = widget.board;
    final gov = widget.gov;

    // When drilling into a single structured Plan detail, render PlanDetailPane
    // full-height directly under CenterStageHeader's plan breadcrumb.
    if (viewMode == 'plans' &&
        plansDrilldown != null &&
        plansDrilldown.selectedPlanId != null &&
        plansDrilldown.hasDetail) {
      return Builder(
        builder: (plansCtx) {
          final fullPlans =
              widget.plans ??
              plansCtx.watch<PlansBloc?>()?.state ??
              const PlansState();
          final planGov = plansCtx.select(
            (GovernanceBloc? b) => b == null
                ? null
                : (watches: b.state.watches, wakeups: b.state.wakeups),
          );
          final effectiveGov = planGov == null
              ? gov
              : gov.copyWith(
                  watches: planGov.watches,
                  wakeups: planGov.wakeups,
                );
          return PlansStage(
            plans: fullPlans,
            gov: effectiveGov,
            board: board,
            scrollController: _plansScrollController,
            embeddedInWorkStage: true,
            onCitePlanInMainSession: widget.onCitePlanInMainSession ?? (_) {},
            onDraftPlanInMainSession: widget.onDraftPlanInMainSession ?? () {},
          );
        },
      );
    }

    final filtered = !isPlansOrArtifacts
        ? board.filteredTickets
        : const <TicketSummary>[];

    var inProgress = const <TicketSummary>[];
    var needsPerson = const <TicketSummary>[];
    var ended = const <TicketSummary>[];
    var archived = const <TicketSummary>[];
    var hiddenSearchAttentionCount = 0;
    var hiddenOtherProjectAttentionCount = 0;
    var personLeadingItems = const <Widget>[];
    var personTrailingItems = const <Widget>[];
    var personColumnCount = 0;

    if (!isPlansOrArtifacts) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final plansList = plansAttentionSlice?.plans ?? const <PlanSummary>[];
      final deletedPlanIds =
          plansAttentionSlice?.deletedPlanIds ?? const <int>{};
      final pendingHumanQuestionCounts =
          plansAttentionSlice?.pendingHumanQuestionCounts ?? const <int, int>{};
      final mergedPlanQuestions = effectivePendingPlanQuestionCounts(
        pendingPlanHumanQuestionCounts: pendingHumanQuestionCounts,
        conversationItems: attentionConversationItems,
        nowMs: nowMs,
      );
      final coveredPlanningIds = coveredPlanningTicketIds(
        plans: plansList,
        deletedPlanIds: deletedPlanIds,
        pendingPlanHumanQuestionCounts: mergedPlanQuestions,
      );
      final parsedQuery = board.parsedSearchQuery;
      final trimmedScope = board.selectedProjectScope?.trim();
      final allAttentionPlans = plansList
          .where(
            (p) => planNeedsPersonAttention(
              p,
              deletedPlanIds: deletedPlanIds,
              pendingPlanHumanQuestionCounts: mergedPlanQuestions,
            ),
          )
          .toList();
      final filteredAttentionPlans = allAttentionPlans
          .where(
            (p) => _planMatchesWorkFilters(
              p,
              parsedQuery: parsedQuery,
              trimmedScope: trimmedScope,
              nowMs: nowMs,
            ),
          )
          .toList();
      final attentionPlans = filteredAttentionPlans
          .where((p) => !p.isSnoozedAt(nowMs))
          .toList();
      final snoozedAttentionPlans = filteredAttentionPlans
          .where((p) => p.isSnoozedAt(nowMs))
          .toList();

      inProgress = filtered.where((t) => t.phase.isInProgress).toList();
      needsPerson = filtered
          .where(
            (t) =>
                !t.phase.isInactive &&
                t.phase.needsPerson &&
                !t.isSnoozedAt(nowMs) &&
                !coveredPlanningIds.contains(t.id),
          )
          .toList();
      final snoozedPersonTickets = filtered
          .where(
            (t) =>
                !t.phase.isInactive &&
                t.phase.needsPerson &&
                t.isSnoozedAt(nowMs) &&
                !coveredPlanningIds.contains(t.id),
          )
          .toList();
      ended = filtered.where((t) => t.phase.isEnded).toList()
        ..sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));
      archived = filtered.where((t) => t.phase.isArchived).toList();

      // Standalone pending human questions & control proposals in main session
      // not already represented by a ticket or plan.
      final ticketById = <String, TicketSummary>{
        for (final t in board.tickets) t.id: t,
      };
      final planById = <int, PlanSummary>{for (final p in plansList) p.id: p};
      final visibleTicketIds = {for (final t in needsPerson) t.id};
      final visiblePlanIds = {for (final p in attentionPlans) p.id};
      final seenQuestionIds = <String>{};
      final seenProposalIds = <String>{};
      final seenUnloadedPlanIds = <int>{};
      final standaloneQuestions = <({int itemId, QuestionCardMeta question})>[];
      final standaloneProposals =
          <({int itemId, ControlProposalCardMeta proposal})>[];
      final activeScope = trimmedScope;
      final activeQuery = board.searchQuery.trim().toLowerCase();

      for (final item in attentionConversationItems) {
        for (final prop in item.allProposalCards) {
          if (!prop.isPending) continue;
          if (prop.expiresAt > 0 && prop.expiresAt <= nowMs) continue;
          final tid = prop.sourceTicketId?.trim();
          TicketSummary? srcTicket;
          if (tid != null && tid.isNotEmpty) {
            if (coveredPlanningIds.contains(tid) ||
                visibleTicketIds.contains(tid)) {
              continue;
            }
            srcTicket = ticketById[tid];
            if (srcTicket case final t?
                when t.phase.isInactive || t.isSnoozedAt(nowMs)) {
              continue;
            }
          }
          final propProject = srcTicket?.projectLabel.trim() ?? '';
          if (activeScope != null &&
              activeScope.isNotEmpty &&
              propProject.isNotEmpty &&
              propProject != activeScope) {
            continue;
          }
          if (activeQuery.isNotEmpty) {
            final hay = [
              prop.summary,
              prop.domain,
              prop.action,
              prop.proposalId,
              propProject,
            ].join(' ').toLowerCase();
            if (!hay.contains(activeQuery)) continue;
          }
          if (seenProposalIds.add(prop.proposalId)) {
            standaloneProposals.add((itemId: item.id, proposal: prop));
          }
        }

        final q = item.questionCard;
        if (q == null ||
            !q.isPending ||
            q.isAgentTargeted ||
            q.isSnoozedAt(nowMs)) {
          continue;
        }
        final tid = q.ticketId?.trim();
        final matchedTicket = (tid != null && tid.isNotEmpty)
            ? ticketById[tid]
            : null;
        if (tid != null && tid.isNotEmpty) {
          if (coveredPlanningIds.contains(tid) ||
              visibleTicketIds.contains(tid)) {
            continue;
          }
          if (matchedTicket case final t?
              when t.phase.isInactive || t.isSnoozedAt(nowMs)) {
            continue;
          }
        }
        final pid = q.planId;
        if (pid != null && pid > 0) {
          if (deletedPlanIds.contains(pid) ||
              visiblePlanIds.contains(pid) ||
              planById.containsKey(pid)) {
            continue;
          }
        }
        final qProject = matchedTicket?.projectLabel.trim() ?? '';
        if (activeScope != null &&
            activeScope.isNotEmpty &&
            qProject.isNotEmpty &&
            qProject != activeScope) {
          continue;
        }
        if (activeQuery.isNotEmpty) {
          final hay = [
            q.title ?? '',
            q.context ?? '',
            if (q.questions.isNotEmpty) q.questions.first.prompt,
            q.questionId,
            qProject,
          ].join(' ').toLowerCase();
          if (!hay.contains(activeQuery)) continue;
        }
        if (pid != null && pid > 0 && !seenUnloadedPlanIds.add(pid)) {
          continue;
        }
        if (seenQuestionIds.add(q.questionId)) {
          standaloneQuestions.add((itemId: item.id, question: q));
        }
      }

      // Pass-4 fallback: open plan human questions reported by Hub whose plan
      // summary has not yet hydrated into `plansList`.
      final fallbackPlanQuestions = <({int planId, int count})>[];
      for (final entry in mergedPlanQuestions.entries) {
        final planId = entry.key;
        if (entry.value <= 0 ||
            deletedPlanIds.contains(planId) ||
            planById.containsKey(planId) ||
            visiblePlanIds.contains(planId) ||
            seenUnloadedPlanIds.contains(planId)) {
          continue;
        }
        if (activeQuery.isNotEmpty) {
          final hay = 'plan #$planId 计划 #$planId 待回答问题'.toLowerCase();
          if (!hay.contains(activeQuery)) continue;
        }
        fallbackPlanQuestions.add((planId: planId, count: entry.value));
      }

      final attentionSummary = computeAttentionSummary(
        tickets: board.tickets,
        plans: plansList,
        conversationItems: attentionConversationItems,
        deletedPlanIds: deletedPlanIds,
        pendingPlanHumanQuestionCounts: mergedPlanQuestions,
        nowMs: nowMs,
      );
      hiddenSearchAttentionCount = board.searchQuery.trim().isNotEmpty
          ? hiddenAttentionBySearch(
              board.tickets,
              filtered,
              allPlans: plansList,
              filteredPlans: filteredAttentionPlans,
              deletedPlanIds: deletedPlanIds,
              pendingPlanHumanQuestionCounts: mergedPlanQuestions,
              conversationItems: attentionConversationItems,
              projectScope: board.selectedProjectScope,
              nowMs: nowMs,
            )
          : 0;
      hiddenOtherProjectAttentionCount = attentionSummary.hiddenInOtherProjects(
        board.selectedProjectScope,
      );

      final hasSnoozedAttention =
          snoozedAttentionPlans.isNotEmpty || snoozedPersonTickets.isNotEmpty;
      final showSnoozedExpanded =
          layoutSlice.snoozedTicketsExpanded ||
          (board.searchQuery.trim().isNotEmpty && hasSnoozedAttention);

      personLeadingItems = <Widget>[
        for (final p in attentionPlans)
          WorkAttentionPlanCard(
            plan: p,
            pendingQuestionCount: mergedPlanQuestions[p.id] ?? 0,
            onTap: () => _openPlan(context, p.id),
            onSnooze: (duration) => _setPlanSnooze(context, p.id, duration),
          ),
        for (final entry in standaloneQuestions)
          WorkAttentionConversationCard(
            cardKey: Key(
              'shell.questionAttentionTile.${entry.question.questionId}',
            ),
            statusLabel: '待回答问题',
            title: (entry.question.title?.trim().isNotEmpty ?? false)
                ? entry.question.title!.trim()
                : (entry.question.questions.isNotEmpty &&
                      entry.question.questions.first.prompt.trim().isNotEmpty)
                ? entry.question.questions.first.prompt.trim()
                : '待回答问题',
            preview: entry.question.context,
            project: entry.question.ticketId != null
                ? ticketById[entry.question.ticketId!]?.projectLabel
                : null,
            icon: FLucideIcons.messageCircleQuestionMark,
            onTap: () {
              final pid = entry.question.planId;
              if (pid != null && pid > 0) {
                _openPlan(context, pid);
              } else {
                context.read<ShellLayoutCubit>().openMainSessionMessage(
                  'conv:${entry.itemId}',
                );
              }
            },
          ),
        for (final fb in fallbackPlanQuestions)
          WorkAttentionConversationCard(
            cardKey: Key('shell.planAttentionTile.${fb.planId}'),
            statusLabel: fb.count > 1 ? '待回答问题 (${fb.count})' : '待回答问题',
            title: '计划 #${fb.planId}',
            icon: FLucideIcons.messageCircleQuestionMark,
            onTap: () => _openPlan(context, fb.planId),
          ),
        for (final entry in standaloneProposals)
          WorkAttentionConversationCard(
            cardKey: Key(
              'shell.proposalAttentionTile.${entry.proposal.proposalId}',
            ),
            statusLabel: '待确认提案',
            title: entry.proposal.summary.trim().isNotEmpty
                ? entry.proposal.summary.trim()
                : '${entry.proposal.domain} · ${entry.proposal.action}',
            preview: entry.proposal.summary.trim().isNotEmpty
                ? '${entry.proposal.domain} · ${entry.proposal.action}'
                : null,
            project: entry.proposal.sourceTicketId != null
                ? ticketById[entry.proposal.sourceTicketId!]?.projectLabel
                : null,
            icon: FLucideIcons.shieldAlert,
            onTap: () => context
                .read<ShellLayoutCubit>()
                .openMainSessionMessage('conv:${entry.itemId}'),
          ),
      ];

      personTrailingItems = <Widget>[
        if (hasSnoozedAttention)
          _SnoozedAttentionSection(
            expanded: showSnoozedExpanded,
            snoozedPlans: snoozedAttentionPlans,
            snoozedTickets: snoozedPersonTickets,
            mergedPlanQuestions: mergedPlanQuestions,
            onToggle: () =>
                context.read<ShellLayoutCubit>().toggleSnoozedTickets(),
            onOpenPlan: (id) => _openPlan(context, id),
            onUnsnoozePlan: (id) => _setPlanSnooze(context, id, null),
            onOpenTicket: (t) => _openTicket(context, t),
            onUnsnoozeTicket: (id) => _setTicketSnooze(context, id, null),
          ),
      ];
      personColumnCount =
          attentionPlans.length +
          needsPerson.length +
          standaloneQuestions.length +
          fallbackPlanQuestions.length +
          standaloneProposals.length;
    }

    final isKanban = viewMode == 'kanban';
    _allowBoardShortcuts = isKanban;
    _currentOpenTicketId = selectedTicketId;
    _orderedVisibleTicketIds = isKanban
        ? <String>[
            for (final t in inProgress) t.id,
            for (final t in needsPerson) t.id,
            for (final t in ended) t.id,
            for (final t in archived) t.id,
          ]
        : const <String>[];
    final snoozeableSelectedIds = isKanban
        ? <String>[
            for (final id in board.selectedTicketIds)
              if (board.summaryById(id) case final t?
                  when TicketBoardCubit.canSnoozeTicket(t))
                id,
          ]
        : const <String>[];

    Widget buildMasterBody() => switch (viewMode) {
      'list' => _BoardListView(
        tickets: filtered,
        board: board,
        gov: gov,
        showTokens: showTokens,
        selectedTicketId: selectedTicketId,
        onOpenTicket: (t) => _openTicket(context, t),
        onStartBacklog: (t) => _startBacklogTicket(context, t),
      ),
      'plans' => Builder(
        builder: (plansCtx) {
          final fullPlans =
              widget.plans ??
              plansCtx.watch<PlansBloc?>()?.state ??
              const PlansState();
          return PlansStage(
            plans: fullPlans,
            gov: gov,
            board: board,
            scrollController: _plansScrollController,
            embeddedInWorkStage: true,
            searchFocusNode: widget.searchFocusNode,
            onCitePlanInMainSession: widget.onCitePlanInMainSession ?? (_) {},
            onDraftPlanInMainSession: widget.onDraftPlanInMainSession ?? () {},
          );
        },
      ),
      'deps' => BoardDependencyPlanView(
        tickets: filtered,
        allTickets: board.tickets,
        showTokens: showTokens,
        onOpenTicket: (t) => _openTicket(context, t),
        onStartBacklog: (t) => _startBacklogTicket(context, t),
      ),
      'artifacts' => Builder(
        builder: (artCtx) {
          final artDetail =
              widget.detail ??
              artCtx.watch<TicketDetailBloc?>()?.state ??
              const TicketDetailState();
          return DeliverablesLibraryView(
            board: board,
            detail: artDetail,
            avatarForRole: gov.avatarForRole,
            searchFocusNode: widget.searchFocusNode,
          );
        },
      ),
      _ => LayoutBuilder(
        builder: (context, constraints) {
          // Four equal-width hairline-divided columns fill wide screens
          // edge-to-edge, falling back to smooth horizontal scrolling
          // below 1043px so cards stay legible.
          const minColumnWidth = 260.0;
          const minBoardWidth = minColumnWidth * 4 + 3;
          final boardWidth = math.max(constraints.maxWidth, minBoardWidth);
          return SingleChildScrollView(
            controller: widget.scrollController,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: boardWidth,
              height: constraints.maxHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _BoardColumn(
                      columnKey: const Key('shell.board.column.working'),
                      title: '进行中',
                      accentColor: tokens.statusInfo,
                      count: inProgress.length,
                      tickets: inProgress,
                      board: board,
                      gov: gov,
                      showTokens: showTokens,
                      selectedTicketId: selectedTicketId,
                      selectedTicketIds: board.selectedTicketIds,
                      onOpenTicket: (t) => _openTicket(context, t),
                      onToggleSelectTicket: (t) =>
                          _toggleTicketCardSelection(context, t),
                      onStartBacklog: (t) => _startBacklogTicket(context, t),
                    ),
                  ),
                  Container(width: 1, color: tokens.hairline),
                  Expanded(
                    child: _BoardColumn(
                      columnKey: const Key('shell.board.column.person'),
                      title: '待你决定',
                      accentColor: tokens.dangerText,
                      count: personColumnCount,
                      tickets: needsPerson,
                      leadingItems: personLeadingItems,
                      trailingItems: personTrailingItems,
                      highlightAlert: true,
                      board: board,
                      gov: gov,
                      showTokens: showTokens,
                      selectedTicketId: selectedTicketId,
                      selectedTicketIds: board.selectedTicketIds,
                      onOpenTicket: (t) => _openTicket(context, t),
                      onToggleSelectTicket: (t) =>
                          _toggleTicketCardSelection(context, t),
                      onStartBacklog: (t) => _startBacklogTicket(context, t),
                      onSnoozeTicket: (t, d) =>
                          _setTicketSnooze(context, t.id, d),
                    ),
                  ),
                  Container(width: 1, color: tokens.hairline),
                  Expanded(
                    child: _BoardColumn(
                      columnKey: const Key('shell.board.column.ended'),
                      title: '已结束',
                      accentColor: tokens.statusSuccess,
                      count: ended.length,
                      tickets: ended,
                      board: board,
                      gov: gov,
                      showTokens: showTokens,
                      selectedTicketId: selectedTicketId,
                      selectedTicketIds: board.selectedTicketIds,
                      onOpenTicket: (t) => _openTicket(context, t),
                      onToggleSelectTicket: (t) =>
                          _toggleTicketCardSelection(context, t),
                      onStartBacklog: (t) => _startBacklogTicket(context, t),
                    ),
                  ),
                  Container(width: 1, color: tokens.hairline),
                  Expanded(
                    child: _BoardColumn(
                      columnKey: const Key('shell.board.column.archived'),
                      title: '已归档',
                      accentColor: tokens.textTertiary,
                      count: archived.length,
                      tickets: archived,
                      board: board,
                      gov: gov,
                      showTokens: showTokens,
                      selectedTicketId: selectedTicketId,
                      selectedTicketIds: board.selectedTicketIds,
                      onOpenTicket: (t) => _openTicket(context, t),
                      onToggleSelectTicket: (t) =>
                          _toggleTicketCardSelection(context, t),
                      onStartBacklog: (t) => _startBacklogTicket(context, t),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    };

    final externalIssuesOpen = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.externalIssuesDrawerOpen ?? false,
    );

    return ColoredBox(
      color: tokens.panel,
      child: Stack(
        children: [
          Column(
            key: const Key('shell.boardStage'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: tokens.panel,
                  border: Border(bottom: BorderSide(color: tokens.hairline)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SegmentedPillControl<String>(
                            items: const [
                              SegmentedPillItem<String>(
                                value: 'kanban',
                                label: '看板',
                                key: Key('shell.board.view.kanban'),
                              ),
                              SegmentedPillItem<String>(
                                value: 'list',
                                label: '列表',
                                key: Key('shell.board.view.list'),
                              ),
                              SegmentedPillItem<String>(
                                value: 'plans',
                                label: '计划',
                                key: Key('shell.board.view.plans'),
                              ),
                              SegmentedPillItem<String>(
                                value: 'deps',
                                label: '依赖拓扑',
                                key: Key('shell.board.view.deps'),
                              ),
                              SegmentedPillItem<String>(
                                value: 'artifacts',
                                label: '产物库',
                                key: Key('shell.board.view.artifacts'),
                              ),
                            ],
                            selected: viewMode,
                            onSelected: (mode) {
                              if (mode != 'kanban' &&
                                  board.selectedTicketIds.isNotEmpty) {
                                context
                                    .read<TicketBoardCubit>()
                                    .clearTicketSelection();
                              }
                              context.read<ShellLayoutCubit>().setBoardViewMode(
                                mode,
                              );
                            },
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (viewMode != 'plans')
                              Semantics(
                                container: true,
                                child: FPopover(
                                  popoverBuilder: (popoverCtx, controller) =>
                                      Padding(
                                        padding: const EdgeInsets.all(12),
                                        child: SizedBox(
                                          width: 220,
                                          child: FCheckbox(
                                            key: const Key(
                                              'shell.board.toggleTokens',
                                            ),
                                            label: const Text('显示 Token 与成本用量'),
                                            value: showTokens,
                                            onChange: (v) {
                                              context
                                                  .read<ShellLayoutCubit>()
                                                  .setBoardShowTokens(v);
                                            },
                                          ),
                                        ),
                                      ),
                                  builder: (btnCtx, controller, _) =>
                                      _BoardActionPill(
                                        key: const Key(
                                          'shell.board.viewOptionsButton',
                                        ),
                                        icon: FLucideIcons.slidersHorizontal,
                                        label: '视图',
                                        active: showTokens,
                                        onTap: controller.toggle,
                                      ),
                                ),
                              ),
                            _BoardActionPill(
                              key: const Key('shell.board.importIssueButton'),
                              icon: FLucideIcons.inbox,
                              label: 'Import Issue',
                              active: externalIssuesOpen,
                              onTap: () => context
                                  .read<ShellLayoutCubit>()
                                  .openExternalIssuesDrawer(),
                            ),
                            _BoardPrimaryButton(
                              key: const Key('shell.board.createTaskButton'),
                              icon: FLucideIcons.plus,
                              label: '新建任务',
                              onTap: () => showBoardCreateTaskDialog(
                                context,
                                gov: gov,
                                existingTickets: board.tickets,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (viewMode != 'plans' && viewMode != 'artifacts') ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 460),
                            child: StructuredSearchBar(
                              query: board.searchQuery,
                              schema: kTicketSearchSchema,
                              facets: buildTicketSearchFacets(board.tickets),
                              fieldKey: const Key('shell.board.searchField'),
                              clearButtonKey: const Key(
                                'shell.board.clearSearchButton',
                              ),
                              filterToggleKey: const Key(
                                'shell.board.filterToggle',
                              ),
                              suggestionsKey: const Key(
                                'shell.board.suggestions',
                              ),
                              activeFiltersKey: const Key(
                                'shell.board.activeFilters',
                              ),
                              suggestionKeyPrefix: 'shell.board.suggestion',
                              chipKeyPrefix: 'shell.board.chip',
                              focusNode: widget.searchFocusNode,
                              hint: '搜索任务，或输入 status: project: role:…',
                              suggestionLeadingBuilder:
                                  (ctx, item, highlighted) {
                                    if (item.kind ==
                                            StructuredSuggestionKind.value &&
                                        item.qualifierKey == 'role') {
                                      return RoleAvatar(
                                        roleName: item.insertText,
                                        avatar: gov.avatarForRole(
                                          item.insertText,
                                        ),
                                        size: 16,
                                      );
                                    }
                                    return Icon(
                                      defaultStructuredQualifierIcon(
                                        item.qualifierKey,
                                      ),
                                      size: 13.5,
                                      color: item.negated
                                          ? ctx.visualTokens.dangerText
                                          : (highlighted
                                                ? ctx.theme.colors.primary
                                                : ctx
                                                      .visualTokens
                                                      .textSecondary),
                                    );
                                  },
                              onQueryChanged: (q) =>
                                  _onSearchChanged(context, q),
                            ),
                          ),
                          if (board.searchQuery.isNotEmpty)
                            SearchResultStatus(
                              message:
                                  '匹配 ${filtered.length} / ${board.tickets.length}',
                              child: FBadge(
                                key: const Key('shell.board.searchChip'),
                                variant: FBadgeVariant.secondary,
                                child: Text(
                                  '匹配 ${filtered.length} / ${board.tickets.length}',
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (!isPlansOrArtifacts)
                WorkAttentionOverflowBanners(
                  hiddenSearchAttentionCount: hiddenSearchAttentionCount,
                  hiddenOtherProjectAttentionCount:
                      hiddenOtherProjectAttentionCount,
                  onClearSearch: () => _onSearchChanged(context, ''),
                  onClearProjectScope: () => context
                      .read<TicketBoardCubit>()
                      .projectScopeChanged(null),
                )
              else if ((board.selectedProjectScope?.trim().isNotEmpty ??
                      false) ||
                  board.searchQuery.trim().isNotEmpty)
                Builder(
                  builder: (overflowCtx) {
                    final overflowPlans = widget.plans != null
                        ? (
                            plans: widget.plans!.plans,
                            deletedPlanIds: widget.plans!.deletedPlanIds,
                            pendingHumanQuestionCounts:
                                widget.plans!.pendingHumanQuestionCounts,
                          )
                        : overflowCtx.select((PlansBloc? b) {
                            if (b == null) return null;
                            return (
                              plans: b.state.plans,
                              deletedPlanIds: b.state.deletedPlanIds,
                              pendingHumanQuestionCounts:
                                  b.state.pendingHumanQuestionCounts,
                            );
                          });
                    final overflowConversation = widget.session != null
                        ? widget.session!.conversationItems
                        : overflowCtx.select((MainSessionBloc? b) {
                            if (b == null) {
                              return const _BoardAttentionConversationSlice([]);
                            }
                            return _BoardAttentionConversationSlice.from(
                              b.state.conversationItems,
                            );
                          }).items;
                    final nowMs = DateTime.now().millisecondsSinceEpoch;
                    final plansList =
                        overflowPlans?.plans ?? const <PlanSummary>[];
                    final deletedPlanIds =
                        overflowPlans?.deletedPlanIds ?? const <int>{};
                    final pendingHumanQuestionCounts =
                        overflowPlans?.pendingHumanQuestionCounts ??
                        const <int, int>{};
                    final mergedPlanQuestions =
                        effectivePendingPlanQuestionCounts(
                          pendingPlanHumanQuestionCounts:
                              pendingHumanQuestionCounts,
                          conversationItems: overflowConversation,
                          nowMs: nowMs,
                        );
                    final hasActiveScope =
                        board.selectedProjectScope?.trim().isNotEmpty ?? false;
                    final hasActiveSearch = board.searchQuery.trim().isNotEmpty;
                    var overflowSearchCount = 0;
                    if (hasActiveSearch) {
                      final parsedQuery = board.parsedSearchQuery;
                      final trimmedScope = board.selectedProjectScope?.trim();
                      final filteredAttentionPlans = plansList
                          .where(
                            (p) =>
                                planNeedsPersonAttention(
                                  p,
                                  deletedPlanIds: deletedPlanIds,
                                  pendingPlanHumanQuestionCounts:
                                      mergedPlanQuestions,
                                ) &&
                                _planMatchesWorkFilters(
                                  p,
                                  parsedQuery: parsedQuery,
                                  trimmedScope: trimmedScope,
                                  nowMs: nowMs,
                                ),
                          )
                          .toList();
                      overflowSearchCount = hiddenAttentionBySearch(
                        board.tickets,
                        board.filteredTickets,
                        allPlans: plansList,
                        filteredPlans: filteredAttentionPlans,
                        deletedPlanIds: deletedPlanIds,
                        pendingPlanHumanQuestionCounts: mergedPlanQuestions,
                        conversationItems: overflowConversation,
                        projectScope: board.selectedProjectScope,
                        nowMs: nowMs,
                      );
                    }
                    final overflowOtherProjectCount = hasActiveScope
                        ? computeAttentionSummary(
                            tickets: board.tickets,
                            plans: plansList,
                            conversationItems: overflowConversation,
                            deletedPlanIds: deletedPlanIds,
                            pendingPlanHumanQuestionCounts: mergedPlanQuestions,
                            nowMs: nowMs,
                          ).hiddenInOtherProjects(board.selectedProjectScope)
                        : 0;
                    return WorkAttentionOverflowBanners(
                      hiddenSearchAttentionCount: overflowSearchCount,
                      hiddenOtherProjectAttentionCount:
                          overflowOtherProjectCount,
                      onClearSearch: () => _onSearchChanged(overflowCtx, ''),
                      onClearProjectScope: () => overflowCtx
                          .read<TicketBoardCubit>()
                          .projectScopeChanged(null),
                    );
                  },
                ),
              if (isKanban && board.selectedTicketIds.isNotEmpty)
                _BulkTriageActionBar(
                  selectedCount: board.selectedTicketIds.length,
                  busy: _bulkActionInProgress,
                  canSnooze: snoozeableSelectedIds.isNotEmpty,
                  onSnooze: (duration) => _runBulkAction(
                    context,
                    actionLabel: '暂缓',
                    targetIds: snoozeableSelectedIds,
                    action: (ids) =>
                        context.read<TicketBoardCubit>().bulkSnoozeTickets(
                          ids,
                          snoozedUntil: DateTime.now()
                              .add(duration)
                              .millisecondsSinceEpoch,
                        ),
                  ),
                  onClose: () => _bulkCloseSelected(context),
                  onArchive: () => _bulkArchiveSelected(context),
                  onClear: () =>
                      context.read<TicketBoardCubit>().clearTicketSelection(),
                ),
              Expanded(child: buildMasterBody()),
            ],
          ),
          if (externalIssuesOpen)
            Positioned.fill(
              child: ExternalIssuesDrawerOverlay(
                gov: gov,
                onClose: () => context
                    .read<ShellLayoutCubit>()
                    .closeExternalIssuesDrawer(),
                onJumpToTicket: (ticketId) =>
                    openLinkedTicketInDock(context, ticketId),
              ),
            ),
        ],
      ),
    );
  }
}

typedef _CardFooterStatus = ({String label, Color color, bool spinning});

_CardFooterStatus _resolveCardFooterStatus(
  TicketSummary t,
  List<TicketActivity> activities,
  AppVisualTokens tokens,
) {
  final detail = _compactSingleLine(t.statusDetail);
  if (t.phase == TicketPhase.working) {
    final latest = activities.isNotEmpty ? activities.last : null;
    final activityText = latest != null ? _formatActivityBrief(latest) : null;
    return (
      label: activityText ?? detail ?? t.displayPhaseLabel,
      color: tokens.statusInfo,
      spinning: true,
    );
  }
  if (t.phase == TicketPhase.personReview) {
    return (
      label: detail ?? t.displayPhaseLabel,
      color: tokens.statusWarning,
      spinning: false,
    );
  }
  if (t.phase.needsPerson) {
    return (
      label: detail ?? t.displayPhaseLabel,
      color: tokens.dangerText,
      spinning: false,
    );
  }
  if (t.phase == TicketPhase.workingQueued || t.isWaitingDeps || t.isRetrying) {
    return (
      label: detail ?? t.displayPhaseLabel,
      color: tokens.statusWarning,
      spinning: false,
    );
  }
  if (t.phase == TicketPhase.ended) {
    final label = switch (t.endedReason) {
      'ready' => '已完成',
      'closed' => '已关闭',
      _ => '已结束',
    };
    return (label: label, color: tokens.statusSuccess, spinning: false);
  }
  if (t.phase == TicketPhase.archived) {
    return (label: '已归档', color: tokens.textTertiary, spinning: false);
  }
  return (
    label: detail ?? t.displayPhaseLabel,
    color: tokens.textSecondary,
    spinning: false,
  );
}

String? _compactSingleLine(String? raw) {
  final s = raw?.trim();
  if (s == null || s.isEmpty) return null;
  final firstLine = s.split(RegExp(r'[\r\n]+')).first.trim();
  return firstLine.isEmpty ? null : firstLine;
}

String? _formatActivityBrief(TicketActivity activity) {
  final text = _compactSingleLine(activity.text);
  if (text == null) return null;
  if (activity.isTool) return '调用 $text';
  return text;
}

int? _ticketTimestamp(TicketSummary t, List<TicketActivity> activities) {
  if (activities.isNotEmpty && activities.last.at > 0) {
    final actAt = activities.last.at;
    final upd = t.updatedAt ?? 0;
    return actAt > upd ? actAt : upd;
  }
  return t.updatedAt ?? t.archivedAt ?? t.createdAt;
}

class _BoardColumn extends StatelessWidget {
  final Key columnKey;
  final String title;
  final Color accentColor;
  final int count;
  final List<TicketSummary> tickets;
  final bool highlightAlert;
  final TicketBoardState board;
  final GovernanceState gov;
  final bool showTokens;
  final String? selectedTicketId;
  final Set<String> selectedTicketIds;
  final List<Widget> leadingItems;
  final List<Widget> trailingItems;
  final void Function(TicketSummary ticket) onOpenTicket;
  final void Function(TicketSummary ticket)? onToggleSelectTicket;
  final void Function(TicketSummary ticket) onStartBacklog;
  final void Function(TicketSummary ticket, Duration duration)? onSnoozeTicket;

  const _BoardColumn({
    required this.columnKey,
    required this.title,
    required this.accentColor,
    required this.count,
    required this.tickets,
    this.leadingItems = const [],
    this.trailingItems = const [],
    this.highlightAlert = false,
    required this.board,
    required this.gov,
    required this.showTokens,
    this.selectedTicketId,
    this.selectedTicketIds = const {},
    required this.onOpenTicket,
    this.onToggleSelectTicket,
    required this.onStartBacklog,
    this.onSnoozeTicket,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isEmpty =
        leadingItems.isEmpty && tickets.isEmpty && trailingItems.isEmpty;
    final totalItems =
        leadingItems.length + tickets.length + trailingItems.length;
    return SizedBox.expand(
      key: columnKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: accentColor,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusMicro,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      title,
                      style: theme.typography.body.sm.copyWith(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: accentColor,
                        letterSpacing: -0.1,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: tokens.textTertiary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: isEmpty
                ? Center(
                    child: Text(
                      '暂无工单',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        color: tokens.textTertiary,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                    itemCount: totalItems,
                    itemBuilder: (context, idx) {
                      if (idx < leadingItems.length) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: leadingItems[idx],
                        );
                      }
                      final ticketIdx = idx - leadingItems.length;
                      if (ticketIdx < tickets.length) {
                        final t = tickets[ticketIdx];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _KanbanTicketCard(
                            ticket: t,
                            board: board,
                            gov: gov,
                            highlightAlert: highlightAlert,
                            selected: t.id == selectedTicketId,
                            checked: selectedTicketIds.contains(t.id),
                            multiSelectActive: selectedTicketIds.isNotEmpty,
                            showTokens: showTokens,
                            onOpen: () => onOpenTicket(t),
                            onToggleSelect: onToggleSelectTicket == null
                                ? null
                                : () => onToggleSelectTicket!(t),
                            onStartBacklog: () => onStartBacklog(t),
                            onSnooze: onSnoozeTicket == null
                                ? null
                                : (d) => onSnoozeTicket!(t, d),
                          ),
                        );
                      }
                      final trailingIdx = ticketIdx - tickets.length;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: trailingItems[trailingIdx],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _KanbanTicketCard extends StatefulWidget {
  final TicketSummary ticket;
  final TicketBoardState board;
  final GovernanceState gov;
  final bool highlightAlert;
  final bool selected;
  final bool checked;
  final bool multiSelectActive;
  final bool showTokens;
  final VoidCallback onOpen;
  final VoidCallback? onToggleSelect;
  final VoidCallback onStartBacklog;
  final ValueChanged<Duration>? onSnooze;

  const _KanbanTicketCard({
    required this.ticket,
    required this.board,
    required this.gov,
    required this.highlightAlert,
    this.selected = false,
    this.checked = false,
    this.multiSelectActive = false,
    required this.showTokens,
    required this.onOpen,
    this.onToggleSelect,
    required this.onStartBacklog,
    this.onSnooze,
  });

  @override
  State<_KanbanTicketCard> createState() => _KanbanTicketCardState();
}

class _KanbanTicketCardState extends State<_KanbanTicketCard> {
  bool _hovered = false;
  bool _cardFocused = false;
  bool _checkboxFocused = false;

  @override
  Widget build(BuildContext context) {
    final ticket = widget.ticket;
    final board = widget.board;
    final gov = widget.gov;
    final highlightAlert = widget.highlightAlert;
    final selected = widget.selected;
    final checked = widget.checked;
    final showTokens = widget.showTokens;
    final onOpen = widget.onOpen;
    final onToggleSelect = widget.onToggleSelect;
    final onStartBacklog = widget.onStartBacklog;
    final onSnooze = widget.onSnooze;
    final showCheckbox =
        onToggleSelect != null &&
        (checked ||
            _hovered ||
            _cardFocused ||
            _checkboxFocused ||
            widget.multiSelectActive);

    final theme = context.theme;
    final tokens = context.visualTokens;
    final selectedActivities = context.select(
      (TicketBoardCubit? c) => c?.state.activitiesFor(ticket.id),
    );
    final activities =
        (selectedActivities != null && selectedActivities.isNotEmpty)
        ? selectedActivities
        : board.activitiesFor(ticket.id);
    final status = _resolveCardFooterStatus(ticket, activities, tokens);
    final elapsed = formatCompactElapsed(_ticketTimestamp(ticket, activities));
    final scope = realProjectScope(ticket);
    final slug = ticket.shortName.trim().isNotEmpty
        ? ticket.shortName.trim()
        : ticket.id;
    final showScopeInline =
        scope != null &&
        board.selectedProjectScope == null &&
        scope.toLowerCase() != slug.toLowerCase();

    FollowedLinkRef? prRef;
    FollowedLink? prLink;
    for (final link in ticket.follows) {
      final parsed = parseFollowedLinkRef(link);
      if (parsed != null) {
        prRef = parsed;
        prLink = link;
        break;
      }
    }

    final monoMeta = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.35,
      color: tokens.textSecondary,
    );
    final monoMuted = monoMeta.copyWith(color: tokens.textTertiary);
    final hasRole = ticket.role != null && ticket.role!.trim().isNotEmpty;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: FocusableInteractiveControl(
        key: Key('shell.board.card.${ticket.id}'),
        onTap: onOpen,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        semanticLabel: ticket.displayTitle,
        excludeSemantics: false,
        explicitChildNodes: true,
        onFocusChanged: (focused) => setState(() => _cardFocused = focused),
        child: _BoardCardSurface(
          alertTint: highlightAlert,
          selected: selected || checked,
          checked: checked,
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      12,
                      14,
                      prRef != null && prLink != null ? 7 : 11,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ExcludeSemantics(
                          child: Text(
                            ticket.displayTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.sm.copyWith(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              height: 1.35,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                        if (ticket.worker != null ||
                            ticket.externalIssue != null) ...[
                          const SizedBox(height: 7),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (ticket.worker != null)
                                TicketWorkerChip(
                                  key: Key('shell.board.worker.${ticket.id}'),
                                  worker: ticket.worker!,
                                ),
                              if (ticket.externalIssue != null)
                                Container(
                                  key: Key(
                                    'shell.board.externalIssue.${ticket.id}',
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: ticket.externalIssue!.isLinear
                                        ? tokens.statusInfoSurface
                                        : tokens.softCard,
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radius2xs,
                                    ),
                                    border: Border.all(
                                      color: tokens.borderSubtle,
                                    ),
                                  ),
                                  child: Text(
                                    '${ticket.externalIssue!.isLinear ? 'L' : 'G'} ${ticket.externalIssue!.identifier}',
                                    style: monoMeta.copyWith(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 9),
                        Row(
                          children: [
                            Icon(
                              FLucideIcons.gitBranch,
                              size: 12.5,
                              color: tokens.textTertiary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(text: slug, style: monoMeta),
                                    if (showScopeInline) ...[
                                      TextSpan(text: ' · ', style: monoMuted),
                                      TextSpan(text: scope, style: monoMuted),
                                    ],
                                  ],
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        if (prRef != null && prLink != null) ...[
                          const SizedBox(height: 4),
                          _BoardPrRefActions(
                            keyPrefix: 'shell.board.pr.${ticket.id}',
                            prRef: prRef,
                            url: prLink.url,
                            projectScope: ticket.project ?? scope,
                            compact: false,
                            monoMeta: monoMeta,
                            monoMuted: monoMuted,
                          ),
                        ],
                        if (ticket.dependsOn.isNotEmpty ||
                            ticket.blocks.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(
                                FLucideIcons.link2,
                                size: 12.5,
                                color: tokens.textTertiary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  [
                                    if (ticket.dependsOn.isNotEmpty)
                                      '等待 ${ticket.dependsOn.length}',
                                    if (ticket.blocks.isNotEmpty)
                                      '阻塞 ${ticket.blocks.length}',
                                  ].join(' · '),
                                  style: monoMuted,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (showTokens && ticket.usageSummary != null) ...[
                          const SizedBox(height: 4),
                          Row(
                            key: Key('shell.board.tokens.${ticket.id}'),
                            children: [
                              Icon(
                                FLucideIcons.coins,
                                size: 12,
                                color: tokens.textTertiary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  formatTicketUsagePill(ticket.usageSummary!),
                                  style: monoMuted,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  Container(
                    height: 1,
                    color: highlightAlert
                        ? tokens.alertDivider
                        : tokens.hairline,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
                    child: Row(
                      children: [
                        if (status.spinning) ...[
                          _CompactWorkingSpinner(color: status.color),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            status.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: status.color,
                              height: 1.3,
                            ),
                          ),
                        ),
                        if (onSnooze != null) ...[
                          const SizedBox(width: 6),
                          EditorialSnoozeMenu(
                            triggerKey: Key(
                              'shell.ticketTile.snoozeTrigger.${ticket.id}',
                            ),
                            key4h: Key(
                              'shell.ticketTile.snooze.4h.${ticket.id}',
                            ),
                            key1d: Key(
                              'shell.ticketTile.snooze.1d.${ticket.id}',
                            ),
                            key3d: Key(
                              'shell.ticketTile.snooze.3d.${ticket.id}',
                            ),
                            compact: true,
                            onSnooze: onSnooze,
                          ),
                        ],
                        if (hasRole) ...[
                          const SizedBox(width: 6),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              RoleAvatar(
                                roleName: ticket.role!,
                                avatar: gov.avatarForRole(ticket.role),
                                size: 18,
                              ),
                              const SizedBox(width: 4),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 112,
                                ),
                                child: Text(
                                  ticket.role!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: tokens.textSecondary,
                                    height: 1.2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (ticket.isBacklog) ...[
                          const SizedBox(width: 8),
                          FButton(
                            key: Key('shell.board.start.${ticket.id}'),
                            variant: FButtonVariant.outline,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: onStartBacklog,
                            child: const Text('立即开始'),
                          ),
                        ] else if (elapsed != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            elapsed,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              fontWeight: FontWeight.w400,
                              color: tokens.textTertiary,
                              height: 1.2,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              PositionedDirectional(
                top: 6,
                end: 6,
                child: IgnorePointer(
                  ignoring: !showCheckbox,
                  child: ExcludeFocus(
                    excluding: !showCheckbox,
                    child: ExcludeSemantics(
                      excluding: !showCheckbox,
                      child: AnimatedOpacity(
                        duration:
                            FocusableInteractiveControl.transitionDuration(
                              context,
                            ),
                        opacity: showCheckbox ? 1.0 : 0.0,
                        child: FocusableInteractiveControl(
                          key: Key('shell.board.card.checkbox.${ticket.id}'),
                          onTap: onToggleSelect,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          selected: checked,
                          checked: checked,
                          semanticLabel: checked
                              ? '取消选择 ${ticket.displayTitle}'
                              : '选择 ${ticket.displayTitle}',
                          onFocusChanged: (focused) =>
                              setState(() => _checkboxFocused = focused),
                          child: MinTargetBox(
                            child: Container(
                              width: 18,
                              height: 18,
                              decoration: BoxDecoration(
                                color: checked
                                    ? theme.colors.primary
                                    : tokens.canvas,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusXs,
                                ),
                                border: Border.all(
                                  color: checked
                                      ? theme.colors.primary
                                      : tokens.borderFocus,
                                ),
                                boxShadow: tokens.cardShadow,
                              ),
                              alignment: Alignment.center,
                              child: checked
                                  ? Icon(
                                      FLucideIcons.check,
                                      size: 12,
                                      color: theme.colors.primaryForeground,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BulkTriageActionBar extends StatelessWidget {
  final int selectedCount;
  final bool busy;
  final bool canSnooze;
  final ValueChanged<Duration> onSnooze;
  final VoidCallback onClose;
  final VoidCallback onArchive;
  final VoidCallback onClear;

  const _BulkTriageActionBar({
    required this.selectedCount,
    required this.busy,
    required this.canSnooze,
    required this.onSnooze,
    required this.onClose,
    required this.onArchive,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Container(
        key: const Key('shell.board.bulkActionBar'),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: tokens.canvas,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          border: Border.all(color: tokens.borderSubtle),
          boxShadow: tokens.cardShadow,
        ),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: theme.colors.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    LiveStatusRegion(
                      label: '已选 $selectedCount 项',
                      kind: LiveStatusKind.status,
                      minInterval: const Duration(milliseconds: 500),
                      child: Text(
                        '已选 $selectedCount 项',
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                Container(width: 1, height: 16, color: tokens.hairline),
                EditorialSnoozeMenu(
                  triggerKey: const Key('shell.board.bulk.snooze'),
                  key4h: const Key('shell.board.bulk.snooze.4h'),
                  key1d: const Key('shell.board.bulk.snooze.1d'),
                  key3d: const Key('shell.board.bulk.snooze.3d'),
                  disabled: busy || !canSnooze,
                  compact: true,
                  label: '暂缓',
                  onSnooze: onSnooze,
                ),
                FButton(
                  key: const Key('shell.board.bulk.close'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: busy ? null : onClose,
                  child: const Text('关闭'),
                ),
                FButton(
                  key: const Key('shell.board.bulk.archive'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: busy ? null : onArchive,
                  child: const Text('归档'),
                ),
                if (busy)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: FCircularProgress(),
                  ),
              ],
            ),
            FButton(
              key: const Key('shell.board.bulk.clear'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: busy ? null : onClear,
              child: const Text('取消选择'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SnoozedAttentionSection extends StatelessWidget {
  final bool expanded;
  final List<PlanSummary> snoozedPlans;
  final List<TicketSummary> snoozedTickets;
  final Map<int, int> mergedPlanQuestions;
  final VoidCallback onToggle;
  final ValueChanged<int> onOpenPlan;
  final ValueChanged<int> onUnsnoozePlan;
  final ValueChanged<TicketSummary> onOpenTicket;
  final ValueChanged<String> onUnsnoozeTicket;

  const _SnoozedAttentionSection({
    required this.expanded,
    required this.snoozedPlans,
    required this.snoozedTickets,
    required this.mergedPlanQuestions,
    required this.onToggle,
    required this.onOpenPlan,
    required this.onUnsnoozePlan,
    required this.onOpenTicket,
    required this.onUnsnoozeTicket,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final total = snoozedPlans.length + snoozedTickets.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FocusableInteractiveControl(
          key: const Key('shell.snoozedTicketsToggle'),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          semanticLabel: '已暂缓 ($total)',
          expanded: expanded,
          onTap: onToggle,
          builder: (context, hovered, focused) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: hovered ? tokens.hover : tokens.panel,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(color: tokens.hairline),
            ),
            child: Row(
              children: [
                AnimatedDisclosureChevron(
                  expanded: expanded,
                  size: 13,
                  color: tokens.textTertiary,
                ),
                const SizedBox(width: 6),
                Icon(
                  FLucideIcons.bellOff,
                  size: 12.5,
                  color: tokens.textTertiary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      '已暂缓',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ),
                ),
                Text(
                  '$total',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11.5,
                    color: tokens.textTertiary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedDisclosure(
          key: const ValueKey('shell.tier.snoozed'),
          expanded: expanded,
          builder: (_) => Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final p in snoozedPlans)
                  WorkAttentionPlanCard(
                    plan: p,
                    compact: true,
                    pendingQuestionCount: mergedPlanQuestions[p.id] ?? 0,
                    onTap: () => onOpenPlan(p.id),
                    onUnsnooze: () => onUnsnoozePlan(p.id),
                  ),
                for (final t in snoozedTickets)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: FocusableInteractiveControl(
                      key: Key('shell.board.card.${t.id}'),
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                      semanticLabel: '已暂缓工单：${t.displayTitle}',
                      onTap: () => onOpenTicket(t),
                      builder: (context, hovered, focused) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: hovered ? tokens.hover : tokens.card,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusSm,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: Row(
                          children: [
                            const StatusIcon(
                              tone: StatusTone.attention,
                              size: 13,
                              slotSize: 13,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                t.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 12.5,
                                  color: tokens.textSecondary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (t.snoozedUntil != null) ...[
                              Text(
                                formatRemainingSnoozeShort(t.snoozedUntil),
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  color: tokens.textTertiary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            EditorialGhostAction(
                              key: Key('shell.ticketTile.unsnooze.${t.id}'),
                              label: '恢复提醒',
                              compact: true,
                              foregroundColor: tokens.textPrimary,
                              onTap: () => onUnsnoozeTicket(t.id),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _BoardListView extends StatefulWidget {
  final List<TicketSummary> tickets;
  final TicketBoardState board;
  final GovernanceState gov;
  final bool showTokens;
  final String? selectedTicketId;
  final void Function(TicketSummary ticket) onOpenTicket;
  final void Function(TicketSummary ticket) onStartBacklog;

  const _BoardListView({
    required this.tickets,
    required this.board,
    required this.gov,
    required this.showTokens,
    this.selectedTicketId,
    required this.onOpenTicket,
    required this.onStartBacklog,
  });

  @override
  State<_BoardListView> createState() => _BoardListViewState();
}

class _BoardListViewState extends State<_BoardListView> {
  bool _archivedExpanded = false;
  bool _wasAutoExpanded = false;
  bool _expandedBeforeAuto = false;

  static bool _shouldAutoExpandArchived(
    List<TicketSummary> tickets,
    TicketBoardState board,
  ) {
    var hasArchived = false;
    var hasActive = false;
    for (final t in tickets) {
      if (t.phase.isArchived) {
        hasArchived = true;
      } else {
        hasActive = true;
      }
      if (hasArchived && hasActive) break;
    }
    if (!hasArchived) return false;
    return ticketSearchQueryRequestsArchived(board.parsedSearchQuery) ||
        (!hasActive && board.searchQuery.trim().isNotEmpty);
  }

  int _compareTicketsDesc(TicketSummary a, TicketSummary b) {
    final aTs = _ticketTimestamp(a, widget.board.activitiesFor(a.id)) ?? 0;
    final bTs = _ticketTimestamp(b, widget.board.activitiesFor(b.id)) ?? 0;
    if (aTs != bTs) return bTs.compareTo(aTs);
    final aCreated = a.createdAt ?? 0;
    final bCreated = b.createdAt ?? 0;
    if (aCreated != bCreated) return bCreated.compareTo(aCreated);
    return a.id.compareTo(b.id);
  }

  @override
  void initState() {
    super.initState();
    _wasAutoExpanded = _shouldAutoExpandArchived(widget.tickets, widget.board);
    if (_wasAutoExpanded) {
      _archivedExpanded = true;
    }
  }

  @override
  void didUpdateWidget(covariant _BoardListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nowAuto = _shouldAutoExpandArchived(widget.tickets, widget.board);
    if (nowAuto && !_wasAutoExpanded) {
      _expandedBeforeAuto = _archivedExpanded;
      _archivedExpanded = true;
    } else if (!nowAuto && _wasAutoExpanded) {
      _archivedExpanded = _expandedBeforeAuto;
    }
    _wasAutoExpanded = nowAuto;
  }

  Widget _buildTicketRow(
    BuildContext context,
    TicketSummary t, {
    required TextStyle monoMuted,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final board = widget.board;
    final gov = widget.gov;
    final showTokens = widget.showTokens;
    final selectedTicketId = widget.selectedTicketId;
    return Builder(
      builder: (rowCtx) {
        final selectedActivities = rowCtx.select(
          (TicketBoardCubit? c) => c?.state.activitiesFor(t.id),
        );
        final activities =
            (selectedActivities != null && selectedActivities.isNotEmpty)
            ? selectedActivities
            : board.activitiesFor(t.id);
        final status = _resolveCardFooterStatus(t, activities, tokens);
        final elapsed = formatCompactElapsed(_ticketTimestamp(t, activities));
        final scope = realProjectScope(t);
        final slug = t.shortName.trim().isNotEmpty ? t.shortName.trim() : t.id;
        final hasRole = t.role != null && t.role!.trim().isNotEmpty;
        FollowedLinkRef? prRef;
        FollowedLink? prLink;
        for (final link in t.follows) {
          final parsed = parseFollowedLinkRef(link);
          if (parsed != null) {
            prRef = parsed;
            prLink = link;
            break;
          }
        }
        return FocusableInteractiveControl(
          key: Key('shell.board.list.row.${t.id}'),
          onTap: () => widget.onOpenTicket(t),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          semanticLabel: '${t.title}，${t.phase.label}',
          child: _BoardCardSurface(
            alertTint: t.phase.needsPerson,
            selected: t.id == selectedTicketId,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isCompact = constraints.maxWidth < 520;
                  return Row(
                    children: [
                      if (hasRole)
                        RoleAvatar(
                          roleName: t.role!,
                          avatar: gov.avatarForRole(t.role),
                          size: 20,
                        )
                      else
                        _FallbackCardIcon(tokens: tokens),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.typography.body.sm.copyWith(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: tokens.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: isCompact ? 8 : 12,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      FLucideIcons.gitBranch,
                                      size: 12,
                                      color: tokens.textTertiary,
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        slug,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: monoMuted,
                                      ),
                                    ),
                                  ],
                                ),
                                if (scope != null)
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        FLucideIcons.folderGit2,
                                        size: 12,
                                        color: tokens.textTertiary,
                                      ),
                                      const SizedBox(width: 5),
                                      Flexible(
                                        child: Text(
                                          scope,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: monoMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                if (t.worker != null)
                                  TicketWorkerChip(
                                    key: Key('shell.board.list.worker.${t.id}'),
                                    worker: t.worker!,
                                  ),
                                if (prRef != null && prLink != null)
                                  _BoardPrRefActions(
                                    keyPrefix: 'shell.board.list.pr.${t.id}',
                                    prRef: prRef,
                                    url: prLink.url,
                                    projectScope: t.project ?? scope,
                                    compact: true,
                                    monoMeta: monoMuted,
                                    monoMuted: monoMuted,
                                  ),
                                if (t.dependsOn.isNotEmpty)
                                  Text(
                                    '依赖 ${t.dependsOn.length}',
                                    style: monoMuted,
                                  ),
                                if (t.blocks.isNotEmpty)
                                  Text(
                                    '阻塞 ${t.blocks.length}',
                                    style: monoMuted,
                                  ),
                                if (showTokens && t.usageSummary != null)
                                  Text(
                                    formatTicketUsagePill(t.usageSummary!),
                                    key: Key('shell.board.tokens.${t.id}'),
                                    style: monoMuted,
                                  ),
                                if (isCompact && elapsed != null)
                                  Text(
                                    elapsed,
                                    key: Key(
                                      'shell.board.list.elapsed.${t.id}',
                                    ),
                                    style: monoMuted.copyWith(
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: isCompact ? 8 : 12),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (status.spinning) ...[
                            _CompactWorkingSpinner(color: status.color),
                            const SizedBox(width: 6),
                          ] else ...[
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: status.color,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusMicro,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: isCompact ? 88 : 160,
                            ),
                            child: Text(
                              status.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: status.color,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (!isCompact && elapsed != null) ...[
                        const SizedBox(width: 12),
                        Text(
                          elapsed,
                          key: Key('shell.board.list.elapsed.${t.id}'),
                          style: monoMuted.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      if (t.isBacklog) ...[
                        SizedBox(width: isCompact ? 6 : 10),
                        CompactActionCluster(
                          collapseBelowWidth: 320,
                          availableWidth: constraints.maxWidth,
                          overflowButtonKey: Key(
                            'shell.board.list.more.${t.id}',
                          ),
                          secondaryActions: [
                            CompactActionItem(
                              key: Key('shell.board.start.${t.id}'),
                              label: '立即开始',
                              icon: FLucideIcons.play,
                              variant: FButtonVariant.outline,
                              onPress: () => widget.onStartBacklog(t),
                            ),
                          ],
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildArchivedHeader(
    BuildContext context, {
    required int count,
    required bool expanded,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      key: const Key('shell.board.list.archivedToggle'),
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      semanticLabel: '已归档 ($count)',
      expanded: expanded,
      onTap: () => setState(() => _archivedExpanded = !_archivedExpanded),
      builder: (context, hovered, focused) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: hovered ? tokens.hover : tokens.panel,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: Border.all(color: tokens.hairline),
        ),
        child: Row(
          children: [
            AnimatedDisclosureChevron(
              expanded: expanded,
              size: 13,
              color: tokens.textTertiary,
            ),
            const SizedBox(width: 6),
            Icon(FLucideIcons.archive, size: 13, color: tokens.textTertiary),
            const SizedBox(width: 6),
            Expanded(
              child: SemanticHeading(
                level: 2,
                child: Text(
                  '已归档',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
            ),
            Text(
              '$count',
              style: theme.typography.body.xs.copyWith(
                fontSize: 12,
                color: tokens.textTertiary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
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
    final tickets = widget.tickets;
    if (tickets.isEmpty) {
      return Center(
        key: const Key('shell.board.listView'),
        child: Text(
          '暂无工单',
          style: theme.typography.body.sm.copyWith(color: tokens.textTertiary),
        ),
      );
    }
    final activeTickets = <TicketSummary>[];
    final archivedTickets = <TicketSummary>[];
    for (final t in tickets) {
      if (t.phase.isArchived) {
        archivedTickets.add(t);
      } else {
        activeTickets.add(t);
      }
    }
    activeTickets.sort(_compareTicketsDesc);
    archivedTickets.sort(_compareTicketsDesc);

    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: tokens.textTertiary,
    );
    final hasArchived = archivedTickets.isNotEmpty;
    final totalItems =
        activeTickets.length +
        (hasArchived ? 1 : 0) +
        (hasArchived && _archivedExpanded ? archivedTickets.length : 0);

    return ListView.separated(
      key: const Key('shell.board.listView'),
      padding: const EdgeInsets.all(16),
      itemCount: totalItems,
      separatorBuilder: (_, idx) {
        if (hasArchived &&
            activeTickets.isNotEmpty &&
            idx == activeTickets.length - 1) {
          return const SizedBox(height: 14);
        }
        return const SizedBox(height: 8);
      },
      itemBuilder: (context, idx) {
        if (idx < activeTickets.length) {
          return _buildTicketRow(
            context,
            activeTickets[idx],
            monoMuted: monoMuted,
          );
        }
        final archivedHeaderIdx = activeTickets.length;
        if (hasArchived && idx == archivedHeaderIdx) {
          return _buildArchivedHeader(
            context,
            count: archivedTickets.length,
            expanded: _archivedExpanded,
          );
        }
        final archivedIdx = idx - archivedHeaderIdx - 1;
        return _buildTicketRow(
          context,
          archivedTickets[archivedIdx],
          monoMuted: monoMuted,
        );
      },
    );
  }
}

class _FallbackCardIcon extends StatelessWidget {
  final AppVisualTokens tokens;

  const _FallbackCardIcon({required this.tokens});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        color: tokens.hover,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      ),
      alignment: Alignment.center,
      child: Icon(FLucideIcons.sparkles, size: 12, color: tokens.textSecondary),
    );
  }
}

/// Compact rotating arc icon for actively running cards; stays static in test
/// bindings and when reduced motion is enabled so `pumpAndSettle` completes.
class _CompactWorkingSpinner extends StatefulWidget {
  final Color color;

  const _CompactWorkingSpinner({required this.color});

  @override
  State<_CompactWorkingSpinner> createState() => _CompactWorkingSpinnerState();
}

class _CompactWorkingSpinnerState extends State<_CompactWorkingSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool _shouldAnimate(BuildContext context) =>
      shouldRunRepeatingMotion(context);

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_shouldAnimate(context)) {
      if (!_controller.isAnimating) _controller.repeat();
    } else if (_controller.isAnimating) {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(FLucideIcons.loaderCircle, size: 12, color: widget.color);
    if (!_shouldAnimate(context)) return icon;
    return RotationTransition(turns: _controller, child: icon);
  }
}

/// High-contrast monochrome primary CTA button matching the crisp `+ Task`
/// button in dark/light mode (`tokens.actionBg` / `tokens.actionFg`).
class _BoardPrimaryButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _BoardPrimaryButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  State<_BoardPrimaryButton> createState() => _BoardPrimaryButtonState();
}

class _BoardPrimaryButtonState extends State<_BoardPrimaryButton> {
  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusSm);
    return FocusableInteractiveControl(
      onTap: widget.onTap,
      semanticLabel: widget.label,
      borderRadius: radius,
      builder: (context, hovered, focused) => AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: hovered ? tokens.actionBgHover : tokens.actionBg,
          borderRadius: radius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(widget.icon, size: 13.5, color: tokens.actionFg),
            const SizedBox(width: 5),
            Text(
              widget.label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: tokens.actionFg,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Subtle bordered secondary pill used for the Board `视图` popover trigger.
class _BoardActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _BoardActionPill({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final radius = BorderRadius.circular(AppVisualTokens.radiusSm);
    return FocusableInteractiveControl(
      onTap: onTap,
      selected: active,
      semanticLabel: label,
      borderRadius: radius,
      builder: (context, hovered, focused) => AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? tokens.active
              : hovered
              ? tokens.hover
              : Colors.transparent,
          borderRadius: radius,
          border: Border.all(
            color: active || hovered ? tokens.borderFocus : tokens.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: active || hovered
                  ? tokens.textPrimary
                  : tokens.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: active || hovered
                    ? tokens.textPrimary
                    : tokens.textSecondary,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Kanban card / list row surface: lifted crisp 1px bordered container, with
/// optional coral-tinted border & wash for `待你决定` cards.
class _BoardCardSurface extends StatefulWidget {
  final Widget child;
  final bool alertTint;
  final bool selected;
  final bool checked;

  const _BoardCardSurface({
    required this.child,
    this.alertTint = false,
    this.selected = false,
    this.checked = false,
  });

  @override
  State<_BoardCardSurface> createState() => _BoardCardSurfaceState();
}

class _BoardCardSurfaceState extends State<_BoardCardSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final bg = widget.checked
        ? tokens.softCard
        : widget.alertTint
        ? (_hovered ? tokens.alertSurfaceHover : tokens.alertSurface)
        : (_hovered ? tokens.cardHover : tokens.elevated);
    final border = widget.selected
        ? context.theme.colors.primary
        : widget.alertTint
        ? (_hovered ? tokens.alertBorderHover : tokens.alertBorder)
        : (_hovered ? tokens.borderFocus : tokens.borderSubtle);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          border: Border.all(color: border),
        ),
        child: widget.child,
      ),
    );
  }
}

bool _hasPendingAttentionCard(ConversationItemView item) {
  if (item.planCard != null || item.planNotice != null) return true;
  final q = item.questionCard;
  if (q != null && q.isPending && !q.isAgentTargeted) return true;
  for (final prop in item.allProposalCards) {
    if (prop.isPending) return true;
  }
  return false;
}

class _BoardAttentionConversationSlice extends Equatable {
  final List<ConversationItemView> items;

  const _BoardAttentionConversationSlice(this.items);

  factory _BoardAttentionConversationSlice.from(
    List<ConversationItemView> all,
  ) {
    if (all.isEmpty) {
      return const _BoardAttentionConversationSlice([]);
    }
    List<ConversationItemView>? filtered;
    for (final item in all) {
      if (_hasPendingAttentionCard(item)) {
        (filtered ??= <ConversationItemView>[]).add(item);
      }
    }
    if (filtered == null) {
      return const _BoardAttentionConversationSlice([]);
    }
    return _BoardAttentionConversationSlice(filtered);
  }

  @override
  List<Object?> get props => [items];
}

class _BoardPrRefActions extends StatelessWidget {
  final String keyPrefix;
  final FollowedLinkRef prRef;
  final String url;
  final String? projectScope;
  final bool compact;
  final TextStyle monoMeta;
  final TextStyle monoMuted;

  const _BoardPrRefActions({
    required this.keyPrefix,
    required this.prRef,
    required this.url,
    required this.projectScope,
    required this.compact,
    required this.monoMeta,
    required this.monoMuted,
  });

  String get _entityLabel => prRef.isPr ? 'PR' : 'Issue';

  Future<void> _openInBrowser(BuildContext context) async {
    final uri = Uri.tryParse(url.trim());
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      try {
        final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (ok) return;
      } on PlatformException {
        // Fall through to clipboard copy.
      }
    }
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) {
      ActionToastScope.maybeOf(context)?.showInfo('已复制 $_entityLabel 链接');
    }
  }

  void _openDiffPanel(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    UiActionCoordinator.dispatch(
      context,
      UiActionEvent(
        actionId: 'board-pr-diff-$keyPrefix',
        kind: 'open_diff',
        label: 'PR / Diff 面板',
        at: DateTime.now().millisecondsSinceEpoch,
        payload: {
          if (projectScope != null && projectScope!.trim().isNotEmpty)
            'project': projectScope!.trim(),
        },
      ),
      sizeClass: WindowSizeClass.fromWidth(width),
    );
  }

  void _copyUrl(BuildContext context) {
    Clipboard.setData(ClipboardData(text: url));
    ActionToastScope.maybeOf(context)?.showInfo('已复制 $_entityLabel 链接');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final iconSize = compact ? 12.0 : 12.5;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: AppTooltip(
            message: '在浏览器打开 ${prRef.ref}',
            excludeFromSemantics: true,
            child: FocusableInteractiveControl(
              key: Key('$keyPrefix.open'),
              onTap: () => _openInBrowser(context),
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              semanticLabel: '在浏览器打开 ${prRef.ref}',
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      prRef.isPr
                          ? FLucideIcons.gitPullRequest
                          : FLucideIcons.circleDot,
                      size: iconSize,
                      color: tokens.textTertiary,
                    ),
                    SizedBox(width: compact ? 4 : 6),
                    Flexible(
                      child: Text(
                        compact
                            ? '${prRef.ref} ${prRef.stateLabel}'
                            : prRef.ref,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: compact
                            ? monoMuted
                            : monoMeta.copyWith(
                                color: tokens.textPrimary,
                                fontWeight: FontWeight.w500,
                              ),
                      ),
                    ),
                    if (!compact) ...[
                      const SizedBox(width: 6),
                      Text(prRef.stateLabel, style: monoMuted),
                    ],
                    const SizedBox(width: 3),
                    Icon(
                      FLucideIcons.externalLink,
                      size: 10,
                      color: tokens.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (prRef.isPr) ...[
          const SizedBox(width: 4),
          AppIconButton.compact(
            key: Key('$keyPrefix.diff'),
            semanticLabel: '打开 Diff / PR 面板',
            tooltip: '在右侧打开 Diff / PR 面板',
            onPress: () => _openDiffPanel(context),
            padding: const EdgeInsets.all(2),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            child: Icon(
              FLucideIcons.gitCompareArrows,
              size: 11,
              color: tokens.textTertiary,
            ),
          ),
        ],
        const SizedBox(width: 2),
        AppIconButton.compact(
          key: Key('$keyPrefix.copy'),
          semanticLabel: '复制 $_entityLabel 链接',
          tooltip: '复制 $_entityLabel 链接',
          onPress: () => _copyUrl(context),
          padding: const EdgeInsets.all(2),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          child: Icon(FLucideIcons.copy, size: 11, color: tokens.textTertiary),
        ),
      ],
    );
  }
}
