import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/platform/deep_link_parser.dart';
import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../main_session/ui/attention_decision_bar.dart';
import '../../state/ticket_board_cubit.dart';
import '../../state/ticket_detail_bloc.dart';
import '../../../conversation/ui/chat_scroll_coordinator.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../shell/ui/center/workbench_composer.dart';
import '../../../shell/ui/center/composer_session_controls.dart';
import '../shared/ticket_actions.dart';
import '../../../../core/widgets/accessible_popover.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/models/composer_reply_target.dart';
import '../../../conversation/ui/activity_widgets.dart';
import '../../../conversation/ui/conversation_bubble.dart';
import '../../../conversation/ui/conversation_pane.dart';
import '../../../conversation/ui/export_transcript_dialog.dart';
import '../../../conversation/state/conversation_timeline.dart';
import '../../../conversation/state/conversation_timeline_projector.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/status_indicators.dart';
import 'checkpoint_rewind_dialog.dart';
import 'queued_followup_tray.dart';
import 'ticket_session_progress.dart';
import 'workspace_todo_checklist.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Right-panel Task Detail view: conclusive conversation, status actions,
/// live worker preview linking to the `执行过程` tab, and task composer.
class RightPanelTaskDetail extends StatefulWidget {
  final TicketSummary ticket;
  final TicketDetailState detail;
  final MainSessionState? session;
  final GovernanceState gov;
  final VoidCallback? onOpenExecutionTab;

  @visibleForTesting
  final VoidCallback? onProjectItemsComputed;

  @visibleForTesting
  final VoidCallback? onTurnsSplitComputed;

  const RightPanelTaskDetail({
    super.key,
    required this.ticket,
    required this.detail,
    this.session,
    required this.gov,
    this.onOpenExecutionTab,
    this.onProjectItemsComputed,
    this.onTurnsSplitComputed,
  });

  @override
  State<RightPanelTaskDetail> createState() => _RightPanelTaskDetailState();
}

class _RightPanelTaskDetailState extends State<RightPanelTaskDetail> {
  late final ChatScrollCoordinator _scrollCoordinator;
  late final WorkbenchComposerController _composerController;
  late String _slotId;
  int _lastItemCount = 0;
  int _lastActivityCount = 0;
  bool _pendingFollowAfterSend = false;

  /// Timeline replies whose turn summary is expanded into a step replay.
  final Set<int> _expandedTurns = <int>{};

  /// Whether the user explicitly opened the workspace todo checklist while
  /// the ticket currently has zero todos.
  bool _showEmptyTodoChecklist = false;

  // Memoized projection + turn-splitting caches keyed by identity of upstream
  // immutable BLoC lists so didUpdateWidget / build / _toggleTurn never
  // recompute when inputs are unchanged.
  String? _cachedItemsTicketId;
  String? _cachedItemsTicketRole;
  bool? _cachedItemsWorking;
  List<TicketInput>? _cachedInputs;
  List<TicketMessage>? _cachedMessages;
  List<ConversationItemView>? _cachedConversationItems;
  List<ConversationItemView>? _cachedItems;

  List<ConversationItemView>? _cachedTurnsItems;
  List<TicketActivity>? _cachedTurnsActivity;
  ({Map<int, List<TicketActivity>> byItem, List<TicketActivity> trailing})?
  _cachedTurns;

