import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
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
import 'package:superagent_gui/features/file_browser/ui/file_browser_tab.dart';
import 'package:superagent_gui/features/git_diff/ui/git_diff_tab.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_conversation_view.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/attention_summary.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/center_stage_pane.dart';
import 'package:superagent_gui/features/shell/ui/dock/right_dock_pane.dart';
import 'package:superagent_gui/features/shell/ui/sidebar/left_sidebar_pane.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/deliverables_library_view.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/ticket_inspector_pane.dart';

import 'support/fake_transport.dart';

class _MutableConnectionBloc extends ConnectionBloc {
  _MutableConnectionBloc({required super.clientFactory});

  void emitState(HubConnectionState next) => emit(next);
}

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
    home: AppTheme(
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
            find.byWidgetPredicate(
              (w) => w.runtimeType.toString() == '_CenterHeaderSlot',
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.centerStageHeader')),
            findsOneWidget,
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
          var scopedHeaderRebuilds = 0;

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
              scopedHeaderRebuilds++;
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
          expect(scopedHeaderRebuilds, 0);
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

  group('RightDockPane narrow selector rebuild isolation', () {
    testWidgets(
      'unrelated layout drags, health checks, governance cron/hook updates, context snapshots, and main session updates cause zero rebuilds in mounted dock tabs',
      (tester) async {
        final fake = FakeTransport();
        const ticket = TicketSummary(
          id: 'T-dock-1',
          shortName: 't-dock-1',
          title: 'Dock selector ticket',
          project: 'alpha',
          role: 'coder',
          phase: TicketPhase.working,
        );
        fake.currentTickets = [ticket];
        fake.currentProjects = const [
          ProjectView(name: 'alpha', kind: 'local', path: '/repo/alpha'),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final plansBloc = PlansBloc(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await dockCubit.close();
          await layoutCubit.close();
          await mainSession.close();
          await detailBloc.close();
          await plansBloc.close();
          await board.close();
          await gov.close();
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

        // Open ticket, files, and diff tabs simultaneously in RightDockPane.
        detailBloc.add(const TicketPanelOpened('T-dock-1'));
        await detailBloc.stream.firstWhere((s) => s.ticket?.id == 'T-dock-1');
        dockCubit.openTicketTab('T-dock-1');
        dockCubit.openFilesTab(rootPath: '/repo/alpha', projectName: 'alpha');
        dockCubit.openDiffTab(rootPath: '/repo/alpha', projectName: 'alpha');
        // Select execution tab on ticket inspector so MainSessionBloc updates
        // must not rebuild TicketInspectorPane.
        layoutCubit.selectInspectorTab(InspectorTab.execution);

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
              BlocProvider<GovernanceBloc>.value(value: gov),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
            ],
            child: _wrapWithForui(
              const SizedBox(
                width: 600,
                height: 800,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byType(FileBrowserTab, skipOffstage: false),
          findsOneWidget,
        );
        expect(find.byType(GitDiffTab, skipOffstage: false), findsOneWidget);
        expect(
          find.byType(TicketInspectorPane, skipOffstage: false),
          findsOneWidget,
        );

        var fileBrowserRebuilds = 0;
        var gitDiffRebuilds = 0;
        var ticketInspectorRebuilds = 0;

        final filesTabId = dockCubit.state.tabs
            .firstWhere((t) => t.kind == RightPanelTabKind.files)
            .id;
        final diffTabId = dockCubit.state.tabs
            .firstWhere((t) => t.kind == RightPanelTabKind.diff)
            .id;

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          if (w is FileBrowserTab) {
            fileBrowserRebuilds++;
          } else if (w is GitDiffTab) {
            gitDiffRebuilds++;
          } else if (w is TicketInspectorPane ||
              w.runtimeType.toString() == '_TicketDockTab') {
            ticketInspectorRebuilds++;
          } else if (w is Builder) {
            final keyed = e.findAncestorWidgetOfExactType<KeyedSubtree>();
            if (keyed?.key == ValueKey(filesTabId)) {
              fileBrowserRebuilds++;
            } else if (keyed?.key == ValueKey(diffTabId)) {
              gitDiffRebuilds++;
            }
          }
        };

        // 1. Pane divider drags changing only rightInspectorWidth / leftSidebarWidth.
        layoutCubit.setRightInspectorWidth(480, persist: false);
        layoutCubit.setRightInspectorWidth(520, persist: false);
        layoutCubit.setLeftSidebarWidth(290, persist: false);
        layoutCubit.setLeftSidebarWidth(310, persist: false);
        await tester.pump();
        await tester.pump();

        expect(
          fileBrowserRebuilds,
          0,
          reason: 'FileBrowserTab must not rebuild on pane width drags',
        );
        expect(
          gitDiffRebuilds,
          0,
          reason: 'GitDiffTab must not rebuild on pane width drags',
        );
        expect(
          ticketInspectorRebuilds,
          0,
          reason: 'TicketInspectorPane must not rebuild on pane width drags',
        );

        // 2. ConnectionBloc health-check update leaving user?.admin unchanged.
        fake.currentStatus = const HubStatus(code: 1, items: []);
        conn.add(const ConnectionHealthCheckTicked());
        await conn.stream.firstWhere((s) => s.hubStatus?.code == 1);
        await tester.pump();

        expect(
          fileBrowserRebuilds,
          0,
          reason:
              'FileBrowserTab must not rebuild on ConnectionBloc health check',
        );
        expect(gitDiffRebuilds, 0);
        expect(ticketInspectorRebuilds, 0);

        // 3. Unrelated GovernanceBloc cron / hook emissions.
        fake.currentCronJobs = const [
          CronJobView(
            job: 'nightly',
            cron: '0 0 * * *',
            prompt: 'check',
            enabled: true,
          ),
        ];
        gov.add(const GovernanceCronReloadRequested());
        await gov.stream.firstWhere((s) => s.cronJobs.isNotEmpty);
        await tester.pump();

        fake.currentHookRuns = const [
          HookRunView(
            id: 'run-1',
            hookId: 'hook-1',
            hookName: 'Notify',
            sourceScope: 'global',
            event: 'ticket.created',
            entityId: 'T-dock-1',
            command: 'echo ok',
            cwd: '/repo/alpha',
            status: 'ok',
            createdAt: 1_700_000_000_000,
          ),
        ];
        gov.add(const GovernanceHookRunsRequested());
        await gov.stream.firstWhere((s) => s.hookRuns.isNotEmpty);
        await tester.pump();

        expect(
          fileBrowserRebuilds,
          0,
          reason: 'FileBrowserTab must not rebuild on unrelated GovernanceBloc emissions',
        );
        expect(
          gitDiffRebuilds,
          0,
          reason: 'GitDiffTab must not rebuild on unrelated GovernanceBloc emissions',
        );
        expect(
          ticketInspectorRebuilds,
          0,
          reason: 'TicketInspectorPane must not rebuild on unrelated GovernanceBloc emissions',
        );

        // 4. MainSessionBloc updates while InspectorTab.execution is active.
        fake.currentConversation = const [
          ConversationItemView(
            id: 501,
            at: 1_700_000_001_000,
            speaker: 'router',
            author: 'router',
            role: 'router',
            text: 'Background router message',
          ),
        ];
        mainSession.add(const MainSessionPolled());
        await mainSession.stream.firstWhere(
          (s) => s.conversationItems.any((item) => item.id == 501),
        );
        await tester.pump();

        expect(
          ticketInspectorRebuilds,
          0,
          reason: 'TicketInspectorPane must not rebuild on MainSessionBloc updates when viewing execution tab',
        );
        expect(fileBrowserRebuilds, 0);
        expect(gitDiffRebuilds, 0);

        // 5. TicketDetailBloc contextSnapshot update (used only by ActiveContextDockTab).
        detailBloc.add(const TicketContextRequested(target: 'main'));
        await detailBloc.stream.firstWhere(
          (s) => s.contextTarget == 'main' && s.contextSnapshot != null,
        );
        await tester.pump();

        // 5b. TicketDetailBloc global deliverables & search updates.
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 901,
            ticketId: 'T-other',
            assignmentId: 'A-901',
            status: 'done',
            kind: 'report',
            title: 'Global report',
            at: 1_700_000_000_000,
          ),
        ];
        detailBloc.add(const GlobalDeliverablesRequested());
        await detailBloc.stream.firstWhere(
          (s) => s.globalDeliverables.isNotEmpty,
        );
        detailBloc.add(const DeliverableSearchChanged(query: 'report'));
        await detailBloc.stream.firstWhere(
          (s) => s.deliverableSearchQuery == 'report',
        );
        detailBloc.add(const DeliverableSearchCleared());
        await detailBloc.stream.firstWhere(
          (s) =>
              s.deliverableSearchQuery == null ||
              s.deliverableSearchQuery!.isEmpty,
        );
        await tester.pump();

        expect(
          ticketInspectorRebuilds,
          0,
          reason: 'TicketInspectorPane must not rebuild on TicketDetailBloc contextSnapshot or global deliverable/search updates',
        );

        // 6. Positive propagation: monoFontSize change propagates to all 3 tabs.
        layoutCubit.setMonoFontSize(16);
        await tester.pump();
        await tester.pump();

        expect(fileBrowserRebuilds, greaterThan(0));
        expect(gitDiffRebuilds, greaterThan(0));
        expect(ticketInspectorRebuilds, greaterThan(0));
        expect(
          tester
              .widget<FileBrowserTab>(
                find.byType(FileBrowserTab, skipOffstage: false),
              )
              .monoFontSize,
          16,
        );
        expect(
          tester
              .widget<GitDiffTab>(find.byType(GitDiffTab, skipOffstage: false))
              .monoFontSize,
          16,
        );
        expect(
          tester
              .widget<TicketInspectorPane>(
                find.byType(TicketInspectorPane, skipOffstage: false),
              )
              .monoFontSize,
          16,
        );
      },
    );

    testWidgets(
      'RightPanelTaskDetail subscribes directly to MainSessionBloc without rebuilding TicketInspectorPane',
      (tester) async {
        final fake = FakeTransport();
        const ticket = TicketSummary(
          id: 'T-dock-2',
          shortName: 't-dock-2',
          title: 'Tasks tab ticket',
          project: 'alpha',
          role: 'coder',
          phase: TicketPhase.working,
        );
        fake.currentTickets = [ticket];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final plansBloc = PlansBloc(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await dockCubit.close();
          await layoutCubit.close();
          await mainSession.close();
          await detailBloc.close();
          await plansBloc.close();
          await board.close();
          await gov.close();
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

        detailBloc.add(const TicketPanelOpened('T-dock-2'));
        await detailBloc.stream.firstWhere((s) => s.ticket?.id == 'T-dock-2');
        dockCubit.openTicketTab('T-dock-2');
        layoutCubit.selectInspectorTab(InspectorTab.tasks);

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
              BlocProvider<GovernanceBloc>.value(value: gov),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
            ],
            child: _wrapWithForui(
              const SizedBox(
                width: 600,
                height: 800,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(TicketInspectorPane), findsOneWidget);
        expect(find.byType(RightPanelTaskDetail), findsOneWidget);

        var ticketInspectorRebuilds = 0;
        var rightPanelTaskDetailRebuilds = 0;

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          if (w is TicketInspectorPane ||
              w.runtimeType.toString() == '_TicketDockTab') {
            ticketInspectorRebuilds++;
          }
          if (w is RightPanelTaskDetail) rightPanelTaskDetailRebuilds++;
        };

        // MainSessionBloc conversation update should rebuild RightPanelTaskDetail
        // directly, with zero rebuilds of TicketInspectorPane.
        fake.currentConversation = const [
          ConversationItemView(
            id: 601,
            at: 1_700_000_002_000,
            speaker: 'router',
            author: 'router',
            role: 'router',
            text: 'Update for tasks tab',
          ),
        ];
        mainSession.add(const MainSessionPolled());
        await mainSession.stream.firstWhere(
          (s) => s.conversationItems.any((item) => item.id == 601),
        );
        await tester.pump();

        expect(
          ticketInspectorRebuilds,
          0,
          reason: 'TicketInspectorPane must not subscribe to MainSessionBloc even on tasks tab',
        );
        expect(
          rightPanelTaskDetailRebuilds,
          greaterThan(0),
          reason: 'RightPanelTaskDetail must receive MainSessionBloc conversationItems updates directly',
        );

        // MainSessionBloc sending + failedDraftNonce transitions also rebuild
        // RightPanelTaskDetail without rebuilding TicketInspectorPane.
        rightPanelTaskDetailRebuilds = 0;
        fake.replyError = Exception('temporary network error');
        mainSession.add(
          const MainSessionReplySubmitted(
            ticketId: 'T-dock-2',
            text: 'Draft that fails',
            draftText: 'Draft that fails',
          ),
        );
        await mainSession.stream.firstWhere(
          (s) => !s.sending && s.failedDraftNonce > 0,
        );
        await tester.pump();

        expect(
          ticketInspectorRebuilds,
          0,
          reason: 'TicketInspectorPane must not rebuild on MainSessionBloc sending/failedDraftNonce updates',
        );
        expect(
          rightPanelTaskDetailRebuilds,
          greaterThan(0),
          reason: 'RightPanelTaskDetail must receive MainSessionBloc sending and failedDraftNonce updates',
        );
      },
    );

    testWidgets(
      'FileBrowserTab updates isLoopbackHub reactively when hubUrl switches between loopback and remote with user?.admin unchanged',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: false),
        );
        fake.currentProjects = const [
          ProjectView(name: 'alpha', kind: 'local', path: '/repo/alpha'),
        ];

        final conn = _MutableConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final plansBloc = PlansBloc(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await dockCubit.close();
          await layoutCubit.close();
          await mainSession.close();
          await detailBloc.close();
          await plansBloc.close();
          await board.close();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        dockCubit.openFilesTab(rootPath: '/repo/alpha', projectName: 'alpha');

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
              BlocProvider<GovernanceBloc>.value(value: gov),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
            ],
            child: _wrapWithForui(
              const SizedBox(
                width: 600,
                height: 800,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final initialTab = tester.widget<FileBrowserTab>(
          find.byType(FileBrowserTab),
        );
        expect(initialTab.isAdmin, isFalse);
        expect(initialTab.isLoopbackHub, isTrue);

        var fileBrowserRebuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is FileBrowserTab) {
            fileBrowserRebuilds++;
          }
        };

        // Switch to a remote Hub while keeping user?.admin == false unchanged.
        conn.emitState(conn.state.copyWith(hubUrl: 'https://hub.example.com'));
        await tester.pump();
        await tester.pump();

        final remoteTab = tester.widget<FileBrowserTab>(
          find.byType(FileBrowserTab),
        );
        expect(fileBrowserRebuilds, greaterThan(0));
        expect(remoteTab.isAdmin, isFalse);
        expect(remoteTab.isLoopbackHub, isFalse);

        // Health checks on the remote Hub still must not rebuild FileBrowserTab.
        fileBrowserRebuilds = 0;
        fake.currentStatus = const HubStatus(code: 2, items: []);
        conn.add(const ConnectionHealthCheckTicked());
        await conn.stream.firstWhere((s) => s.hubStatus?.code == 2);
        await tester.pump();
        expect(fileBrowserRebuilds, 0);

        // Switch back to a loopback Hub while keeping user?.admin == false unchanged.
        conn.emitState(conn.state.copyWith(hubUrl: 'http://localhost:7788'));
        await tester.pump();
        await tester.pump();

        final loopbackAgainTab = tester.widget<FileBrowserTab>(
          find.byType(FileBrowserTab),
        );
        expect(fileBrowserRebuilds, greaterThan(0));
        expect(loopbackAgainTab.isAdmin, isFalse);
        expect(loopbackAgainTab.isLoopbackHub, isTrue);
      },
    );

    testWidgets(
      'positive propagation updates isAdmin, projects, roles, watches, and wakeups across mounted dock tabs',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: false),
        );
        const ticket = TicketSummary(
          id: 'T-prop-1',
          shortName: 't-prop-1',
          title: 'Propagation ticket',
          project: 'alpha',
          role: 'coder',
          phase: TicketPhase.working,
        );
        fake.currentTickets = [ticket];
        fake.currentProjects = const [
          ProjectView(name: 'alpha', kind: 'local', path: '/repo/alpha'),
        ];

        final conn = _MutableConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final plansBloc = PlansBloc(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);

        addTearDown(() async {
          await dockCubit.close();
          await layoutCubit.close();
          await mainSession.close();
          await detailBloc.close();
          await plansBloc.close();
          await board.close();
          await gov.close();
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

        detailBloc.add(const TicketPanelOpened('T-prop-1'));
        await detailBloc.stream.firstWhere((s) => s.ticket?.id == 'T-prop-1');
        dockCubit.openTicketTab('T-prop-1');
        dockCubit.openFilesTab(rootPath: '/repo/alpha', projectName: 'alpha');
        dockCubit.openDiffTab(rootPath: '/repo/alpha', projectName: 'alpha');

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
              BlocProvider<GovernanceBloc>.value(value: gov),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
            ],
            child: _wrapWithForui(
              const SizedBox(
                width: 600,
                height: 800,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // 1. isAdmin change propagates to FileBrowserTab and TicketInspectorPane.
        expect(
          tester
              .widget<FileBrowserTab>(
                find.byType(FileBrowserTab, skipOffstage: false),
              )
              .isAdmin,
          isFalse,
        );
        expect(
          tester
              .widget<TicketInspectorPane>(
                find.byType(TicketInspectorPane, skipOffstage: false),
              )
              .isAdmin,
          isFalse,
        );

        conn.emitState(
          conn.state.copyWith(user: const HubUser(login: 'alice', admin: true)),
        );
        await tester.pump();
        await tester.pump();

        expect(
          tester
              .widget<FileBrowserTab>(
                find.byType(FileBrowserTab, skipOffstage: false),
              )
              .isAdmin,
          isTrue,
        );
        expect(
          tester
              .widget<TicketInspectorPane>(
                find.byType(TicketInspectorPane, skipOffstage: false),
              )
              .isAdmin,
          isTrue,
        );

        // 2. projects update propagates to FileBrowserTab, GitDiffTab, and TicketInspectorPane.
        gov.add(
          const GovernanceProjectSaved(
            project: ProjectView(
              name: 'beta',
              kind: 'local',
              path: '/repo/beta',
            ),
          ),
        );
        await gov.stream.firstWhere(
          (s) => s.projects.any((p) => p.name == 'beta'),
        );
        await tester.pump();

        expect(
          tester
              .widget<FileBrowserTab>(
                find.byType(FileBrowserTab, skipOffstage: false),
              )
              .projects
              .any((p) => p.name == 'beta'),
          isTrue,
        );
        expect(
          tester
              .widget<GitDiffTab>(find.byType(GitDiffTab, skipOffstage: false))
              .projects
              .any((p) => p.name == 'beta'),
          isTrue,
        );
        expect(
          tester
              .widget<TicketInspectorPane>(
                find.byType(TicketInspectorPane, skipOffstage: false),
              )
              .gov
              .projects
              .any((p) => p.name == 'beta'),
          isTrue,
        );

        // 3. roles update propagates to TicketInspectorPane.
        gov.add(
          const GovernanceRoleSaved(
            role: RoleView(
              name: 'reviewer',
              prompt: 'Review code carefully.',
              providerKind: 'anthropic',
              providerName: 'anthropic',
              modelId: 'claude-sonnet-4-5',
              collaboration: 'solo',
            ),
          ),
        );
        await gov.stream.firstWhere(
          (s) => s.roles.any((r) => r.name == 'reviewer'),
        );
        await tester.pump();

        expect(
          tester
              .widget<TicketInspectorPane>(
                find.byType(TicketInspectorPane, skipOffstage: false),
              )
              .gov
              .roles
              .any((r) => r.name == 'reviewer'),
          isTrue,
        );

        // 4. watches and wakeups updates propagate to TicketInspectorPane.
        fake.currentWatches = const [
          ExternalWatchView(
            id: 'watch-1',
            ownerKind: 'ticket',
            ownerId: 'T-prop-1',
            integrationId: 'github',
            mode: 'mcp_poll',
            label: 'PR checks',
          ),
        ];
        fake.currentWakeups = const [
          ScheduledWakeupView(
            id: 'wake-1',
            ownerKind: 'ticket',
            ownerId: 'T-prop-1',
            wakeKey: 'followup',
            about: 'Check deploy',
            wakeAt: 1_700_000_060_000,
          ),
        ];
        gov.add(const GovernanceWatchesReloadRequested());
        await gov.stream.firstWhere(
          (s) => s.watches.isNotEmpty && s.wakeups.isNotEmpty,
        );
        await tester.pump();

        final inspectorGov = tester
            .widget<TicketInspectorPane>(
              find.byType(TicketInspectorPane, skipOffstage: false),
            )
            .gov;
        expect(inspectorGov.watches.any((w) => w.id == 'watch-1'), isTrue);
        expect(inspectorGov.wakeups.any((w) => w.id == 'wake-1'), isTrue);
      },
    );
  });

  group('CenterStagePane artifacts stage selectors & DeliverablesLibraryView memoization', () {
    testWidgets(
      'unrelated TicketDetailBloc and GovernanceBloc emissions cause zero rebuilds in DeliverablesLibraryView while relevant updates propagate',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(name: 'alpha', kind: 'local', path: '/repo/alpha'),
          ],
          initialRoles: const [
            RoleView(
              name: 'coder',
              avatar: '🤖',
              prompt: 'Write clean code.',
              providerKind: 'anthropic',
              providerName: 'anthropic',
              modelId: 'claude-sonnet-4-5',
              collaboration: 'solo',
            ),
          ],
        );
        const ticket = TicketSummary(
          id: 'T-art-1',
          shortName: 't-art-1',
          title: 'Active streaming ticket',
          project: 'alpha',
          role: 'coder',
          phase: TicketPhase.working,
        );
        fake.currentTickets = [ticket];
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 301,
            ticketId: 'T-art-1',
            ticketTitle: 'Active streaming ticket',
            assignmentId: 'A-301',
            role: 'coder',
            project: 'alpha',
            status: 'ready',
            kind: 'report',
            curated: true,
            title: 'Initial Architecture Report',
            body: 'Initial report body.',
            at: 1_700_000_000_000,
          ),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final plansBloc = PlansBloc(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await dockCubit.close();
          await layoutCubit.close();
          await mainSession.close();
          await detailBloc.close();
          await plansBloc.close();
          await board.close();
          await insights.close();
          await gov.close();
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
        if (!gov.state.roles.any((r) => r.name == 'coder')) {
          await gov.stream.firstWhere(
            (s) => s.roles.any((r) => r.name == 'coder'),
          );
        }
        detailBloc.add(const GlobalDeliverablesRequested());
        if (!detailBloc.state.globalDeliverablesLoaded ||
            detailBloc.state.globalDeliverables.isEmpty) {
          await detailBloc.stream.firstWhere(
            (s) =>
                s.globalDeliverablesLoaded && s.globalDeliverables.isNotEmpty,
          );
        }
        layoutCubit.selectSection(NavSection.artifacts);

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
              BlocProvider<GovernanceBloc>.value(value: gov),
              BlocProvider<InsightsBloc>.value(value: insights),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
            ],
            child: _wrapWithForui(
              const CenterStagePane(sizeClass: WindowSizeClass.expanded),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DeliverablesLibraryView), findsOneWidget);
        expect(find.text('Initial Architecture Report'), findsOneWidget);

        var deliverablesViewRebuilds = 0;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          if (element.widget is DeliverablesLibraryView) {
            deliverablesViewRebuilds++;
          }
        };
        debugResetDeliverablesMemoCounters();

        // 1. Unrelated TicketDetailBloc updates: open ticket, activity, trace, context snapshot.
        detailBloc.add(const TicketPanelOpened('T-art-1'));
        await detailBloc.stream.firstWhere((s) => s.openTicketId == 'T-art-1');
        await tester.pump();

        fake.emitHubChange(
          'ticket.activity',
          ticketId: 'T-art-1',
          activity: _makeTicketActivity(401),
        );
        await detailBloc.stream.firstWhere(
          (s) => s.activity.any((a) => a.id == 401),
        );
        await tester.pump();

        detailBloc.add(const TicketContextRequested(target: 'main'));
        await detailBloc.stream.firstWhere(
          (s) => s.contextTarget == 'main' && s.contextSnapshot != null,
        );
        await tester.pump();

        expect(
          deliverablesViewRebuilds,
          0,
          reason: 'DeliverablesLibraryView must not rebuild on unrelated TicketDetailBloc emissions (open ticket, activity, context snapshot)',
        );
        expect(debugDeliverablesProjectMapComputeCount, 0);
        expect(debugDeliverablesSearchMergeComputeCount, 0);
        expect(debugDeliverablesKindCountsComputeCount, 0);
        expect(debugDeliverablesFilterComputeCount, 0);

        // 2. Unrelated GovernanceBloc updates: projects, hook runs, watches/wakeups.
        gov.add(
          const GovernanceProjectSaved(
            project: ProjectView(
              name: 'gamma',
              kind: 'local',
              path: '/repo/gamma',
            ),
          ),
        );
        await gov.stream.firstWhere(
          (s) => s.projects.any((p) => p.name == 'gamma'),
        );
        await tester.pump();

        fake.currentCronJobs = const [
          CronJobView(
            job: 'nightly-audit',
            cron: '0 0 * * *',
            prompt: 'audit',
            enabled: true,
          ),
        ];
        gov.add(const GovernanceCronReloadRequested());
        await gov.stream.firstWhere((s) => s.cronJobs.isNotEmpty);
        await tester.pump();

        fake.currentHookRuns = const [
          HookRunView(
            id: 'hr-art-1',
            hookId: 'hook-1',
            hookName: 'pre-check',
            sourceScope: 'global',
            event: 'ticket.created',
            entityId: 'T-art-1',
            command: 'echo ok',
            cwd: '/repo/alpha',
            status: 'ok',
            createdAt: 1_700_000_000_000,
          ),
        ];
        gov.add(const GovernanceHookRunsRequested());
        await gov.stream.firstWhere((s) => s.hookRuns.isNotEmpty);
        await tester.pump();

        fake.currentWatches = const [
          ExternalWatchView(
            id: 'watch-art-1',
            ownerKind: 'ticket',
            ownerId: 'T-art-1',
            integrationId: 'github',
            mode: 'mcp_poll',
            label: 'CI checks',
          ),
        ];
        gov.add(const GovernanceWatchesReloadRequested());
        await gov.stream.firstWhere((s) => s.watches.isNotEmpty);
        await tester.pump();

        expect(
          deliverablesViewRebuilds,
          0,
          reason: 'DeliverablesLibraryView must not rebuild on unrelated GovernanceBloc emissions (projects, hookRuns, watches)',
        );
        expect(debugDeliverablesProjectMapComputeCount, 0);
        expect(debugDeliverablesSearchMergeComputeCount, 0);
        expect(debugDeliverablesKindCountsComputeCount, 0);
        expect(debugDeliverablesFilterComputeCount, 0);

        // 3. Positive propagation: globalDeliverables update rebuilds and renders new row.
        fake.currentDeliverables = [
          ...fake.currentDeliverables,
          const DeliverableView(
            reportId: 302,
            ticketId: 'T-art-1',
            ticketTitle: 'Active streaming ticket',
            assignmentId: 'A-302',
            role: 'coder',
            project: 'alpha',
            status: 'ready',
            kind: 'document',
            title: 'Updated Security Audit',
            body: 'Contains secret-body-token for remote search.',
            at: 1_700_000_005_000,
          ),
        ];
        detailBloc.add(const GlobalDeliverablesRequested());
        await detailBloc.stream.firstWhere(
          (s) => s.globalDeliverables.any(
            (d) => d.title == 'Updated Security Audit',
          ),
        );
        await tester.pump();

        expect(deliverablesViewRebuilds, greaterThan(0));
        expect(find.text('Updated Security Audit'), findsOneWidget);

        // 4. Positive propagation: deliverableSearchResults update rebuilds and renders remote body match.
        deliverablesViewRebuilds = 0;
        await tester.enterText(
          find.byKey(const Key('shell.rightPanel.artifactsSearch')),
          'secret-body-token',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        if (detailBloc.state.deliverableSearchQuery != 'secret-body-token' ||
            detailBloc.state.searchingDeliverables ||
            detailBloc.state.deliverableSearchResults.isEmpty) {
          await detailBloc.stream.firstWhere(
            (s) =>
                s.deliverableSearchQuery == 'secret-body-token' &&
                !s.searchingDeliverables &&
                s.deliverableSearchResults.isNotEmpty,
          );
        }
        await tester.pump();

        expect(deliverablesViewRebuilds, greaterThan(0));
        expect(find.text('Updated Security Audit'), findsOneWidget);

        // 5. Positive propagation: GovernanceState.roles update rebuilds DeliverablesLibraryView
        //    and updates avatarForRole WITHOUT recomputing memoized maps/matches/counts.
        deliverablesViewRebuilds = 0;
        debugResetDeliverablesMemoCounters();
        gov.add(
          const GovernanceRoleSaved(
            role: RoleView(
              name: 'coder',
              avatar: '🦊',
              prompt: 'Write clean code.',
              providerKind: 'anthropic',
              providerName: 'anthropic',
              modelId: 'claude-sonnet-4-5',
              collaboration: 'solo',
            ),
          ),
        );
        await gov.stream.firstWhere(
          (s) => s.roles.any((r) => r.name == 'coder' && r.avatar == '🦊'),
        );
        await tester.pump();

        expect(deliverablesViewRebuilds, greaterThan(0));
        expect(
          tester
              .widget<DeliverablesLibraryView>(
                find.byType(DeliverablesLibraryView),
              )
              .avatarForRole
              ?.call('coder'),
          '🦊',
        );
        expect(
          debugDeliverablesProjectMapComputeCount,
          0,
          reason: 'Role avatar update must not re-run buildTicketProjectMap when tickets are unchanged',
        );
        expect(
          debugDeliverablesSearchMergeComputeCount,
          0,
          reason: 'Role avatar update must not re-run mergeArtifactSearchMatches when search inputs are unchanged',
        );
        expect(debugDeliverablesKindCountsComputeCount, 0);
        expect(debugDeliverablesFilterComputeCount, 0);
      },
    );

    testWidgets(
      'DeliverablesLibraryView memoizes project map, search matches, and kind counts across unchanged rebuilds and kind-filter switches',
      (tester) async {
        const tickets = [
          TicketSummary(
            id: 'T-m-1',
            shortName: 't-m-1',
            title: 'Memo ticket',
            project: 'alpha',
            phase: TicketPhase.working,
          ),
        ];
        const deliverables = [
          DeliverableView(
            reportId: 1,
            ticketId: 'T-m-1',
            assignmentId: 'A-1',
            status: 'ready',
            kind: 'report',
            curated: true,
            title: 'Curated Report',
            at: 1_700_000_001_000,
          ),
          DeliverableView(
            reportId: 2,
            ticketId: 'T-m-1',
            assignmentId: 'A-2',
            status: 'ready',
            kind: 'file',
            title: 'Diff Patch',
            files: ['lib/main.dart'],
            at: 1_700_000_002_000,
          ),
          DeliverableView(
            reportId: 3,
            ticketId: 'T-m-1',
            assignmentId: 'A-3',
            status: 'ready',
            kind: 'pr',
            pr: 'https://github.com/acme/app/pull/42',
            title: 'Feature PR',
            at: 1_700_000_003_000,
          ),
        ];
        const boardState = TicketBoardState(tickets: tickets);
        const detailState = TicketDetailState(
          globalDeliverables: deliverables,
          globalDeliverablesLoaded: true,
        );

        final trigger = ValueNotifier<int>(0);
        addTearDown(trigger.dispose);

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        debugResetDeliverablesMemoCounters();
        await tester.pumpWidget(
          _wrapWithForui(
            ValueListenableBuilder<int>(
              valueListenable: trigger,
              builder: (_, _, _) => const DeliverablesLibraryView(
                board: boardState,
                detail: detailState,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(debugDeliverablesProjectMapComputeCount, 1);
        expect(debugDeliverablesSearchMergeComputeCount, 1);
        expect(debugDeliverablesKindCountsComputeCount, 1);
        expect(debugDeliverablesFilterComputeCount, 1);
        expect(find.text('Curated Report'), findsOneWidget);
        expect(find.text('Diff Patch'), findsOneWidget);
        expect(find.text('Feature PR'), findsOneWidget);

        // 1. Repeated parent rebuilds with unchanged inputs do zero recomputation.
        debugResetDeliverablesMemoCounters();
        for (var i = 1; i <= 3; i++) {
          trigger.value = i;
          await tester.pump();
        }
        expect(debugDeliverablesProjectMapComputeCount, 0);
        expect(debugDeliverablesSearchMergeComputeCount, 0);
        expect(debugDeliverablesKindCountsComputeCount, 0);
        expect(debugDeliverablesFilterComputeCount, 0);

        // 2. Switching _kindFilter reuses cached ticketProjectById, searchMatches,
        //    and single-pass kind counts, recomputing only the filtered slice.
        await tester.tap(find.byKey(const Key('artifacts.kindFilter.curated')));
        await tester.pump();
        expect(find.text('Curated Report'), findsOneWidget);
        expect(find.text('Diff Patch'), findsNothing);
        expect(find.text('Feature PR'), findsNothing);

        await tester.tap(find.byKey(const Key('artifacts.kindFilter.code')));
        await tester.pump();
        expect(find.text('Diff Patch'), findsOneWidget);
        expect(find.text('Curated Report'), findsNothing);

        await tester.tap(find.byKey(const Key('artifacts.kindFilter.pr')));
        await tester.pump();
        expect(find.text('Feature PR'), findsOneWidget);
        expect(find.text('Diff Patch'), findsNothing);

        await tester.tap(find.byKey(const Key('artifacts.kindFilter.doc')));
        await tester.pump();
        expect(find.text('Curated Report'), findsOneWidget);
        expect(find.text('Feature PR'), findsNothing);

        await tester.tap(find.byKey(const Key('artifacts.kindFilter.all')));
        await tester.pump();
        expect(find.text('Curated Report'), findsOneWidget);
        expect(find.text('Diff Patch'), findsOneWidget);
        expect(find.text('Feature PR'), findsOneWidget);

        expect(
          debugDeliverablesProjectMapComputeCount,
          0,
          reason: 'Switching kindFilter must not rebuild ticketProjectById',
        );
        expect(
          debugDeliverablesSearchMergeComputeCount,
          0,
          reason:
              'Switching kindFilter must not re-run mergeArtifactSearchMatches',
        );
        expect(
          debugDeliverablesKindCountsComputeCount,
          0,
          reason: 'Switching kindFilter must not re-scan kind counts',
        );
        expect(debugDeliverablesFilterComputeCount, 5);
      },
    );
  });
}
