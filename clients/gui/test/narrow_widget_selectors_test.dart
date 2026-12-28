import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_plan_card.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_plan_notice_card.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_question_card.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_task_card.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_conversation_view.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/attention_summary.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/sidebar/left_sidebar_pane.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';

import 'support/fake_transport.dart';

TicketActivity _makeTicketActivity(int id, {String target = 'step'}) {
  return TicketActivity(
    id: id,
    assignmentId: 'A-1',
    kind: 'tool',
    text: 'Bash',
    meta: ActivityMeta(
      callId: 'call-$id',
      tool: 'Bash',
      target: '$target-$id',
      status: 'running',
    ),
    at: 1_700_000_000_000 + id * 1000,
  );
}

PlanActivityEntry _makePlanActivity(int id, {int planId = 1}) {
  return PlanActivityEntry(
    id: id,
    planId: planId,
    turnId: 'turn-$id',
    kind: 'tool',
    text: 'Working step $id',
    at: 1_700_000_000_000 + id * 1000,
  );
}

Widget _wrapWithForui(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(extensions: [AppVisualTokens.light]),
    home: FTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('TicketBoardState.ticketsById and summaryById', () {
    test('lazily memoizes ticketsById per tickets identity and summaryById returns raw summary without liveActivityMeta copies', () {
      final tickets = <TicketSummary>[
        const TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'First task',
          project: 'alpha',
          phase: TicketPhase.working,
          activityCount: 1,
        ),
        const TicketSummary(
          id: 'T-2',
          shortName: 't-2',
          title: 'Second task',
          project: 'beta',
          phase: TicketPhase.personReview,
        ),
      ];

      final liveAct = _makeTicketActivity(9);
      final s1 = TicketBoardState(tickets: tickets);
      final s2 = TicketBoardState(
        tickets: tickets,
        liveActivityMeta: {
          'T-1': TicketLiveActivityMeta(
            latestActivity: liveAct,
            activityCount: 9,
          ),
        },
      );

      expect(identical(s1.ticketsById, s2.ticketsById), isTrue);
      expect(identical(s2.summaryById('T-1'), tickets.first), isTrue);
      expect(s2.summaryById('T-1')?.activityCount, 1);
      expect(s2.summaryById(''), isNull);
      expect(s2.summaryById(null), isNull);
      expect(s2.summaryById('T-missing'), isNull);
      expect(
        () => s1.ticketsById['T-3'] = tickets.first,
        throwsUnsupportedError,
        reason: 'ticketsById cache must be unmodifiable',
      );
      expect(const TicketBoardState().ticketsById, isEmpty);

      // byId preserves effective liveActivityMeta resolution semantics.
      final hydrated = s2.byId('T-1');
      expect(hydrated, isNotNull);
      expect(hydrated!.activityCount, 9);
      expect(hydrated.latestActivity, liveAct);
      expect(identical(hydrated, tickets.first), isFalse);

      // Duplicate IDs preserve first-wins semantics (matching plansBySlug and
      // prior linear scans).
      const duplicateFirst = TicketSummary(
        id: 'T-dup',
        shortName: 'dup-1',
        title: 'First duplicate',
        phase: TicketPhase.working,
      );
      const duplicateSecond = TicketSummary(
        id: 'T-dup',
        shortName: 'dup-2',
        title: 'Second duplicate',
        phase: TicketPhase.personReview,
      );
      final dupState = TicketBoardState(
        tickets: const [duplicateFirst, duplicateSecond],
      );
      expect(identical(dupState.summaryById('T-dup'), duplicateFirst), isTrue);
    });
  });

  group('PlansState.plansBySlug and PlansBloc stability', () {
    test(
      'PlansState.plansBySlug caches O(1) lookup map per plans list identity',
      () {
        final plans = <PlanSummary>[
          const PlanSummary(
            id: 1,
            slug: 'plan-alpha',
            title: 'Alpha Plan',
            status: PlanStatus.executing,
          ),
          const PlanSummary(
            id: 2,
            slug: 'plan-beta',
            title: 'Beta Plan',
            status: PlanStatus.pendingReview,
          ),
        ];
        final s1 = PlansState(plans: plans);
        final s2 = PlansState(plans: plans, sendingMessage: true);
        expect(identical(s1.plansBySlug, s2.plansBySlug), isTrue);
        expect(s1.planBySlug('plan-alpha')?.id, 1);
        expect(s1.planBySlug('plan-beta')?.id, 2);
        expect(s1.planBySlug(''), isNull);
        expect(s1.planBySlug(null), isNull);
        expect(s1.planBySlug('missing'), isNull);
        expect(
          () => s1.plansBySlug['x'] = plans.first,
          throwsUnsupportedError,
          reason: 'plansBySlug cache must be unmodifiable',
        );
        expect(const PlansState().plansBySlug, isEmpty);
      },
    );

    test('PlansBloc preserves plans reference across unchanged polls and skips empty PlanActivityRequested emissions', () async {
      final fake = FakeTransport();
      fake.currentPlans = [
        const PlanDetailView(
          id: 1,
          slug: 'plan-alpha',
          title: 'Alpha Plan',
          status: PlanStatus.executing,
          project: 'alpha',
        ),
        const PlanDetailView(
          id: 2,
          slug: 'plan-beta',
          title: 'Beta Plan',
          status: PlanStatus.pendingReview,
          project: 'beta',
        ),
      ];
      fake.currentPlanActivities[1] = [_makePlanActivity(1, planId: 1)];

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final plansBloc = PlansBloc(
        connection: conn,
        pollInterval: const Duration(milliseconds: 25),
      );
      addTearDown(() async {
        await plansBloc.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);
      plansBloc.add(const PlansRequested());
      await plansBloc.stream.firstWhere((s) => s.hasLoaded);

      plansBloc.add(const PlanSelected(1));
      await plansBloc.stream.firstWhere(
        (s) => s.selectedPlanId == 1 && s.detail?.id == 1 && !s.loadingDetail,
      );
      // Load initial activity entry so subsequent empty/duplicate requests are no-ops.
      plansBloc.add(const PlanActivityRequested(1));
      await plansBloc.stream.firstWhere((s) => s.activitiesFor(1).length == 1);

      final baselinePlansRef = plansBloc.state.plans;
      var emittedCount = 0;
      final sub = plansBloc.stream.listen((_) => emittedCount++);
      addTearDown(sub.cancel);

      // Wait for at least two unchanged _PlansPolled ticks.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        identical(plansBloc.state.plans, baselinePlansRef),
        isTrue,
        reason: '_upsertPlanSummary must preserve plans list reference on unchanged poll',
      );
      expect(
        emittedCount,
        0,
        reason: 'unchanged _PlansPolled must not emit a new PlansState',
      );

      // Dispatch PlanActivityRequested with no new incoming entries (reset=false).
      plansBloc.add(const PlanActivityRequested(1));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        emittedCount,
        0,
        reason: '_onActivityRequested must skip emitting when incoming adds no new entries and reset is false',
      );

      // Dispatch PlanActivityRequested with reset=true when server has entries -> still works.
      fake.currentPlanActivities[1] = [];
      plansBloc.add(const PlanActivityRequested(1, reset: true));
      await plansBloc.stream.firstWhere((s) => s.activitiesFor(1).isEmpty);
      expect(plansBloc.state.activitiesFor(1), isEmpty);
    });

    test('PlansBloc._upsertPlanSummary preserves plans list reference when PlanSummary is polled as PlanDetailView with identical summary fields', () async {
      const baseSummary = PlanSummary(
        id: 1,
        slug: 'plan-alpha',
        title: 'Alpha Plan',
        summary: 'Unchanged summary',
        status: PlanStatus.executing,
        project: 'alpha',
        roles: ['dev'],
      );
      const detailSameSummary = PlanDetailView(
        id: 1,
        slug: 'plan-alpha',
        title: 'Alpha Plan',
        summary: 'Unchanged summary',
        status: PlanStatus.executing,
        project: 'alpha',
        roles: ['dev'],
        bodyMarkdown: '# Detailed markdown body',
      );
      expect(baseSummary == detailSameSummary, isFalse);
      expect(baseSummary.hasSameSummaryFields(detailSameSummary), isTrue);

      final fake = _SummaryListFakeTransport(
        summaryPlans: const [baseSummary],
        detailById: {1: detailSameSummary},
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final plansBloc = PlansBloc(
        connection: conn,
        pollInterval: const Duration(milliseconds: 25),
      );
      addTearDown(() async {
        await plansBloc.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);
      plansBloc.add(const PlansRequested());
      await plansBloc.stream.firstWhere((s) => s.hasLoaded);

      final initialPlansRef = plansBloc.state.plans;
      expect(initialPlansRef.single.runtimeType, PlanSummary);

      // Selecting the plan fetches PlanDetailView (different runtimeType,
      // identical summary fields); state.plans list identity must stay intact.
      plansBloc.add(const PlanSelected(1));
      await plansBloc.stream.firstWhere(
        (s) => s.selectedPlanId == 1 && s.detail?.id == 1 && !s.loadingDetail,
      );
      expect(
        identical(plansBloc.state.plans, initialPlansRef),
        isTrue,
        reason: 'first PlanDetailView upsert with unchanged summary fields must preserve plans list identity',
      );
    });

    test('debugAttentionSummaryComputeCount stays constant across unchanged polls and unrelated activity pushes', () async {
      debugResetAttentionSummaryCache();
      final fake = FakeTransport();
      fake.currentTickets = [
        const TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'Active task',
          project: 'alpha',
          phase: TicketPhase.working,
        ),
      ];
      fake.currentPlans = [
        const PlanDetailView(
          id: 1,
          slug: 'plan-alpha',
          title: 'Alpha Plan',
          status: PlanStatus.pendingReview,
          project: 'alpha',
        ),
      ];
      fake.currentPlanActivities[1] = [_makePlanActivity(1, planId: 1)];

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final board = TicketBoardCubit(connection: conn);
      final plansBloc = PlansBloc(
        connection: conn,
        pollInterval: const Duration(milliseconds: 25),
      );
      addTearDown(() async {
        await plansBloc.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);
      await board.refresh();
      plansBloc.add(const PlansRequested());
      await plansBloc.stream.firstWhere((s) => s.hasLoaded);
      plansBloc.add(const PlanSelected(1));
      await plansBloc.stream.firstWhere(
        (s) => s.selectedPlanId == 1 && s.detail?.id == 1 && !s.loadingDetail,
      );

      const conversation = <ConversationItemView>[];
      final first = computeAttentionSummary(
        tickets: board.state.tickets,
        plans: plansBloc.state.plans,
        conversationItems: conversation,
        deletedPlanIds: plansBloc.state.deletedPlanIds,
        pendingPlanHumanQuestionCounts:
            plansBloc.state.pendingHumanQuestionCounts,
        nowMs: 1000,
      );
      expect(first.totalCount, 1);
      expect(debugAttentionSummaryComputeCount, 1);

      // Unchanged plan polls + new plan_activity + ticket.activity pushes.
      await Future<void>.delayed(const Duration(milliseconds: 70));
      fake.currentPlanActivities[1] = [
        _makePlanActivity(1, planId: 1),
        _makePlanActivity(2, planId: 1),
      ];
      fake.emitHubChange('plan_activity', planId: 1);
      fake.emitHubChange(
        'ticket.activity',
        ticketId: 'T-1',
        activity: _makeTicketActivity(1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final second = computeAttentionSummary(
        tickets: board.state.tickets,
        plans: plansBloc.state.plans,
        conversationItems: conversation,
        deletedPlanIds: plansBloc.state.deletedPlanIds,
        pendingPlanHumanQuestionCounts:
            plansBloc.state.pendingHumanQuestionCounts,
        nowMs: 2000,
      );
      expect(identical(first, second), isTrue);
      expect(debugAttentionSummaryComputeCount, 1);
    });
  });

  group('Widget rebuild isolation for TicketBoardCubit activity pushes', () {
    testWidgets(
      'unrelated ticket.activity pushes cause zero rebuilds in InlineTaskCard, InlineQuestionCard, and RightPanelTaskDetail',
      (tester) async {
        final fake = FakeTransport();
        const taskTicket = TicketSummary(
          id: 'T-card',
          shortName: 't-card',
          title: 'Card ticket',
          project: 'alpha',
          role: 'coder',
          phase: TicketPhase.working,
        );
        const detailTicket = TicketSummary(
          id: 'T-detail',
          shortName: 't-detail',
          title: 'Detail ticket',
          project: 'alpha',
          role: 'coder',
          phase: TicketPhase.working,
        );
        const otherTicket = TicketSummary(
          id: 'T-other',
          shortName: 't-other',
          title: 'Other background ticket',
          project: 'beta',
          role: 'coder',
          phase: TicketPhase.working,
        );
        fake.currentTickets = [taskTicket, detailTicket, otherTicket];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final plansBloc = PlansBloc(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layoutCubit = ShellLayoutCubit();

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await layoutCubit.close();
          await mainSession.close();
          await detailBloc.close();
          await plansBloc.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        await board.refresh();

        const taskCardMeta = TaskCardMeta(
          ticketId: 'T-card',
          event: 'created',
          title: 'Card ticket',
          role: 'coder',
          phase: TicketPhase.working,
          summary: 'Implementing feature',
        );
        const questionCardMeta = QuestionCardMeta(
          questionId: 'q-1',
          callerKind: 'ticket',
          ticketId: 'T-card',
          title: 'Need confirmation',
          status: 'pending',
          questions: [
            QuestionItemMeta(
              id: 'item-1',
              prompt: 'Proceed with rollout?',
              options: [
                QuestionOptionMeta(key: 'yes', label: 'Yes'),
                QuestionOptionMeta(key: 'no', label: 'No'),
              ],
            ),
          ],
        );

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
            ],
            child: _wrapWithForui(
              Row(
                children: [
                  Expanded(
                    child: ListView(
                      children: const [
                        InlineTaskCard(card: taskCardMeta),
                        InlineQuestionCard(card: questionCardMeta),
                      ],
                    ),
                  ),
                  Expanded(
                    child: RightPanelTaskDetail(
                      ticket: detailTicket,
                      detail: const TicketDetailState(ticket: detailTicket),
                      session: const MainSessionState(),
                      gov: const GovernanceState(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        var taskCardRebuilds = 0;
        var questionCardRebuilds = 0;
        var rightPanelRebuilds = 0;

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          if (w is InlineTaskCard ||
              w
                  is BlocSelector<
                    TicketBoardCubit,
                    TicketBoardState,
                    TicketSummary?
                  >) {
            taskCardRebuilds++;
          }
          if (w is InlineQuestionCard) questionCardRebuilds++;
          if (w is RightPanelTaskDetail) rightPanelRebuilds++;
        };

        for (var i = 1; i <= 10; i++) {
          fake.emitHubChange(
            'ticket.activity',
            ticketId: 'T-other',
            activity: _makeTicketActivity(i, target: 'other-step-$i'),
          );
          await tester.pump();
        }

        expect(
          taskCardRebuilds,
          0,
          reason:
              'InlineTaskCard must not rebuild on unrelated ticket.activity',
        );
        expect(
          questionCardRebuilds,
          0,
          reason: 'InlineQuestionCard must not rebuild on unrelated ticket.activity',
        );
        expect(
          rightPanelRebuilds,
          0,
          reason: 'RightPanelTaskDetail must not rebuild on unrelated ticket.activity',
        );
      },
    );
  });

  group(
    'Widget rebuild isolation for PlansBloc activity and unchanged polls',
    () {
      testWidgets(
        'plan_activity and unchanged polls cause zero rebuilds in RouterConversationView, InlinePlanCard, InlinePlanNoticeCard, LeftSidebarPane, _CenterHeaderSlot',
        (tester) async {
          final fake = FakeTransport();
          fake.currentPlans = [
            const PlanDetailView(
              id: 1,
              slug: 'plan-active',
              title: 'Active Plan',
              summary: 'Executing active plan',
              status: PlanStatus.executing,
              project: 'alpha',
            ),
            const PlanDetailView(
              id: 2,
              slug: 'plan-review',
              title: 'Review Plan',
              summary: 'Needs review',
              status: PlanStatus.pendingReview,
              project: 'alpha',
            ),
          ];
          fake.currentConversation = [
            const ConversationItemView(
              id: 100,
              at: 1_700_000_000_000,
              speaker: 'router',
              author: 'router',
              role: 'router',
              text: 'Plan ready',
              planCard: PlanCardMeta(
                planId: 2,
                slug: 'plan-review',
                title: 'Review Plan',
                summary: 'Needs review',
                status: PlanStatus.pendingReview,
                stepCount: 2,
              ),
            ),
            const ConversationItemView(
              id: 101,
              at: 1_700_000_001_000,
              speaker: 'router',
              author: 'router',
              role: 'router',
              text: 'Plan notice',
              planNotice: PlanNoticeMeta(
                planId: 2,
                slug: 'plan-review',
                title: 'Review Plan',
                summary: 'Ready for acceptance',
                status: PlanStatus.pendingAcceptance,
                noticeKind: 'pending_acceptance',
              ),
            ),
          ];

          final conn = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => fake,
          );
          final layoutCubit = ShellLayoutCubit();

          tester.view.physicalSize = const Size(1440, 900);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            debugOnRebuildDirtyWidget = null;
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            conn.close();
            layoutCubit.close();
          });

          await tester.pumpWidget(
            SuperAgentGuiApp(
              connectionBloc: conn,
              layoutCubit: layoutCubit,
              plansPollInterval: const Duration(milliseconds: 50),
            ),
          );
          await tester.pump();
          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://127.0.0.1:7788',
              token: 'alice-token',
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(find.byKey(const Key('shell.leftSidebar')), findsOneWidget);
          expect(
            find.byKey(const Key('shell.centerStageHeader')),
            findsOneWidget,
          );
          expect(
            find.byWidgetPredicate(
              (w) => w.runtimeType.toString() == '_CenterHeaderSlot',
            ),
            findsOneWidget,
            reason: '_CenterHeaderSlot must be mounted so its rebuild assertion is active',
          );
          expect(find.byType(InlinePlanCard), findsOneWidget);
          expect(find.byType(InlinePlanNoticeCard), findsOneWidget);

          // Select plan 1 in PlansBloc so plan_activity events for plan 1 are processed.
          final shellContext = tester.element(find.byType(LeftSidebarPane));
          final plansBloc = shellContext.read<PlansBloc>();
          plansBloc.add(const PlanSelected(1));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          var routerConversationRebuilds = 0;
          var inlinePlanCardRebuilds = 0;
          var inlinePlanNoticeRebuilds = 0;
          var leftSidebarRebuilds = 0;
          var centerHeaderSlotRebuilds = 0;

          debugResetAttentionSummaryCache();
          debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
            final w = e.widget;
            if (w is RouterConversationView) routerConversationRebuilds++;
            if (w is InlinePlanCard ||
                (w
                        is BlocSelector<
                          PlansBloc,
                          PlansState,
                          ({PlanSummary? live, bool isDeleted, bool mutating})
                        > &&
                    e.findAncestorWidgetOfExactType<InlinePlanCard>() !=
                        null)) {
              inlinePlanCardRebuilds++;
            }
            if (w is InlinePlanNoticeCard ||
                (w
                        is BlocSelector<
                          PlansBloc,
                          PlansState,
                          ({PlanSummary? live, bool isDeleted, bool mutating})
                        > &&
                    e.findAncestorWidgetOfExactType<InlinePlanNoticeCard>() !=
                        null)) {
              inlinePlanNoticeRebuilds++;
            }
            if (w is LeftSidebarPane) leftSidebarRebuilds++;
            if (w.runtimeType.toString() == '_CenterHeaderSlot') {
              centerHeaderSlotRebuilds++;
            }
          };

          // Emit plan_activity updates for plan 1.
          for (var i = 1; i <= 5; i++) {
            fake.currentPlanActivities[1] = [
              for (var k = 1; k <= i; k++) _makePlanActivity(k, planId: 1),
            ];
            fake.emitHubChange('plan_activity', planId: 1);
            await tester.pump();
            await tester.pump();
          }

          // Also trigger an empty PlanActivityRequested (no new entries) and
          // unchanged _PlansPolled ticks.
          plansBloc.add(const PlanActivityRequested(1));
          await tester.pump();
          final detailCallsBeforePoll = fake.calls
              .where((c) => c.startsWith('plans/detail'))
              .length;
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
          final detailCallsAfterPoll = fake.calls
              .where((c) => c.startsWith('plans/detail'))
              .length;
          expect(
            detailCallsAfterPoll,
            greaterThan(detailCallsBeforePoll),
            reason: 'expected at least one _PlansPolled tick to run',
          );

          expect(routerConversationRebuilds, 0);
          expect(inlinePlanCardRebuilds, 0);
          expect(inlinePlanNoticeRebuilds, 0);
          expect(leftSidebarRebuilds, 0);
          expect(centerHeaderSlotRebuilds, 0);
          expect(debugAttentionSummaryComputeCount, 0);
        },
      );

      testWidgets(
        'plan_activity causes zero rebuilds in _CompactBottomNav on compact shell',
        (tester) async {
          final fake = FakeTransport();
          fake.currentPlans = [
            const PlanDetailView(
              id: 1,
              slug: 'plan-active',
              title: 'Active Plan',
              status: PlanStatus.executing,
              project: 'alpha',
            ),
          ];

          final conn = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => fake,
          );
          final layoutCubit = ShellLayoutCubit();

          tester.view.physicalSize = const Size(480, 840);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            debugOnRebuildDirtyWidget = null;
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            conn.close();
            layoutCubit.close();
          });

          await tester.pumpWidget(
            SuperAgentGuiApp(
              connectionBloc: conn,
              layoutCubit: layoutCubit,
              plansPollInterval: const Duration(milliseconds: 50),
            ),
          );
          await tester.pump();
          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://127.0.0.1:7788',
              token: 'alice-token',
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            find.byKey(const Key('shell.bottomNavigationBar')),
            findsOneWidget,
          );
          expect(
            find.byWidgetPredicate(
              (w) => w.runtimeType.toString() == '_CompactBottomNav',
            ),
            findsOneWidget,
            reason: '_CompactBottomNav must be mounted so its rebuild assertion is active',
          );

          final navContext = tester.element(
            find.byKey(const Key('shell.bottomNavigationBar')),
          );
          final plansBloc = navContext.read<PlansBloc>();
          plansBloc.add(const PlanSelected(1));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          var compactBottomNavRebuilds = 0;
          debugResetAttentionSummaryCache();
          debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
            if (e.widget.runtimeType.toString() == '_CompactBottomNav') {
              compactBottomNavRebuilds++;
            }
          };

          for (var i = 1; i <= 5; i++) {
            fake.currentPlanActivities[1] = [
              for (var k = 1; k <= i; k++) _makePlanActivity(k, planId: 1),
            ];
            fake.emitHubChange('plan_activity', planId: 1);
            await tester.pump();
            await tester.pump();
          }
          final detailCallsBeforePoll = fake.calls
              .where((c) => c.startsWith('plans/detail'))
              .length;
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
          expect(
            fake.calls.where((c) => c.startsWith('plans/detail')).length,
            greaterThan(detailCallsBeforePoll),
            reason: 'expected at least one _PlansPolled tick to run',
          );

          expect(compactBottomNavRebuilds, 0);
          expect(debugAttentionSummaryComputeCount, 0);
        },
      );
    },
  );
}

class _SummaryListFakeTransport extends FakeTransport {
  final List<PlanSummary> summaryPlans;
  final Map<int, PlanDetailView> detailById;

  _SummaryListFakeTransport({
    required this.summaryPlans,
    required this.detailById,
  });

  @override
  Future<List<PlanSummary>> plans({
    String? status,
    String? project,
    bool includeArchived = false,
  }) async {
    calls.add('plans');
    return summaryPlans;
  }

  @override
  Future<PlanDetailView> planDetail(Object planRef) async {
    calls.add('plans/detail/$planRef');
    if (planRef is int && detailById.containsKey(planRef)) {
      return detailById[planRef]!;
    }
    return super.planDetail(planRef);
  }
}