  @override
  void initState() {
    super.initState();
    _scrollCoordinator = ChatScrollCoordinator();
    _composerController = WorkbenchComposerController();
    _slotId = 'shell.scroll.panel.${widget.ticket.id}';
    _composerController.switchSession('panel:${widget.ticket.id}');
    _composerController.syncSessionOverridesFromTicket(
      'panel:${widget.ticket.id}',
      widget.ticket,
    );
    _lastItemCount = _conclusiveItems(_readConversationItems()).length;
    _lastActivityCount = widget.detail.activity.length;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollCoordinator.bindStandaloneSlot(
        context,
        slotId: _slotId,
        isMounted: () => mounted,
        dataReady: !_awaitingTicketLoad(widget.detail),
      );
    });
  }

  static bool _awaitingTicketLoad(TicketDetailState detail) =>
      detail.isLoading &&
      detail.inputs.isEmpty &&
      detail.messages.isEmpty &&
      detail.activity.isEmpty;

  @override
  void didUpdateWidget(covariant RightPanelTaskDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ticket.id != widget.ticket.id) {
      _slotId = 'shell.scroll.panel.${widget.ticket.id}';
      _composerController.switchSession('panel:${widget.ticket.id}');
      _composerController.syncSessionOverridesFromTicket(
        'panel:${widget.ticket.id}',
        widget.ticket,
      );
      _lastItemCount = _conclusiveItems(_readConversationItems()).length;
      _lastActivityCount = widget.detail.activity.length;
      _pendingFollowAfterSend = false;
      _expandedTurns.clear();
      _showEmptyTodoChecklist = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scrollCoordinator.bindStandaloneSlot(
          context,
          slotId: _slotId,
          isMounted: () => mounted,
          dataReady: !_awaitingTicketLoad(widget.detail),
        );
      });
      return;
    }

    final nextItems = _conclusiveItems(_readConversationItems());
    final nextCount = nextItems.length;
    final nextActivityCount = widget.detail.activity.length;
    if (oldWidget.detail.isLoading &&
        !widget.detail.isLoading &&
        _lastItemCount == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scrollCoordinator.bindStandaloneSlot(
          context,
          slotId: _slotId,
          isMounted: () => mounted,
          dataReady: true,
        );
      });
    }
    _syncContentGrowth(nextCount, nextActivityCount);
  }

  List<ConversationItemView> _readConversationItems() =>
      widget.session?.conversationItems ??
      context.read<MainSessionBloc?>()?.state.conversationItems ??
      const <ConversationItemView>[];

  void _syncContentGrowth(int nextCount, int nextActivityCount) {
    if (nextCount != _lastItemCount ||
        nextActivityCount != _lastActivityCount) {
      final forceFollow = _pendingFollowAfterSend;
      _pendingFollowAfterSend = false;
      // Treat live activity growth as content growth so near-bottom viewers
      // keep following interim steps while the ticket is working.
      final previousCombined = _lastItemCount + _lastActivityCount;
      final nextCombined = nextCount + nextActivityCount;
      _scrollCoordinator.noteStandaloneContentChanged(
        slotId: _slotId,
        previousCount: previousCombined,
        nextCount: nextCombined,
        isMounted: () => mounted,
        forceFollow: forceFollow,
      );
      _lastItemCount = nextCount;
      _lastActivityCount = nextActivityCount;
    }
  }

  @override
  void dispose() {
    _composerController.dispose();
    _scrollCoordinator.dispose();
    super.dispose();
  }

  Future<void> _startBacklog() async {
    final connBloc = context.read<ConnectionBloc>();
    final boardCubit = context.read<TicketBoardCubit>();
    final toast = ActionToastScope.maybeOf(context);
    if (!connBloc.state.isConnected) return;
    try {
      await boardCubit.startBacklogTicket(widget.ticket.id);
      toast?.showInfo('已启动任务「${widget.ticket.displayTitle}」');
    } catch (e) {
      toast?.showError(formatHubError(e, fallbackPrefix: '启动任务失败'));
    }
  }

  Future<void> _copyDeepLink() async {
    final uri = buildTicketDeepLink(widget.ticket.id);
    await Clipboard.setData(ClipboardData(text: uri));
    if (!mounted) return;
    ActionToastScope.maybeOf(context)?.showInfo('已复制深链接：$uri');
  }

  Future<void> _branchTicket() async {
    final detailBloc = context.read<TicketDetailBloc>();
    try {
      final result = await detailBloc.branchTicketNow(
        ticketId: widget.ticket.id,
      );
      if (!mounted) return;
      openTicketInRightPanel(context, result.ticket.id);
    } catch (_) {
      // Failure toast is surfaced by TicketActionOutcomeListener.
    }
  }

  List<ConversationItemView> _conclusiveItems(
    List<ConversationItemView> conversationItems,
  ) {
    final ticket = widget.ticket;
    final inputs = widget.detail.inputs;
    final messages = widget.detail.messages;
    final isWorking = ticket.phase.isWorking;
    final cached = _cachedItems;
    if (cached != null &&
        _cachedItemsTicketId == ticket.id &&
        _cachedItemsTicketRole == ticket.role &&
        _cachedItemsWorking == isWorking &&
        identical(_cachedInputs, inputs) &&
        identical(_cachedMessages, messages) &&
        identical(_cachedConversationItems, conversationItems)) {
      return cached;
    }
    widget.onProjectItemsComputed?.call();
    final timelineInputs = isWorking
        ? [
            for (final i in inputs)
              if (i.assignmentId != null || !i.id.startsWith('input:')) i,
          ]
        : inputs;
    final projected = projectTaskDetailItems(
      ticket: ticket,
      inputs: timelineInputs,
      messages: messages,
      conversationItems: conversationItems,
    );
    _cachedItemsTicketId = ticket.id;
    _cachedItemsTicketRole = ticket.role;
    _cachedItemsWorking = isWorking;
    _cachedInputs = inputs;
    _cachedMessages = messages;
    _cachedConversationItems = conversationItems;
    _cachedItems = projected;
    return projected;
  }

  ({Map<int, List<TicketActivity>> byItem, List<TicketActivity> trailing})
  _turnsFor(List<ConversationItemView> items, List<TicketActivity> activity) {
    final cached = _cachedTurns;
    if (cached != null &&
        identical(_cachedTurnsItems, items) &&
        identical(_cachedTurnsActivity, activity)) {
      return cached;
    }
    widget.onTurnsSplitComputed?.call();
    final turns = splitActivitiesByReply(items, activity);
    _cachedTurnsItems = items;
    _cachedTurnsActivity = activity;
    _cachedTurns = turns;
    return turns;
  }

  void _toggleTurn(int itemId) => setState(() {
    if (!_expandedTurns.remove(itemId)) _expandedTurns.add(itemId);
  });

  void _handleQuote(String selectedText, {ComposerReplyTarget? target}) {
    _composerController.insertQuoteAtCaret(selectedText);
    if (target != null) {
      _composerController.selectReplyTarget(target);
    }
  }

  ComposerReplyTarget _replyTargetFor(ConversationItemView item) {
    return ComposerReplyTarget(
      conversationId: item.id > 0 ? item.id : null,
      ticketId: widget.ticket.id,
      author: item.isPerson ? item.author : (item.role ?? item.author),
      preview: item.text,
      defaultFork: false,
      isFork: false,
      jumpTargetId: 'panelConv:${item.id}',
    );
  }

  String? _roleAvatarFor(String? roleName) {
    if (roleName == null || roleName.isEmpty) return null;
    return widget.gov.avatarForRole(roleName);
  }

  /// Precomputes the turn checkpoint captured when each user message in
  /// [items] triggered an agent turn, using exact `assignmentId` linkage when
  /// available and falling back to chronological turn window matching only
  /// when the input has no explicit `assignmentId`.
  Map<int, TicketCheckpointView> _buildUserMessageCheckpointMap(
    List<ConversationItemView> items,
    TicketDetailState detail,
  ) {
    if (!detail.checkpointsIsGitWorkspace) return const {};
    final turnCheckpoints =
        detail.checkpoints.where((cp) => !cp.isPreRewind).toList()
          ..sort((a, b) {
            final cmp = a.createdAt.compareTo(b.createdAt);
            return cmp != 0 ? cmp : a.id.compareTo(b.id);
          });
    if (turnCheckpoints.isEmpty) return const {};

    final cpByAssignmentId = <String, TicketCheckpointView>{};
    for (final cp in turnCheckpoints) {
      final aid = cp.assignmentId;
      if (aid != null && aid.isNotEmpty) {
        cpByAssignmentId.putIfAbsent(aid, () => cp);
      }
    }

    final personItems = <ConversationItemView>[
      for (final item in items)
        if (item.isPerson) item,
    ];
    if (personItems.isEmpty) return const {};

    final result = <int, TicketCheckpointView>{};
    final claimedCheckpointIds = <String>{};
    final matchedInputByItemId = <int, TicketInput>{};

    // Pass 1: Bind items with explicit assignmentId first so their checkpoints
    // are claimed and never stolen by the timestamp heuristic.
    for (final item in personItems) {
      final trimmed = item.text.trim();
      TicketInput? matchedInput;
      for (final input in detail.inputs) {
        if (input.at == item.at && input.text.trim() == trimmed) {
          matchedInput = input;
          break;
        }
      }
      if (matchedInput == null) continue;
      matchedInputByItemId[item.id] = matchedInput;
      final aid = matchedInput.assignmentId;
      if (aid != null && aid.isNotEmpty) {
        final cp = cpByAssignmentId[aid];
        if (cp != null) {
          result[item.id] = cp;
          claimedCheckpointIds.add(cp.id);
        }
      }
    }

    // Pass 2: Chronological turn window fallback for legacy inputs without an
    // explicit assignmentId. Inputs with an explicit assignmentId whose
    // assignment had no checkpoint intentionally stay unbound (no fallthrough).
    for (var i = 0; i < personItems.length; i++) {
      final item = personItems[i];
      if (result.containsKey(item.id)) continue;
      final matchedInput = matchedInputByItemId[item.id];
      final explicitAid = matchedInput?.assignmentId;
      if (explicitAid != null && explicitAid.isNotEmpty) continue;

      final nextPersonAt = i + 1 < personItems.length
          ? personItems[i + 1].at
          : null;
      final upperBound = nextPersonAt ?? (1 << 62);
      for (final cp in turnCheckpoints) {
        if (claimedCheckpointIds.contains(cp.id)) continue;
        final cpAid = cp.assignmentId;
        if (cpAid != null &&
            cpAid.isNotEmpty &&
            detail.inputs.any((inp) => inp.assignmentId == cpAid)) {
          continue;
        }
        if (cp.createdAt >= item.at && cp.createdAt < upperBound) {
          result[item.id] = cp;
          claimedCheckpointIds.add(cp.id);
          break;
        }
      }
    }

    return result;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final t = widget.ticket;
    final detail = widget.detail;
    final mainSessionBloc = widget.session == null
        ? context.read<MainSessionBloc?>()
        : null;
    final session =
        widget.session ??
        () {
          final sessionSlice = context.select(
            (MainSessionBloc? b) => (
              conversationItems:
                  b?.state.conversationItems ?? const <ConversationItemView>[],
              sending: b?.state.sending ?? false,
              failedDraftText: b?.state.failedDraftText,
              failedDraftNonce: b?.state.failedDraftNonce ?? 0,
            ),
          );
          return MainSessionState(
            conversationItems: sessionSlice.conversationItems,
            sending: sessionSlice.sending,
            failedDraftText: sessionSlice.failedDraftText,
            failedDraftNonce: sessionSlice.failedDraftNonce,
          );
        }();
    final items = _conclusiveItems(session.conversationItems);
    final connSlice = context.select(
      (ConnectionBloc c) =>
          (phase: c.state.phase, user: c.state.user, hubUrl: c.state.hubUrl),
    );
    final conn = HubConnectionState(
      phase: connSlice.phase,
      user: connSlice.user,
      hubUrl: connSlice.hubUrl,
    );
    final boardSlice = context.select(
      (TicketBoardCubit c) => (
        tickets: c.state.tickets,
        selectedProjectScope: c.state.selectedProjectScope,
      ),
    );
    final board = TicketBoardState(
      tickets: boardSlice.tickets,
      selectedProjectScope: boardSlice.selectedProjectScope,
    );
    final turns = _turnsFor(items, detail.activity);
    final checkpointsByItemId = _buildUserMessageCheckpointMap(items, detail);

    void openFullExecution() {
      widget.onOpenExecutionTab?.call();
    }

    final content = Column(
      key: const Key('shell.rightPanel.taskDetail'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('shell.rightPanel.taskActions'),
          padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
          decoration: BoxDecoration(
            color: context.visualTokens.hover,
            border: Border(
              bottom: BorderSide(color: context.visualTokens.hairline),
            ),
          ),
          child: Row(
            children: [
              if (t.parentTicketId != null && t.parentTicketId!.isNotEmpty)
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FocusableInteractiveControl(
                      key: const Key('shell.rightPanel.parentLineage'),
                      semanticLabel: '打开父工单 ${t.parentTicketId}',
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusFull,
                      ),
                      onTap: () =>
                          openTicketInRightPanel(context, t.parentTicketId!),
                      builder: (context, hovered, focused) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: hovered
                              ? context.visualTokens.active
                              : theme.colors.secondary,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusFull,
                          ),
                          border: Border.all(
                            color: context.visualTokens.borderSubtle,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              LucideIcons.gitBranch,
                              size: 11,
                              color: context.visualTokens.textSecondary,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                t.branchedFromCheckpointId != null &&
                                        t.branchedFromCheckpointId!.isNotEmpty
                                    ? '分支自 ${t.parentTicketId} @ ${t.branchedFromCheckpointId}'
                                    : '分支自 ${t.parentTicketId}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                softWrap: false,
                                style: theme.typography.body.xs.copyWith(
                                  color: context.visualTokens.textSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (permissionOptionFromTicket(t) !=
                      SessionPermissionOption.profileDefault ||
                  (t.effort?.trim().isNotEmpty ?? false))
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: TicketSessionOverrideBadges(ticket: t),
                ),
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 2,
                  runSpacing: 4,
                  children: [
                    if (t.isBacklog)
                      SaButton.custom(
                        key: Key('shell.rightPanel.start.${t.id}'),
                        variant: SaButtonVariant.primary,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: const Icon(LucideIcons.play, size: 11),
                        onPressed: _startBacklog,
                        child: const Text('立即开始'),
                      ),
                    if (t.phase.isWorking)
                      SaButton.custom(
                        key: const Key('shell.rightPanel.stopTicket'),
                        variant: SaButtonVariant.destructive,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: const Icon(LucideIcons.square, size: 11),
                        onPressed: detail.stopping
                            ? null
                            : () => context.read<TicketDetailBloc>().add(
                                TicketStopRequested(ticketId: t.id),
                              ),
                        child: Text(detail.stopping ? '停止中…' : '停止'),
                      ),
                    if (t.canRetry)
                      SaButton.custom(
                        key: const Key('shell.rightPanel.retryTicket'),
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: const Icon(LucideIcons.rotateCw, size: 11),
                        onPressed: detail.retrying
                            ? null
                            : () => context.read<TicketDetailBloc>().add(
                                TicketRetryRequested(ticketId: t.id),
                              ),
                        child: Text(detail.retrying ? '重试中…' : '重试'),
                      ),
                    if (detail.todos.isEmpty && !t.phase.isArchived)
                      SaButton.custom(
                        key: Key('shell.rightPanel.toggleTodos.${t.id}'),
                        variant: _showEmptyTodoChecklist
                            ? SaButtonVariant.secondary
                            : SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: const Icon(LucideIcons.listTodo, size: 11),
                        onPressed: () => setState(
                          () => _showEmptyTodoChecklist =
                              !_showEmptyTodoChecklist,
                        ),
                        child: const Text('待办'),
                      ),
                    AppIconButton.compact(
                      key: const Key('shell.rightPanel.copyDeepLink'),
                      semanticLabel: '复制深链接',
                      tooltip: '复制深链接',
                      onPress: _copyDeepLink,
                      child: Icon(
                        LucideIcons.link,
                        size: 12,
                        color: context.visualTokens.textSecondary,
                      ),
                    ),
                    SaButton.custom(
                      key: const Key('shell.rightPanel.branchTicket'),
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.gitBranch, size: 11),
                      onPressed: t.phase.isWorking || detail.branching
                          ? null
                          : _branchTicket,
                      child: Text(detail.branching ? '分支中…' : '分支'),
                    ),
                    SaButton.custom(
                      key: const Key('shell.rightPanel.rewindTicket'),
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.history, size: 11),
                      onPressed: detail.rewinding
                          ? null
                          : () =>
                                showCheckpointRewindDialog(context, ticket: t),
                      child: Text(detail.rewinding ? '回退中…' : '回退'),
                    ),
                    AppIconButton.compact(
                      key: const Key('shell.rightPanel.exportTicket'),
                      semanticLabel: '导出工单转录',
                      tooltip: '导出工单转录 (/export)',
                      onPress: () {
                        final detailBloc = context.read<TicketDetailBloc>();
                        showExportTranscriptDialog(
                          context,
                          loader:
                              ({
                                required includeTimestamps,
                                required includeToolSummaries,
                              }) => detailBloc.exportTicket(
                                t.id,
                                includeTimestamps: includeTimestamps,
                                includeToolSummaries: includeToolSummaries,
                              ),
                        );
                      },
                      child: Icon(
                        LucideIcons.download,
                        size: 13,
                        color: context.visualTokens.textSecondary,
                      ),
                    ),
                    if (!t.phase.isInactive)
                      SaButton.custom(
                        key: const Key('shell.rightPanel.closeTicket'),
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: const Icon(LucideIcons.check, size: 11),
                        onPressed: () => closeTicketWithGuard(
                          context,
                          ticket: t,
                          ticketId: t.id,
                        ),
                        child: const Text('结束'),
                      ),
                    if (t.phase.canArchive && !t.phase.needsPerson)
                      SaButton.custom(
                        key: const Key('shell.rightPanel.archiveTicket'),
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: const Icon(LucideIcons.archive, size: 11),
                        onPressed: () => archiveTicketWithUndo(
                          context,
                          ticket: t,
                          ticketId: t.id,
                        ),
                        child: const Text('归档'),
                      ),
                    if (t.phase.isArchived)
                      SaButton.custom(
                        key: const Key('shell.rightPanel.unarchiveTicket'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: const Icon(
                          LucideIcons.archiveRestore,
                          size: 11,
                        ),
                        onPressed: () => context.read<TicketDetailBloc>().add(
                          TicketUnarchiveRequested(ticketId: t.id),
                        ),
                        child: const Text('取消归档'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ConversationPane<ConversationItemView>(
            coordinator: _scrollCoordinator,
            slotId: _slotId,
            listKey: const Key('shell.rightPanel.conclusiveChat'),
            items: items,
            sortKeyOf: (item) => item.id,
            onQuote: _handleQuote,
            isMounted: () => mounted,
            isLoadingInitial: _awaitingTicketLoad(detail),
            topHeader: (detail.todos.isNotEmpty || _showEmptyTodoChecklist)
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: WorkspaceTodoChecklist(
                      key: Key('shell.rightPanel.todoChecklist.${t.id}'),
                      ticketId: t.id,
                      todos: detail.todos,
                      mutating: detail.todosMutating,
                      error: detail.todosError,
                      initiallyExpanded: true,
                      readOnly: t.phase.isArchived,
                      onCreate: (content) =>
                          context.read<TicketDetailBloc>().add(
                            TicketTodoCreateRequested(
                              ticketId: t.id,
                              content: content,
                            ),
                          ),
                      onUpdateContent: (id, content) =>
                          context.read<TicketDetailBloc>().add(
                            TicketTodoUpdateRequested(
                              ticketId: t.id,
                              id: id,
                              content: content,
                            ),
                          ),
                      onToggle: (id) => context.read<TicketDetailBloc>().add(
                        TicketTodoToggleRequested(ticketId: t.id, id: id),
                      ),
                      onDelete: (id) => context.read<TicketDetailBloc>().add(
                        TicketTodoDeleteRequested(ticketId: t.id, id: id),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
            emptyPlaceholder: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                t.phase.isWorking
                    ? '任务执行中，过程步骤会实时出现在下方。'
                    : '暂无结论性对话，可切换到上方「执行过程」标签查看执行详情。',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ),
            // Every reply carries its own turn summary above it (see
            // `itemBuilder`); the footer only narrates the still-open turn.
            bottomFooter: t.phase.isWorking
                ? _LiveProgressPreviewCard(
                    key: Key('shell.rightPanel.liveProgress.${t.id}'),
                    ticket: t,
                    activities: turns.trailing,
                    totalSteps: detail.activity.length,
                    onOpenFull: openFullExecution,
                  )
                : (t.canRetry ||
                      t.isRetrying ||
                      t.phase == TicketPhase.personFailed ||
                      t.isStopped)
                ? _buildStatusActionCard(context, theme, t)
                : turns.trailing.isNotEmpty
                ? _SettledProgressSummary(
                    ticket: t,
                    steps: turns.trailing,
                    totalSteps: detail.activity.length,
                    onOpenFull: openFullExecution,
                  )
                : detail.activity.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          height: 1,
                          color: context.visualTokens.hairline,
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: _OpenFullExecutionLink(
                            ticket: t,
                            steps: detail.activity.length,
                            onTap: openFullExecution,
                          ),
                        ),
                      ],
                    ),
                  ),
            itemBuilder: (itemCtx, item, _) {
              final replyTarget = _replyTargetFor(item);
              final matchedCheckpoint = checkpointsByItemId[item.id];
              final bubble = ConversationBubble(
                item: item,
                avatar: _roleAvatarFor(item.role),
                bubbleKey: Key('shell.rightPanel.conversation.${item.id}'),
                highlighted:
                    _scrollCoordinator.highlightedMessageKey ==
                    'panelConv:${item.id}',
                onReply: () =>
                    _composerController.selectReplyTarget(replyTarget),
                quoteTarget: replyTarget,
                replyButtonKey: Key('shell.rightPanel.reply.${item.id}'),
                rewindButtonKey: Key('shell.rightPanel.rewind.${item.id}'),
                onRewindToHere: matchedCheckpoint == null || detail.rewinding
                    ? null
                    : () => showCheckpointRewindDialog(
                        context,
                        ticket: t,
                        initialCheckpointId: matchedCheckpoint.id,
                      ),
              );
              final turnSteps = turns.byItem[item.id];
              return _scrollCoordinator.wrapTarget(
                'panelConv:${item.id}',
                turnSteps == null
                    ? bubble
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 输入 → 摘要 → 输出: the steps this reply took,
                          // summarized above the result they produced.
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: _ProgressSummaryBlock(
                              rowKey: Key(
                                'shell.rightPanel.turnSummary.${item.id}',
                              ),
                              steps: turnSteps,
                              expanded: _expandedTurns.contains(item.id),
                              onTap: () => _toggleTurn(item.id),
                            ),
                          ),
                          bubble,
                        ],
                      ),
              );
            },
            padding: const EdgeInsets.all(12),
          ),
        ),
        if (t.phase.needsPerson) AttentionDecisionBar(ticket: t),
        if (t.phase.isWorking)
          Builder(
            builder: (ctx) {
              final queuedInputs = [
                for (final i in detail.inputs)
                  if (i.assignmentId == null && i.id.startsWith('input:')) i,
              ];
              if (queuedInputs.isEmpty) return const SizedBox.shrink();
              return QueuedFollowupTray(
                ticketId: t.id,
                inputs: queuedInputs,
                mutatingInputIds: detail.mutatingQueuedInputIds,
                redirecting: detail.redirecting,
                onUpdate: (inputId, text) => ctx.read<TicketDetailBloc>().add(
                  TicketQueuedInputUpdateRequested(
                    ticketId: t.id,
                    inputId: inputId,
                    text: text,
                  ),
                ),
                onCancel: (inputId) => ctx.read<TicketDetailBloc>().add(
                  TicketQueuedInputCancelRequested(
                    ticketId: t.id,
                    inputId: inputId,
                  ),
                ),
                onInterruptAndRedirect: () => ctx.read<TicketDetailBloc>().add(
                  TicketInterruptAndRedirectRequested(ticketId: t.id),
                ),
              );
            },
          ),
        Container(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: context.visualTokens.hairline),
            ),
          ),
          child: WorkbenchComposer(
            controller: _composerController,
            conn: conn,
            gov: widget.gov,
            board: board,
            detail: detail,
            session: session,
            // Compact panel / dialog: fill available width.
            maxWidth: double.infinity,
            destinationBadge: t.id,
            destinationMeta: t.role,
            destinationNote: t.phase.isWorking ? '消息将排队等待下一轮执行' : '回复将发送到此任务',
            hintOverride: t.phase.isArchived
                ? '工单已归档，发送消息即可取消归档并继续…'
                : t.phase.isInactive
                ? '输入消息以重开并继续（Enter 发送 · Shift+Enter 换行）…'
                : t.phase.isWorking
                ? '消息将排队等待下一轮执行（Enter 排队 · Shift+Enter 换行）…'
                : '回复此任务（Enter 发送 · Shift+Enter 换行）…',
            onJumpToMessage: (targetId) => _scrollCoordinator.jumpToMessage(
              context,
              targetId,
              slotId: _slotId,
              isMounted: () => mounted,
            ),
            onMessageSent: () {
              _pendingFollowAfterSend = true;
              _scrollCoordinator.onMessageSent(
                context,
                isMounted: () => mounted,
              );
            },
            onSubmitOverride:
                ({
                  required text,
                  draftText,
                  required images,
                  required replyTarget,
                }) {
                  final overrides = _composerController.lastSubmissionOverrides;
                  context.read<MainSessionBloc>().add(
                    MainSessionReplySubmitted(
                      ticketId: t.id,
                      text: text,
                      draftText: draftText,
                      reopen: t.phase.isInactive,
                      replyToId: replyTarget?.conversationId,
                      to: t.id,
                      images: images,
                      permissionMode: overrides.permissionMode,
                      sandboxPolicy: overrides.sandboxPolicy,
                      effort: overrides.effort,
                      clearPermissionMode: overrides.clearPermissionMode,
                      clearSandboxPolicy: overrides.clearSandboxPolicy,
                      clearEffort: overrides.clearEffort,
                    ),
                  );
                  return true;
                },
          ),
        ),
      ],
    );
    if (mainSessionBloc == null) return content;
    return BlocListener<MainSessionBloc, MainSessionState>(
      bloc: mainSessionBloc,
      listenWhen: (prev, curr) =>
          !identical(prev.conversationItems, curr.conversationItems),
      listener: (context, state) {
        final nextItems = _conclusiveItems(state.conversationItems);
        _syncContentGrowth(nextItems.length, widget.detail.activity.length);
      },
      child: content,
    );
  }

  Widget _buildStatusActionCard(
    BuildContext context,
    AppThemeData theme,
    TicketSummary selected,
  ) {
    final detailText = selected.statusDetail?.trim();
    final isUnplaced =
        (detailText?.toLowerCase().contains('unplaced') ?? false) ||
        (detailText?.toLowerCase().contains('profile') ?? false) ||
        (detailText?.contains('执行器') ?? false);
    final title = selected.isStopped
        ? '已手动停止'
        : isUnplaced
        ? '未找到可用执行器'
        : selected.isRetrying
        ? '等待自动重试'
        : selected.phase == TicketPhase.personBlocked
        ? '执行受阻，等待处理'
        : '执行异常';
    final retryAt = selected.retryAt;
    final retrying = widget.detail.retrying;

    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: SaCard(
        padding: EdgeInsets.zero,
        key: const Key('shell.ticket.statusActionCard'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    LucideIcons.triangleAlert,
                    size: 15,
                    color: selected.isStopped
                        ? theme.colors.mutedForeground
                        : theme.colors.destructive,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (retryAt != null)
                    Text(
                      '预计重试：${formatMessageTime(retryAt)}',
                      style: buildMonoTextStyle(
                        base: theme.typography.body.xs,
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                ],
              ),
              if (detailText != null && detailText.isNotEmpty) ...[
                const SizedBox(height: 6),
                SelectableText(
                  detailText,
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (selected.canRetry ||
                      selected.isRetrying ||
                      selected.phase == TicketPhase.personFailed ||
                      selected.isStopped) ...[
                    SaButton.custom(
                      key: const Key('shell.ticket.retryButton'),
                      variant: SaButtonVariant.primary,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      leading: retrying
                          ? const SizedBox(
                              width: 12,
                              height: 12,
                              child: SaSpinner(size: SaSpinnerSize.sm),
                            )
                          : const Icon(LucideIcons.rotateCw, size: 12),
                      onPressed: retrying
                          ? null
                          : () => context.read<TicketDetailBloc>().add(
                              TicketRetryRequested(ticketId: selected.id),
                            ),
                      child: Text(retrying ? '正在重试…' : '立即重试'),
                    ),
                    _buildRetryOptionsControl(
                      context,
                      theme,
                      selected,
                      retrying: retrying,
                    ),
                  ],
                  if (isUnplaced)
                    SaButton.custom(
                      key: const Key('shell.ticket.openExecutorsButton'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.cpu, size: 12),
                      onPressed: () => context
                          .read<ShellLayoutCubit>()
                          .openSettings(NavSection.executors),
                      child: const Text('查看执行器设置'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRetryOptionsControl(
    BuildContext context,
    AppThemeData theme,
    TicketSummary selected, {
    required bool retrying,
  }) {
    final profiles = widget.gov.profiles;
    if (profiles.isEmpty) {
      return SaButton.custom(
        key: const Key('shell.ticket.retryOptionsButton'),
        variant: SaButtonVariant.outline,
        size: SaButtonSize.xs,
        mainAxisSize: MainAxisSize.min,
        leading: const Icon(LucideIcons.refreshCw, size: 12),
        onPressed: retrying
            ? null
            : () => context.read<TicketDetailBloc>().add(
                TicketRetryRequested(ticketId: selected.id, fresh: true),
              ),
        child: const Text('全新重试'),
      );
    }
    final currentProfile = selected.worker?.profile;
    return AccessiblePopoverMenu(
      alignEnd: false,
      popupGap: 6,
      entriesBuilder: (_) => <SaMenuEntry>[
        SaMenuItem(
          key: const Key('shell.ticket.retryFreshItem'),
          enabled: !retrying,
          icon: const Icon(LucideIcons.refreshCw, size: 14),
          label: '全新会话重试',
          subtitle: '清除旧会话上下文，重新开始',
          onSelected: () => context.read<TicketDetailBloc>().add(
            TicketRetryRequested(ticketId: selected.id, fresh: true),
          ),
        ),
        const SaMenuDivider(),
        for (final p in profiles)
          SaMenuItem(
            key: Key('shell.ticket.retryProfile.${p.id}'),
            enabled: !retrying,
            icon: Icon(
              p.id == currentProfile ? LucideIcons.check : LucideIcons.cpu,
              size: 14,
            ),
            label: p.id == currentProfile ? '${p.id}（当前执行器）' : '切换至 ${p.id}',
            subtitle: [
              p.agent,
              if (p.model != null && p.model!.isNotEmpty) p.model!,
            ].join(' · '),
            onSelected: () => context.read<TicketDetailBloc>().add(
              TicketRetryRequested(
                ticketId: selected.id,
                fresh: true,
                profile: p.id,
              ),
            ),
          ),
      ],
      triggerBuilder: (menuContext, expanded, triggerFocusNode, toggle) =>
          SaButton.custom(
            key: const Key('shell.ticket.retryOptionsButton'),
            focusNode: triggerFocusNode,
            expanded: expanded,
            variant: SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            leading: const Icon(LucideIcons.sparkles, size: 12),
            trailing: const Icon(LucideIcons.chevronDown, size: 11),
            onPressed: retrying ? null : toggle,
            child: const Text('全新重试 / 切换执行器'),
          ),
    );
  }
}

/// The still-open turn: the pinned Todo progress bar (if any), the newest
/// steps as flat rows, and a direct jump into the `执行过程` tab.
class _LiveProgressPreviewCard extends StatelessWidget {
  static const int _maxSteps = 8;

  final TicketSummary ticket;

  /// Steps of the still-open turn, newest last.
  final List<TicketActivity> activities;

  /// Steps of the whole run, for the link into the `执行过程` tab.
  final int totalSteps;
  final VoidCallback onOpenFull;

  const _LiveProgressPreviewCard({
    super.key,
    required this.ticket,
    required this.activities,
    required this.totalSteps,
    required this.onOpenFull,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final visible = _visibleSteps(activities);
    final tail = visible.length <= _maxSteps
        ? visible
        : visible.sublist(visible.length - _maxSteps);

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A hairline, not a box: the open turn reads as the next lines of the
          // conversation instead of a card pasted under it.
          Container(height: 1, color: tokens.hairline),
          const SizedBox(height: 10),
          Row(
            children: [
              const StatusIcon(
                tone: StatusTone.live,
                live: true,
                size: 12,
                slotSize: 14,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  liveStatusLabel(ticket.phase),
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              _OpenFullExecutionLink(
                ticket: ticket,
                steps: totalSteps,
                onTap: onOpenFull,
              ),
            ],
          ),
          if (tail.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final (idx, act) in tail.indexed)
              Padding(
                padding: EdgeInsets.only(top: idx > 0 ? 6 : 0),
                child: _previewStepRow(context, act, live: true),
              ),
          ],
        ],
      ),
    );
  }
}

/// Steps worth showing in the preview: an empty `thinking` step carries no
/// information, so it never takes a row of its own.
List<TicketActivity> _visibleSteps(List<TicketActivity> activities) => [
  for (final a in activities)
    if (!(a.isThinking && a.meta?.hasThinkingText != true)) a,
];

/// One preview step: narration reads as plain text, a tool call is a single
/// quiet line (icon · name · target). What a call actually ran stays in the
/// `执行过程` tab, so this card never grows detail boxes.
Widget _previewStepRow(
  BuildContext context,
  TicketActivity act, {
  required bool live,
}) {
  final theme = context.theme;
  final tokens = context.visualTokens;
  final meta = act.meta;
  final isError = meta?.isError == true;
  final errorColor = statusToneColors(StatusTone.attention, tokens).color;
  final dur = formatActivityDuration(meta?.durationMs);

  if (act.isText) {
    final preview = act.text
        .replaceAll(r'\n', ' ')
        .replaceAll('**', '')
        .replaceAll('`', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (preview.isEmpty) return const SizedBox.shrink();
    return Text(
      preview,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: theme.typography.body.xs.copyWith(
        fontSize: 12.5,
        height: 1.5,
        color: tokens.textPrimary,
      ),
    );
  }

  final target = (meta?.target ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
  final icon = act.isThinking
      ? LucideIcons.sparkles
      : act.isTodo
      ? LucideIcons.listChecks
      : activityToolVisual(act.toolName).icon;
  final row = Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Icon(
          icon,
          size: 13,
          color: isError ? errorColor : tokens.textTertiary,
        ),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: act.isTool
            ? Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: act.toolName,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: isError ? errorColor : tokens.textSecondary,
                      ),
                    ),
                    if (target.isNotEmpty) ...[
                      const TextSpan(text: '  '),
                      TextSpan(
                        text: target,
                        style: buildMonoTextStyle(
                          fontSize: 11,
                          height: 1.45,
                          color: tokens.textTertiary,
                        ),
                      ),
                    ],
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(fontSize: 12),
              )
            : Text(
                act.isThinking
                    ? '思考'
                    : target.isNotEmpty
                    ? '进度 $target'
                    : act.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  fontSize: 12,
                  fontStyle: act.isThinking
                      ? FontStyle.italic
                      : FontStyle.normal,
                  color: tokens.textTertiary,
                ),
              ),
      ),
      if (dur != null) ...[
        const SizedBox(width: 6),
        Text(
          dur,
          style: buildMonoTextStyle(
            base: theme.typography.body.xs,
            fontSize: 10.5,
            color: tokens.textTertiary,
          ),
        ),
      ],
      if (isError) ...[
        const SizedBox(width: 4),
        Icon(LucideIcons.circleAlert, size: 12, color: errorColor),
      ],
    ],
  );
  return live && act.isRunning ? Shimmer(child: row) : row;
}

