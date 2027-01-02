import 'dart:async';
import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/accessible_popover.dart';
import '../../../../core/utils/external_url.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/search/structured_search_query.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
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
import '../../../../core/widgets/list_page_scaffold.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/modal_overlay_shell.dart';
import '../../../../core/widgets/motion_preferences.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../../core/widgets/ticket_worker_chip.dart';
import '../../../../core/widgets/uniform_selection_area.dart';
import '../shared/ticket_actions.dart';
import 'board_create_task_dialog.dart';
import 'external_issues_drawer.dart';
import 'work_attention_widgets.dart';

import 'package:superagent_ui/superagent_ui.dart';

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
  final FocusNode _importIssueButtonFocusNode = FocusNode(
    debugLabel: 'shell.board.importIssueButton',
  );
  ScrollController? _ownedPlansScrollController;
  TicketBoardCubit? _boardCubit;
  ShellLayoutCubit? _layoutCubit;
  StreamSubscription<ShellLayoutState>? _layoutSub;
  bool _bulkActionInProgress = false;
  bool _allowBoardShortcuts = false;
  bool _isCurrentRoute = true;
  bool _showArchived = false;
  bool _wasExternalIssuesOpen = false;
  bool _suppressExternalIssuesFocusRestore = false;
  String _phaseFilter =
      'all'; // 'all' | 'person' | 'working' | 'queued' | 'ended'
  List<String> _orderedVisibleTicketIds = const [];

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
    _importIssueButtonFocusNode.dispose();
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
        inspectorOpen:
            c.state.rightInspectorOpen || c.state.overlayInspectorOpen,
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
    final rawOpenTicketId = widget.detail != null
        ? widget.detail!.openTicketId
        : context.select((TicketDetailBloc? b) => b?.state.openTicketId);
    final selectedTicketId = layoutSlice.inspectorOpen ? rawOpenTicketId : null;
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

      final hasSnoozedAttention = snoozedPersonTickets.isNotEmpty;
      final showSnoozedExpanded =
          layoutSlice.snoozedTicketsExpanded ||
          (board.searchQuery.trim().isNotEmpty && hasSnoozedAttention);

      personLeadingItems = <Widget>[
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
            icon: LucideIcons.messageCircleQuestionMark,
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
            icon: LucideIcons.shieldAlert,
            onTap: () => context
                .read<ShellLayoutCubit>()
                .openMainSessionMessage('conv:${entry.itemId}'),
          ),
      ];

      personTrailingItems = <Widget>[
        if (hasSnoozedAttention)
          _SnoozedAttentionSection(
            expanded: showSnoozedExpanded,
            snoozedPlans: const [],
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
          needsPerson.length +
          standaloneQuestions.length +
          standaloneProposals.length;
    }

    final isKanban = viewMode == 'kanban';
    _allowBoardShortcuts = isKanban;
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

    final effectiveViewMode = viewMode == 'list' ? 'list' : 'kanban';
    final sa = context.saTokens;
    final reducedMotion = !shouldRunRepeatingMotion(context);
    final activeFiltered = filtered.where((t) => !t.phase.isArchived).toList();
    final archivedFiltered = filtered.where((t) => t.phase.isArchived).toList();
    final needsYouCount = activeFiltered
        .where((t) => t.phase.needsPerson)
        .length;
    final workingCount = activeFiltered.where((t) => t.phase.isWorking).length;
    final endedCount = activeFiltered
        .where((t) => t.phase == TicketPhase.ended)
        .length;
    final queuedCount = activeFiltered
        .where(
          (t) =>
              !t.phase.needsPerson &&
              !t.phase.isWorking &&
              t.phase != TicketPhase.ended,
        )
        .length;
    String phaseGroupOf(TicketSummary t) {
      if (t.phase.needsPerson) return 'person';
      if (t.phase.isWorking) return 'working';
      if (t.phase == TicketPhase.ended) return 'ended';
      return 'queued';
    }

    final visibleActive = _phaseFilter == 'all'
        ? activeFiltered
        : activeFiltered.where((t) => phaseGroupOf(t) == _phaseFilter).toList();
    final searchRequestsArchived = ticketSearchQueryRequestsArchived(
      board.parsedSearchQuery,
    );
    final showArchivedEffective =
        _showArchived ||
        searchRequestsArchived ||
        (board.searchQuery.trim().isNotEmpty &&
            visibleActive.isEmpty &&
            archivedFiltered.isNotEmpty);
    final visibleArchived = (_phaseFilter == 'all' && showArchivedEffective)
        ? archivedFiltered
        : const <TicketSummary>[];
    final hasAnyFilter = board.searchQuery.isNotEmpty || _phaseFilter != 'all';
    final resultCount = searchRequestsArchived
        ? visibleActive.length + visibleArchived.length
        : visibleActive.length;
    final totalScopeCount = searchRequestsArchived
        ? board.tickets.length
        : board.tickets.where((t) => !t.phase.isArchived).length;

    void selectViewMode(String mode) {
      if (mode != 'kanban' && board.selectedTicketIds.isNotEmpty) {
        context.read<TicketBoardCubit>().clearTicketSelection();
      }
      context.read<ShellLayoutCubit>().setBoardViewMode(mode);
    }

    final kanbanInProgress = _phaseFilter == 'all' || _phaseFilter == 'working'
        ? inProgress
        : _phaseFilter == 'queued'
        ? inProgress.where((t) => !t.phase.isWorking).toList()
        : const <TicketSummary>[];
    final kanbanNeedsPerson = _phaseFilter == 'all' || _phaseFilter == 'person'
        ? needsPerson
        : const <TicketSummary>[];
    final kanbanPersonLeading =
        _phaseFilter == 'all' || _phaseFilter == 'person'
        ? personLeadingItems
        : const <Widget>[];
    final kanbanPersonTrailing =
        _phaseFilter == 'all' || _phaseFilter == 'person'
        ? personTrailingItems
        : const <Widget>[];
    final kanbanPersonCount = _phaseFilter == 'all' || _phaseFilter == 'person'
        ? personColumnCount
        : 0;
    final kanbanEnded = _phaseFilter == 'all' || _phaseFilter == 'ended'
        ? ended
        : const <TicketSummary>[];
    final kanbanArchived = (_phaseFilter == 'all' && showArchivedEffective)
        ? archived
        : const <TicketSummary>[];
    final showArchivedColumn = showArchivedEffective;

    Widget buildKanbanBody() => ColoredBox(
      color: sa.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final outerPad = constraints.maxWidth < 500 ? 16.0 : 24.0;
          final colCount = showArchivedColumn ? 4 : 3;
          const colGap = 12.0;
          const minColumnWidth = 228.0;
          final minBoardWidth =
              minColumnWidth * colCount + colGap * (colCount - 1);
          final availableWidth = math.max(
            0.0,
            constraints.maxWidth - outerPad * 2,
          );
          final targetWidth = math.min(1020.0, availableWidth);
          final boardWidth = math.max(targetWidth, minBoardWidth);
          final availableHeight = math.max(
            0.0,
            constraints.maxHeight - outerPad,
          );
          final boardHeight = math.min(
            availableHeight,
            math.max(260.0, availableHeight * 4 / 5),
          );
          return SingleChildScrollView(
            controller: widget.scrollController,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.fromLTRB(outerPad, 0, outerPad, outerPad),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: availableWidth,
                minHeight: availableHeight,
                maxHeight: availableHeight,
              ),
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: boardWidth,
                  height: boardHeight,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _BoardColumn(
                          columnKey: const Key('shell.board.column.working'),
                          title: '进行中',
                          dotKind:
                              kanbanInProgress.any((t) => t.phase.isWorking)
                              ? SaStatusKind.running
                              : SaStatusKind.idle,
                          reducedMotion: reducedMotion,
                          accentColor: tokens.statusInfo,
                          count: kanbanInProgress.length,
                          tickets: kanbanInProgress,
                          board: board,
                          gov: gov,
                          showTokens: showTokens,
                          selectedTicketId: selectedTicketId,
                          selectedTicketIds: board.selectedTicketIds,
                          onOpenTicket: (t) => _openTicket(context, t),
                          onToggleSelectTicket: (t) =>
                              _toggleTicketCardSelection(context, t),
                          onStartBacklog: (t) =>
                              _startBacklogTicket(context, t),
                        ),
                      ),
                      const SizedBox(width: colGap),
                      Expanded(
                        child: _BoardColumn(
                          columnKey: const Key('shell.board.column.person'),
                          title: '待你决定',
                          dotKind: SaStatusKind.pending,
                          reducedMotion: reducedMotion,
                          accentColor: tokens.dangerText,
                          count: kanbanPersonCount,
                          tickets: kanbanNeedsPerson,
                          leadingItems: kanbanPersonLeading,
                          trailingItems: kanbanPersonTrailing,
                          highlightAlert: true,
                          board: board,
                          gov: gov,
                          showTokens: showTokens,
                          selectedTicketId: selectedTicketId,
                          selectedTicketIds: board.selectedTicketIds,
                          onOpenTicket: (t) => _openTicket(context, t),
                          onToggleSelectTicket: (t) =>
                              _toggleTicketCardSelection(context, t),
                          onStartBacklog: (t) =>
                              _startBacklogTicket(context, t),
                          onSnoozeTicket: (t, d) =>
                              _setTicketSnooze(context, t.id, d),
                        ),
                      ),
                      const SizedBox(width: colGap),
                      Expanded(
                        child: _BoardColumn(
                          columnKey: const Key('shell.board.column.ended'),
                          title: '已结束',
                          dotKind: SaStatusKind.verified,
                          reducedMotion: reducedMotion,
                          accentColor: tokens.statusSuccess,
                          count: kanbanEnded.length,
                          tickets: kanbanEnded,
                          board: board,
                          gov: gov,
                          showTokens: showTokens,
                          selectedTicketId: selectedTicketId,
                          selectedTicketIds: board.selectedTicketIds,
                          onOpenTicket: (t) => _openTicket(context, t),
                          onToggleSelectTicket: (t) =>
                              _toggleTicketCardSelection(context, t),
                          onStartBacklog: (t) =>
                              _startBacklogTicket(context, t),
                        ),
                      ),
                      if (showArchivedColumn) ...[
                        const SizedBox(width: colGap),
                        Expanded(
                          child: _BoardColumn(
                            columnKey: const Key('shell.board.column.archived'),
                            title: '已归档',
                            dotKind: SaStatusKind.idle,
                            reducedMotion: reducedMotion,
                            accentColor: tokens.textTertiary,
                            count: kanbanArchived.length,
                            tickets: kanbanArchived,
                            board: board,
                            gov: gov,
                            showTokens: showTokens,
                            selectedTicketId: selectedTicketId,
                            selectedTicketIds: board.selectedTicketIds,
                            onOpenTicket: (t) => _openTicket(context, t),
                            onToggleSelectTicket: (t) =>
                                _toggleTicketCardSelection(context, t),
                            onStartBacklog: (t) =>
                                _startBacklogTicket(context, t),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );

    final externalIssuesOpen = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.externalIssuesDrawerOpen ?? false,
    );
    if (externalIssuesOpen && !_wasExternalIssuesOpen) {
      _suppressExternalIssuesFocusRestore = false;
    }
    _wasExternalIssuesOpen = externalIssuesOpen;

    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );

    final searchBar = StructuredSearchBar(
      query: board.searchQuery,
      schema: kTicketSearchSchema,
      facets: buildTicketSearchFacets(board.tickets),
      fieldKey: const Key('shell.board.searchField'),
      clearButtonKey: const Key('shell.board.clearSearchButton'),
      filterToggleKey: const Key('shell.board.filterToggle'),
      suggestionsKey: const Key('shell.board.suggestions'),
      activeFiltersKey: const Key('shell.board.activeFilters'),
      suggestionKeyPrefix: 'shell.board.suggestion',
      chipKeyPrefix: 'shell.board.chip',
      focusNode: widget.searchFocusNode,
      hint: '按 #ID、标题、来源或角色筛选…',
      suggestionLeadingBuilder: (ctx, item, highlighted) {
        if (item.kind == StructuredSuggestionKind.value &&
            item.qualifierKey == 'role') {
          return RoleAvatar(
            roleName: item.insertText,
            avatar: gov.avatarForRole(item.insertText),
            size: 16,
          );
        }
        return Icon(
          defaultStructuredQualifierIcon(item.qualifierKey),
          size: 13.5,
          color: item.negated
              ? ctx.visualTokens.dangerText
              : (highlighted
                    ? ctx.theme.colors.primary
                    : ctx.visualTokens.textSecondary),
        );
      },
      onQueryChanged: (q) => _onSearchChanged(context, q),
    );

    final phaseFilterBar = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedPillControl<String>(
        items: const [
          SegmentedPillItem<String>(
            value: 'all',
            label: '全部',
            key: Key('shell.board.phaseFilter.all'),
          ),
          SegmentedPillItem<String>(
            value: 'person',
            label: '待处理',
            key: Key('shell.board.phaseFilter.person'),
          ),
          SegmentedPillItem<String>(
            value: 'working',
            label: '执行中',
            key: Key('shell.board.phaseFilter.working'),
          ),
          SegmentedPillItem<String>(
            value: 'queued',
            label: '排队',
            key: Key('shell.board.phaseFilter.queued'),
          ),
          SegmentedPillItem<String>(
            value: 'ended',
            label: '已结束',
            key: Key('shell.board.phaseFilter.ended'),
          ),
        ],
        selected: _phaseFilter,
        onSelected: (v) => setState(() => _phaseFilter = v),
      ),
    );

    Widget buildDisplayPrefsButton() {
      final hasNonDefault = showTokens || _showArchived;
      return Semantics(
        container: true,
        child: AccessiblePopover(
          alignEnd: true,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          contentBuilder: (popoverCtx, close) => StatefulBuilder(
            builder: (ctx, setPopoverState) {
              final liveShowTokens = ctx.select<ShellLayoutCubit?, bool>(
                (c) => c?.state.boardShowTokens ?? showTokens,
              );
              return SizedBox(
                width: 236,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '显示偏好',
                      style: SaTypography.labelSm.copyWith(
                        fontWeight: SaTypography.weightMedium,
                        color: sa.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '显示 Token 与成本用量',
                            style: TextStyle(
                              fontSize: 13,
                              color: sa.onSurface,
                              height: 1.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        SaSwitch(
                          key: const Key('shell.board.toggleTokens'),
                          semanticLabel: '显示 Token 与成本用量',
                          value: liveShowTokens,
                          onChanged: (v) {
                            ctx.read<ShellLayoutCubit>().setBoardShowTokens(v);
                            setPopoverState(() {});
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '显示已归档',
                            style: TextStyle(
                              fontSize: 13,
                              color: sa.onSurface,
                              height: 1.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        SaSwitch(
                          key: const Key('shell.board.toggleShowArchived'),
                          semanticLabel: '显示已归档',
                          value: _showArchived,
                          onChanged: (v) {
                            setState(() => _showArchived = v);
                            setPopoverState(() {});
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
          triggerBuilder: (btnCtx, expanded, triggerFocusNode, toggle) =>
              AppTooltip(
                message: '显示偏好',
                child: FocusableInteractiveControl(
                  key: const Key('shell.board.viewOptionsButton'),
                  focusNode: triggerFocusNode,
                  expanded: expanded,
                  semanticLabel: '显示偏好',
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  onTap: toggle,
                  builder: (_, hovered, focused) => SaAnimatedSurface(
                    baseColor: sa.surface,
                    color: hasNonDefault
                        ? sa.surfaceContainerHigh
                        : (hovered
                              ? sa.surfaceContainerHigh
                              : sa.surfaceContainer),
                    borderColor: focused
                        ? sa.outline
                        : (hasNonDefault ? sa.outline : sa.outlineVariant),
                    borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                    width: 30,
                    height: 30,
                    child: Center(
                      child: Icon(
                        LucideIcons.slidersHorizontal,
                        size: 14,
                        color: hasNonDefault || hovered
                            ? sa.onSurface
                            : sa.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
        ),
      );
    }

    final importIssueButton = SaButton.custom(
      key: const Key('shell.board.importIssueButton'),
      focusNode: _importIssueButtonFocusNode,
      variant: externalIssuesOpen
          ? SaButtonVariant.secondary
          : SaButtonVariant.outline,
      size: SaButtonSize.sm,
      mainAxisSize: MainAxisSize.min,
      leading: const Icon(LucideIcons.inbox, size: 13.5),
      onPressed: () =>
          context.read<ShellLayoutCubit>().openExternalIssuesDrawer(),
      child: const Text('导入 Issue'),
    );

    final wideViewModeToggle = SegmentedPillControl<String>(
      items: const [
        SegmentedPillItem<String>(
          value: 'list',
          label: '列表',
          key: Key('shell.board.view.list'),
        ),
        SegmentedPillItem<String>(
          value: 'kanban',
          label: '看板',
          key: Key('shell.board.view.kanban'),
        ),
      ],
      selected: effectiveViewMode,
      onSelected: selectViewMode,
    );
    final compactViewModeToggle = _CompactViewModeToggle(
      selected: effectiveViewMode,
      onSelected: selectViewMode,
    );

    return ModalOverlayShell(
      active: externalIssuesOpen,
      debugLabel: 'shell.externalIssuesDrawer',
      scrimKey: const Key('shell.externalIssues.scrim'),
      scrimColor: tokens.scrim,
      restoreFocusOnClose: !_suppressExternalIssuesFocusRestore,
      fallbackRestoreFocusNode: _importIssueButtonFocusNode,
      onDismiss: () =>
          context.read<ShellLayoutCubit>().closeExternalIssuesDrawer(),
      overlay: ExternalIssuesDrawerOverlay(
        gov: gov,
        onClose: () =>
            context.read<ShellLayoutCubit>().closeExternalIssuesDrawer(),
        onJumpToTicket: (ticketId) {
          _suppressExternalIssuesFocusRestore = true;
          openLinkedTicketInDock(context, ticketId);
        },
      ),
      child: ListPageScaffold(
        key: const Key('shell.boardStage'),
        title: '任务',
        subtitle: '从主会话与事件源派发的并行任务，待处理事项优先置顶。',
        headerTrailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            importIssueButton,
            const SizedBox(width: 8),
            ListPagePrimaryButton(
              key: const Key('shell.board.createTaskButton'),
              icon: LucideIcons.plus,
              label: '新建任务',
              onTap: () => showBoardCreateTaskDialog(
                context,
                gov: gov,
                existingTickets: board.tickets,
              ),
            ),
          ],
        ),
        banners:
            (hiddenSearchAttentionCount > 0 ||
                hiddenOtherProjectAttentionCount > 0)
            ? WorkAttentionOverflowBanners(
                hiddenSearchAttentionCount: hiddenSearchAttentionCount,
                hiddenOtherProjectAttentionCount:
                    hiddenOtherProjectAttentionCount,
                onClearSearch: () => _onSearchChanged(context, ''),
                onClearProjectScope: () =>
                    context.read<TicketBoardCubit>().projectScopeChanged(null),
              )
            : null,
        metrics: [
          ListPageMetric(
            dotKind: SaStatusKind.pending,
            count: needsYouCount,
            label: '待处理',
            countColor: sa.tertiary,
          ),
          ListPageMetric(
            dotKind: workingCount > 0
                ? SaStatusKind.running
                : SaStatusKind.idle,
            count: workingCount,
            label: '执行中',
            countColor: sa.secondary,
          ),
          ListPageMetric(
            count: queuedCount,
            label: '排队 / 空闲',
            countColor: sa.onSurface,
          ),
          ListPageMetric(
            count: endedCount,
            label: '已结束',
            countColor: sa.onSurface,
          ),
        ],
        summaryTrailing: hasAnyFilter
            ? SearchResultStatus(
                message: '筛选 $resultCount / $totalScopeCount 项',
                child: Text(
                  '筛选 $resultCount / $totalScopeCount 项',
                  key: const Key('shell.board.searchChip'),
                  style: monoMuted.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              )
            : Text(
                '共 ${activeFiltered.length} 项',
                style: monoMuted.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
        searchBar: searchBar,
        filterBar: phaseFilterBar,
        toolbarTrailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            buildDisplayPrefsButton(),
            const SizedBox(width: 8),
            wideViewModeToggle,
          ],
        ),
        toolbarTrailingCompact: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            buildDisplayPrefsButton(),
            const SizedBox(width: 6),
            compactViewModeToggle,
          ],
        ),
        subHeaderBuilder: (context, _) {
          if (!(isKanban && board.selectedTicketIds.isNotEmpty)) {
            return const SizedBox.shrink();
          }
          return _BulkTriageActionBar(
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
          );
        },
        bodyBuilder: (_, _) => effectiveViewMode == 'list'
            ? _BoardListView(
                activeTickets: visibleActive,
                archivedTickets: visibleArchived,
                hasFilter:
                    board.searchQuery.trim().isNotEmpty ||
                    _phaseFilter != 'all',
                board: board,
                showTokens: showTokens,
                selectedTicketId: selectedTicketId,
                onOpenTicket: (t) => _openTicket(context, t),
                onStartBacklog: (t) => _startBacklogTicket(context, t),
              )
            : buildKanbanBody(),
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
  final SaStatusKind dotKind;
  final bool reducedMotion;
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
    required this.dotKind,
    required this.reducedMotion,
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
    final sa = context.saTokens;
    final isEmpty =
        leadingItems.isEmpty && tickets.isEmpty && trailingItems.isEmpty;
    final totalItems =
        leadingItems.length + tickets.length + trailingItems.length;
    final ticketIndexById = <String, int>{
      for (var i = 0; i < tickets.length; i++)
        tickets[i].id: leadingItems.length + i,
    };
    return Container(
      key: columnKey,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: sa.isDark ? sa.surfaceContainer : sa.surfaceContainerLow,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: sa.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: sa.outlineVariant)),
            ),
            child: Row(
              children: [
                SaStatusDot(
                  kind: dotKind,
                  size: 7,
                  reducedMotionOverride: reducedMotion,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      title,
                      style: theme.typography.body.sm.copyWith(
                        fontSize: 12,
                        fontWeight: SaTypography.weightSemibold,
                        color: sa.onSurface,
                        letterSpacing: -0.1,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                SaBadge.numeric(count),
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
                    padding: const EdgeInsets.only(top: 8, bottom: 16),
                    itemCount: totalItems,
                    findChildIndexCallback: (key) {
                      if (key is ValueKey<String>) {
                        return ticketIndexById[key.value];
                      }
                      return null;
                    },
                    itemBuilder: (context, idx) {
                      if (idx < leadingItems.length) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: leadingItems[idx],
                        );
                      }
                      final ticketIdx = idx - leadingItems.length;
                      if (ticketIdx < tickets.length) {
                        final t = tickets[ticketIdx];
                        return Padding(
                          key: ValueKey<String>(t.id),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _KanbanTicketCard(
                            key: ValueKey<String>(t.id),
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
                        padding: const EdgeInsets.only(bottom: 8),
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
    super.key,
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
  final FocusNode _cardFocusNode = FocusNode(debugLabel: 'board.card');
  bool _hovered = false;
  bool _cardFocused = false;
  bool _checkboxFocused = false;

  @override
  void didUpdateWidget(covariant _KanbanTicketCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected && !widget.selected) {
      _cardFocused = false;
      _checkboxFocused = false;
      if (_cardFocusNode.hasFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _cardFocusNode.hasFocus) {
            _cardFocusNode.unfocus();
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _cardFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleCardKeyEvent(FocusNode node, KeyEvent event) {
    final onToggleSelect = widget.onToggleSelect;
    if (onToggleSelect == null || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey != LogicalKeyboardKey.keyX) {
      return KeyEventResult.ignored;
    }
    final hw = HardwareKeyboard.instance;
    if (hw.isMetaPressed ||
        hw.isControlPressed ||
        hw.isAltPressed ||
        hw.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final primaryCtx = FocusManager.instance.primaryFocus?.context;
    if (BoardShortcutIsolationScope.isIsolated(primaryCtx)) {
      return KeyEventResult.ignored;
    }
    if (primaryCtx != null &&
        (primaryCtx.widget is EditableText ||
            primaryCtx.findAncestorWidgetOfExactType<EditableText>() != null ||
            primaryCtx.widget is SelectableText ||
            primaryCtx.findAncestorWidgetOfExactType<SelectableText>() !=
                null ||
            primaryCtx.widget is SelectableRegion ||
            primaryCtx.findAncestorWidgetOfExactType<SelectableRegion>() !=
                null ||
            primaryCtx.widget is UniformSelectionArea ||
            primaryCtx.findAncestorWidgetOfExactType<UniformSelectionArea>() !=
                null)) {
      return KeyEventResult.ignored;
    }
    onToggleSelect();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final ticket = widget.ticket;
    final board = widget.board;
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

    final badgeVariant = _BoardListView._phaseBadgeVariant(ticket);
    final sourceText = ticket.source?.trim();
    final roleText = ticket.role != null && ticket.role!.trim().isNotEmpty
        ? ticket.role!.trim()
        : null;
    final workerLabel = switch (ticket.worker) {
      final w? when w.profile.trim().isNotEmpty => w.profile.trim(),
      final w? when w.agent.trim().isNotEmpty => w.agent.trim(),
      _ => null,
    };
    final sa = context.saTokens;
    final footMeta = [
      if (sourceText != null && sourceText.isNotEmpty) sourceText,
      if (roleText != null && roleText.isNotEmpty) roleText,
    ].join(' · ');

    final monoMeta = buildMonoTextStyle(
      fontSize: 11,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );
    final monoMuted = monoMeta;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleCardKeyEvent,
        child: FocusableInteractiveControl(
          key: Key('shell.board.card.${ticket.id}'),
          focusNode: _cardFocusNode,
          onTap: onOpen,
          borderRadius: BorderRadius.circular(SaTokens.radiusSm),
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
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 1. Top row: mono semantic phase badge + flush-right slug/ID
                      // (crossfades smoothly with the hover checkbox — 0px layout shift).
                      Row(
                        children: [
                          Flexible(
                            child: SaBadge(
                              label: status.label,
                              variant: badgeVariant,
                              mono: true,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: AnimatedOpacity(
                              duration:
                                  FocusableInteractiveControl.transitionDuration(
                                    context,
                                  ),
                              opacity: showCheckbox ? 0.0 : 1.0,
                              child: Text(
                                slug,
                                textAlign: TextAlign.end,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: monoMeta.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // 2. Middle: title (13px w500, 18px line-height)
                      ExcludeSemantics(
                        child: Text(
                          ticket.displayTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: SaTypography.weightMedium,
                            height: 18 / 13,
                            color: sa.onSurface,
                          ),
                        ),
                      ),
                      if (ticket.worker != null ||
                          ticket.externalIssue != null) ...[
                        const SizedBox(height: 6),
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
                      if (ticket.dependsOn.isNotEmpty ||
                          ticket.blocks.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Icon(
                              LucideIcons.link2,
                              size: 12,
                              color: sa.onSurfaceVariant,
                            ),
                            const SizedBox(width: 5),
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
                      if (prRef != null && prLink != null) ...[
                        const SizedBox(height: 6),
                        _BoardPrRefActions(
                          keyPrefix: 'shell.board.pr.${ticket.id}',
                          prRef: prRef,
                          url: prLink.url,
                          projectScope: ticket.project ?? scope,
                          compact: true,
                          monoMeta: monoMeta,
                          monoMuted: monoMuted,
                        ),
                      ],
                      if (showTokens && ticket.usageSummary != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          formatTicketUsagePill(ticket.usageSummary!),
                          key: Key('shell.board.tokens.${ticket.id}'),
                          style: monoMuted,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 8),
                      // 3. Footer: mono source · role (or worker) + optional actions/elapsed
                      Row(
                        children: [
                          Expanded(
                            child: footMeta.isNotEmpty || workerLabel != null
                                ? Text.rich(
                                    TextSpan(
                                      children: [
                                        if (sourceText != null &&
                                            sourceText.isNotEmpty)
                                          TextSpan(
                                            text: sourceText,
                                            style: monoMeta,
                                          ),
                                        if (roleText != null) ...[
                                          if (sourceText != null &&
                                              sourceText.isNotEmpty)
                                            TextSpan(
                                              text: ' · ',
                                              style: monoMeta,
                                            ),
                                          WidgetSpan(
                                            alignment:
                                                PlaceholderAlignment.middle,
                                            child: Padding(
                                              padding: const EdgeInsets.only(
                                                right: 4,
                                              ),
                                              child: RoleAvatar(
                                                roleName: roleText,
                                                avatar: widget.gov
                                                    .avatarForRole(roleText),
                                                size: 14,
                                              ),
                                            ),
                                          ),
                                          TextSpan(
                                            text: roleText,
                                            style: monoMeta,
                                          ),
                                        ],
                                        if (workerLabel != null) ...[
                                          if (footMeta.isNotEmpty)
                                            TextSpan(
                                              text: ' · ',
                                              style: monoMeta,
                                            ),
                                          WidgetSpan(
                                            alignment:
                                                PlaceholderAlignment.baseline,
                                            baseline: TextBaseline.alphabetic,
                                            child: Text(
                                              workerLabel,
                                              style: monoMeta,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  )
                                : const SizedBox.shrink(),
                          ),
                          if (onSnooze != null) ...[
                            const SizedBox(width: 4),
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
                          if (ticket.isBacklog) ...[
                            const SizedBox(width: 6),
                            SaButton.custom(
                              key: Key('shell.board.start.${ticket.id}'),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: onStartBacklog,
                              child: const Text('立即开始'),
                            ),
                          ] else if (elapsed != null) ...[
                            const SizedBox(width: 6),
                            Text(
                              elapsed,
                              style: monoMeta.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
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
                                        LucideIcons.check,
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
                SaButton.custom(
                  key: const Key('shell.board.bulk.close'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: busy ? null : onClose,
                  child: const Text('关闭'),
                ),
                SaButton.custom(
                  key: const Key('shell.board.bulk.archive'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: busy ? null : onArchive,
                  child: const Text('归档'),
                ),
                if (busy)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: SaSpinner(size: SaSpinnerSize.sm),
                  ),
              ],
            ),
            SaButton.custom(
              key: const Key('shell.board.bulk.clear'),
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: busy ? null : onClear,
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
        SemanticHeading(
          level: 2,
          child: FocusableInteractiveControl(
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
                    LucideIcons.bellOff,
                    size: 12.5,
                    color: tokens.textTertiary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '已暂缓',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: tokens.textSecondary,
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
                    child: _BoardHoverCardSurface(
                      normalColor: tokens.card,
                      hoverColor: tokens.hover,
                      borderColor: tokens.borderSubtle,
                      child: Row(
                        children: [
                          Expanded(
                            child: FocusableInteractiveControl(
                              key: Key('shell.board.card.${t.id}'),
                              borderRadius: BorderRadius.circular(
                                AppVisualTokens.radiusSm,
                              ),
                              semanticLabel: '已暂缓工单：${t.displayTitle}',
                              onTap: () => onOpenTicket(t),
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
                                  if (t.snoozedUntil != null) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      formatRemainingSnoozeShort(
                                        t.snoozedUntil,
                                      ),
                                      style: theme.typography.body.xs.copyWith(
                                        fontSize: 11,
                                        color: tokens.textTertiary,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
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
              ],
            ),
          ),
        ),
      ],
    );
  }
}

@visibleForTesting
int debugBoardListSortCount = 0;

class _BoardListView extends StatefulWidget {
  final List<TicketSummary> activeTickets;
  final List<TicketSummary> archivedTickets;
  final bool hasFilter;
  final TicketBoardState board;
  final bool showTokens;
  final String? selectedTicketId;
  final void Function(TicketSummary ticket) onOpenTicket;
  final void Function(TicketSummary ticket) onStartBacklog;

  const _BoardListView({
    required this.activeTickets,
    required this.archivedTickets,
    required this.hasFilter,
    required this.board,
    required this.showTokens,
    this.selectedTicketId,
    required this.onOpenTicket,
    required this.onStartBacklog,
  });

  static SaStatusKind _statusDotKind(TicketSummary t) {
    if (t.phase == TicketPhase.personFailed ||
        t.phase == TicketPhase.personBlocked) {
      return SaStatusKind.blocked;
    }
    if (t.phase.needsPerson) return SaStatusKind.pending;
    if (t.phase.isWorking) return SaStatusKind.running;
    if (t.phase == TicketPhase.ended) return SaStatusKind.verified;
    return SaStatusKind.idle;
  }

  static SaBadgeVariant _phaseBadgeVariant(TicketSummary t) {
    if (t.phase == TicketPhase.personFailed ||
        t.phase == TicketPhase.personBlocked) {
      return SaBadgeVariant.error;
    }
    if (t.phase.needsPerson) return SaBadgeVariant.warning;
    if (t.phase.isWorking || t.phase == TicketPhase.ended) {
      return SaBadgeVariant.success;
    }
    return SaBadgeVariant.neutral;
  }

  @override
  State<_BoardListView> createState() => _BoardListViewState();
}

class _BoardListViewState extends State<_BoardListView> {
  static const _archivedDividerKey = ValueKey<Object>(
    'shell.board.list.archivedDivider',
  );

  late List<TicketSummary> _sortedActive;
  late List<TicketSummary> _sortedArchived;
  Map<String, int> _ticketIndexById = const {};

  @override
  void initState() {
    super.initState();
    _sortedActive = _sortTicketsDesc(widget.activeTickets);
    _sortedArchived = _sortTicketsDesc(widget.archivedTickets);
    _rebuildChildIndexMap();
  }

  @override
  void didUpdateWidget(covariant _BoardListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final activitiesChanged = !identical(
      widget.board.activities,
      oldWidget.board.activities,
    );
    var changed = false;
    if (activitiesChanged ||
        !_sameTicketList(widget.activeTickets, oldWidget.activeTickets)) {
      _sortedActive = _sortTicketsDesc(widget.activeTickets);
      changed = true;
    }
    if (activitiesChanged ||
        !_sameTicketList(widget.archivedTickets, oldWidget.archivedTickets)) {
      _sortedArchived = _sortTicketsDesc(widget.archivedTickets);
      changed = true;
    }
    if (changed) {
      _rebuildChildIndexMap();
    }
  }

  static bool _sameTicketList(List<TicketSummary> a, List<TicketSummary> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  List<TicketSummary> _sortTicketsDesc(List<TicketSummary> source) {
    if (source.isEmpty) return const <TicketSummary>[];
    if (source.length == 1) return <TicketSummary>[source.first];
    assert(() {
      debugBoardListSortCount++;
      return true;
    }());
    final entries = <({TicketSummary ticket, int ts, int created})>[
      for (final t in source)
        (
          ticket: t,
          ts: _ticketTimestamp(t, widget.board.activitiesFor(t.id)) ?? 0,
          created: t.createdAt ?? 0,
        ),
    ];
    entries.sort((a, b) {
      if (a.ts != b.ts) return b.ts.compareTo(a.ts);
      if (a.created != b.created) return b.created.compareTo(a.created);
      return a.ticket.id.compareTo(b.ticket.id);
    });
    return [for (final e in entries) e.ticket];
  }

  void _rebuildChildIndexMap() {
    final hasArchivedDivider =
        _sortedActive.isNotEmpty && _sortedArchived.isNotEmpty;
    final archivedStart = _sortedActive.length + (hasArchivedDivider ? 1 : 0);
    _ticketIndexById = <String, int>{
      for (var i = 0; i < _sortedActive.length; i++) _sortedActive[i].id: i,
      for (var i = 0; i < _sortedArchived.length; i++)
        _sortedArchived[i].id: archivedStart + i,
    };
  }

  Widget _buildTicketRow(
    BuildContext context,
    TicketSummary t, {
    required TextStyle monoMuted,
    required bool isCompact,
    required bool showSource,
    required bool showRole,
    required bool showMeta,
    required bool isDark,
    required bool reducedMotion,
  }) {
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    return Builder(
      builder: (rowCtx) {
        final selectedActivities = rowCtx.select(
          (TicketBoardCubit? c) => c?.state.activitiesFor(t.id),
        );
        final activities =
            (selectedActivities != null && selectedActivities.isNotEmpty)
            ? selectedActivities
            : widget.board.activitiesFor(t.id);
        final status = _resolveCardFooterStatus(t, activities, tokens);
        final elapsed = formatCompactElapsed(_ticketTimestamp(t, activities));
        final scope = realProjectScope(t);
        final slug = t.shortName.trim().isNotEmpty ? t.shortName.trim() : t.id;
        final hasRole = t.role != null && t.role!.trim().isNotEmpty;
        final sourceText = t.source?.trim();
        final executorLabel = switch (t.worker) {
          final w? when w.profile.trim().isNotEmpty => w.profile.trim(),
          final w? when w.agent.trim().isNotEmpty => w.agent.trim(),
          _ => null,
        };
        final planTag = t.planId != null ? 'PLAN-${t.planId}' : null;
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
        final hoverFill = isDark ? sa.surfaceContainer : sa.surfaceContainerLow;
        final dotKind = _BoardListView._statusDotKind(t);
        final badgeVariant = _BoardListView._phaseBadgeVariant(t);

        final isSelectedRow = t.id == widget.selectedTicketId;
        return _BoardListRowHoverSurface(
          baseColor: sa.surface,
          normalColor: isSelectedRow ? sa.surfaceContainer : sa.surface,
          hoverColor: isSelectedRow ? sa.surfaceContainer : hoverFill,
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? 4 : 8,
            vertical: 12,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: FocusableInteractiveControl(
                          key: Key('shell.board.list.row.${t.id}'),
                          onTap: () => widget.onOpenTicket(t),
                          borderRadius: BorderRadius.zero,
                          semanticLabel: '${t.title}，${t.phase.label}',
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              // Col 1: Status dot (top-aligned to title line) + title + mono meta
                              Expanded(
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 5),
                                      child: SaStatusDot(
                                        kind: dotKind,
                                        size: 7,
                                        reducedMotionOverride: reducedMotion,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            t.displayTitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            textHeightBehavior:
                                                SaTypography.textHeightBehavior,
                                            style: SaTypography.labelLg
                                                .copyWith(
                                                  fontSize: 13.5,
                                                  fontWeight:
                                                      SaTypography.weightMedium,
                                                  color: sa.onSurface,
                                                ),
                                          ),
                                          const SizedBox(height: 2),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 2,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: [
                                              Text(
                                                slug,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: monoMuted,
                                              ),
                                              if (scope != null)
                                                Text(
                                                  '· @$scope',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: monoMuted,
                                                ),
                                              if (planTag != null)
                                                Text(
                                                  '· $planTag',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: monoMuted,
                                                ),
                                              if (!showRole && t.worker != null)
                                                TicketWorkerChip(
                                                  key: Key(
                                                    'shell.board.list.worker.${t.id}',
                                                  ),
                                                  worker: t.worker!,
                                                ),
                                              if (!showMeta &&
                                                  widget.showTokens &&
                                                  t.usageSummary != null)
                                                Text(
                                                  formatTicketUsagePill(
                                                    t.usageSummary!,
                                                  ),
                                                  key: Key(
                                                    'shell.board.tokens.${t.id}',
                                                  ),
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
                                  ],
                                ),
                              ),
                              // Col 2: Phase badge (demo: 128px, mono 11px, radius-xs 4px)
                              SizedBox(width: isCompact ? 8 : 12),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  minWidth: isCompact ? 0 : 128,
                                  maxWidth: isCompact ? 96 : 128,
                                ),
                                child: Align(
                                  alignment: isCompact
                                      ? AlignmentDirectional.centerEnd
                                      : AlignmentDirectional.centerStart,
                                  child: SaBadge(
                                    label: status.label,
                                    variant: badgeVariant,
                                    mono: true,
                                  ),
                                ),
                              ),
                              // Col 3: Source mono badge (demo: 92px)
                              if (showSource) ...[
                                const SizedBox(width: 12),
                                SizedBox(
                                  width: 92,
                                  child:
                                      sourceText != null &&
                                          sourceText.isNotEmpty
                                      ? Align(
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          child: SaBadge(
                                            label: sourceText,
                                            variant: SaBadgeVariant.neutral,
                                            mono: true,
                                          ),
                                        )
                                      : Text('—', style: monoMuted),
                                ),
                              ],
                              // Col 4: Role / Executor (demo: 148px)
                              if (showRole) ...[
                                const SizedBox(width: 12),
                                SizedBox(
                                  width: 148,
                                  child: hasRole || t.worker != null
                                      ? Row(
                                          children: [
                                            if (hasRole)
                                              Flexible(
                                                child: Text(
                                                  t.role!,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: SaTypography
                                                        .weightMedium,
                                                    color: sa.onSurface,
                                                    height: 1.25,
                                                  ),
                                                ),
                                              ),
                                            if (hasRole &&
                                                executorLabel != null &&
                                                executorLabel.isNotEmpty)
                                              const SizedBox(width: 6),
                                            if (executorLabel != null &&
                                                executorLabel.isNotEmpty)
                                              Flexible(
                                                child: Text(
                                                  executorLabel,
                                                  key: Key(
                                                    'shell.board.list.worker.${t.id}',
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: buildMonoTextStyle(
                                                    fontSize: 11,
                                                    color: sa.onSurfaceVariant,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        )
                                      : Text('—', style: monoMuted),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      // Col 5: Relations / PR / Tokens / Backlog action (demo: 84–104px)
                      if (showMeta) ...[
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 104,
                          child: t.isBacklog
                              ? Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: CompactActionCluster(
                                    collapseBelowWidth: 320,
                                    availableWidth: constraints.maxWidth,
                                    overflowButtonKey: Key(
                                      'shell.board.list.more.${t.id}',
                                    ),
                                    secondaryActions: [
                                      CompactActionItem(
                                        key: Key('shell.board.start.${t.id}'),
                                        label: '立即开始',
                                        icon: LucideIcons.play,
                                        variant: SaButtonVariant.outline,
                                        onPress: () => widget.onStartBacklog(t),
                                      ),
                                    ],
                                  ),
                                )
                              : Wrap(
                                  spacing: 6,
                                  runSpacing: 2,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (prRef != null && prLink != null)
                                      _BoardPrRefActions(
                                        keyPrefix:
                                            'shell.board.list.pr.${t.id}',
                                        prRef: prRef,
                                        url: prLink.url,
                                        projectScope: t.project ?? scope,
                                        compact: true,
                                        showStateLabel: false,
                                        monoMeta: monoMuted,
                                        monoMuted: monoMuted,
                                      )
                                    else if (widget.showTokens &&
                                        t.usageSummary != null)
                                      Text(
                                        formatTicketUsagePill(t.usageSummary!),
                                        key: Key('shell.board.tokens.${t.id}'),
                                        style: monoMuted.copyWith(fontSize: 12),
                                      )
                                    else if (t.dependsOn.isNotEmpty)
                                      Text(
                                        '依赖 ${t.dependsOn.length}',
                                        style: monoMuted.copyWith(fontSize: 12),
                                      )
                                    else if (t.blocks.isNotEmpty)
                                      Text(
                                        '阻塞 ${t.blocks.length}',
                                        style: monoMuted.copyWith(fontSize: 12),
                                      )
                                    else
                                      Text(
                                        '—',
                                        style: monoMuted.copyWith(fontSize: 12),
                                      ),
                                  ],
                                ),
                        ),
                      ] else if (t.isBacklog) ...[
                        const SizedBox(width: 8),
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
                              icon: LucideIcons.play,
                              variant: SaButtonVariant.outline,
                              onPress: () => widget.onStartBacklog(t),
                            ),
                          ],
                        ),
                      ],
                      // Col 6: Updated (demo: 74px, right-aligned mono 12px)
                      if (showMeta) ...[
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 74,
                          child: Text(
                            elapsed ?? '—',
                            key: elapsed != null
                                ? Key('shell.board.list.elapsed.${t.id}')
                                : null,
                            textAlign: TextAlign.right,
                            maxLines: 1,
                            softWrap: false,
                            style:
                                buildMonoTextStyle(
                                  fontSize: 12,
                                  color: sa.onSurfaceVariant,
                                ).copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (!showMeta && prRef != null && prLink != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 17, top: 2),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: _BoardPrRefActions(
                          keyPrefix: 'shell.board.list.pr.${t.id}',
                          prRef: prRef,
                          url: prLink.url,
                          projectScope: t.project ?? scope,
                          compact: true,
                          monoMeta: monoMuted,
                          monoMuted: monoMuted,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildArchivedDivider(BuildContext context, {required int count}) {
    final sa = context.saTokens;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 16, 8, 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: sa.outlineVariant)),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.archive, size: 12.5, color: sa.onSurfaceVariant),
          const SizedBox(width: 6),
          SemanticHeading(
            level: 2,
            child: Text(
              '已归档',
              style: SaTypography.labelSm.copyWith(
                fontWeight: SaTypography.weightMedium,
                color: sa.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '$count',
            style: buildMonoTextStyle(
              fontSize: 11.5,
              color: sa.onSurfaceVariant,
            ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final tokens = context.visualTokens;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reducedMotion = !shouldRunRepeatingMotion(context);
    final visibleActive = _sortedActive;
    final visibleArchived = _sortedArchived;
    final hasArchived = visibleArchived.isNotEmpty;
    final hasAnyRow = visibleActive.isNotEmpty || hasArchived;
    final showArchivedDivider = visibleActive.isNotEmpty && hasArchived;
    final archivedStartIndex =
        visibleActive.length + (showArchivedDivider ? 1 : 0);
    final totalItems = archivedStartIndex + visibleArchived.length;

    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final outerPad = constraints.maxWidth < 500 ? 16.0 : 24.0;
        final listHorizontalPad = math.max(
          outerPad,
          (constraints.maxWidth - 1020.0) / 2,
        );
        final innerWidth = math.min(
          1020.0,
          math.max(0.0, constraints.maxWidth - outerPad * 2),
        );
        final isCompact = innerWidth < 500;
        final showSource = innerWidth >= 500;
        final showRole = innerWidth >= 660;
        final showMeta = innerWidth >= 840;
        final headerStyle = SaTypography.labelSm.copyWith(
          fontSize: 12,
          color: sa.onSurfaceVariant,
          fontWeight: SaTypography.weightMedium,
        );

        Widget tableHeader() => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: sa.outlineVariant)),
          ),
          child: Row(
            children: [
              Expanded(child: Text('任务', style: headerStyle)),
              const SizedBox(width: 12),
              SizedBox(width: 128, child: Text('阶段', style: headerStyle)),
              if (showSource) ...[
                const SizedBox(width: 12),
                SizedBox(width: 92, child: Text('来源', style: headerStyle)),
              ],
              if (showRole) ...[
                const SizedBox(width: 12),
                SizedBox(
                  width: 148,
                  child: Text('角色 / 执行器', style: headerStyle),
                ),
              ],
              if (showMeta) ...[
                const SizedBox(width: 12),
                SizedBox(width: 104, child: Text('关联', style: headerStyle)),
                const SizedBox(width: 12),
                SizedBox(
                  width: 74,
                  child: Text(
                    '更新',
                    textAlign: TextAlign.right,
                    style: headerStyle,
                  ),
                ),
              ],
            ],
          ),
        );

        Widget centeredBox({
          required EdgeInsetsGeometry padding,
          required Widget child,
        }) => Padding(
          padding: padding,
          child: ListPageScaffold.centered(1020, child),
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasAnyRow && !isCompact)
              centeredBox(
                padding: EdgeInsets.symmetric(horizontal: outerPad),
                child: tableHeader(),
              ),
            Expanded(
              child: ListView.builder(
                key: const Key('shell.board.listView'),
                padding: EdgeInsets.fromLTRB(
                  listHorizontalPad,
                  0,
                  listHorizontalPad,
                  outerPad,
                ),
                itemCount: hasAnyRow ? totalItems : 1,
                findChildIndexCallback: hasAnyRow
                    ? (key) {
                        if (key == _archivedDividerKey) {
                          return showArchivedDivider
                              ? visibleActive.length
                              : null;
                        }
                        if (key is ValueKey<String>) {
                          return _ticketIndexById[key.value];
                        }
                        return null;
                      }
                    : null,
                itemBuilder: (context, index) {
                  if (!hasAnyRow) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 36,
                      ),
                      child: Center(
                        child: Text(
                          widget.hasFilter ? '暂无匹配当前筛选条件的任务' : '暂无工单',
                          style: TextStyle(
                            fontSize: 13,
                            color: tokens.textTertiary,
                          ),
                        ),
                      ),
                    );
                  }
                  if (showArchivedDivider && index == visibleActive.length) {
                    return KeyedSubtree(
                      key: _archivedDividerKey,
                      child: _buildArchivedDivider(
                        context,
                        count: visibleArchived.length,
                      ),
                    );
                  }
                  final ticket = index < visibleActive.length
                      ? visibleActive[index]
                      : visibleArchived[index - archivedStartIndex];
                  return Container(
                    key: ValueKey<String>(ticket.id),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: sa.outlineVariant),
                      ),
                    ),
                    child: _buildTicketRow(
                      context,
                      ticket,
                      monoMuted: monoMuted,
                      isCompact: isCompact,
                      showSource: showSource,
                      showRole: showRole,
                      showMeta: showMeta,
                      isDark: isDark,
                      reducedMotion: reducedMotion,
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Compact rotating arc icon for actively running cards; stays static in test
/// bindings and when reduced motion is enabled so `pumpAndSettle` completes.
class _BoardHoverCardSurface extends StatefulWidget {
  final Color normalColor;
  final Color hoverColor;
  final Color borderColor;
  final Widget child;

  const _BoardHoverCardSurface({
    required this.normalColor,
    required this.hoverColor,
    required this.borderColor,
    required this.child,
  });

  @override
  State<_BoardHoverCardSurface> createState() => _BoardHoverCardSurfaceState();
}

class _BoardHoverCardSurfaceState extends State<_BoardHoverCardSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (!_hovered && mounted) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered && mounted) setState(() => _hovered = false);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: _hovered ? widget.hoverColor : widget.normalColor,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: Border.all(color: widget.borderColor),
        ),
        child: widget.child,
      ),
    );
  }
}

class _BoardListRowHoverSurface extends StatefulWidget {
  final Color baseColor;
  final Color normalColor;
  final Color hoverColor;
  final EdgeInsetsGeometry padding;
  final Widget child;

  const _BoardListRowHoverSurface({
    required this.baseColor,
    required this.normalColor,
    required this.hoverColor,
    required this.padding,
    required this.child,
  });

  @override
  State<_BoardListRowHoverSurface> createState() =>
      _BoardListRowHoverSurfaceState();
}

class _BoardListRowHoverSurfaceState extends State<_BoardListRowHoverSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (!_hovered && mounted) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered && mounted) setState(() => _hovered = false);
      },
      child: SaAnimatedSurface(
        baseColor: widget.baseColor,
        color: _hovered ? widget.hoverColor : widget.normalColor,
        borderWidth: 0,
        padding: widget.padding,
        child: widget.child,
      ),
    );
  }
}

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
    final icon = Icon(LucideIcons.loaderCircle, size: 12, color: widget.color);
    if (!_shouldAnimate(context)) return icon;
    return RotationTransition(turns: _controller, child: icon);
  }
}

/// Compact icon-only dual-state `列表 | 看板` toggle used on narrow widths so
/// high-frequency view switching stays one tap away on the toolbar right edge.
class _CompactViewModeToggle extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onSelected;

  const _CompactViewModeToggle({
    required this.selected,
    required this.onSelected,
  });

  Widget _buildOption(
    BuildContext context, {
    required String value,
    required IconData icon,
    required String label,
    required Key key,
  }) {
    final t = context.saTokens;
    final isSelected = value == selected;
    final selectedBg = t.isDark ? t.surfaceBright : t.surface;
    final selectedBorder = t.isDark ? t.controlBorder : t.outlineVariant;
    return AppTooltip(
      message: label,
      child: FocusableInteractiveControl(
        key: key,
        semanticLabel: label,
        selected: isSelected,
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        onTap: () => onSelected(value),
        builder: (_, hovered, focused) => SaAnimatedSurface(
          baseColor: t.surfaceContainer,
          color: isSelected
              ? selectedBg
              : (hovered
                    ? Color.alphaBlend(t.hoverOverlay, t.surfaceContainer)
                    : t.surfaceContainer),
          borderColor: focused
              ? t.outline
              : (isSelected ? selectedBorder : null),
          borderRadius: BorderRadius.circular(SaTokens.radiusSm),
          width: 26,
          height: 24,
          boxShadow: isSelected && !t.isDark
              ? context.visualTokens.segmentShadow
              : null,
          child: Center(
            child: Icon(
              icon,
              size: 14,
              color: isSelected || hovered ? t.onSurface : t.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: t.surfaceContainer,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: t.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildOption(
            context,
            value: 'list',
            icon: LucideIcons.list,
            label: '列表',
            key: const Key('shell.board.view.list'),
          ),
          const SizedBox(width: 2),
          _buildOption(
            context,
            value: 'kanban',
            icon: LucideIcons.kanban,
            label: '看板',
            key: const Key('shell.board.view.kanban'),
          ),
        ],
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
    final sa = context.saTokens;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final bg = (widget.selected || widget.checked)
        ? sa.surfaceContainer
        : sa.surface;
    final border = (widget.selected || widget.checked || _hovered)
        ? sa.outline
        : sa.outlineVariant;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: SaAnimatedSurface(
        baseColor: sa.surface,
        color: bg,
        borderColor: border,
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        reducedMotionOverride: reduceMotion,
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
  final bool showStateLabel;
  final TextStyle monoMeta;
  final TextStyle monoMuted;

  const _BoardPrRefActions({
    required this.keyPrefix,
    required this.prRef,
    required this.url,
    required this.projectScope,
    required this.compact,
    this.showStateLabel = true,
    required this.monoMeta,
    required this.monoMuted,
  });

  String get _entityLabel => prRef.isPr ? 'PR' : 'Issue';

  Future<void> _openInBrowser(BuildContext context) async {
    final uri = parseAllowedExternalUri(url);
    if (uri != null) {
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
                          ? LucideIcons.gitPullRequest
                          : LucideIcons.circleDot,
                      size: iconSize,
                      color: tokens.textTertiary,
                    ),
                    SizedBox(width: compact ? 4 : 6),
                    Flexible(
                      child: Text(
                        prRef.ref,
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
                    if (showStateLabel) ...[
                      SizedBox(width: compact ? 4 : 6),
                      Flexible(
                        child: Text(
                          prRef.stateLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: monoMuted,
                        ),
                      ),
                    ],
                    const SizedBox(width: 3),
                    Icon(
                      LucideIcons.externalLink,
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
              LucideIcons.gitCompareArrows,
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
          child: Icon(LucideIcons.copy, size: 11, color: tokens.textTertiary),
        ),
      ],
    );
  }
}
