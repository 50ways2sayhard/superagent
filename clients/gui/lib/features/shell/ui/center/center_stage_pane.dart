import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../../insights/state/insights_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../plans/ui/plan_accept_hooks_dialog.dart';
import '../../../plans/ui/plans_stage.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../state/attention_summary.dart';
import '../../state/shell_layout_cubit.dart';
import '../../../tickets/ui/board/board_stage.dart';
import '../../../tickets/ui/board/deliverables_library_view.dart';
import '../../../governance/ui/stages/cron_stage.dart';
import '../../../insights/ui/decisions_stage.dart';
import '../../../insights/ui/observability_stage.dart';
import '../chrome/banners.dart';
import '../settings/settings_stage.dart';
import '../../../main_session/ui/active_plans_composer_strip.dart';
import '../../../../core/models/composer_reply_target.dart';
import '../../../main_session/ui/router_conversation_view.dart';
import '../../../../core/widgets/chat_scroll_constants.dart';
import '../../../conversation/ui/conversation_scroll_frame.dart';
import '../../../../core/widgets/quote_intent_scope.dart';
import 'center_stage_header.dart';
import '../../../conversation/ui/chat_scroll_coordinator.dart';
import 'workbench_composer.dart';
import 'workbench_scroll_adapter.dart';

class CenterStagePane extends StatefulWidget {
  final WindowSizeClass sizeClass;
  final double? frozenBodyWidth;
  final FocusNode? searchFocusNode;
  final FocusNode? mobileDrawerButtonFocusNode;
  final FocusNode? mainContentFocusNode;
  final VoidCallback? onOpenMobileDrawer;
  final VoidCallback? onOpenQuickSearch;
  final ValueChanged<double>? onBottomComposerHeightChanged;

  const CenterStagePane({
    super.key,
    required this.sizeClass,
    this.composerController,
    this.frozenBodyWidth,
    this.searchFocusNode,
    this.mobileDrawerButtonFocusNode,
    this.mainContentFocusNode,
    this.onOpenMobileDrawer,
    this.onOpenQuickSearch,
    this.onBottomComposerHeightChanged,
  });

  /// When null the pane owns an internal controller (standalone tests).
  final WorkbenchComposerController? composerController;

  @override
  State<CenterStagePane> createState() => _CenterStagePaneState();
}

class _CenterStagePaneState extends State<CenterStagePane> {
  final ChatScrollCoordinator _scrollCoordinator = ChatScrollCoordinator();
  final ValueNotifier<bool> _headerHairlineVisible = ValueNotifier<bool>(false);
  final WorkbenchComposerController _ownedComposerController =
      WorkbenchComposerController();

  final ValueNotifier<int> _dismissActivePlansPopoverSignal =
      ValueNotifier<int>(0);

  WorkbenchComposerController get _composerController =>
      widget.composerController ?? _ownedComposerController;

  late ShellLayoutState _lastLayout;
  late HubConnectionState _lastConn;
  late TicketBoardState _lastBoard;
  late TicketDetailState _lastDetail;
  late MainSessionState _lastSession;

  /// Inserts the quoted text into the composer draft. When the quote carries
  /// a structured [target] (the source bubble knew which message it belonged
  /// to), the composer also replies to that message so the sent text is
  /// threaded under the quoted message instead of a bare text quote.
  void _handleQuote(String selectedText, {ComposerReplyTarget? target}) {
    _composerController.insertQuoteAtCaret(selectedText);
    if (target != null) {
      _composerController.selectReplyTarget(target);
    }
  }

  @override
  void initState() {
    super.initState();
    _lastLayout = context.read<ShellLayoutCubit>().state;
    _lastConn = context.read<ConnectionBloc>().state;
    _lastBoard = context.read<TicketBoardCubit>().state;
    _lastDetail = context.read<TicketDetailBloc>().state;
    _lastSession = context.read<MainSessionBloc>().state;
    _scrollCoordinator.scheduleInitialPlacement(
      getContext: () => context,
      isMounted: () => mounted,
      slotId: WorkbenchScrollAdapter.chatScrollSlotIdFor(
        _lastLayout,
        _lastDetail,
      ),
      isDataReady: () {
        return context.read<MainSessionBloc>().state.initialLoaded;
      },
    );
  }