/// Summary line for a window of steps, plus the replay it unfolds into. Renders
/// nothing when the window holds no step worth showing.
class _ProgressSummaryBlock extends StatelessWidget {
  final Key rowKey;
  final List<TicketActivity> steps;
  final bool expanded;
  final VoidCallback onTap;

  const _ProgressSummaryBlock({
    required this.rowKey,
    required this.steps,
    required this.expanded,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final visible = _visibleSteps(steps);
    if (visible.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TicketSessionSummaryRow(
          rowKey: rowKey,
          text: ticketSessionSummaryLine(steps),
          expanded: expanded,
          onTap: onTap,
        ),
        // Same shared reveal as the `执行过程` tab's settled summary: height +
        // opacity, reversible mid-flight, unmounted while collapsed.
        AnimatedDisclosure(
          expanded: expanded,
          builder: (_) => TicketSessionStepNest(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (idx, act) in visible.indexed)
                      Padding(
                        padding: EdgeInsets.only(top: idx > 0 ? 6 : 4),
                        child: _previewStepRow(context, act, live: false),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Quiet link into the `执行过程` tab, which holds every step of the run.
class _OpenFullExecutionLink extends StatelessWidget {
  final TicketSummary ticket;
  final int steps;
  final VoidCallback onTap;

  const _OpenFullExecutionLink({
    required this.ticket,
    required this.steps,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return FocusableInteractiveControl(
      key: Key('shell.rightPanel.openFullExecution.${ticket.id}'),
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      onTap: onTap,
      child: Text(
        steps > 0 ? '查看完整执行过程 ($steps 步) →' : '查看执行过程 →',
        style: theme.typography.body.xs.copyWith(
          fontSize: 11,
          color: theme.colors.primary,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

/// Steps that ran after the last reply: no result to sit above yet, so they
/// stay at the bottom of the conversation as one summary line.
class _SettledProgressSummary extends StatefulWidget {
  final TicketSummary ticket;
  final List<TicketActivity> steps;
  final int totalSteps;
  final VoidCallback onOpenFull;

  const _SettledProgressSummary({
    required this.ticket,
    required this.steps,
    required this.totalSteps,
    required this.onOpenFull,
  });

  @override
  State<_SettledProgressSummary> createState() =>
      _SettledProgressSummaryState();
}

class _SettledProgressSummaryState extends State<_SettledProgressSummary> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(height: 1, color: context.visualTokens.hairline),
          const SizedBox(height: 10),
          _ProgressSummaryBlock(
            rowKey: Key('shell.rightPanel.settledSummary.${widget.ticket.id}'),
            steps: widget.steps,
            expanded: _expanded,
            onTap: () => setState(() => _expanded = !_expanded),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: _OpenFullExecutionLink(
              ticket: widget.ticket,
              steps: widget.totalSteps,
              onTap: widget.onOpenFull,
            ),
          ),
        ],
      ),
    );
  }
}
