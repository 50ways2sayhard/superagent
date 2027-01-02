import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/state/governance_bloc.dart';
import '../../governance/ui/shared/main_session_activation_form.dart';
import '../state/main_session_bloc.dart';
import '../../plans/state/plans_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../conversation/ui/chat_scroll_coordinator.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../../tickets/ui/shared/ticket_list_tile.dart';
import '../../../core/models/composer_reply_target.dart';
import '../../conversation/ui/conversation_bubble.dart';
import '../../conversation/ui/conversation_minimap.dart';
import '../../conversation/ui/conversation_scroll_frame.dart';
import '../../conversation/state/conversation_timeline.dart';
import '../../conversation/ui/lazy_conversation_list.dart';
import 'live_working_reply_card.dart';
import 'router_history_card.dart';
import 'router_timeline_builder.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Default Router Stage: talk directly to the SuperAgent Router, which dispatches and tracks tickets automatically.
class RouterConversationView extends StatefulWidget {
  const RouterConversationView({
    super.key,
    required this.conn,
    required this.gov,
    required this.board,
    required this.session,
    required this.scrollControllerFor,
    required this.onUserScroll,
    required this.highlightedMessageKey,
    required this.wrapTarget,
    required this.onJumpToMessage,
    this.onJumpToLoadedMessage,
    required this.onSelectReplyTarget,
    required this.readPaginationAnchor,
    required this.writePaginationAnchor,
    required this.isSlotReadyForLoadMore,
    required this.isSlotVisuallySettled,
    this.measuredExtentsFor,
    required this.onLoadMoreOlder,
    this.onPrefillPrompt,
  });

  final HubConnectionState conn;
  final GovernanceState gov;
  final TicketBoardState board;
  final MainSessionState session;
  final ScrollController Function(String slotId) scrollControllerFor;
  final bool Function(UserScrollNotification notification) onUserScroll;
  final String? highlightedMessageKey;
  final Widget Function(String targetId, Widget child) wrapTarget;
  final ValueChanged<String> onJumpToMessage;
  final void Function(
    String targetId,
    LoadedJumpTarget? Function(String targetId) resolveLoadedTarget,
  )?
  onJumpToLoadedMessage;
  final ValueChanged<ComposerReplyTarget> onSelectReplyTarget;
  final ChatPaginationAnchor? Function(String slotId) readPaginationAnchor;
  final void Function(String slotId, ChatPaginationAnchor anchor)
  writePaginationAnchor;
  final bool Function(String slotId) isSlotReadyForLoadMore;
  final bool Function(String slotId) isSlotVisuallySettled;
  final Map<int, double> Function(String slotId, double width)?
  measuredExtentsFor;
  final VoidCallback onLoadMoreOlder;

  /// Prefills the composer (e.g. from empty-state starter pills).
  final ValueChanged<String>? onPrefillPrompt;

  /// Counter incremented whenever [_RouterConversationViewState._timelinePlan]
  /// misses its cache and recomputes [buildRouterTimelinePlan]. Intended for
  /// tests verifying timeline cache stability.
  static int debugTimelinePlanBuildCount = 0;

  /// Counter incremented whenever [_RouterConversationViewState._minimapTurns]
  /// misses its cache and recomputes [_buildMinimapTurns]. Intended for tests
  /// verifying minimap turn cache stability.
  static int debugMinimapTurnsBuildCount = 0;

  @override
  State<RouterConversationView> createState() => _RouterConversationViewState();
}

class _RouterConversationViewState extends State<RouterConversationView> {
  static const String _slotId = 'shell.scroll.router';

  List<TicketSummary>? _lastTickets;
  List<RouterChatEntry>? _lastRouterHistory;
  List<ConversationItemView>? _lastConversationItems;
  Map<String, List<TicketActivity>?>? _lastRelevantActivities;
  RouterTimelinePlan? _cachedPlan;
  final Set<String> _expandedFoldIds = <String>{};
  int _expandedFoldVersion = 0;
  RouterTimelinePlan? _lastMinimapPlan;
  bool? _lastMinimapQuietMode;
  int? _lastMinimapExpandedFoldVersion;
  List<PlanSummary>? _lastMinimapPlans;
  Set<int>? _lastMinimapDeletedPlanIds;
  Map<String, TicketSummary>? _lastMinimapTicketsById;
  List<MinimapTurn>? _cachedMinimapTurns;
  int? _scheduledJumpToken;

  @override
  void initState() {
    super.initState();
    final pending = context
        .read<ShellLayoutCubit?>()
        ?.state
        .pendingMainSessionJump;
    if (pending != null) {
      _maybeSchedulePendingJump(pending);
    }
  }