  void _syncScrollState(BuildContext ctx) {
    final nextLayout = ctx.read<ShellLayoutCubit>().state;
    final nextConn = ctx.read<ConnectionBloc>().state;
    final nextBoard = ctx.read<TicketBoardCubit>().state;
    final nextDetail = ctx.read<TicketDetailBloc>().state;
    final nextSession = ctx.read<MainSessionBloc>().state;

    final states = WorkbenchScrollAdapter.diffSlotStates(
      prevLayout: _lastLayout,
      nextLayout: nextLayout,
      prevConn: _lastConn,
      nextConn: nextConn,
      prevBoard: _lastBoard,
      nextBoard: nextBoard,
      prevDetail: _lastDetail,
      nextDetail: nextDetail,
      prevSession: _lastSession,
      nextSession: nextSession,
    );
    _lastLayout = nextLayout;
    _lastConn = nextConn;
    _lastBoard = nextBoard;
    _lastDetail = nextDetail;
    _lastSession = nextSession;

    final slotChanged = _scrollCoordinator.syncSlot(
      ctx,
      prev: states.prev,
      next: states.next,
      isMounted: () => mounted,
    );
    if (slotChanged) {
      if (_headerHairlineVisible.value) {
        _headerHairlineVisible.value = false;
      }
      if (nextLayout.section == NavSection.workbench) {
        _composerController.switchSession('router');
      }
    }
  }

  @override
  void dispose() {
    _scrollCoordinator.dispose();
    _headerHairlineVisible.dispose();
    _dismissActivePlansPopoverSignal.dispose();
    if (widget.composerController == null) {
      _ownedComposerController.dispose();
    }
    super.dispose();
  }

  void _startChatWithProject(ProjectView project) {
    _composerController.switchSession('router');
    context.read<ShellLayoutCubit>().selectSection(NavSection.workbench);
    _composerController.prefillAndFocus('@${project.name} ');
  }

  void _citePlanInMainSession(String slug) {
    _composerController.switchSession('router');
    context.read<ShellLayoutCubit>().selectSection(NavSection.workbench);
    _composerController.prefillAndFocus('@plan:$slug ');
  }

  void _draftPlanInMainSession() {
    _composerController.switchSession('router');
    context.read<ShellLayoutCubit>().selectSection(NavSection.workbench);
    _composerController.prefillAndFocus('/plan ');
  }

