import 'package:equatable/equatable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/state/governance_bloc.dart';
import '../../main_session/state/main_session_bloc.dart';
import '../state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../shell/ui/ui_action_coordinator.dart';
import '../../conversation/ui/chat_scroll_coordinator.dart';
import '../../shell/ui/center/workbench_composer.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/error_callout.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../conversation/ui/activity_widgets.dart';
import '../../../core/models/composer_reply_target.dart';
import '../../conversation/ui/conversation_bubble.dart';
import '../../conversation/ui/conversation_pane.dart';
import '../../conversation/state/conversation_timeline.dart';
import '../../tickets/ui/detail/ticket_session_progress.dart';
import '../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

enum _PlanToolFamily { command, read, edit, tool }

_PlanToolFamily _planToolFamily(String rawText) {
  final token =
      rawText.trim().split(RegExp(r'\s+')).firstOrNull?.toLowerCase() ?? '';
  if (const {
    'bash',
    'shell',
    'exec',
    'command_execution',
    'run_command',
  }.contains(token)) {
    return _PlanToolFamily.command;
  }
  if (const {
    'read',
    'read_file',
    'file_read',
    'view',
    'cat',
    'grep',
    'glob',
    'search',
  }.contains(token)) {
    return _PlanToolFamily.read;
  }
  if (const {
    'edit',
    'edit_file',
    'multiedit',
    'multi_edit',
    'write',
    'write_file',
    'notebookedit',
    'file_change',
    'patch',
  }.contains(token)) {
    return _PlanToolFamily.edit;
  }
  return _PlanToolFamily.tool;
}

/// Splits PlanSession activities into one window per PlanSession reply/receipt,
/// leaving child reports and system lines out so they never steal a turn's steps.
({Map<int, List<PlanActivityEntry>> byItem, List<PlanActivityEntry> trailing})
splitPlanActivitiesByReply(
  List<ConversationItemView> items,
  List<PlanActivityEntry> activities,
) {
  final byItem = <int, List<PlanActivityEntry>>{};
  var cursor = 0;
  var lower = -1;
  for (final item in items) {
    final isPlanOutput =
        !item.isPerson &&
        (item.planChangeReceipt != null ||
            (item.effectiveOrigin != ConversationOrigin.childReport &&
                item.effectiveOrigin != ConversationOrigin.system));
    if (!isPlanOutput) continue;
    final bucket = <PlanActivityEntry>[];
    while (cursor < activities.length && activities[cursor].at <= item.at) {
      final step = activities[cursor];
      if (step.at > lower) bucket.add(step);
      cursor++;
    }
    if (bucket.isNotEmpty) byItem[item.id] = bucket;
    lower = item.at;
  }
  final trailing = cursor < activities.length
      ? activities.sublist(cursor)
      : const <PlanActivityEntry>[];
  return (byItem: byItem, trailing: trailing);
}

/// Collapses a settled turn of PlanSession tool calls into a single quiet line.
String planSessionSummaryLine(List<PlanActivityEntry> steps) {
  var commands = 0;
  var reads = 0;
  var edits = 0;
  var tools = 0;
  for (final s in steps) {
    if (s.kind != 'tool') continue;
    switch (_planToolFamily(s.text)) {
      case _PlanToolFamily.command:
        commands++;
      case _PlanToolFamily.read:
        reads++;
      case _PlanToolFamily.edit:
        edits++;
      case _PlanToolFamily.tool:
        tools++;
    }
  }
  final parts = <String>[
    if (commands > 0) '运行了 $commands 个命令',
    if (reads > 0) '读取了 $reads 个文件',
    if (edits > 0) '修改了 $edits 个文件',
    if (tools > 0) '调用了 $tools 个工具',
  ];
  if (parts.isEmpty) return '${steps.length} 个过程步骤';
  return parts.join('，');
}

/// Dedicated `to: 'plan:<planId>'` conversation channel inside [PlanDetailPane]:
/// renders full role outputs, review verdicts, and user follow-ups for this plan
/// without cluttering the Main Session, using the same chat interaction shell.
class PlanConversationTab extends StatefulWidget {
  final PlanDetailView plan;
  final GovernanceState gov;
  final List<ConversationItemView> items;
  final List<PlanActivityEntry> activities;
  final bool loading;
  final bool sending;
  final VoidCallback? onApproveReapproval;