  @override
  void didUpdateWidget(covariant RouterConversationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.session.initialLoaded && widget.session.initialLoaded) {
      final pending = context
          .read<ShellLayoutCubit?>()
          ?.state
          .pendingMainSessionJump;
      if (pending != null) {
        _maybeSchedulePendingJump(pending);
      }
    }
  }

  void _maybeSchedulePendingJump(MainSessionMessageJumpRequest request) {
    if (!widget.session.initialLoaded) return;
    if (request.token == _scheduledJumpToken) return;
    _scheduledJumpToken = request.token;
    _schedulePendingJumpConsumption(request);
  }

  void _schedulePendingJumpConsumption(
    MainSessionMessageJumpRequest request, {
    int attempt = 0,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!widget.session.initialLoaded) {
        if (_scheduledJumpToken == request.token) {
          _scheduledJumpToken = null;
        }
        return;
      }
      final layoutCubit = context.read<ShellLayoutCubit?>();
      final current = layoutCubit?.state.pendingMainSessionJump;
      if (current == null || current.token != request.token) return;
      final scrollController = widget.scrollControllerFor(_slotId);
      if (!scrollController.hasClients && attempt < 4) {
        _schedulePendingJumpConsumption(request, attempt: attempt + 1);
        return;
      }
      layoutCubit?.clearPendingMainSessionJump(token: request.token);
      _handleJumpToMessage(request.targetId);
    });
  }

  bool _relevantActivitiesUnchanged(
    RouterTimelinePlan plan,
    Map<String, List<TicketActivity>> activities,
  ) {
    final prev = _lastRelevantActivities;
    if (prev == null) return false;
    for (final id in plan.referencedTicketIds) {
      if (!identical(prev[id], activities[id])) {
        return false;
      }
    }
    return true;
  }

  RouterTimelinePlan _timelinePlan() {
    final tickets = widget.board.tickets;
    final routerHistory = widget.session.routerHistory;
    final conversationItems = widget.session.conversationItems;
    final activities = widget.board.activities;
    final cached = _cachedPlan;
    if (cached != null &&
        identical(_lastTickets, tickets) &&
        identical(_lastRouterHistory, routerHistory) &&
        identical(_lastConversationItems, conversationItems) &&
        _relevantActivitiesUnchanged(cached, activities)) {
      return cached;
    }
    RouterConversationView.debugTimelinePlanBuildCount++;
    _lastTickets = tickets;
    _lastRouterHistory = routerHistory;
    _lastConversationItems = conversationItems;
    final plan = buildRouterTimelinePlan(
      tickets: tickets,
      routerHistory: routerHistory,
      conversationItems: conversationItems,
      activitiesByTicket: activities,
    );
    _lastRelevantActivities = {
      for (final id in plan.referencedTicketIds) id: activities[id],
    };
    _cachedPlan = plan;
    return plan;
  }

  String _targetIdForEntry(RouterTimelineEntry entry) => switch (entry) {
    ConversationTimelineEntry(:final item) => 'conv:${item.id}',
    RouterHistoryTimelineEntry(:final entry) =>
      'routerHistory:${entry.requestId}',
    QuietFoldTimelineEntry(:final foldId, :final kind) => switch (kind) {
      QuietFoldKind.collapsed => 'quietFold:$foldId',
      QuietFoldKind.expandedHeader => 'quietFold:$foldId:header',
      QuietFoldKind.expandedFooter => 'quietFold:$foldId:footer',
    },
  };

  List<RouterTimelineEntry> _renderedEntriesFor(
    RouterTimelinePlan plan,
    PlansState? plansState,
    Map<String, TicketSummary> ticketsById, {
    required bool needsAttentionOnly,
    required bool quietMode,
  }) {
    if (needsAttentionOnly) {
      return [
        for (final entry in plan.entries)
          if (_entryNeedsAttention(entry, plansState, ticketsById)) entry,
      ];
    }
    if (!quietMode) return plan.entries;
    return foldQuietTimelineEntries(
      plan.entries,
      needsAttention: (entry) =>
          _entryNeedsAttention(entry, plansState, ticketsById),
      expandedFoldIds: _expandedFoldIds,
    );
  }

  LoadedJumpTarget? _resolveLoadedTarget(String targetId) {
    final plan = _timelinePlan();
    final shellState = context.read<ShellLayoutCubit?>()?.state;
    final plansState = context.read<PlansBloc?>()?.state;
    final ticketsById = widget.board.ticketsById;
    final entries = _renderedEntriesFor(
      plan,
      plansState,
      ticketsById,
      needsAttentionOnly: shellState?.mainSessionNeedsAttentionOnly ?? false,
      quietMode: shellState?.mainSessionQuietMode ?? true,
    );
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final matched = switch (e) {
        ConversationTimelineEntry(:final item) => targetId == 'conv:${item.id}',
        RouterHistoryTimelineEntry(:final entry) =>
          targetId == 'routerHistory:${entry.requestId}' ||
              targetId == 'routerReply:${entry.requestId}',
        QuietFoldTimelineEntry() => e.isCollapsed && e.containsTarget(targetId),
      };
      if (matched) {
        return (
          index: i,
          totalCount: entries.length,
          targetIdAt: (idx) => idx >= 0 && idx < entries.length
              ? _targetIdForEntry(entries[idx])
              : null,
        );
      }
    }
    return null;
  }

  void _handleJumpToMessage(String targetId) {
    final plan = _timelinePlan();
    final shellState = context.read<ShellLayoutCubit?>()?.state;
    final needsAttentionOnly =
        shellState?.mainSessionNeedsAttentionOnly ?? false;
    final quietMode = shellState?.mainSessionQuietMode ?? true;
    if (!needsAttentionOnly && quietMode) {
      final plansState = context.read<PlansBloc?>()?.state;
      final ticketsById = widget.board.ticketsById;
      final folded = foldQuietTimelineEntries(
        plan.entries,
        needsAttention: (entry) =>
            _entryNeedsAttention(entry, plansState, ticketsById),
        expandedFoldIds: _expandedFoldIds,
      );
      String? matchingFoldId;
      for (final e in folded) {
        if (e is QuietFoldTimelineEntry &&
            e.isCollapsed &&
            e.containsTarget(targetId)) {
          matchingFoldId = e.foldId;
          break;
        }
      }
      if (matchingFoldId != null) {
        setState(() {
          if (_expandedFoldIds.add(matchingFoldId!)) {
            _expandedFoldVersion++;
          }
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final loadedJump = widget.onJumpToLoadedMessage;
          if (loadedJump != null) {
            loadedJump(targetId, _resolveLoadedTarget);
          } else {
            widget.onJumpToMessage(targetId);
          }
        });
        return;
      }
    }
    final loadedJump = widget.onJumpToLoadedMessage;
    if (loadedJump != null) {
      loadedJump(targetId, _resolveLoadedTarget);
      return;
    }
    widget.onJumpToMessage(targetId);
  }

  List<MinimapTurn> _minimapTurns({
    required RouterTimelinePlan plan,
    required bool quietMode,
    required List<PlanSummary>? plans,
    required Set<int>? deletedPlanIds,
    required Map<String, TicketSummary> ticketsById,
    required List<RouterTimelineEntry> visibleEntries,
  }) {
    final cached = _cachedMinimapTurns;
    if (cached != null &&
        identical(_lastMinimapPlan, plan) &&
        _lastMinimapQuietMode == quietMode &&
        _lastMinimapExpandedFoldVersion == _expandedFoldVersion &&
        identical(_lastMinimapPlans, plans) &&
        identical(_lastMinimapDeletedPlanIds, deletedPlanIds) &&
        identical(_lastMinimapTicketsById, ticketsById)) {
      return cached;
    }
    RouterConversationView.debugMinimapTurnsBuildCount++;
    _lastMinimapPlan = plan;
    _lastMinimapQuietMode = quietMode;
    _lastMinimapExpandedFoldVersion = _expandedFoldVersion;
    _lastMinimapPlans = plans;
    _lastMinimapDeletedPlanIds = deletedPlanIds;
    _lastMinimapTicketsById = ticketsById;
    final turns = _buildMinimapTurns(visibleEntries);
    _cachedMinimapTurns = turns;
    return turns;
  }

  List<MinimapTurn> _buildMinimapTurns(List<RouterTimelineEntry> entries) {
    final raw = <MinimapRawEntry>[];
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      switch (entry) {
        case ConversationTimelineEntry(:final item, :final speakerName):
          raw.add(
            MinimapRawEntry(
              id: 'conv-${item.id}',
              targetId: 'conv:${item.id}',
              entryIndex: i,
              isPrompt: item.isPerson,
              text: item.text,
              speakerLabel: speakerName,
              at: item.at,
              isError: item.status == 'failed' || item.status == 'blocked',
            ),
          );
        case RouterHistoryTimelineEntry(
          :final entry,
          :final entryPerson,
          :final turnRoleItems,
        ):
          final replyText =
              turnRoleItems.lastOrNull?.text ??
              entry.outcomeError ??
              entry.replyPreview;
          raw.add(
            MinimapRawEntry(
              id: 'hist-${entry.requestId}',
              targetId: 'routerHistory:${entry.requestId}',
              entryIndex: i,
              isPrompt: true,
              text: entry.text,
              secondaryReply: replyText,
              speakerLabel: entryPerson?.author,
              at: entryPerson?.at ?? entry.at,
              isError: entry.outcomeError != null,
            ),
          );
        case QuietFoldTimelineEntry():
          break;
      }
    }
    return buildMinimapTurns(
      rawEntries: raw,
      totalEntries: entries.length,
      onJump: _handleJumpToMessage,
    );
  }

  bool _entryNeedsAttention(
    RouterTimelineEntry entry,
    PlansState? plansState,
    Map<String, TicketSummary> ticketsById,
  ) {
    PlanSummary? findPlan(int planId, String slug) {
      if (plansState == null) return null;
      if (planId > 0) {
        final byId = plansState.plansById[planId];
        if (byId != null) return byId;
      }
      if (slug.isNotEmpty) {
        return plansState.plansBySlug[slug];
      }
      return null;
    }

    switch (entry) {
      case ConversationTimelineEntry(
        :final item,
        :final matchedTicket,
        :final isSupersededPlanCard,
      ):
        if (matchedTicket != null &&
            matchedTicket.phase.needsPerson &&
            !matchedTicket.isSnoozed) {
          return true;
        }
        if (item.allTaskCards.isNotEmpty) {
          for (final card in item.allTaskCards) {
            final live = ticketsById[card.ticketId];
            if (live != null && live.phase.needsPerson && !live.isSnoozed) {
              return true;
            }
            if (live == null && card.needsPerson) return true;
          }
        }
        if (item.allProposalCards.any((p) => p.isPending)) return true;
        final q = item.questionCard;
        if (q != null && q.isPending && !q.isAgentTargeted && !q.isSnoozed) {
          return true;
        }
        // A replaced plan card is history: the newest card for that plan is
        // the one that needs the person.
        if (isSupersededPlanCard) return false;
        if (item.planCard != null) {
          final live = findPlan(item.planCard!.planId, item.planCard!.slug);
          final status = live?.status ?? item.planCard!.status;
          final snoozed = live?.isSnoozed ?? false;
          final deleted =
              item.planCard!.deleted ||
              (plansState != null &&
                  item.planCard!.planId > 0 &&
                  plansState.deletedPlanIds.contains(item.planCard!.planId));
          if (!deleted &&
              !snoozed &&
              (status == PlanStatus.pendingReview ||
                  status == PlanStatus.pendingAcceptance ||
                  status == PlanStatus.needsAttention)) {
            return true;
          }
        }
        if (item.planNotice != null) {
          final live = findPlan(item.planNotice!.planId, item.planNotice!.slug);
          final status = live?.status ?? item.planNotice!.status;
          final snoozed = live?.isSnoozed ?? false;
          final deleted =
              item.planNotice!.deleted ||
              (plansState != null &&
                  item.planNotice!.planId > 0 &&
                  plansState.deletedPlanIds.contains(item.planNotice!.planId));
          if (!deleted &&
              !snoozed &&
              (status == PlanStatus.pendingAcceptance ||
                  status == PlanStatus.needsAttention)) {
            return true;
          }
        }
        return false;
      case RouterHistoryTimelineEntry(:final entry):
        if (entry.outcomeError != null) return true;
        final t = entry.ticketId != null ? ticketsById[entry.ticketId!] : null;
        return t != null && t.phase.needsPerson && !t.isSnoozed;
      case QuietFoldTimelineEntry():
        return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final plan = _timelinePlan();
    final needsAttentionOnly = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.mainSessionNeedsAttentionOnly ?? false,
    );
    final quietMode = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.mainSessionQuietMode ?? true,
    );
    final plansSlice = context
        .select<
          PlansBloc?,
          ({List<PlanSummary> plans, Set<int> deletedPlanIds})?
        >((b) {
          final s = b?.state;
          if (s == null) return null;
          return (plans: s.plans, deletedPlanIds: s.deletedPlanIds);
        });
    final plansState = plansSlice == null
        ? null
        : PlansState(
            plans: plansSlice.plans,
            deletedPlanIds: plansSlice.deletedPlanIds,
          );
    final ticketsById = widget.board.ticketsById;
    final visibleEntries = _renderedEntriesFor(
      plan,
      plansState,
      ticketsById,
      needsAttentionOnly: needsAttentionOnly,
      quietMode: quietMode,
    );

    final showWelcome =
        !needsAttentionOnly && plan.entries.isEmpty && plan.isEmpty;
    final ticketsFallback =
        showWelcome && widget.board.filteredTickets.isNotEmpty
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '近期活跃工单（点击可在右侧面板查看详情）：',
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colors.mutedForeground,
                ),
              ),
              const SizedBox(height: 8),
              for (final t in widget.board.filteredTickets.where(
                (x) => !x.phase.isArchived,
              ))
                TicketListTile(
                  ticket: t,
                  selected: false,
                  onTap: () => openTicketInRightPanel(context, t.id),
                ),
            ],
          )
        : null;
    final emptyAttentionPlaceholder =
        needsAttentionOnly && visibleEntries.isEmpty
        ? Padding(
            key: const Key('shell.routerAttentionEmpty'),
            padding: const EdgeInsets.only(top: 72, bottom: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  LucideIcons.circleCheck,
                  size: 28,
                  color: context.visualTokens.textTertiary,
                ),
                const SizedBox(height: 12),
                Text(
                  '当前没有待你处理的事项',
                  style: theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w600,
                    color: context.visualTokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '后台任务与计划正在安静推进，有异常或待验收时会在这里提醒你。',
                  textAlign: TextAlign.center,
                  style: theme.typography.body.xs.copyWith(
                    color: context.visualTokens.textSecondary,
                  ),
                ),
                const SizedBox(height: 16),
                SaButton.custom(
                  key: const Key('shell.routerAttentionEmpty.showAll'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => context
                      .read<ShellLayoutCubit?>()
                      ?.setMainSessionNeedsAttentionOnly(false),
                  child: const Text('查看全部对话'),
                ),
              ],
            ),
          )
        : null;
    final emptyTicketsFallback = showWelcome
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RouterWelcomeHeader(
                gov: widget.gov,
                conn: widget.conn,
                onPrefillPrompt: widget.onPrefillPrompt,
              ),
              if (ticketsFallback != null) ...[
                const SizedBox(height: 28),
                ticketsFallback,
              ],
            ],
          )
        : emptyAttentionPlaceholder;

    final minimapEnabled = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.conversationMinimapEnabled ?? false,
    );
    final minimapTurns = minimapEnabled && !needsAttentionOnly
        ? _minimapTurns(
            plan: plan,
            quietMode: quietMode,
            plans: plansSlice?.plans,
            deletedPlanIds: plansSlice?.deletedPlanIds,
            ticketsById: ticketsById,
            visibleEntries: visibleEntries,
          )
        : const <MinimapTurn>[];
    final rightInspectorOpen = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.rightInspectorOpen ?? false,
    );
    final scrollController = widget.scrollControllerFor(_slotId);
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final sizeClass = WindowSizeClass.fromWidth(viewportWidth);
    final scrollbarRightInset =
        rightInspectorOpen && sizeClass == WindowSizeClass.expanded
        ? ConversationScrollFrame.resizeHandleClearanceInset
        : ConversationScrollFrame.defaultScrollbarRightInset;
    final content = ConversationScrollFrame(
      minimapTurns: minimapTurns,
      minimapScrollController: scrollController,
      showScrollToBottom: false,
      rightEdgeInset: scrollbarRightInset,
      contentBuilder: (context, contentPadding) =>
          LazyConversationList<RouterTimelineEntry>(
            listKey: const Key('shell.routerStage'),
            slotId: _slotId,
            scrollController: scrollController,
            scrollbarRightInset: scrollbarRightInset,
            measuredExtents: widget.measuredExtentsFor?.call(
              _slotId,
              viewportWidth,
            ),
            onUserScroll: widget.onUserScroll,
            items: visibleEntries,
            sortKeyOf: routerTimelineSortKey,
            hasMore: !needsAttentionOnly && widget.session.hasMoreOlder,
            loadingMore: widget.session.loadingOlder,
            onLoadMore: widget.onLoadMoreOlder,
            canTriggerLoadMore: () =>
                !needsAttentionOnly && widget.isSlotReadyForLoadMore(_slotId),
            readAnchor: () => widget.readPaginationAnchor(_slotId),
            writeAnchor: (anchor) =>
                widget.writePaginationAnchor(_slotId, anchor),
            remainingOlderCount: widget.session.remainingOlderCount,
            visuallySettled: widget.isSlotVisuallySettled(_slotId),
            maxContentWidth: AppVisualTokens.readingMaxWidth,
            padding: contentPadding,
            topHeader: const SizedBox.shrink(),
            emptyPlaceholder: emptyTicketsFallback,
            itemBuilder: (context, entry, _) => switch (entry) {
              ConversationTimelineEntry() => _buildConversationNode(
                context,
                entry,
              ),
              RouterHistoryTimelineEntry() => _buildHistoryNode(entry),
              QuietFoldTimelineEntry() => _buildQuietFoldChip(context, entry),
            },
          ),
    );
    final layoutCubit = context.read<ShellLayoutCubit?>();
    if (layoutCubit == null) {
      return content;
    }
    return BlocListener<ShellLayoutCubit, ShellLayoutState>(
      bloc: layoutCubit,
      listenWhen: (prev, next) =>
          prev.pendingMainSessionJump != next.pendingMainSessionJump &&
          next.pendingMainSessionJump != null,
      listener: (context, state) {
        final req = state.pendingMainSessionJump;
        if (req != null) {
          _maybeSchedulePendingJump(req);
        }
      },
      child: content,
    );
  }

  Widget _buildConversationNode(
    BuildContext context,
    ConversationTimelineEntry entry,
  ) {
    final item = entry.item;
    final quote = entry.quote;
    final planId = item.planCard?.planId ?? item.planNotice?.planId;
    final planSlug = item.planCard?.slug ?? item.planNotice?.slug;
    final replyTarget = ComposerReplyTarget(
      conversationId: item.id,
      ticketId: entry.replyTicketId,
      planId: planId,
      planSlug: planSlug,
      author: entry.speakerName,
      preview: item.text,
      defaultFork: entry.defaultFork,
      isFork: entry.defaultFork,
      jumpTargetId: 'conv:${item.id}',
    );
    Widget buildBubble(
      List<TicketActivity> progressActivities,
    ) => widget.wrapTarget(
      'conv:${item.id}',
      ConversationBubble(
        item: item,
        avatar: item.isRole
            ? widget.gov.avatarForRole(item.role ?? item.author)
            : null,
        highlighted: widget.highlightedMessageKey == 'conv:${item.id}',
        compactTicketLink: true,
        collapseChildReports: true,
        claimedRole: entry.claimedRole,
        claimedRoleAvatar: widget.gov.avatarForRole(entry.claimedRole),
        reactionKey: entry.claimedRole != null
            ? Key('shell.conversation.reaction.${item.id}')
            : null,
        quoteKey: quote != null
            ? Key('shell.conversation.quote.${item.id}')
            : null,
        quoteAuthor: quote?.author,
        quotePreview: quote?.preview,
        onQuoteTap: quote?.jumpTargetId != null
            ? () => _handleJumpToMessage(quote!.jumpTargetId!)
            : null,
        replyButtonKey: Key('shell.conversation.reply.${item.id}'),
        onReply: () => widget.onSelectReplyTarget(replyTarget),
        quoteTarget: replyTarget,
        planCardSuperseded: entry.isSupersededPlanCard,
        progressScopeKey: 'conv:${item.id}',
        progressActivities: progressActivities,
        progressLive: entry.roleProgressLive,
        progressEmptyLiveLabel: liveStatusLabel(entry.matchedTicket?.phase),
        closeTicketId: entry.showCloseButton ? entry.bubbleTicketId : null,
        onCloseTicket: entry.showCloseButton && entry.bubbleTicketId != null
            ? () => closeTicketWithGuard(
                context,
                ticket: entry.matchedTicket,
                ticketId: entry.bubbleTicketId!,
              )
            : null,
        archiveTicketId: entry.showArchiveButton ? entry.bubbleTicketId : null,
        onArchiveTicket: entry.showArchiveButton && entry.bubbleTicketId != null
            ? () => archiveTicketWithUndo(
                context,
                ticket: entry.matchedTicket,
                ticketId: entry.bubbleTicketId!,
              )
            : null,
      ),
    );

    final bubble = entry.roleTurnActivityWindow != null
        ? _LiveTurnActivitiesBuilder(
            window: entry.roleTurnActivityWindow!,
            fallback: entry.roleTurnActivities,
            builder: (_, liveActivities) => buildBubble(liveActivities),
          )
        : buildBubble(entry.roleTurnActivities);

    if (!entry.showWorkingReplyCard || entry.matchedTicket == null) {
      final isCompact =
          item.effectiveOrigin == ConversationOrigin.childReport ||
          item.effectiveOrigin == ConversationOrigin.system;
      return Padding(
        padding: EdgeInsets.only(bottom: isCompact ? 14 : 32),
        child: bubble,
      );
    }
    final workingCardWindow = entry.workingCardActivityWindow;
    Widget buildWorkingCard(List<TicketActivity> liveActivities) =>
        LiveWorkingReplyCard(
          personItem: item,
          ticket: entry.matchedTicket!,
          roleAvatar: widget.gov.avatarForRole(entry.matchedTicket!.role),
          activities: liveActivities,
          onJumpToOrigin: () => _handleJumpToMessage('conv:${item.id}'),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          bubble,
          const SizedBox(height: 10),
          if (workingCardWindow != null)
            _LiveTurnActivitiesBuilder(
              window: workingCardWindow,
              fallback: entry.workingCardActivities,
              builder: (_, liveActivities) => buildWorkingCard(liveActivities),
            )
          else
            buildWorkingCard(entry.workingCardActivities),
        ],
      ),
    );
  }

  void _toggleQuietFold(
    BuildContext chipContext,
    String foldId, {
    bool fromFooter = false,
  }) {
    final willExpand = !_expandedFoldIds.contains(foldId);
    if (!fromFooter) {
      final anchor = ReverseScrollAnchorScope.maybeOf(chipContext);
      final token = anchor?.pinTop(chipContext, expanding: willExpand);
      if (token != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => anchor?.unpin(token),
        );
      }
    }
    setState(() {
      final changed = willExpand
          ? _expandedFoldIds.add(foldId)
          : _expandedFoldIds.remove(foldId);
      if (changed) {
        _expandedFoldVersion++;
      }
    });
  }

  Widget _buildQuietFoldChip(
    BuildContext context,
    QuietFoldTimelineEntry fold,
  ) {
    if (fold.kind == QuietFoldKind.expandedFooter) {
      return _buildQuietFoldFooter(context, fold);
    }
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isExpanded = fold.isExpanded;
    return Padding(
      padding: EdgeInsets.only(bottom: isExpanded ? 12 : 14),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Material(
          color: isExpanded ? tokens.hoverSubtle : tokens.hover,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            side: BorderSide(color: tokens.hairline),
          ),
          clipBehavior: Clip.antiAlias,
          child: Builder(
            builder: (chipContext) => InkWell(
              key: Key('shell.quietFold.${fold.foldId}'),
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              onTap: () => _toggleQuietFold(chipContext, fold.foldId),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.layers,
                      size: 13,
                      color: tokens.textTertiary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        isExpanded
                            ? '已展开 ${fold.entries.length} 条后台动态 / 历史过程'
                            : '已折叠 ${fold.entries.length} 条后台动态 / 历史过程',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          isExpanded ? '收起' : '展开',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: theme.colors.primary,
                          ),
                        ),
                        const SizedBox(width: 3),
                        Icon(
                          isExpanded
                              ? LucideIcons.chevronUp
                              : LucideIcons.chevronDown,
                          size: 13,
                          color: theme.colors.primary,
                        ),
                      ],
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

  Widget _buildQuietFoldFooter(
    BuildContext context,
    QuietFoldTimelineEntry fold,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        children: [
          Expanded(
            child: Divider(height: 1, thickness: 1, color: tokens.hairline),
          ),
          const SizedBox(width: 10),
          FocusableInteractiveControl(
            key: Key('shell.quietFold.footer.${fold.foldId}'),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
            onTap: () =>
                _toggleQuietFold(context, fold.foldId, fromFooter: true),
            builder: (context, hovered, _) => DecoratedBox(
              decoration: BoxDecoration(
                color: hovered ? tokens.hover : Colors.transparent,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.chevronUp,
                      size: 13,
                      color: tokens.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '收起 ${fold.entries.length} 条后台动态',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Divider(height: 1, thickness: 1, color: tokens.hairline),
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryNode(RouterHistoryTimelineEntry entry) {
    final item = entry.entry;
    final userQuote = entry.userQuote;
    final latestRole = entry.turnRoleItems.lastOrNull;
    final latestPlanId =
        latestRole?.planCard?.planId ?? latestRole?.planNotice?.planId;
    final latestPlanSlug =
        latestRole?.planCard?.slug ?? latestRole?.planNotice?.slug;
    Widget buildCard(List<TicketActivity> activities) => RouterHistoryCard(
      item: item,
      conn: widget.conn,
      board: widget.board,
      session: widget.session,
      gov: widget.gov,
      turnRoleItems: entry.turnRoleItems,
      activities: activities,
      supersededByLaterTurn: entry.supersededByLaterTurn,
      isLatestTaskTurn: entry.isLatestTaskTurn,
      planCardSuperseded: entry.isSupersededPlanCard,
      userAuthor: entry.entryPerson?.author,
      userAt: entry.entryPerson?.at ?? item.at,
      wrapTarget: widget.wrapTarget,
      userHighlighted:
          widget.highlightedMessageKey == 'routerHistory:${item.requestId}',
      replyHighlighted:
          widget.highlightedMessageKey == 'routerReply:${item.requestId}',
      userQuoteAuthor: userQuote?.author,
      userQuotePreview: userQuote?.preview,
      onUserQuoteTap: userQuote?.jumpTargetId != null
          ? () => _handleJumpToMessage(userQuote!.jumpTargetId!)
          : null,
      onJumpToOrigin: () =>
          _handleJumpToMessage('routerHistory:${item.requestId}'),
      userImages: entry.entryPerson?.images ?? const [],
      onReplyToResult: (responderName, previewText) {
        widget.onSelectReplyTarget(
          ComposerReplyTarget(
            conversationId: entry.latestRoleId,
            ticketId: item.ticketId,
            planId: latestPlanId,
            planSlug: latestPlanSlug,
            author: responderName,
            preview: previewText,
            defaultFork: entry.defaultFork,
            isFork: entry.defaultFork,
            jumpTargetId: 'routerReply:${item.requestId}',
          ),
        );
      },
      quoteTargetSeed: ComposerReplyTarget(
        conversationId: entry.latestRoleId,
        ticketId: item.ticketId,
        planId: latestPlanId,
        planSlug: latestPlanSlug,
        author: '',
        preview: '',
        defaultFork: entry.defaultFork,
        isFork: entry.defaultFork,
        jumpTargetId: 'routerReply:${item.requestId}',
      ),
    );
    final window = entry.activityWindow;
    if (window != null) {
      return _LiveTurnActivitiesBuilder(
        window: window,
        fallback: entry.activities,
        builder: (_, liveActivities) => buildCard(liveActivities),
      );
    }
    return buildCard(entry.activities);
  }
}

/// Subscribes a single conversation card/bubble to only its ticket's live
/// activity list from [TicketBoardCubit] and slices it to [window], avoiding
/// full-timeline rebuilds on streamed `ticket.activity` chunks.
class _LiveTurnActivitiesBuilder extends StatelessWidget {
  final ActivityTurnWindow window;
  final List<TicketActivity> fallback;
  final Widget Function(BuildContext context, List<TicketActivity> activities)
  builder;

  const _LiveTurnActivitiesBuilder({
    required this.window,
    required this.fallback,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) {
    final liveAll = context.select<TicketBoardCubit?, List<TicketActivity>?>(
      (c) => c?.state.activities[window.ticketId],
    );
    final sliced = (liveAll != null && liveAll.isNotEmpty)
        ? activitiesForTurn(
            liveAll,
            turnStartAt: window.turnStartAt,
            replyAt: window.replyAt,
          )
        : fallback;
    return builder(context, sliced);
  }
}

/// Centered empty-state welcome: shows a 3-step workspace readiness checklist
/// whenever any prerequisite (main session model, project, or local executor)
/// is missing, and automatically restores the calm editorial greeting + starter
/// pills once the workspace is ready.
class RouterWelcomeHeader extends StatefulWidget {
  final GovernanceState gov;
  final HubConnectionState? conn;
  final ValueChanged<String>? onPrefillPrompt;

  const RouterWelcomeHeader({
    super.key,
    required this.gov,
    this.conn,
    this.onPrefillPrompt,
  });

  @override
  State<RouterWelcomeHeader> createState() => _RouterWelcomeHeaderState();
}

class _RouterWelcomeHeaderState extends State<RouterWelcomeHeader> {
  bool _modelStepExpanded = true;
  bool _requestedRuntimeProbe = false;

  @override
  void initState() {
    super.initState();
    _maybeRequestRuntimeProbe();
  }

  @override
  void didUpdateWidget(covariant RouterWelcomeHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    _maybeRequestRuntimeProbe();
  }

  void _maybeRequestRuntimeProbe() {
    if (_requestedRuntimeProbe) return;
    final isAdmin = widget.conn?.user?.admin == true;
    if (!isAdmin ||
        widget.gov.runtimeProbes.isNotEmpty ||
        widget.gov.probingRuntimes ||
        widget.gov.runtimeProbeAttempted ||
        !widget.gov.runtimeProbingSupported) {
      return;
    }
    _requestedRuntimeProbe = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        context.read<GovernanceBloc>().add(
          const GovernanceRuntimesProbeRequested(silent: true),
        );
      } on ProviderNotFoundException {
        // Standalone widget tests may mount RouterWelcomeHeader without GovernanceBloc.
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final gov = widget.gov;
    final conn = widget.conn;
    final isDegraded = conn?.isMainSessionDegraded ?? false;
    final isAdmin = conn?.user?.admin == true;

    final modelReady = !isDegraded;
    final projectsReady = gov.projects.isNotEmpty;
    final executorsNeedLogin = gov.executorsNeedLogin;
    final executorsReady = gov.executorsReady;
    final showReadinessChecklist =
        !modelReady ||
        (gov.hasLoaded &&
            !gov.isLoading &&
            (!projectsReady || !executorsReady));

    if (showReadinessChecklist) {
      return _buildReadinessChecklist(
        context,
        tokens: tokens,
        gov: gov,
        isAdmin: isAdmin,
        modelReady: modelReady,
        projectsReady: projectsReady,
        executorsReady: executorsReady,
        executorsNeedLogin: executorsNeedLogin,
      );
    }

    final starters = <({String label, String prefill})>[];
    for (final p in gov.projects.take(2)) {
      starters.add((label: '在 ${p.name} 中推进任务', prefill: '@${p.name} '));
    }
    starters.add((label: '规划一个新功能', prefill: '/plan '));
    starters.add((label: '帮我查看当前所有进行中的任务进展', prefill: '帮我查看当前所有进行中的任务进展'));

    return Padding(
      key: const Key('shell.routerWelcome'),
      padding: const EdgeInsets.only(top: 72, bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            '今天想让团队推进什么？',
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.02 * 26,
              color: tokens.textPrimary,
            ),
            textAlign: TextAlign.center,
          ),
          if (starters.isNotEmpty) ...[
            const SizedBox(height: 26),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                for (final starter in starters.take(4))
                  _StarterPill(
                    label: starter.label,
                    onTap: widget.onPrefillPrompt == null
                        ? null
                        : () => widget.onPrefillPrompt!(starter.prefill),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReadinessChecklist(
    BuildContext context, {
    required AppVisualTokens tokens,
    required GovernanceState gov,
    required bool isAdmin,
    required bool modelReady,
    required bool projectsReady,
    required bool executorsReady,
    required bool executorsNeedLogin,
  }) {
    final completedCount =
        (modelReady ? 1 : 0) +
        (projectsReady ? 1 : 0) +
        (executorsReady ? 1 : 0);

    final modelSubtitle = modelReady
        ? (gov.mainSessionModel != null
              ? '已启用 · ${gov.mainSessionModel!.provider}/${gov.mainSessionModel!.modelId}'
              : '主会话模型已就绪')
        : isAdmin
        ? '连接模型服务商以启用对话路由、角色协作与 /plan'
        : '未配置 · 需由 Hub 管理员完成模型凭证配置';

    final projectsSubtitle = projectsReady
        ? '已配置 ${gov.projects.length} 个项目'
        : isAdmin
        ? '绑定本地代码目录或 Git 仓库，让团队在项目上下文中协作'
        : '暂无已配置项目 · 需由 Hub 管理员添加';

    final executorsSubtitle = executorsReady
        ? '已配置 ${gov.profiles.length} 个本机执行器'
        : executorsNeedLogin
        ? isAdmin
              ? '已配置 ${gov.profiles.length} 个执行器，但尚无已登录的本机 CLI，请前往执行器页完成登录'
              : '已配置 ${gov.profiles.length} 个执行器，但本机 CLI 尚未完成登录 · 需由 Hub 管理员处理'
        : isAdmin
        ? '检测并启用 Claude Code、Codex 或 Pi，用于自动执行代码任务'
        : '暂无已配置执行器 · 需由 Hub 管理员配置';

    return Padding(
      key: const Key('shell.readinessChecklist'),
      padding: const EdgeInsets.only(top: 36, bottom: 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '完成工作区初始化',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.02 * 22,
                  color: tokens.textPrimary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                isAdmin
                    ? '配置主会话模型、项目仓库与本机执行器后，团队即可开始自动规划与执行任务。'
                    : '工作区尚有未完成的初始化项，请联系 Hub 管理员完成配置。',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: tokens.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Center(
                child: Container(
                  key: const Key('shell.readinessChecklist.progress'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.card,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusFull,
                    ),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Text(
                    '已完成 $completedCount / 3',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Container(
                decoration: BoxDecoration(
                  color: tokens.card,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _ReadinessStepRow(
                      rowKey: const Key('shell.readiness.step.model'),
                      stepNumber: 1,
                      completed: modelReady,
                      title: '配置主会话模型',
                      subtitle: modelSubtitle,
                      isAdmin: isAdmin,
                      trailing: modelReady
                          ? _ReadinessStatusBadge(label: '已完成', ready: true)
                          : isAdmin
                          ? SaButton.custom(
                              key: const Key(
                                'shell.readiness.step.model.toggle',
                              ),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: () => setState(
                                () => _modelStepExpanded = !_modelStepExpanded,
                              ),
                              child: Text(_modelStepExpanded ? '收起' : '配置模型'),
                            )
                          : _ReadinessStatusBadge(
                              label: '待管理员配置',
                              ready: false,
                            ),
                      onTap: !modelReady && isAdmin
                          ? () => setState(
                              () => _modelStepExpanded = !_modelStepExpanded,
                            )
                          : null,
                      expandedChild: !modelReady && isAdmin
                          ? AnimatedDisclosure(
                              expanded: _modelStepExpanded,
                              child: Container(
                                margin: const EdgeInsets.only(top: 12),
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: tokens.canvas,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusMd,
                                  ),
                                  border: Border.all(
                                    color: tokens.borderSubtle,
                                  ),
                                ),
                                child: MainSessionActivationForm(
                                  gov: gov,
                                  keyPrefix: 'shell.readiness.modelForm',
                                ),
                              ),
                            )
                          : null,
                    ),
                    Divider(height: 1, thickness: 1, color: tokens.hairline),
                    _ReadinessStepRow(
                      rowKey: const Key('shell.readiness.step.projects'),
                      stepNumber: 2,
                      completed: projectsReady,
                      title: '添加首个项目仓库',
                      subtitle: projectsSubtitle,
                      isAdmin: isAdmin,
                      trailing: projectsReady
                          ? _ReadinessStatusBadge(label: '已完成', ready: true)
                          : isAdmin
                          ? SaButton.custom(
                              key: const Key(
                                'shell.readiness.step.projects.action',
                              ),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: () => context
                                  .read<ShellLayoutCubit>()
                                  .openSettings(NavSection.projects),
                              child: const Text('新建项目'),
                            )
                          : _ReadinessStatusBadge(
                              label: '待管理员配置',
                              ready: false,
                            ),
                      onTap: !projectsReady && isAdmin
                          ? () => context.read<ShellLayoutCubit>().openSettings(
                              NavSection.projects,
                            )
                          : null,
                    ),
                    Divider(height: 1, thickness: 1, color: tokens.hairline),
                    _ReadinessStepRow(
                      rowKey: const Key('shell.readiness.step.executors'),
                      stepNumber: 3,
                      completed: executorsReady,
                      title: '配置本机执行器',
                      subtitle: executorsSubtitle,
                      isAdmin: isAdmin,
                      trailing: executorsReady
                          ? _ReadinessStatusBadge(label: '已完成', ready: true)
                          : isAdmin
                          ? SaButton.custom(
                              key: const Key(
                                'shell.readiness.step.executors.action',
                              ),
                              variant: SaButtonVariant.outline,
                              size: SaButtonSize.xs,
                              mainAxisSize: MainAxisSize.min,
                              onPressed: () => context
                                  .read<ShellLayoutCubit>()
                                  .openSettings(NavSection.executors),
                              child: Text(
                                executorsNeedLogin ? '去登录 CLI' : '检测执行器',
                              ),
                            )
                          : _ReadinessStatusBadge(
                              label: '待管理员配置',
                              ready: false,
                            ),
                      onTap: !executorsReady && isAdmin
                          ? () => context.read<ShellLayoutCubit>().openSettings(
                              NavSection.executors,
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReadinessStepRow extends StatelessWidget {
  final Key rowKey;
  final int stepNumber;
  final bool completed;
  final String title;
  final String subtitle;
  final bool isAdmin;
  final Widget trailing;
  final VoidCallback? onTap;
  final Widget? expandedChild;

  const _ReadinessStepRow({
    required this.rowKey,
    required this.stepNumber,
    required this.completed,
    required this.title,
    required this.subtitle,
    required this.isAdmin,
    required this.trailing,
    this.onTap,
    this.expandedChild,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final header = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (completed)
            Icon(LucideIcons.circleCheck, size: 20, color: tokens.statusSuccess)
          else
            Container(
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: isAdmin ? tokens.textSecondary : tokens.borderSubtle,
                  width: 1.4,
                ),
              ),
              child: Text(
                '$stepNumber',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: isAdmin ? tokens.textPrimary : tokens.textTertiary,
                ),
              ),
            ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: completed
                        ? tokens.textSecondary
                        : tokens.textPrimary,
                    decoration: completed ? TextDecoration.lineThrough : null,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: tokens.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          trailing,
        ],
      ),
    );

    return KeyedSubtree(
      key: rowKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (onTap != null)
            FocusableInteractiveControl(
              onTap: onTap,
              semanticLabel: title,
              builder: (context, hovered, focused) => SaAnimatedSurface(
                baseColor: tokens.card,
                color: hovered ? tokens.hover : null,
                borderWidth: 0,
                child: header,
              ),
            )
          else
            header,
          if (expandedChild != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: expandedChild!,
            ),
        ],
      ),
    );
  }
}

class _ReadinessStatusBadge extends StatelessWidget {
  final String label;
  final bool ready;

  const _ReadinessStatusBadge({required this.label, required this.ready});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: ready ? tokens.statusSuccessSurface : tokens.canvas,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
        border: Border.all(
          color: ready ? tokens.statusSuccessBorder : tokens.borderSubtle,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: ready ? tokens.statusSuccess : tokens.textTertiary,
        ),
      ),
    );
  }
}

class _StarterPill extends StatefulWidget {
  final String label;
  final VoidCallback? onTap;

  const _StarterPill({required this.label, this.onTap});

  @override
  State<_StarterPill> createState() => _StarterPillState();
}

class _StarterPillState extends State<_StarterPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      enabled: widget.onTap != null,
      disabledMouseCursor: MouseCursor.defer,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
      semanticLabel: widget.label,
      onHoverChanged: (hovered) => setState(() => _hovered = hovered),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: _hovered ? tokens.hover : tokens.card,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: Text(
          widget.label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: tokens.textSecondary,
          ),
        ),
      ),
    );
  }
}