  Future<bool> _loadOlderMainSessionBatch() async {
    final bloc = context.read<MainSessionBloc>();
    final cur = bloc.state;
    if (!cur.hasMoreOlder || cur.loadingOlder) return false;
    final prevCount = cur.conversationItems.length;
    bloc.add(const MainSessionOlderRequested());
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      if (!mounted) return false;
      final next = bloc.state;
      if (next.conversationItems.length > prevCount || !next.hasMoreOlder) {
        return next.conversationItems.length > prevCount;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final section = context.select((ShellLayoutCubit c) => c.state.section);

    return WorkbenchComposerScope(
      controller: _composerController,
      child: MultiBlocListener(
        listeners: [
          BlocListener<ShellLayoutCubit, ShellLayoutState>(
            listener: (ctx, _) => _syncScrollState(ctx),
          ),
          BlocListener<ConnectionBloc, HubConnectionState>(
            listener: (ctx, _) => _syncScrollState(ctx),
          ),
          BlocListener<TicketBoardCubit, TicketBoardState>(
            listener: (ctx, _) => _syncScrollState(ctx),
          ),
          BlocListener<TicketDetailBloc, TicketDetailState>(
            listener: (ctx, _) => _syncScrollState(ctx),
          ),
          BlocListener<MainSessionBloc, MainSessionState>(
            listener: (ctx, _) => _syncScrollState(ctx),
          ),
        ],
        child: Semantics(
          role: SemanticsRole.main,
          container: true,
          explicitChildNodes: true,
          label: '主内容区',
          child: Focus(
            focusNode: widget.mainContentFocusNode,
            debugLabel: 'shell.mainContent',
            skipTraversal: true,
            child: ColoredBox(
              color: context.visualTokens.canvas,
              child: Column(
                key: const Key('shell.centerStage'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _CenterHeaderSlot(
                    sizeClass: widget.sizeClass,
                    hairlineListenable: _headerHairlineVisible,
                    onCitePlanInMainSession: _citePlanInMainSession,
                    mobileDrawerButtonFocusNode:
                        widget.mobileDrawerButtonFocusNode,
                    onOpenMobileDrawer: widget.onOpenMobileDrawer,
                    onOpenQuickSearch: widget.onOpenQuickSearch,
                  ),
                  const _ScopedWorkspaceReadinessBanner(),
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final stageBody = switch (section) {
                          NavSection.workbench => Builder(
                            key: const ValueKey<String>(
                              'shell.stageBody.workbench',
                            ),
                            builder: (context) {
                              final conn = context
                                  .watch<ConnectionBloc>()
                                  .state;
                              final gov = context.watch<GovernanceBloc>().state;
                              final boardSlice = context.select(
                                (TicketBoardCubit c) => (
                                  tickets: c.state.tickets,
                                  selectedProjectScope:
                                      c.state.selectedProjectScope,
                                  searchQuery: c.state.searchQuery,
                                ),
                              );
                              final board = TicketBoardState(
                                tickets: boardSlice.tickets,
                                selectedProjectScope:
                                    boardSlice.selectedProjectScope,
                                searchQuery: boardSlice.searchQuery,
                              );
                              final session = context
                                  .watch<MainSessionBloc>()
                                  .state;

                              void syncHeaderHairline(ScrollMetrics metrics) {
                                final distanceFromTop =
                                    metrics.axisDirection == AxisDirection.up
                                    ? metrics.extentAfter
                                    : metrics.extentBefore;
                                final hairline =
                                    distanceFromTop >
                                    ChatScrollConstants.headerHairlineThreshold;
                                if (hairline != _headerHairlineVisible.value &&
                                    mounted) {
                                  // Scroll/metrics notifications can fire synchronously from
                                  // within viewport layout — never update listeners in the
                                  // middle of a frame, defer to the next one instead.
                                  final next = hairline;
                                  WidgetsBinding.instance.addPostFrameCallback((
                                    _,
                                  ) {
                                    if (!mounted ||
                                        _headerHairlineVisible.value == next) {
                                      return;
                                    }
                                    _headerHairlineVisible.value = next;
                                  });
                                }
                              }

                              return ConversationScrollFrame(
                                coordinator: _scrollCoordinator,
                                isMounted: () => mounted,
                                showScrollToBottom: true,
                                child: NotificationListener<ScrollMetricsNotification>(
                                  onNotification: (notification) {
                                    if (!_scrollCoordinator
                                        .isActiveChatScrollMetrics(
                                          notification,
                                        )) {
                                      return false;
                                    }
                                    syncHeaderHairline(notification.metrics);
                                    return false;
                                  },
                                  child: NotificationListener<ScrollNotification>(
                                    onNotification: (notification) {
                                      if (notification.depth == 0) {
                                        syncHeaderHairline(
                                          notification.metrics,
                                        );
                                      }
                                      return false;
                                    },
                                    child: QuoteIntentScope(
                                      handleQuote: _handleQuote,
                                      child: ValueListenableBuilder<String?>(
                                        valueListenable: _scrollCoordinator
                                            .highlightedMessageKeyListenable,
                                        builder:
                                            (
                                              context,
                                              highlightedMessageKey,
                                              _,
                                            ) => RouterConversationView(
                                              conn: conn,
                                              gov: gov,
                                              board: board,
                                              session: session,
                                              scrollControllerFor:
                                                  _scrollCoordinator
                                                      .controllerFor,
                                              onUserScroll: (notification) =>
                                                  _scrollCoordinator
                                                      .handleUserScroll(
                                                        context,
                                                        notification,
                                                      ),
                                              highlightedMessageKey:
                                                  highlightedMessageKey,
                                              wrapTarget:
                                                  _scrollCoordinator.wrapTarget,
                                              onJumpToMessage: (targetId) =>
                                                  _scrollCoordinator.jumpToMessage(
                                                    context,
                                                    targetId,
                                                    slotId:
                                                        'shell.scroll.router',
                                                    isMounted: () => mounted,
                                                    loadOlderBatch:
                                                        _loadOlderMainSessionBatch,
                                                  ),
                                              onJumpToLoadedMessage:
                                                  (
                                                    targetId,
                                                    resolveLoadedTarget,
                                                  ) => _scrollCoordinator
                                                      .jumpToMessage(
                                                        context,
                                                        targetId,
                                                        slotId: 'shell.scroll.router',
                                                        resolveLoadedTarget:
                                                            resolveLoadedTarget,
                                                        isMounted: () =>
                                                            mounted,
                                                        loadOlderBatch:
                                                            _loadOlderMainSessionBatch,
                                                      ),
                                              onSelectReplyTarget:
                                                  _composerController
                                                      .selectReplyTarget,
                                              onPrefillPrompt:
                                                  _composerController
                                                      .prefillAndFocus,
                                              readPaginationAnchor: (slotId) =>
                                                  _scrollCoordinator
                                                      .paginationAnchorFor(
                                                        context,
                                                        slotId,
                                                      ),
                                              writePaginationAnchor:
                                                  (slotId, anchor) =>
                                                      _scrollCoordinator
                                                          .setPaginationAnchor(
                                                            context,
                                                            slotId,
                                                            anchor,
                                                          ),
                                              isSlotReadyForLoadMore:
                                                  (slotId) => _scrollCoordinator
                                                      .isSlotReadyForLoadMore(
                                                        context,
                                                        slotId,
                                                      ),
                                              isSlotVisuallySettled: (slotId) =>
                                                  _scrollCoordinator
                                                      .isSlotVisuallySettled(
                                                        context,
                                                        slotId,
                                                      ),
                                              measuredExtentsFor:
                                                  _scrollCoordinator
                                                      .measuredExtentsFor,
                                              onLoadMoreOlder: () => context
                                                  .read<MainSessionBloc>()
                                                  .add(
                                                    const MainSessionOlderRequested(),
                                                  ),
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                          NavSection.work => Builder(
                            key: const ValueKey<String>('shell.stageBody.work'),
                            builder: (context) {
                              final boardSlice = context.select(
                                (TicketBoardCubit c) => (
                                  tickets: c.state.tickets,
                                  selectedProjectScope:
                                      c.state.selectedProjectScope,
                                  searchQuery: c.state.searchQuery,
                                  selectedTicketIds: c.state.selectedTicketIds,
                                  lastToggledTicketId:
                                      c.state.lastToggledTicketId,
                                ),
                              );
                              final govSlice = context.select(
                                (GovernanceBloc b) => (
                                  projects: b.state.projects,
                                  roles: b.state.roles,
                                  defaultRole: b.state.defaultRole,
                                  skills: b.state.skills,
                                ),
                              );
                              return BoardStage(
                                board: TicketBoardState(
                                  tickets: boardSlice.tickets,
                                  selectedProjectScope:
                                      boardSlice.selectedProjectScope,
                                  searchQuery: boardSlice.searchQuery,
                                  selectedTicketIds:
                                      boardSlice.selectedTicketIds,
                                  lastToggledTicketId:
                                      boardSlice.lastToggledTicketId,
                                ),
                                gov: GovernanceState(
                                  projects: govSlice.projects,
                                  roles: govSlice.roles,
                                  defaultRole: govSlice.defaultRole,
                                  skills: govSlice.skills,
                                ),
                                isAdmin: context.select(
                                  (ConnectionBloc b) =>
                                      b.state.user?.admin == true,
                                ),
                                scrollController: _scrollCoordinator
                                    .controllerFor('shell.scroll.board'),
                                plansScrollController: _scrollCoordinator
                                    .controllerFor('shell.scroll.plans'),
                                searchFocusNode: widget.searchFocusNode,
                                onCitePlanInMainSession: _citePlanInMainSession,
                                onDraftPlanInMainSession:
                                    _draftPlanInMainSession,
                              );
                            },
                          ),
                          NavSection.plans => Builder(
                            key: const ValueKey<String>(
                              'shell.stageBody.plans',
                            ),
                            builder: (context) {
                              final plansState = context
                                  .watch<PlansBloc>()
                                  .state;
                              final boardSlice = context.select(
                                (TicketBoardCubit c) => (
                                  tickets: c.state.tickets,
                                  selectedProjectScope:
                                      c.state.selectedProjectScope,
                                  searchQuery: c.state.searchQuery,
                                  selectedTicketIds: c.state.selectedTicketIds,
                                  lastToggledTicketId:
                                      c.state.lastToggledTicketId,
                                ),
                              );
                              final govState = context
                                  .watch<GovernanceBloc>()
                                  .state;
                              return PlansStage(
                                plans: plansState,
                                gov: govState,
                                board: TicketBoardState(
                                  tickets: boardSlice.tickets,
                                  selectedProjectScope:
                                      boardSlice.selectedProjectScope,
                                  searchQuery: boardSlice.searchQuery,
                                  selectedTicketIds:
                                      boardSlice.selectedTicketIds,
                                  lastToggledTicketId:
                                      boardSlice.lastToggledTicketId,
                                ),
                                scrollController: _scrollCoordinator
                                    .controllerFor('shell.scroll.plans'),
                                searchFocusNode: widget.searchFocusNode,
                                onCitePlanInMainSession: _citePlanInMainSession,
                                onDraftPlanInMainSession:
                                    _draftPlanInMainSession,
                              );
                            },
                          ),
                          NavSection.artifacts => Builder(
                            key: const ValueKey<String>(
                              'shell.stageBody.artifacts',
                            ),
                            builder: (context) {
                              final boardSlice = context.select(
                                (TicketBoardCubit c) => (
                                  tickets: c.state.tickets,
                                  selectedProjectScope:
                                      c.state.selectedProjectScope,
                                  artifactsSearchQuery:
                                      c.state.artifactsSearchQuery,
                                ),
                              );
                              final roles = context.select(
                                (GovernanceBloc b) => b.state.roles,
                              );
                              final detailSlice = context.select(
                                (TicketDetailBloc b) => (
                                  globalDeliverables:
                                      b.state.globalDeliverables,
                                  globalDeliverablesLoaded:
                                      b.state.globalDeliverablesLoaded,
                                  globalDeliverablesStale:
                                      b.state.globalDeliverablesStale,
                                  globalDeliverablesHasMore:
                                      b.state.globalDeliverablesHasMore,
                                  loadingGlobalDeliverables:
                                      b.state.loadingGlobalDeliverables,
                                  globalDeliverablesError:
                                      b.state.globalDeliverablesError,
                                  deliverableSearchQuery:
                                      b.state.deliverableSearchQuery,
                                  deliverableSearchProject:
                                      b.state.deliverableSearchProject,
                                  deliverableSearchResults:
                                      b.state.deliverableSearchResults,
                                  searchingDeliverables:
                                      b.state.searchingDeliverables,
                                  deliverableSearchError:
                                      b.state.deliverableSearchError,
                                ),
                              );
                              return DeliverablesLibraryView(
                                board: TicketBoardState(
                                  tickets: boardSlice.tickets,
                                  selectedProjectScope:
                                      boardSlice.selectedProjectScope,
                                  artifactsSearchQuery:
                                      boardSlice.artifactsSearchQuery,
                                ),
                                detail: TicketDetailState(
                                  globalDeliverables:
                                      detailSlice.globalDeliverables,
                                  globalDeliverablesLoaded:
                                      detailSlice.globalDeliverablesLoaded,
                                  globalDeliverablesStale:
                                      detailSlice.globalDeliverablesStale,
                                  globalDeliverablesHasMore:
                                      detailSlice.globalDeliverablesHasMore,
                                  loadingGlobalDeliverables:
                                      detailSlice.loadingGlobalDeliverables,
                                  globalDeliverablesError:
                                      detailSlice.globalDeliverablesError,
                                  deliverableSearchQuery:
                                      detailSlice.deliverableSearchQuery,
                                  deliverableSearchProject:
                                      detailSlice.deliverableSearchProject,
                                  deliverableSearchResults:
                                      detailSlice.deliverableSearchResults,
                                  searchingDeliverables:
                                      detailSlice.searchingDeliverables,
                                  deliverableSearchError:
                                      detailSlice.deliverableSearchError,
                                ),
                                avatarForRole: (roleName) =>
                                    GovernanceState.lookupAvatarForRole(
                                      roles,
                                      roleName,
                                    ),
                                searchFocusNode: widget.searchFocusNode,
                              );
                            },
                          ),
                          NavSection.cron => Builder(
                            key: const ValueKey<String>('shell.stageBody.cron'),
                            builder: (context) => CronStage(
                              conn: context.watch<ConnectionBloc>().state,
                              gov: context.watch<GovernanceBloc>().state,
                              scrollController: _scrollCoordinator
                                  .controllerFor('shell.scroll.cron'),
                            ),
                          ),
                          NavSection.decisions => Builder(
                            builder: (context) => DecisionsStage(
                              conn: context.watch<ConnectionBloc>().state,
                              gov: context.watch<GovernanceBloc>().state,
                              insights: context.watch<InsightsBloc>().state,
                              scrollController: _scrollCoordinator
                                  .controllerFor('shell.scroll.decisions'),
                            ),
                          ),
                          NavSection.observability => Builder(
                            builder: (context) => ObservabilityStage(
                              conn: context.watch<ConnectionBloc>().state,
                              insights: context.watch<InsightsBloc>().state,
                              scrollController: _scrollCoordinator
                                  .controllerFor('shell.scroll.observability'),
                            ),
                          ),
                          _ => Builder(
                            key: const ValueKey<String>(
                              'shell.stageBody.settings',
                            ),
                            builder: (context) => SettingsStage(
                              layout: context.watch<ShellLayoutCubit>().state,
                              conn: context.watch<ConnectionBloc>().state,
                              gov: context.watch<GovernanceBloc>().state,
                              sizeClass: widget.sizeClass,
                              scrollControllerFor:
                                  _scrollCoordinator.controllerFor,
                              onStartChatWithProject: _startChatWithProject,
                            ),
                          ),
                        };
                        final freezeHeavyBody =
                            section == NavSection.work ||
                            section == NavSection.plans ||
                            section == NavSection.artifacts ||
                            section == NavSection.cron ||
                            section == NavSection.decisions ||
                            section == NavSection.observability ||
                            section.isSettings;
                        final frozenWidth =
                            freezeHeavyBody &&
                                widget.frozenBodyWidth != null &&
                                widget.frozenBodyWidth! > 0
                            ? widget.frozenBodyWidth
                            : null;
                        // Keep ClipRect + OverflowBox mounted unconditionally so the
                        // center stage subtree never unmounts/remounts when sidebar
                        // folding animation starts or ends.
                        return ClipRect(
                          child: OverflowBox(
                            alignment: AlignmentDirectional.topStart,
                            minWidth: frozenWidth,
                            maxWidth: frozenWidth,
                            child: stageBody,
                          ),
                        );
                      },
                    ),
                  ),
                  if (section == NavSection.workbench)
                    _ComposerHeightObserver(
                      onHeightChanged: widget.onBottomComposerHeightChanged,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Builder(
                            builder: (context) {
                              final plansSlice = context.select(
                                (PlansBloc b) => (
                                  plans: b.state.plans,
                                  mutating: b.state.mutating,
                                  pendingHumanQuestionCounts:
                                      b.state.pendingHumanQuestionCounts,
                                ),
                              );
                              final plans = PlansState(
                                plans: plansSlice.plans,
                                mutating: plansSlice.mutating,
                                pendingHumanQuestionCounts:
                                    plansSlice.pendingHumanQuestionCounts,
                              );
                              return ActivePlansComposerStrip(
                                plans: plans,
                                dismissPopoverSignal:
                                    _dismissActivePlansPopoverSignal,
                                onCitePlan: _citePlanInMainSession,
                                onOpenPlan: (planId) {
                                  context.read<PlansBloc>().add(
                                    PlanSelected(planId),
                                  );
                                  context.read<ShellLayoutCubit>().openWork(
                                    mode: 'plans',
                                  );
                                },
                                onOpenAllPlans: () => context
                                    .read<ShellLayoutCubit>()
                                    .openWork(mode: 'plans'),
                                onAcceptPlan: (planId) =>
                                    confirmAndAcceptPlanById(context, planId),
                                onExecutePlan: (planId) => context
                                    .read<PlansBloc>()
                                    .add(PlanExecuted(planId, mode: 'auto')),
                                onStartBacklog: (planId) => context
                                    .read<PlansBloc>()
                                    .add(PlanBacklogStarted(planId)),
                              );
                            },
                          ),
                          Builder(
                            builder: (context) {
                              final connSlice = context.select(
                                (ConnectionBloc b) => (
                                  hubUrl: b.state.hubUrl,
                                  isConnected: b.state.isConnected,
                                  user: b.state.user,
                                ),
                              );
                              final govSlice = context.select(
                                (GovernanceBloc b) => (
                                  projects: b.state.projects,
                                  roles: b.state.roles,
                                  defaultRole: b.state.defaultRole,
                                  skills: b.state.skills,
                                  profiles: b.state.profiles,
                                  modelCatalog: b.state.modelCatalog,
                                ),
                              );
                              final boardSlice = context.select(
                                (TicketBoardCubit c) => (
                                  tickets: c.state.tickets,
                                  selectedProjectScope:
                                      c.state.selectedProjectScope,
                                ),
                              );
                              final sessionSlice = context.select(
                                (MainSessionBloc b) => (
                                  sending: b.state.sending,
                                  failedDraftNonce: b.state.failedDraftNonce,
                                  failedDraftText: b.state.failedDraftText,
                                ),
                              );
                              final plansList = context.select(
                                (PlansBloc b) => b.state.plans,
                              );
                              return WorkbenchComposer(
                                controller: _composerController,
                                conn: HubConnectionState(
                                  hubUrl: connSlice.hubUrl,
                                  phase: connSlice.isConnected
                                      ? HubConnectionPhase.connected
                                      : HubConnectionPhase.disconnected,
                                  user: connSlice.user,
                                ),
                                gov: GovernanceState(
                                  projects: govSlice.projects,
                                  roles: govSlice.roles,
                                  defaultRole: govSlice.defaultRole,
                                  skills: govSlice.skills,
                                  profiles: govSlice.profiles,
                                  modelCatalog: govSlice.modelCatalog,
                                ),
                                board: TicketBoardState(
                                  tickets: boardSlice.tickets,
                                  selectedProjectScope:
                                      boardSlice.selectedProjectScope,
                                ),
                                detail: const TicketDetailState(),
                                session: MainSessionState(
                                  sending: sessionSlice.sending,
                                  failedDraftNonce:
                                      sessionSlice.failedDraftNonce,
                                  failedDraftText: sessionSlice.failedDraftText,
                                ),
                                plans: PlansState(plans: plansList),
                                onJumpToMessage: (targetId) =>
                                    _scrollCoordinator.jumpToMessage(
                                      context,
                                      targetId,
                                    ),
                                onMessageSent: () {
                                  _scrollCoordinator.onMessageSent(
                                    context,
                                    isMounted: () => mounted,
                                  );
                                },
                                onOverlayOpened: () {
                                  _dismissActivePlansPopoverSignal.value++;
                                },
                              );
                            },
                          ),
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
  }
}

class _ComposerHeightObserver extends SingleChildRenderObjectWidget {
  final ValueChanged<double>? onHeightChanged;

  const _ComposerHeightObserver({this.onHeightChanged, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderComposerHeightObserver(onHeightChanged: onHeightChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderComposerHeightObserver renderObject,
  ) {
    renderObject.onHeightChanged = onHeightChanged;
  }
}

class _RenderComposerHeightObserver extends RenderProxyBox {
  ValueChanged<double>? onHeightChanged;
  double? _lastReportedHeight;

  _RenderComposerHeightObserver({this.onHeightChanged});

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    final last = _lastReportedHeight;
    if (last != null && (height - last).abs() <= 0.5) return;
    _lastReportedHeight = height;
    final cb = onHeightChanged;
    if (cb != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => cb(height));
    }
  }
}

class _CenterHeaderSlot extends StatelessWidget {
  final WindowSizeClass sizeClass;
  final ValueListenable<bool> hairlineListenable;
  final ValueChanged<String>? onCitePlanInMainSession;
  final FocusNode? mobileDrawerButtonFocusNode;
  final VoidCallback? onOpenMobileDrawer;
  final VoidCallback? onOpenQuickSearch;

  const _CenterHeaderSlot({
    required this.sizeClass,
    required this.hairlineListenable,
    this.onCitePlanInMainSession,
    this.mobileDrawerButtonFocusNode,
    this.onOpenMobileDrawer,
    this.onOpenQuickSearch,
  });

  @override
  Widget build(BuildContext context) {
    final layout = context.watch<ShellLayoutCubit>().state;
    final conn = context.watch<ConnectionBloc>().state;
    final gov = context.watch<GovernanceBloc>().state;
    final insights = context.watch<InsightsBloc>().state;
    final boardSlice = context.select(
      (TicketBoardCubit c) => (
        tickets: c.state.tickets,
        selectedProjectScope: c.state.selectedProjectScope,
        searchQuery: c.state.searchQuery,
      ),
    );
    final board = TicketBoardState(
      tickets: boardSlice.tickets,
      selectedProjectScope: boardSlice.selectedProjectScope,
      searchQuery: boardSlice.searchQuery,
    );
    final plansSlice = context.select(
      (PlansBloc b) => (
        plans: b.state.plans,
        deletedPlanIds: b.state.deletedPlanIds,
        pendingHumanQuestionCounts: b.state.pendingHumanQuestionCounts,
        selectedPlanId: b.state.selectedPlanId,
        detail: b.state.detail,
        mutating: b.state.mutating,
      ),
    );
    final plans = PlansState(
      plans: plansSlice.plans,
      deletedPlanIds: plansSlice.deletedPlanIds,
      pendingHumanQuestionCounts: plansSlice.pendingHumanQuestionCounts,
      selectedPlanId: plansSlice.selectedPlanId,
      detail: plansSlice.detail,
      mutating: plansSlice.mutating,
    );
    final conversationItems = context.select(
      (MainSessionBloc b) => b.state.conversationItems,
    );
    final attentionSummary = computeAttentionSummary(
      tickets: board.tickets,
      plans: plans.plans,
      conversationItems: conversationItems,
      deletedPlanIds: plans.deletedPlanIds,
      pendingPlanHumanQuestionCounts: plans.pendingHumanQuestionCounts,
    );
    return ValueListenableBuilder<bool>(
      valueListenable: hairlineListenable,
      builder: (context, showBottomHairline, _) => CenterStageHeader(
        layout: layout,
        conn: conn,
        gov: gov,
        insights: insights,
        board: board,
        plans: plans,
        attentionSummary: attentionSummary,
        sizeClass: sizeClass,
        onCitePlanInMainSession: onCitePlanInMainSession,
        showBottomHairline: showBottomHairline,
        mobileDrawerButtonFocusNode: mobileDrawerButtonFocusNode,
        onOpenMobileDrawer: onOpenMobileDrawer,
        onOpenQuickSearch: onOpenQuickSearch,
      ),
    );
  }
}

class _ScopedWorkspaceReadinessBanner extends StatefulWidget {
  const _ScopedWorkspaceReadinessBanner();

  @override
  State<_ScopedWorkspaceReadinessBanner> createState() =>
      _ScopedWorkspaceReadinessBannerState();
}

class _ScopedWorkspaceReadinessBannerState
    extends State<_ScopedWorkspaceReadinessBanner> {
  bool _dismissed = false;

  @override
  Widget build(BuildContext context) {
    final section = context.select((ShellLayoutCubit c) => c.state.section);
    final hasOpenTicket = context.select(
      (TicketDetailBloc b) => b.state.openTicketId != null,
    );
    final hasInlineTicketOpen = section == NavSection.work && hasOpenTicket;
    final isMainSessionSection = section == NavSection.mainSession;
    final connInfo = context.select(
      (ConnectionBloc b) => (
        connected: b.state.isConnected,
        isAdmin: b.state.user?.admin == true,
        hasGlobalBanner: hasVisibleGlobalShellBanner(
          b.state,
          isMainSessionSection: isMainSessionSection,
        ),
      ),
    );
    final govInfo = context.select(
      (GovernanceBloc b) => (
        isLoading: b.state.isLoading,
        hasLoaded: b.state.hasLoaded,
        missingProjects: b.state.projects.isEmpty,
        missingExecutors: b.state.profiles.isEmpty,
        executorsNeedLogin: b.state.executorsNeedLogin,
      ),
    );

    final targetSection = govInfo.missingProjects
        ? NavSection.projects
        : NavSection.executors;
    final hasMissing =
        govInfo.missingProjects ||
        govInfo.missingExecutors ||
        govInfo.executorsNeedLogin;
    final visible =
        hasMissing &&
        connInfo.connected &&
        !connInfo.hasGlobalBanner &&
        section != NavSection.workbench &&
        section != NavSection.mainSession &&
        section != targetSection &&
        !hasInlineTicketOpen &&
        govInfo.hasLoaded &&
        !govInfo.isLoading &&
        !_dismissed;

    return BlocListener<GovernanceBloc, GovernanceState>(
      listenWhen: (prev, next) =>
          _dismissed &&
          next.hasLoaded &&
          next.projects.isNotEmpty &&
          next.executorsReady,
      listener: (_, _) {
        if (mounted && _dismissed) {
          setState(() => _dismissed = false);
        }
      },
      child: visible
          ? WorkspaceReadinessBanner(
              missingProjects: govInfo.missingProjects,
              missingExecutors: govInfo.missingExecutors,
              executorsNeedLogin: govInfo.executorsNeedLogin,
              isAdmin: connInfo.isAdmin,
              onOpenSetup: () async {
                final cubit = context.read<ShellLayoutCubit>();
                if (cubit.state.section != targetSection) {
                  final proceed =
                      await confirmDiscardBeforeGovernanceNavigation(context);
                  if (!proceed || !mounted || !context.mounted) return;
                }
                cubit.openSettings(targetSection);
              },
              onDismiss: () => setState(() => _dismissed = true),
            )
          : const SizedBox.shrink(),
    );
  }
}