  const PlanConversationTab({
    super.key,
    required this.plan,
    required this.gov,
    required this.items,
    this.activities = const [],
    required this.loading,
    required this.sending,
    this.onApproveReapproval,
  });

  @override
  State<PlanConversationTab> createState() => _PlanConversationTabState();
}

class _PlanConversationTabState extends State<PlanConversationTab> {
  late final ChatScrollCoordinator _scrollCoordinator;
  WorkbenchComposerController? _scopedComposerController;
  WorkbenchComposerController? _ownedComposerController;
  WorkbenchComposerController get _composerController =>
      _scopedComposerController ??
      (_ownedComposerController ??= WorkbenchComposerController());
  late String _slotId;
  int _lastItemCount = 0;
  int _lastLiveFingerprint = 0;
  bool _pendingFollowAfterSend = false;
  // Bridges the gap after plans/message returns but before the plan channel
  // echoes a new message / related ticket starts working.
  bool _awaitingReplyAfterSend = false;
  final Set<int> _expandedTurns = <int>{};
  bool _trailingExpanded = false;

  @override
  void initState() {
    super.initState();
    _scrollCoordinator = ChatScrollCoordinator();
    _slotId = 'shell.scroll.plan.${widget.plan.id}';
    _lastItemCount = widget.items.length;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scrollCoordinator.bindStandaloneSlot(
        context,
        slotId: _slotId,
        isMounted: () => mounted,
        dataReady: !widget.loading || widget.items.isNotEmpty,
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scopedComposerController = WorkbenchComposerScope.maybeOf(context);
    final targetSessionId = 'plan:${widget.plan.id}';
    if (_composerController.currentSessionId != targetSessionId) {
      _composerController.switchSession(targetSessionId, notify: false);
    }
  }

  @override
  void didUpdateWidget(covariant PlanConversationTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plan.id != widget.plan.id) {
      _slotId = 'shell.scroll.plan.${widget.plan.id}';
      _composerController.switchSession(
        'plan:${widget.plan.id}',
        notify: false,
      );
      _lastItemCount = widget.items.length;
      _lastLiveFingerprint = 0;
      _pendingFollowAfterSend = false;
      _awaitingReplyAfterSend = false;
      _expandedTurns.clear();
      _trailingExpanded = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scrollCoordinator.bindStandaloneSlot(
          context,
          slotId: _slotId,
          isMounted: () => mounted,
          dataReady: !widget.loading || widget.items.isNotEmpty,
        );
      });
      return;
    }

    if (!oldWidget.sending && widget.sending) {
      _awaitingReplyAfterSend = true;
    }
    if (widget.plan.sessionActive && _awaitingReplyAfterSend) {
      _awaitingReplyAfterSend = false;
    }

    final prevCount = _lastItemCount;
    final nextCount = widget.items.length;
    if (oldWidget.loading &&
        !widget.loading &&
        prevCount == 0 &&
        nextCount >= 0) {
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
    if (nextCount != prevCount) {
      if (nextCount > prevCount) {
        final latestIsReply =
            widget.items.isNotEmpty && !widget.items.last.isPerson;
        if (latestIsReply || (!widget.sending && !widget.plan.sessionActive)) {
          _awaitingReplyAfterSend = false;
        }
      }
      final forceFollow = _pendingFollowAfterSend;
      _pendingFollowAfterSend = false;
      _scrollCoordinator.noteStandaloneContentChanged(
        slotId: _slotId,
        previousCount: prevCount,
        nextCount: nextCount,
        isMounted: () => mounted,
        forceFollow: forceFollow,
      );
      _lastItemCount = nextCount;
    }
  }

  @override
  void dispose() {
    _ownedComposerController?.dispose();
    _scrollCoordinator.dispose();
    super.dispose();
  }

  String? _roleAvatarFor(String? roleName) {
    if (roleName == null || roleName.isEmpty) return null;
    for (final r in widget.gov.roles) {
      if (r.name == roleName) return r.avatar;
    }
    return null;
  }

  void _openTicket(BuildContext context, String ticketId) {
    final width = MediaQuery.sizeOf(context).width;
    UiActionCoordinator.dispatch(
      context,
      UiActionEvent(
        actionId: 'plan-conv-ticket-${widget.plan.id}-$ticketId',
        kind: 'open_ticket',
        label: ticketId,
        payload: {'ticketId': ticketId},
        at: DateTime.now().millisecondsSinceEpoch,
      ),
      sizeClass: WindowSizeClass.fromWidth(width),
    );
  }

  void _handleQuote(String selectedText, {ComposerReplyTarget? target}) {
    _composerController.insertQuoteAtCaret(selectedText);
    if (target != null) {
      _composerController.selectReplyTarget(target);
    }
  }

  ComposerReplyTarget _replyTargetFor(ConversationItemView item) {
    return ComposerReplyTarget(
      conversationId: item.id,
      planId: widget.plan.id,
      planSlug: widget.plan.slug,
      ticketId: item.ticketId,
      author: item.isPerson
          ? item.author
          : (item.role ??
                (item.author == 'router' ? 'SuperAgent' : item.author)),
      preview: item.text,
      defaultFork: false,
      isFork: false,
      jumpTargetId: 'planConv:${item.id}',
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final plan = widget.plan;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              LucideIcons.messagesSquare,
              size: 28,
              color: tokens.textTertiary,
            ),
            const SizedBox(height: 10),
            Text(
              '暂无计划对话记录',
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '该计划各步骤的角色完整输出、Review 意见与你的追问都会沉淀在 @plan:${plan.slug} 独立频道中，不打扰主会话。',
              textAlign: TextAlign.center,
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  PlanStepView? _matchedStepFor(String? ticketId) {
    if (ticketId == null || ticketId.isEmpty) return null;
    for (final step in widget.plan.steps) {
      if (step.ticketId == ticketId) return step;
    }
    return null;
  }

  Set<String> _relatedTicketIds(TicketBoardState board) {
    final ids = <String>{};
    final planning = widget.plan.planningTicketId?.trim();
    if (planning != null && planning.isNotEmpty) ids.add(planning);
    for (final step in widget.plan.steps) {
      final id = step.ticketId?.trim();
      if (id != null && id.isNotEmpty) ids.add(id);
    }
    for (final item in widget.items) {
      final id = item.ticketId?.trim();
      if (id != null && id.isNotEmpty) ids.add(id);
    }
    // Also catch plan-bound tickets that have not been mirrored into steps yet
    // (e.g. freshly routed follow-ups still working under this plan).
    for (final ticket in board.tickets) {
      if (ticket.planId == widget.plan.id) ids.add(ticket.id);
    }
    return ids;
  }

  ({TicketSummary? ticket, List<TicketActivity> activities, bool awaiting})
  _liveProgress(TicketBoardState board) {
    final related = _relatedTicketIds(board);
    TicketSummary? chosen;
    var chosenAt = -1;
    for (final id in related) {
      final ticket = board.byId(id);
      if (ticket == null) continue;
      if (!ticket.phase.isWorking && !ticket.isRetrying) continue;
      final activities = board.activitiesFor(id);
      // Prefer the ticket with the freshest activity; fall back to any working
      // related ticket so a pending send still has somewhere to attach.
      final latestAt = activities.isNotEmpty ? activities.last.at : 0;
      if (chosen == null || latestAt >= chosenAt) {
        chosen = ticket;
        chosenAt = latestAt;
      }
    }
    if (chosen != null) {
      final all = board.activitiesFor(chosen.id);
      return (
        ticket: chosen,
        activities: activitiesForTurn(
          all,
          turnStartAt: _lastAskAt(),
          replyAt: _lastReplyAt(),
        ),
        awaiting: false,
      );
    }
    final awaiting = widget.sending || _awaitingReplyAfterSend;
    return (
      ticket: null,
      activities: const <TicketActivity>[],
      awaiting: awaiting,
    );
  }

  List<TicketActivity> _currentTurnPlanActivities() {
    if (widget.activities.isEmpty) return const [];
    // The turn runs from the last question the person asked to the session's
    // reply. With no reply yet the turn is still open, so it starts at the
    // question — never at the previous reply, which would pull every earlier
    // turn's steps into this one.
    final startAt = _lastAskAt();
    final replyAt = _lastReplyAt();
    return [
      for (final a in widget.activities)
        if (a.at >= startAt && (replyAt == null || a.at <= replyAt))
          TicketActivity(
            id: a.id,
            assignmentId: a.turnId,
            kind: a.kind,
            text: a.text,
            at: a.at,
          ),
    ];
  }

  /// When the person last asked something in this plan's channel; 0 when they
  /// never did, which leaves the turn open from the start.
  int _lastAskAt() {
    var at = 0;
    for (final item in widget.items) {
      if (item.isPerson && item.at > at) at = item.at;
    }
    return at;
  }

  /// When the session last answered; null while it is still working, so the
  /// open turn keeps streaming.
  int? _lastReplyAt() {
    var replyAt = 0;
    for (final item in widget.items) {
      if (!item.isPerson && item.at > replyAt) replyAt = item.at;
    }
    return replyAt >= _lastAskAt() ? replyAt : null;
  }

  int _liveFingerprint({
    required TicketSummary? ticket,
    required List<TicketActivity> activities,
    required bool awaiting,
    required bool sessionWorking,
    required List<TicketActivity> turnPlanActivities,
  }) {
    final lastId = activities.isEmpty ? 0 : activities.last.id;
    final lastPlanActId = turnPlanActivities.isEmpty
        ? 0
        : turnPlanActivities.last.id;
    final ticketHash = ticket?.id.hashCode ?? 0;
    return Object.hash(
      ticketHash,
      activities.length,
      lastId,
      awaiting,
      sessionWorking,
      turnPlanActivities.length,
      lastPlanActId,
    );
  }

  Widget? _buildLiveProgressFooter(
    BuildContext context, {
    required TicketSummary? ticket,
    required List<TicketActivity> activities,
    required bool awaiting,
    required bool sessionWorking,
    required List<TicketActivity> turnPlanActivities,
  }) {
    if (!sessionWorking && ticket == null && !awaiting) return null;
    final tokens = context.visualTokens;
    final rawRole = (sessionWorking || ticket == null)
        ? widget.plan.orchestratorRole?.trim()
        : ticket.role?.trim();
    final hasRole = rawRole != null && rawRole.isNotEmpty;
    final speakerLabel = hasRole ? rawRole : 'SuperAgent';
    final String statusLabel;
    if (sessionWorking) {
      // Plan Session stays terse while a turn runs: one status line that
      // counts only the current turn's tool calls (see
      // docs/design/tool-progress-sessions-demo.html).
      final turnTools = turnPlanActivities.where((a) => a.isTool).length;
      statusLabel = turnTools > 0 ? '正在处理计划 · 已调用 $turnTools 个工具' : '正在处理计划…';
    } else if (ticket != null) {
      statusLabel = '${liveStatusLabel(ticket.phase)} · ${ticket.displayTitle}';
    } else {
      statusLabel = '正在唤醒计划编排…';
    }

    return Padding(
      key: Key('plans.detail.conversation.liveProgress.${widget.plan.id}'),
      padding: const EdgeInsets.only(top: 2, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          MessageSignatureRow(
            avatar: hasRole
                ? RoleAvatar(
                    roleName: speakerLabel,
                    avatar: _roleAvatarFor(speakerLabel),
                    size: kConversationAvatarSize,
                  )
                : const DefaultAgentAvatar(size: kConversationAvatarSize),
            speaker: speakerLabel,
            metaItems: [
              LiveStatusRegion(
                label: statusLabel,
                kind: LiveStatusKind.status,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 11,
                      height: 11,
                      child: SaSpinner(size: SaSpinnerSize.sm),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Shimmer(
                        child: Text(
                          statusLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _toggleTurn(int itemId) => setState(() {
    if (!_expandedTurns.remove(itemId)) _expandedTurns.add(itemId);
  });

  Widget _buildApprovalGateCallout(BuildContext context, PlanDetailView plan) {
    final sa = context.saTokens;
    final stepCount = plan.steps.where((s) => s.ticketId == null).length;
    final desc = stepCount > 0
        ? '计划尚未经过人工审批；批准后将按步骤开始派发 $stepCount 个待执行步骤。'
        : '计划尚未经过人工审批；批准后将按步骤开始派发任务。';
    return Container(
      key: const Key('plans.detail.conversation.approvalGate'),
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: sa.calloutTertiaryWash,
        borderRadius: BorderRadius.circular(SaTokens.radiusXs),
        border: Border(left: BorderSide(color: sa.tertiary, width: 3)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 14,
        runSpacing: 10,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 220, maxWidth: 520),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '审批门禁 · 待确认 → 执行中',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    color: sa.tertiary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  desc,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: sa.onSurface,
                  ),
                ),
              ],
            ),
          ),
          SaButton.custom(
            key: const Key('plans.detail.conversation.approvalGate.approve'),
            variant: SaButtonVariant.primary,
            size: SaButtonSize.sm,
            mainAxisSize: MainAxisSize.min,
            onPressed: widget.sending ? null : widget.onApproveReapproval,
            child: const Text('批准并执行'),
          ),
        ],
      ),
    );
  }

  Widget _buildItem(
    BuildContext context,
    ConversationItemView item, {
    List<PlanActivityEntry>? turnSteps,
  }) {
    // Plan-channel timeline: keep consecutive direct replies clearly separated
    // while stacking compact child-report & system receipts tightly.
    final isCompactReceipt =
        item.planChangeReceipt != null ||
        item.effectiveOrigin == ConversationOrigin.childReport ||
        item.effectiveOrigin == ConversationOrigin.system;
    final itemGap = EdgeInsets.only(bottom: isCompactReceipt ? 12 : 28);
    Widget wrapWithTurnSummary(Widget child) {
      if (turnSteps == null || turnSteps.isEmpty) return child;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _PlanTurnSummaryBlock(
              rowKey: Key('plans.detail.conversation.turnSummary.${item.id}'),
              steps: turnSteps,
              expanded: _expandedTurns.contains(item.id),
              onTap: () => _toggleTurn(item.id),
            ),
          ),
          child,
        ],
      );
    }

    final receipt = item.planChangeReceipt;
    if (receipt != null) {
      final tokens = context.visualTokens;
      final summary = receipt.changeSummary.trim();
      final timeText = formatMessageTime(item.at);
      return Padding(
        padding: itemGap,
        child: wrapWithTurnSummary(
          Container(
            key: Key('plans.detail.conversation.changeReceipt.${item.id}'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 16,
                      child: Center(
                        child: Icon(
                          LucideIcons.gitCommitHorizontal,
                          size: 13.5,
                          color: receipt.reapprovalRequired
                              ? tokens.dangerText
                              : tokens.textTertiary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '计划变更回执 · v${receipt.version}',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.25,
                        leadingDistribution: TextLeadingDistribution.even,
                        fontWeight: FontWeight.w600,
                        color: receipt.reapprovalRequired
                            ? tokens.dangerText
                            : tokens.textSecondary,
                      ),
                    ),
                    if (receipt.reapprovalRequired) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.dangerSurface,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                        ),
                        child: Text(
                          '需重审',
                          style: TextStyle(
                            fontSize: 10.5,
                            height: 1.2,
                            leadingDistribution: TextLeadingDistribution.even,
                            fontWeight: FontWeight.w600,
                            color: tokens.dangerText,
                          ),
                        ),
                      ),
                    ],
                    if (summary.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          summary,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    if (timeText != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        timeText,
                        key: Key('shell.conversation.time.${item.id}'),
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.2,
                          color: tokens.textTertiary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
                if (receipt.stepsChanged.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(left: 24),
                    child: Text(
                      '步骤变更：${receipt.stepsChanged.join('、')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.35,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    final matchedStep = _matchedStepFor(item.ticketId);
    final replyTarget = _replyTargetFor(item);
    final highlighted =
        _scrollCoordinator.highlightedMessageKey == 'planConv:${item.id}';
    String? quoteAuthor;
    String? quotePreview;
    String? quoteJumpId;
    if (item.replyTo case final replyRef?) {
      quoteAuthor = replyRef.author;
      quotePreview = replyRef.preview;
      quoteJumpId = 'planConv:${replyRef.id}';
    } else if (item.replyToId case final replyId?) {
      for (final candidate in widget.items) {
        if (candidate.id == replyId) {
          quoteAuthor = candidate.isPerson
              ? candidate.author
              : (candidate.role ??
                    (candidate.author == 'router'
                        ? 'SuperAgent'
                        : candidate.author));
          quotePreview = candidate.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          quoteJumpId = 'planConv:${candidate.id}';
          break;
        }
      }
    } else if (!item.isPerson) {
      if (item.originMeta?.answersTo case final answersTo?) {
        quoteAuthor = answersTo.author;
        quotePreview = answersTo.preview;
        quoteJumpId = 'planConv:${answersTo.id}';
      }
    }

    final ticketId = item.ticketId?.trim();
    final showTicketChip =
        ticketId != null && ticketId.isNotEmpty && !item.isPerson;
    final tokens = context.visualTokens;
    final Widget? ticketFooterSlot = showTicketChip
        ? AppTooltip(
            message: matchedStep != null
                ? '${matchedStep.stepKey} · ${matchedStep.title} ($ticketId)'
                : ticketId,
            excludeFromSemantics: true,
            child: CompactInteractiveChip(
              key: Key('plans.detail.conversation.ticketChip.${item.id}'),
              onTap: () => _openTicket(context, ticketId),
              borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
              semanticLabel: matchedStep != null
                  ? '${matchedStep.stepKey} · ${matchedStep.title}'
                  : ticketId,
              builder: (context, hovered, _) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: hovered ? tokens.hover : Colors.transparent,
                  borderRadius: BorderRadius.circular(
                    AppVisualTokens.radius2xs,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.ticket,
                      size: 11.5,
                      color: tokens.textTertiary,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        matchedStep != null
                            ? '${matchedStep.stepKey} · ${matchedStep.title}'
                            : ticketId,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: tokens.textTertiary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      LucideIcons.chevronRight,
                      size: 11.5,
                      color: tokens.textTertiary,
                    ),
                  ],
                ),
              ),
            ),
          )
        : null;

    return Padding(
      padding: itemGap,
      child: _scrollCoordinator.wrapTarget(
        'planConv:${item.id}',
        wrapWithTurnSummary(
          ConversationBubble(
            item: item,
            avatar: _roleAvatarFor(item.role),
            bubbleKey: Key('plans.conversation.item.${item.id}'),
            highlighted: highlighted,
            compactTicketLink: !showTicketChip,
            collapseChildReports: true,
            stepKey: item.originMeta?.stepKey ?? matchedStep?.stepKey,
            stepTitle: item.originMeta?.stepTitle ?? matchedStep?.title,
            onOpenTicket: ticketId != null && ticketId.isNotEmpty
                ? () => _openTicket(context, ticketId)
                : null,
            quoteKey: quotePreview != null && quotePreview.isNotEmpty
                ? Key('plans.conversation.quote.${item.id}')
                : null,
            quoteAuthor: quoteAuthor,
            quotePreview: quotePreview,
            onQuoteTap: quoteJumpId != null
                ? () => _scrollCoordinator.jumpToMessage(
                    context,
                    quoteJumpId!,
                    slotId: _slotId,
                    isMounted: () => mounted,
                  )
                : null,
            onReply: () => _composerController.selectReplyTarget(replyTarget),
            quoteTarget: replyTarget,
            replyButtonKey: Key('plans.conversation.reply.${item.id}'),
            footerSlot: ticketFooterSlot,
          ),
        ),
      ),
    );
  }

  _PlanLiveProgress _selectLiveProgress(TicketBoardState board) {
    final live = _liveProgress(board);
    return _PlanLiveProgress(
      ticket: live.ticket,
      activities: live.activities,
      awaiting: live.awaiting,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final sa = context.saTokens;
    final plan = widget.plan;
    final items = widget.items;
    final activities = widget.activities;
    final padH = MediaQuery.sizeOf(context).width < 500 ? 16.0 : 24.0;
    final reapprovalReason = plan.pendingReapprovalReason?.trim() ?? '';
    final showReapprovalBanner =
        plan.status == PlanStatus.pendingReview && reapprovalReason.isNotEmpty;
    final live = context.select(
      (TicketBoardCubit c) => _selectLiveProgress(c.state),
    );
    final turnPlanActivities = _currentTurnPlanActivities();
    final hasFreshTurnActivity =
        items.isNotEmpty &&
        items.last.isPerson &&
        turnPlanActivities.isNotEmpty;
    final sessionWorking = plan.sessionActive || hasFreshTurnActivity;
    if ((live.ticket != null || sessionWorking) && _awaitingReplyAfterSend) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_awaitingReplyAfterSend) return;
        setState(() => _awaitingReplyAfterSend = false);
      });
    }
    final liveFingerprint = _liveFingerprint(
      ticket: live.ticket,
      activities: live.activities,
      awaiting: live.awaiting,
      sessionWorking: sessionWorking,
      turnPlanActivities: turnPlanActivities,
    );
    if (liveFingerprint != _lastLiveFingerprint) {
      final previous = _lastLiveFingerprint;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_lastLiveFingerprint == liveFingerprint) return;
        _lastLiveFingerprint = liveFingerprint;
        if (previous == 0) return;
        _scrollCoordinator.noteStandaloneActivityChanged(
          slotId: _slotId,
          isMounted: () => mounted,
          forceFollow: _pendingFollowAfterSend,
        );
      });
    }
    final planTurns = splitPlanActivitiesByReply(items, activities);
    final liveFooter = _buildLiveProgressFooter(
      context,
      ticket: live.ticket,
      activities: live.activities,
      awaiting: live.awaiting,
      sessionWorking: sessionWorking,
      turnPlanActivities: turnPlanActivities,
    );
    final showApprovalGate =
        plan.status == PlanStatus.pendingReview &&
        plan.hasUnexpandedSteps &&
        !showReapprovalBanner &&
        widget.onApproveReapproval != null;
    final bottomFooter =
        liveFooter ??
        (planTurns.trailing.isNotEmpty
            ? Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 8),
                child: _PlanTurnSummaryBlock(
                  rowKey: const Key(
                    'plans.detail.conversation.trailingSummary',
                  ),
                  steps: planTurns.trailing,
                  expanded: _trailingExpanded,
                  onTap: () =>
                      setState(() => _trailingExpanded = !_trailingExpanded),
                ),
              )
            : (showApprovalGate
                  ? _buildApprovalGateCallout(context, plan)
                  : null));

    return Column(
      key: Key('plans.detail.conversationView.${plan.slug}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showReapprovalBanner)
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 780 + padH * 2),
              child: ErrorCallout.custom(
                key: const Key('plans.detail.reapprovalBanner'),
                margin: EdgeInsets.fromLTRB(padH, 16, padH, 0),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                borderRadius: SaTokens.radiusXs,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ExcludeSemantics(
                            child: Row(
                              children: [
                                Icon(
                                  LucideIcons.triangleAlert,
                                  size: 15,
                                  color: tokens.dangerText,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '重大变更待重审',
                                    style: theme.typography.body.sm.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: tokens.dangerText,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (widget.onApproveReapproval != null)
                          SaButton.custom(
                            key: const Key(
                              'plans.detail.reapprovalBanner.approve',
                            ),
                            variant: SaButtonVariant.primary,
                            size: SaButtonSize.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPressed: widget.sending
                                ? null
                                : widget.onApproveReapproval,
                            child: const Text('批准变更并继续'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    LiveStatusRegion(
                      label: '重大变更待重审：$reapprovalReason',
                      kind: LiveStatusKind.alert,
                      child: Text(
                        reapprovalReason,
                        style: theme.typography.body.xs.copyWith(
                          color: sa.onSurface,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Expanded(
          child: ConversationPane<ConversationItemView>(
            coordinator: _scrollCoordinator,
            slotId: _slotId,
            listKey: const Key('plans.detail.conversation.list'),
            items: items,
            sortKeyOf: (item) => item.id,
            itemBuilder: (itemCtx, item, _) =>
                _buildItem(itemCtx, item, turnSteps: planTurns.byItem[item.id]),
            onQuote: _handleQuote,
            isMounted: () => mounted,
            isLoadingInitial: widget.loading && items.isEmpty,
            maxContentWidth: 780,
            emptyPlaceholder: liveFooter != null
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Builder(
                      builder: (emptyCtx) => Text(
                        '计划频道处理中，回复会出现在下方。',
                        style: emptyCtx.theme.typography.body.xs.copyWith(
                          color: emptyCtx.theme.colors.mutedForeground,
                        ),
                      ),
                    ),
                  )
                : Builder(builder: _buildEmpty),
            bottomFooter: bottomFooter,
            padding: EdgeInsets.fromLTRB(padH, 24, padH, 20),
          ),
        ),
        ColoredBox(
          color: sa.surface,
          child: Builder(
            builder: (composerCtx) {
              final connSlice = composerCtx.select(
                (ConnectionBloc b) =>
                    (hubUrl: b.state.hubUrl, isConnected: b.state.isConnected),
              );
              final boardSlice = composerCtx.select(
                (TicketBoardCubit c) => (
                  tickets: c.state.tickets,
                  selectedProjectScope: c.state.selectedProjectScope,
                ),
              );
              final detailProject = composerCtx.select(
                (TicketDetailBloc b) => b.state.ticket?.project,
              );
              final plansList = composerCtx.select(
                (PlansBloc b) => b.state.plans,
              );
              final failedDraft = composerCtx.select(
                (PlansBloc b) => b.state.failedDraftFor(plan.id),
              );
              return WorkbenchComposer(
                key: const Key('plans.detail.conversation.composer'),
                controller: _composerController,
                conn: HubConnectionState(
                  hubUrl: connSlice.hubUrl,
                  phase: connSlice.isConnected
                      ? HubConnectionPhase.connected
                      : HubConnectionPhase.disconnected,
                ),
                gov: widget.gov,
                board: TicketBoardState(
                  tickets: boardSlice.tickets,
                  selectedProjectScope: boardSlice.selectedProjectScope,
                ),
                detail: detailProject == null
                    ? const TicketDetailState()
                    : TicketDetailState(
                        ticket: TicketSummary(
                          id: '',
                          shortName: '',
                          title: '',
                          phase: TicketPhase.idle,
                          project: detailProject,
                        ),
                      ),
                session: const MainSessionState(),
                plans: PlansState(plans: plansList),
                // Match .pchat-composer-inner (780px) aligned with the stream.
                maxWidth: 780,
                destinationBadge: '@plan:${plan.slug}',
                destinationMeta: plan.project,
                destinationNote: '仅发送至本计划频道',
                hintOverride:
                    '在 @plan:${plan.slug} 中追问、补充说明或反馈修改（Enter 发送 · Shift+Enter 换行）…',
                ignoreSessionSending: true,
                sendingOverride: widget.sending,
                failedDraft: failedDraft,
                useExternalFailedDraft: true,
                expectedSessionId: 'plan:${plan.id}',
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
                      context.read<PlansBloc>().add(
                        PlanMessageSubmitted(
                          planId: plan.id,
                          planSlug: plan.slug,
                          text: text,
                          draftText: draftText,
                          project: plan.project,
                          images: images,
                          replyTarget: replyTarget,
                        ),
                      );
                      return true;
                    },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PlanLiveProgress extends Equatable {
  final TicketSummary? ticket;
  final List<TicketActivity> activities;
  final bool awaiting;

  const _PlanLiveProgress({
    required this.ticket,
    required this.activities,
    required this.awaiting,
  });

  @override
  List<Object?> get props => [ticket, activities, awaiting];
}

class _PlanTurnSummaryBlock extends StatelessWidget {
  final Key rowKey;
  final List<PlanActivityEntry> steps;
  final bool expanded;
  final VoidCallback onTap;

  const _PlanTurnSummaryBlock({
    required this.rowKey,
    required this.steps,
    required this.expanded,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TicketSessionSummaryRow(
          rowKey: rowKey,
          text: planSessionSummaryLine(steps),
          expanded: expanded,
          onTap: onTap,
        ),
        AnimatedDisclosure(
          expanded: expanded,
          builder: (_) => TicketSessionStepNest(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (idx, entry) in steps.indexed)
                      Padding(
                        padding: EdgeInsets.only(top: idx > 0 ? 5 : 4),
                        child: _buildStepLine(theme, tokens, entry),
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

  Widget _buildStepLine(
    AppThemeData theme,
    AppVisualTokens tokens,
    PlanActivityEntry entry,
  ) {
    final trimmed = entry.text.trim();
    final spaceIdx = trimmed.indexOf(RegExp(r'\s+'));
    final isTool = entry.kind == 'tool';
    final name = isTool && spaceIdx > 0
        ? trimmed.substring(0, spaceIdx)
        : trimmed;
    final target = isTool && spaceIdx > 0
        ? trimmed.substring(spaceIdx).trim()
        : '';
    final icon = switch (_planToolFamily(trimmed)) {
      _PlanToolFamily.command => LucideIcons.terminal,
      _PlanToolFamily.read => LucideIcons.fileText,
      _PlanToolFamily.edit => LucideIcons.filePenLine,
      _PlanToolFamily.tool => LucideIcons.wrench,
    };
    return Row(
      children: [
        Icon(icon, size: 12, color: tokens.textTertiary),
        const SizedBox(width: 6),
        if (isTool && target.isNotEmpty) ...[
          Text(
            name,
            style: buildMonoTextStyle(
              base: theme.typography.body.xs,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: tokens.textSecondary,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              target,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: buildMonoTextStyle(
                base: theme.typography.body.xs,
                fontSize: 11,
                color: tokens.textTertiary,
              ),
            ),
          ),
        ] else
          Expanded(
            child: Text(
              trimmed,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: isTool
                  ? buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                    )
                  : theme.typography.body.xs.copyWith(
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                    ),
            ),
          ),
      ],
    );
  }
}
