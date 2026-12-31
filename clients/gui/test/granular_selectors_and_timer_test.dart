import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_conversation_tab.dart';
import 'package:superagent_gui/features/shell/state/attention_summary.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/shell/ui/dock/right_dock_pane.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_search_query.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_stage.dart';
import 'package:superagent_gui/features/tickets/ui/detail/worker_stream_tab.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_list_tile.dart';

import 'support/fake_transport.dart';

TicketActivity _makeActivity(int id, {String target = 'step'}) {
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
  group('Memoized search query parsing, filteredTickets, and facets', () {
    setUp(() {
      debugResetTicketSearchCaches();
      debugResetTicketBoardFilterCache();
    });

    test(
      'parseTicketSearchQuery parses at most once per unique query string',
      () {
        final q1 = parseTicketSearchQuery('status:working project:alpha');
        final q2 = parseTicketSearchQuery('status:working project:alpha');
        expect(identical(q1, q2), isTrue);
        expect(debugTicketSearchParseCount, 1);

        final q3 = parseTicketSearchQuery('is:snoozed');
        expect(identical(q1, q3), isFalse);
        expect(debugTicketSearchParseCount, 2);

        final q4 = parseTicketSearchQuery('status:working project:alpha');
        expect(identical(q1, q4), isTrue);
        expect(debugTicketSearchParseCount, 2);
      },
    );

    test('TicketBoardState.filteredTickets memoizes results and invalidates on snooze expiry', () {
      final tickets = <TicketSummary>[
        const TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'Snoozed ticket',
          project: 'alpha',
          phase: TicketPhase.personReview,
          snoozedUntil: 5000,
        ),
        const TicketSummary(
          id: 'T-2',
          shortName: 't-2',
          title: 'Active ticket',
          project: 'alpha',
          phase: TicketPhase.working,
        ),
      ];

      // Non-time-dependent query caches across calls.
      final state = TicketBoardState(
        tickets: tickets,
        searchQuery: 'status:working',
      );
      final r1 = state.filteredTicketsAt(nowMs: 1000);
      final r2 = state.filteredTicketsAt(nowMs: 999999);
      expect(r1.map((t) => t.id), ['T-2']);
      expect(identical(r1, r2), isTrue);
      expect(debugTicketBoardFilterComputeCount, 1);
      expect(debugTicketSearchParseCount, 1);

      // Time-dependent is:snoozed query caches before expiry and invalidates at expiry.
      final snoozeState = TicketBoardState(
        tickets: tickets,
        searchQuery: 'is:snoozed',
      );
      final s1 = snoozeState.filteredTicketsAt(nowMs: 2000);
      final s2 = snoozeState.filteredTicketsAt(nowMs: 4999);
      expect(s1.map((t) => t.id), ['T-1']);
      expect(identical(s1, s2), isTrue);
      expect(debugTicketBoardFilterComputeCount, 2);

      final s3 = snoozeState.filteredTicketsAt(nowMs: 5000);
      expect(s3, isEmpty);
      expect(debugTicketBoardFilterComputeCount, 3);
    });

    test('buildTicketSearchFacets memoizes by ticket list identity and invalidates on snooze expiry', () {
      final tickets = <TicketSummary>[
        const TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'Snoozed ticket',
          project: 'alpha',
          role: 'coder',
          phase: TicketPhase.personReview,
          snoozedUntil: 6000,
        ),
      ];

      final f1 = buildTicketSearchFacets(tickets, nowMs: 2000);
      final f2 = buildTicketSearchFacets(tickets, nowMs: 5999);
      expect(identical(f1, f2), isTrue);
      expect(debugTicketSearchFacetsBuildCount, 1);
      expect(
        f1.valuesFor('is').any((v) => v.value == 'snoozed' && v.count == 1),
        isTrue,
      );

      final f3 = buildTicketSearchFacets(tickets, nowMs: 6000);
      expect(identical(f1, f3), isFalse);
      expect(debugTicketSearchFacetsBuildCount, 2);
      expect(f3.valuesFor('is').any((v) => v.value == 'snoozed'), isFalse);
    });
  });

  group('PlansState indexed lookup and _PlanRefChip rebuild isolation', () {
    test(
      'PlansState.plansById caches O(1) lookup map per plans list identity',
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
            status: PlanStatus.drafting,
          ),
        ];
        final s1 = PlansState(plans: plans);
        final s2 = PlansState(plans: plans, sendingMessage: true);
        expect(identical(s1.plansById, s2.plansById), isTrue);
        expect(s1.planById(1)?.title, 'Alpha Plan');
        expect(s1.planById(2)?.slug, 'plan-beta');
        expect(s1.planById(999), isNull);
        expect(
          () => s1.plansById[99] = plans.first,
          throwsUnsupportedError,
          reason: 'plansById cache must be unmodifiable',
        );
        expect(const PlansState().plansById, isEmpty);
      },
    );

    testWidgets(
      '_PlanRefChip rebuilds only when its referenced planId title or status changes',
      (tester) async {
        final fake = FakeTransport();
        fake.currentPlans = [
          const PlanDetailView(
            id: 1,
            slug: 'plan-one',
            title: 'Plan One',
            status: PlanStatus.executing,
          ),
          const PlanDetailView(
            id: 2,
            slug: 'plan-two',
            title: 'Plan Two',
            status: PlanStatus.drafting,
          ),
        ];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final plansBloc = PlansBloc(connection: conn);
        addTearDown(() {
          debugOnRebuildDirtyWidget = null;
          plansBloc.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-plan',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        plansBloc.add(const PlansRequested());
        await plansBloc.stream.firstWhere((s) => s.plans.length == 2);

        const ticket = TicketSummary(
          id: 'T-10',
          shortName: 't-10',
          title: 'Linked ticket',
          role: 'coder',
          phase: TicketPhase.working,
          planId: 1,
        );

        await tester.pumpWidget(
          BlocProvider<PlansBloc>.value(
            value: plansBloc,
            child: _wrapWithForui(
              SizedBox(
                width: 420,
                child: TicketListTile(
                  ticket: ticket,
                  selected: false,
                  onTap: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Plan One'), findsOneWidget);

        var chipRebuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget.runtimeType.toString() == '_PlanRefChip') {
            chipRebuilds++;
          }
        };

        // Update unrelated plan #2: chip for plan #1 must NOT rebuild.
        fake.currentPlans = [
          const PlanDetailView(
            id: 1,
            slug: 'plan-one',
            title: 'Plan One',
            status: PlanStatus.executing,
          ),
          const PlanDetailView(
            id: 2,
            slug: 'plan-two',
            title: 'Plan Two Renamed',
            status: PlanStatus.completed,
          ),
        ];
        plansBloc.add(const PlansRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          chipRebuilds,
          0,
          reason: '_PlanRefChip must not rebuild when another plan changes',
        );

        // Update plan #1's title: chip MUST rebuild and render new title.
        fake.currentPlans = [
          const PlanDetailView(
            id: 1,
            slug: 'plan-one',
            title: 'Plan One Updated',
            status: PlanStatus.executing,
          ),
          const PlanDetailView(
            id: 2,
            slug: 'plan-two',
            title: 'Plan Two Renamed',
            status: PlanStatus.completed,
          ),
        ];
        plansBloc.add(const PlansRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(chipRebuilds, greaterThan(0));
        expect(find.text('Plan One Updated'), findsOneWidget);
      },
    );
  });

  group('BoardStage, WorkbenchComposer, and PlanConversationTab rebuild isolation', () {
    testWidgets(
      'BoardStage does not rebuild on TicketDetailBloc run-stream events, unrelated MainSessionBloc messages, or TicketBoardCubit.activities, and skips scans in plans/artifacts modes',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-work',
            shortName: 't-work',
            title: 'Working ticket',
            role: 'coder',
            phase: TicketPhase.working,
          ),
          const TicketSummary(
            id: 'T-idle',
            shortName: 't-idle',
            title: 'Ended ticket',
            role: 'coder',
            phase: TicketPhase.ended,
          ),
        ];
        fake.currentPlans = [
          const PlanDetailView(
            id: 1,
            slug: 'plan-a',
            title: 'Plan A',
            status: PlanStatus.pendingReview,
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
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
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
        await tester.pump(const Duration(milliseconds: 50));

        // Navigate to Work (Kanban) and open inline inspector for T-work.
        layoutCubit.openWork(mode: 'kanban');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);

        final boardCtx = tester.element(
          find.byKey(const Key('shell.boardStage')),
        );
        final detailBloc = BlocProvider.of<TicketDetailBloc>(boardCtx);
        final sessionBloc = BlocProvider.of<MainSessionBloc>(boardCtx);

        detailBloc.add(const TicketPanelOpened('T-work'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(const Key('shell.board.column.working')),
          findsOneWidget,
        );

        var boardStageRebuilds = 0;
        var workingColumnRebuilds = 0;
        var endedColumnRebuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          if (w is BoardStage) boardStageRebuilds++;
          if (w.runtimeType.toString() == '_BoardColumn') {
            final key = (w as dynamic).columnKey as Key?;
            if (key == const Key('shell.board.column.working')) {
              workingColumnRebuilds++;
            } else if (key == const Key('shell.board.column.ended')) {
              endedColumnRebuilds++;
            }
          }
        };

        // 1. Burst of TicketDetailBloc run-stream requests.
        detailBloc.add(const TicketExecutionVisibilityChanged(true));
        await tester.pump();
        for (var i = 1; i <= 15; i++) {
          detailBloc.add(const TicketRunStreamRequested('A-1'));
          await tester.pump();
        }
        expect(
          boardStageRebuilds,
          0,
          reason:
              'BoardStage must not rebuild on TicketDetailBloc stream events',
        );
        expect(workingColumnRebuilds, 0);
        expect(endedColumnRebuilds, 0);

        // 2. Burst of unrelated MainSessionBloc conversation messages.
        for (var i = 1; i <= 10; i++) {
          fake.currentConversation = [
            ...fake.currentConversation,
            ConversationItemView(
              id: 100 + i,
              at: 1_700_000_000_000 + i * 1000,
              speaker: 'router',
              author: 'router',
              role: 'router',
              text: 'Streamed chat message #$i',
            ),
          ];
          sessionBloc.add(const MainSessionPolled());
          await tester.pump();
        }
        expect(
          boardStageRebuilds,
          0,
          reason:
              'BoardStage must not rebuild on normal MainSessionBloc messages',
        );
        expect(workingColumnRebuilds, 0);
        expect(endedColumnRebuilds, 0);

        // 3. Burst of TicketBoardCubit ticket.activity events.
        for (var i = 1; i <= 20; i++) {
          fake.emitHubChange(
            'ticket.activity',
            ticketId: 'T-work',
            activity: _makeActivity(i, target: 'cmd'),
          );
          await tester.pump();
        }
        expect(
          boardStageRebuilds,
          0,
          reason: 'BoardStage must not rebuild on ticket.activity stream',
        );
        expect(endedColumnRebuilds, 0);

        // 4. Switching to plans and artifacts modes must skip attention and facet scans,
        // and multi-plan search filtering parses searchQuery at most once per query change.
        debugResetAttentionSummaryCache();
        debugResetTicketSearchCaches();
        fake.currentPlans = [
          for (var p = 1; p <= 8; p++)
            PlanDetailView(
              id: p,
              slug: 'plan-$p',
              title: 'Plan $p',
              status: PlanStatus.pendingReview,
            ),
        ];
        final plansBloc = BlocProvider.of<PlansBloc>(boardCtx);
        final boardCubit = BlocProvider.of<TicketBoardCubit>(boardCtx);
        plansBloc.add(const PlansRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        debugResetTicketSearchCaches();
        boardCubit.searchChanged('plan');
        await tester.pump();
        expect(
          debugTicketSearchParseCount,
          1,
          reason: 'BoardStage must parse searchQuery at most once across all plans and tickets',
        );

        debugResetAttentionSummaryCache();
        debugResetTicketSearchCaches();
        layoutCubit.setBoardViewMode('plans');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(debugTicketSearchFacetsBuildCount, 0);

        debugResetAttentionSummaryCache();
        debugResetTicketSearchCaches();
        layoutCubit.setBoardViewMode('artifacts');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(debugTicketSearchFacetsBuildCount, 0);
      },
    );

    testWidgets(
      'WorkbenchComposer does not rebuild on unrelated TicketDetailBloc, MainSessionBloc, or PlansBloc emissions',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-1',
            shortName: 't-1',
            title: 'Task 1',
            role: 'coder',
            phase: TicketPhase.working,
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
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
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
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(WorkbenchComposer), findsOneWidget);
        final stageCtx = tester.element(
          find.byKey(const Key('shell.centerStage')),
        );
        final detailBloc = BlocProvider.of<TicketDetailBloc>(stageCtx);
        final sessionBloc = BlocProvider.of<MainSessionBloc>(stageCtx);

        var composerRebuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is WorkbenchComposer) composerRebuilds++;
        };

        // Emit TicketDetailBloc updates.
        detailBloc.add(const TicketExecutionVisibilityChanged(true));
        detailBloc.add(const TicketPanelOpened('T-1'));
        await tester.pump();
        detailBloc.add(const TicketRunStreamRequested('A-1'));
        await tester.pump();

        // Emit MainSessionBloc conversation messages (sending unchanged).
        for (var i = 1; i <= 10; i++) {
          fake.currentConversation = [
            ...fake.currentConversation,
            ConversationItemView(
              id: 200 + i,
              at: 1_700_000_000_000 + i * 1000,
              speaker: 'router',
              author: 'router',
              role: 'router',
              text: 'Message #$i',
            ),
          ];
          sessionBloc.add(const MainSessionPolled());
          await tester.pump();
        }

        expect(
          composerRebuilds,
          0,
          reason: 'WorkbenchComposer must not rebuild on TicketDetailBloc or MainSessionBloc conversation updates',
        );
      },
    );

    testWidgets(
      'PlanConversationTab does not rebuild on unrelated TicketBoardCubit.activities, TicketDetailBloc, or MainSessionBloc updates',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-plan-1',
            shortName: 't-plan-1',
            title: 'Plan 1 ticket',
            phase: TicketPhase.idle,
            planId: 1,
          ),
          const TicketSummary(
            id: 'T-unrelated',
            shortName: 't-unrelated',
            title: 'Unrelated working ticket',
            phase: TicketPhase.working,
            planId: 99,
          ),
        ];
        const planDetail = PlanDetailView(
          id: 1,
          slug: 'plan-1',
          title: 'Plan 1',
          status: PlanStatus.executing,
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        final sessionBloc = MainSessionBloc(
          connection: conn,
          board: boardCubit,
          detail: detailBloc,
        );
        final plansBloc = PlansBloc(connection: conn);
        final layoutCubit = ShellLayoutCubit();

        addTearDown(() {
          debugOnRebuildDirtyWidget = null;
          layoutCubit.close();
          plansBloc.close();
          sessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-conv',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        await boardCubit.refresh();

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<TicketBoardCubit>.value(value: boardCubit),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: sessionBloc),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
            ],
            child: _wrapWithForui(
              const PlanConversationTab(
                plan: planDetail,
                gov: GovernanceState(),
                items: [],
                loading: false,
                sending: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(PlanConversationTab), findsOneWidget);

        var tabRebuilds = 0;
        var composerRebuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is PlanConversationTab) tabRebuilds++;
          if (e.widget is WorkbenchComposer) composerRebuilds++;
        };

        // Stream 20 unrelated ticket.activity events.
        for (var i = 1; i <= 20; i++) {
          fake.emitHubChange(
            'ticket.activity',
            ticketId: 'T-unrelated',
            activity: _makeActivity(i, target: 'other'),
          );
          await tester.pump();
        }

        // Emit unrelated MainSessionBloc messages.
        fake.currentConversation = [
          const ConversationItemView(
            id: 500,
            at: 1_700_000_000_000,
            speaker: 'router',
            author: 'router',
            role: 'router',
            text: 'Main session message',
          ),
        ];
        sessionBloc.add(const MainSessionPolled());
        await tester.pump();

        // Emit TicketDetailBloc run-stream events.
        detailBloc.add(const TicketExecutionVisibilityChanged(true));
        detailBloc.add(const TicketRunStreamRequested('A-unrelated'));
        await tester.pump();

        expect(
          tabRebuilds,
          0,
          reason: 'PlanConversationTab must not rebuild on unrelated activities, detail, or main session updates',
        );
        expect(
          composerRebuilds,
          0,
          reason: 'PlanConversationTab composer must not rebuild on unrelated activities, detail, or main session updates',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        unawaited(layoutCubit.close());
        unawaited(plansBloc.close());
        unawaited(sessionBloc.close());
        unawaited(detailBloc.close());
        unawaited(boardCubit.close());
        unawaited(conn.close());
        await tester.pump();
      },
    );
  });

  group('WorkerStreamTab stable 1500ms tail timer', () {
    testWidgets(
      'keeps active Timer.periodic across unrelated parent rebuilds and fires on schedule',
      (tester) async {
        WorkerStreamTab.debugTailTimerCreationCount = 0;
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
          pollInterval: const Duration(seconds: 5),
        );
        addTearDown(() {
          detailBloc.close();
          boardCubit.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-stream',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        detailBloc.add(const TicketExecutionVisibilityChanged(true));
        detailBloc.add(const TicketPanelOpened('T-stream'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        const ticket = TicketSummary(
          id: 'T-stream',
          shortName: 't-stream',
          title: 'Streaming worker',
          phase: TicketPhase.working,
        );
        const trace = [
          TraceEntryView(
            seq: 1,
            at: 1_700_000_000_000,
            kind: 'assignment.started',
            assignmentId: 'A-live',
            data: {
              'assignee': {'profile': 'coder'},
            },
          ),
        ];

        Widget buildHost(TicketDetailState detail) {
          return BlocProvider<TicketDetailBloc>.value(
            value: detailBloc,
            child: _wrapWithForui(
              WorkerStreamTab(ticket: ticket, detail: detail),
            ),
          );
        }

        final baseDetail = TicketDetailState(
          openTicketId: 'T-stream',
          ticket: ticket,
          trace: trace,
          runStreams: const {
            'A-live': RunStreamState(
              assignmentId: 'A-live',
              running: true,
              events: [],
            ),
          },
        );

        await tester.pumpWidget(buildHost(baseDetail));
        await tester.pump();
        expect(WorkerStreamTab.debugTailTimerCreationCount, 1);

        // Rebuild parent 10 times every 200ms (total 2000ms > 1500ms).
        // Without the timer guard, every rebuild cancelled and reset the 1500ms timer,
        // starving polling forever!
        final initialStreamCalls = fake.calls
            .where((c) => c.startsWith('run/stream:'))
            .length;
        for (var i = 1; i <= 10; i++) {
          final updatedDetail = baseDetail.copyWith(
            runStreams: {
              'A-live': RunStreamState(
                assignmentId: 'A-live',
                running: true,
                events: [
                  RunStreamLine(
                    seq: i,
                    kind: 'assistant',
                    summary: 'line $i',
                    raw: '{"seq":$i}',
                    at: 1_700_000_000_000 + i * 100,
                  ),
                ],
              ),
            },
          );
          await tester.pumpWidget(buildHost(updatedDetail));
          await tester.pump(const Duration(milliseconds: 200));
        }

        expect(
          WorkerStreamTab.debugTailTimerCreationCount,
          1,
          reason: 'Unrelated parent rebuilds must not cancel and recreate the tail timer',
        );
        final afterBurstStreamCalls = fake.calls
            .where((c) => c.startsWith('run/stream:'))
            .length;
        expect(
          afterBurstStreamCalls,
          greaterThan(initialStreamCalls),
          reason: 'Stable 1500ms timer must fire on schedule despite 200ms parent rebuilds',
        );

        // Pausing cancels timer; resuming creates a new one.
        await tester.tap(find.bySemanticsLabel('暂停实时追踪'));
        await tester.pump();
        expect(WorkerStreamTab.debugTailTimerCreationCount, 1);

        await tester.tap(find.bySemanticsLabel('恢复实时追踪'));
        await tester.pump();
        expect(WorkerStreamTab.debugTailTimerCreationCount, 2);

        // Ending the assignment cancels the timer without creating a new one.
        final endedDetail = baseDetail.copyWith(
          trace: const [
            TraceEntryView(
              seq: 1,
              at: 1_700_000_000_000,
              kind: 'assignment.started',
              assignmentId: 'A-live',
              data: {
                'assignee': {'profile': 'coder'},
              },
            ),
            TraceEntryView(
              seq: 2,
              at: 1_700_000_005_000,
              kind: 'assignment.ended',
              assignmentId: 'A-live',
              data: {},
            ),
          ],
          runStreams: const {
            'A-live': RunStreamState(
              assignmentId: 'A-live',
              running: false,
              events: [],
            ),
          },
        );
        await tester.pumpWidget(buildHost(endedDetail));
        await tester.pump();
        expect(WorkerStreamTab.debugTailTimerCreationCount, 2);

        // Unmount cleanly and flush Forui's 100ms tooltip/tappable timers.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
        // Close manually owned BLoCs before testWidgets asserts !timersPending
        // (addTearDown runs after that check and serves as fallback on failure).
        unawaited(detailBloc.close());
        unawaited(boardCubit.close());
        unawaited(conn.close());
        await tester.pump();
      },
    );
  });

  group('Review regression checks', () {
    testWidgets(
      'PlanDetailPane step detail sheet renders live TicketBoardCubit activities through CenterStagePane trimmed TicketBoardState',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-step',
            shortName: 't-step',
            title: 'Build feature',
            role: 'coder',
            phase: TicketPhase.working,
            planId: 7,
          ),
        ];
        fake.currentPlans = [
          const PlanDetailView(
            id: 7,
            slug: 'plan-live-step',
            title: 'Live Step Plan',
            status: PlanStatus.executing,
            steps: [
              PlanStepView(
                id: 101,
                stepKey: 'step-1',
                order: 1,
                title: 'Implement core logic',
                role: 'coder',
                ticketId: 'T-step',
                ticketPhase: TicketPhase.working,
              ),
            ],
          ),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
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
        await tester.pump(const Duration(milliseconds: 50));

        // Open Work -> Plans -> select plan #7.
        layoutCubit.openWork(mode: 'plans');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final stageCtx = tester.element(
          find.byKey(const Key('shell.centerStage')),
        );
        final plansBloc = BlocProvider.of<PlansBloc>(stageCtx);
        plansBloc.add(const PlanSelected(7));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const Key('plans.detail.plan-live-step')),
          findsOneWidget,
        );

        // Switch to Blueprint mode and tap step-1 node to open step detail sheet.
        await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        await tester.tap(find.byKey(const Key('plans.detail.stepNode.step-1')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const Key('plans.detail.stepDetail.liveActivity')),
          findsOneWidget,
        );

        // Stream live ticket.activity events; PlanDetailPane must render them
        // via TicketBoardCubit even though CenterStagePane passes a trimmed TicketBoardState.
        fake.emitHubChange(
          'ticket.activity',
          ticketId: 'T-step',
          activity: _makeActivity(1, target: 'live-cmd-alpha'),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.textContaining('live-cmd-alpha-1'), findsOneWidget);
        expect(find.text('1 条'), findsOneWidget);

        fake.emitHubChange(
          'ticket.activity',
          ticketId: 'T-step',
          activity: _makeActivity(2, target: 'live-cmd-beta'),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.textContaining('live-cmd-beta-2'), findsOneWidget);
        expect(find.text('2 条'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );

    testWidgets(
      'WorkAttentionOverflowBanners remain visible in plans and artifacts modes when project scope or search hides attention items',
      (tester) async {
        final fake = FakeTransport();
        fake.currentProjects = [
          const ProjectView(name: 'alpha', kind: 'local', path: '/tmp/alpha'),
          const ProjectView(name: 'beta', kind: 'local', path: '/tmp/beta'),
        ];
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-alpha',
            shortName: 't-alpha',
            title: 'Alpha task',
            project: 'alpha',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
          const TicketSummary(
            id: 'T-beta',
            shortName: 't-beta',
            title: 'Beta pending task',
            project: 'beta',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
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
        await tester.pump(const Duration(milliseconds: 50));

        layoutCubit.openWork(mode: 'plans');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final boardCtx = tester.element(
          find.byKey(const Key('shell.boardStage')),
        );
        final boardCubit = BlocProvider.of<TicketBoardCubit>(boardCtx);

        // Select project scope 'alpha' -> T-beta in 'beta' must surface in otherProject banner.
        debugResetTicketSearchCaches();
        boardCubit.projectScopeChanged('alpha');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const Key('shell.work.hiddenOtherProjectAttentionBanner')),
          findsOneWidget,
        );
        expect(find.text('其他项目还有 1 项待你决定'), findsOneWidget);
        expect(
          debugTicketSearchFacetsBuildCount,
          0,
          reason: 'plans mode must still skip buildTicketSearchFacets',
        );

        // Search query hiding T-alpha in 'alpha' must also surface search attention banner.
        boardCubit.searchChanged('nomatch-xyz');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(const Key('shell.work.hiddenSearchAttentionBanner')),
          findsOneWidget,
        );
        expect(find.text('当前有 1 项待你决定被搜索隐藏'), findsOneWidget);

        // Switch to artifacts mode: both overflow banners must still render, facets still skipped.
        debugResetTicketSearchCaches();
        layoutCubit.setBoardViewMode('artifacts');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const Key('shell.work.hiddenOtherProjectAttentionBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.work.hiddenSearchAttentionBanner')),
          findsOneWidget,
        );
        expect(
          debugTicketSearchFacetsBuildCount,
          0,
          reason: 'artifacts mode must still skip buildTicketSearchFacets',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );

    testWidgets(
      'BoardStage counts unhydrated pending planCard in hiddenOtherProjectAttentionCount',
      (tester) async {
        final fake = FakeTransport();
        fake.currentProjects = [
          const ProjectView(name: 'alpha', kind: 'local', path: '/tmp/alpha'),
          const ProjectView(name: 'beta', kind: 'local', path: '/tmp/beta'),
        ];
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-alpha',
            shortName: 't-alpha',
            title: 'Alpha working task',
            project: 'alpha',
            role: 'coder',
            phase: TicketPhase.working,
          ),
        ];
        // Plan #999 is NOT in fake.currentPlans yet, only present as a pendingReview planCard
        // in MainSessionBloc conversationItems (computeAttentionSummary Pass 3a).
        fake.currentPlans = [];
        fake.currentConversation = [
          const ConversationItemView(
            id: 42,
            at: 1_700_000_000_000,
            speaker: 'router',
            author: 'router',
            role: 'router',
            text: 'Plan ready for review',
            planCard: PlanCardMeta(
              planId: 999,
              slug: 'unhydrated-beta-plan',
              title: 'Unhydrated Beta Plan',
              project: 'beta',
              status: PlanStatus.pendingReview,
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
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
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
        await tester.pump(const Duration(milliseconds: 50));

        layoutCubit.openWork(mode: 'kanban');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final boardCtx = tester.element(
          find.byKey(const Key('shell.boardStage')),
        );
        final boardCubit = BlocProvider.of<TicketBoardCubit>(boardCtx);
        boardCubit.projectScopeChanged('alpha');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const Key('shell.work.hiddenOtherProjectAttentionBanner')),
          findsOneWidget,
          reason: '_BoardAttentionConversationSlice must retain planCard/planNotice items for Pass 3a',
        );
        expect(find.text('其他项目还有 1 项待你决定'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );
  });

  group('RightDockPane dock tab visibility propagation', () {
    testWidgets(
      'switching away from ticket dock tab in raw mode pauses run/stream and trace polling and catches up on return',
      (tester) async {
        WorkerStreamTab.debugTailTimerCreationCount = 0;
        const ticket = TicketSummary(
          id: 'T-dock-raw',
          shortName: 't-dock-raw',
          title: 'Dock raw visibility',
          phase: TicketPhase.working,
        );
        final fake = FakeTransport()
          ..currentTickets = [ticket]
          ..ticketActivity['T-dock-raw'] = [_makeActivity(1, target: 'init')]
          ..ticketTraces['T-dock-raw'] = const [
            TraceEntryView(
              seq: 1,
              at: 1_700_000_000_000,
              kind: 'assignment.started',
              ticketId: 'T-dock-raw',
              assignmentId: 'A-dock-live',
              data: {
                'assignee': {'profile': 'coder'},
              },
            ),
          ]
          ..runStreams['A-dock-live'] = const RunStreamChunk(
            assignmentId: 'A-dock-live',
            running: true,
            restricted: false,
            events: [
              RunStreamLine(
                seq: 1,
                kind: 'assistant',
                summary: 'initial output',
                raw: '{"seq":1}',
                at: 1_700_000_000_100,
              ),
            ],
            stderr: '',
            nextOffset: 10,
            nextStderrOffset: 0,
          );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);
        final govBloc = GovernanceBloc(connection: conn);
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
          pollInterval: const Duration(seconds: 2),
          connectedPollInterval: const Duration(seconds: 2),
        );
        final sessionBloc = MainSessionBloc(
          connection: conn,
          board: boardCubit,
          detail: detailBloc,
        );
        final plansBloc = PlansBloc(connection: conn);

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          unawaited(plansBloc.close());
          unawaited(sessionBloc.close());
          unawaited(detailBloc.close());
          unawaited(boardCubit.close());
          unawaited(govBloc.close());
          unawaited(dockCubit.close());
          unawaited(layoutCubit.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-dock-raw',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);

        layoutCubit.selectInspectorTab(InspectorTab.execution);
        dockCubit.openTicketTab('T-dock-raw');
        detailBloc.add(const TicketPanelOpened('T-dock-raw'));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
              BlocProvider<GovernanceBloc>.value(value: govBloc),
              BlocProvider<MainSessionBloc>.value(value: sessionBloc),
              BlocProvider<TicketBoardCubit>.value(value: boardCubit),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<PlansBloc>.value(value: plansBloc),
            ],
            child: _wrapWithForui(
              const SizedBox(
                width: 560,
                height: 820,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Enter raw output sub-mode inside TicketExecutionView.
        await tester.tap(find.byKey(const Key('shell.execution.mode.raw')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(WorkerStreamTab.debugTailTimerCreationCount, 1);
        final streamCallsBeforeHide = fake.calls
            .where((c) => c.startsWith('run/stream:'))
            .length;
        final traceCallsBeforeHide = fake.calls
            .where((c) => c.startsWith('trace:T-dock-raw'))
            .length;
        expect(streamCallsBeforeHide, greaterThanOrEqualTo(1));
        expect(traceCallsBeforeHide, greaterThanOrEqualTo(1));

        // Switch right dock to Files tab, keeping TicketInspectorPane mounted in IndexedStack.
        dockCubit.openFilesTab(rootPath: '/tmp/alpha', projectName: 'alpha');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Simulate new activity arriving while hidden so TicketDetailBloc polls see activityChanged.
        fake.ticketActivity['T-dock-raw'] = [
          _makeActivity(1, target: 'init'),
          _makeActivity(2, target: 'while-hidden'),
        ];

        final streamCallsAfterHide = fake.calls
            .where((c) => c.startsWith('run/stream:'))
            .length;
        final traceCallsAfterHide = fake.calls
            .where((c) => c.startsWith('trace:T-dock-raw'))
            .length;
        final updateCallsAfterHide = fake.calls
            .where((c) => c == 'updates:T-dock-raw')
            .length;

        // Advance 6 seconds of fake time while hidden (>= 5s requirement, spans 3 poll cycles & 4 tail ticks).
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 1));
        }

        expect(
          fake.calls.where((c) => c == 'updates:T-dock-raw').length,
          greaterThan(updateCallsAfterHide),
          reason: 'TicketDetailBloc polling must have ticked while hidden',
        );

        expect(
          fake.calls.where((c) => c.startsWith('run/stream:')).length,
          streamCallsAfterHide,
          reason: 'Hidden ticket dock tab must emit zero run/stream RPCs',
        );
        expect(
          fake.calls.where((c) => c.startsWith('trace:T-dock-raw')).length,
          traceCallsAfterHide,
          reason:
              'Hidden ticket dock tab must emit zero trace RPCs during polling',
        );
        expect(
          WorkerStreamTab.debugTailTimerCreationCount,
          1,
          reason: 'Hidden WorkerStreamTab must not recreate its periodic tail timer',
        );

        // Switch back to ticket dock tab -> should catch up trace & run/stream and start 1 fresh timer.
        dockCubit.selectTab(RightPanelTab.ticketIdConst);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final streamCallsOnReturn = fake.calls
            .where((c) => c.startsWith('run/stream:'))
            .length;
        final traceCallsOnReturn = fake.calls
            .where((c) => c.startsWith('trace:T-dock-raw'))
            .length;
        expect(
          traceCallsOnReturn,
          greaterThan(traceCallsAfterHide),
          reason: 'Reactivating ticket tab must fetch stale trace',
        );
        expect(
          streamCallsOnReturn,
          greaterThan(streamCallsAfterHide),
          reason: 'Reactivating ticket tab in raw mode must perform catch-up run/stream fetch',
        );
        expect(
          WorkerStreamTab.debugTailTimerCreationCount,
          2,
          reason: 'Reactivating ticket tab must create a single fresh 1.5s tail timer',
        );

        // Confirm the restarted 1.5s timer fires again on schedule.
        await tester.pump(const Duration(milliseconds: 1600));
        expect(
          fake.calls.where((c) => c.startsWith('run/stream:')).length,
          greaterThan(streamCallsOnReturn),
          reason: 'Restarted tail timer must continue firing while visible',
        );

        // Unmount cleanly, flush Forui timers, and close manually owned BLoCs
        // before testWidgets asserts !timersPending (addTearDown runs after).
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
        unawaited(plansBloc.close());
        unawaited(sessionBloc.close());
        unawaited(detailBloc.close());
        unawaited(boardCubit.close());
        unawaited(govBloc.close());
        unawaited(dockCubit.close());
        unawaited(layoutCubit.close());
        unawaited(conn.close());
        await tester.pump();
      },
    );

    testWidgets(
      'switching away from ticket dock tab in diagnostics mode stops trace and run-archive polls and refreshes on return',
      (tester) async {
        const ticket = TicketSummary(
          id: 'T-dock-diag',
          shortName: 't-dock-diag',
          title: 'Dock diagnostics visibility',
          phase: TicketPhase.working,
        );
        final fake = FakeTransport()
          ..currentTickets = [ticket]
          ..ticketActivity['T-dock-diag'] = [_makeActivity(1, target: 'step-1')]
          ..ticketTraces['T-dock-diag'] = const [
            TraceEntryView(
              seq: 1,
              at: 1_700_000_000_000,
              kind: 'assignment.ended',
              ticketId: 'T-dock-diag',
              assignmentId: 'A-diag-1',
              data: {'durationMs': 1200},
            ),
          ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);
        final govBloc = GovernanceBloc(connection: conn);
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
          pollInterval: const Duration(seconds: 2),
          connectedPollInterval: const Duration(seconds: 2),
        );
        final sessionBloc = MainSessionBloc(
          connection: conn,
          board: boardCubit,
          detail: detailBloc,
        );
        final plansBloc = PlansBloc(connection: conn);

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          unawaited(plansBloc.close());
          unawaited(sessionBloc.close());
          unawaited(detailBloc.close());
          unawaited(boardCubit.close());
          unawaited(govBloc.close());
          unawaited(dockCubit.close());
          unawaited(layoutCubit.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-dock-diag',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);

        layoutCubit.selectInspectorTab(InspectorTab.execution);
        dockCubit.openTicketTab('T-dock-diag');
        detailBloc.add(const TicketPanelOpened('T-dock-diag'));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
              BlocProvider<GovernanceBloc>.value(value: govBloc),
              BlocProvider<MainSessionBloc>.value(value: sessionBloc),
              BlocProvider<TicketBoardCubit>.value(value: boardCubit),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<PlansBloc>.value(value: plansBloc),
            ],
            child: _wrapWithForui(
              const SizedBox(
                width: 560,
                height: 820,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Enter diagnostics sub-mode inside TicketExecutionView.
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          fake.calls.where((c) => c == 'run:A-diag-1').length,
          1,
          reason:
              'Diagnostics mode must fetch run archive for ended assignment',
        );

        // Switch right dock to Files tab while diagnostics mode stays mounted.
        dockCubit.openFilesTab(rootPath: '/tmp/alpha', projectName: 'alpha');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Add new activity and a new ended assignment while hidden.
        fake.ticketActivity['T-dock-diag'] = [
          _makeActivity(1, target: 'step-1'),
          _makeActivity(2, target: 'step-2'),
        ];
        fake.ticketTraces['T-dock-diag'] = const [
          TraceEntryView(
            seq: 1,
            at: 1_700_000_000_000,
            kind: 'assignment.ended',
            ticketId: 'T-dock-diag',
            assignmentId: 'A-diag-1',
            data: {'durationMs': 1200},
          ),
          TraceEntryView(
            seq: 2,
            at: 1_700_000_005_000,
            kind: 'assignment.ended',
            ticketId: 'T-dock-diag',
            assignmentId: 'A-diag-2',
            data: {'durationMs': 2400},
          ),
        ];

        final traceCallsAfterHide = fake.calls
            .where((c) => c.startsWith('trace:T-dock-diag'))
            .length;
        final runCallsAfterHide = fake.calls
            .where((c) => c.startsWith('run:'))
            .length;
        final updateCallsAfterHide = fake.calls
            .where((c) => c == 'updates:T-dock-diag')
            .length;

        // Advance 6 seconds of fake time while hidden.
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(seconds: 1));
        }

        expect(
          fake.calls.where((c) => c == 'updates:T-dock-diag').length,
          greaterThan(updateCallsAfterHide),
          reason: 'TicketDetailBloc polling must have ticked while hidden',
        );

        expect(
          fake.calls.where((c) => c.startsWith('trace:T-dock-diag')).length,
          traceCallsAfterHide,
          reason: 'Hidden ticket dock tab must emit zero trace RPCs in diagnostics mode',
        );
        expect(
          fake.calls.where((c) => c.startsWith('run:')).length,
          runCallsAfterHide,
          reason: 'Hidden ticket dock tab must emit zero run-archive RPCs',
        );

        // Switch back to ticket dock tab -> should refresh stale trace and fetch A-diag-2 archive.
        dockCubit.selectTab(RightPanelTab.ticketIdConst);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          fake.calls.where((c) => c.startsWith('trace:T-dock-diag')).length,
          traceCallsAfterHide + 1,
          reason: 'Reactivating ticket tab in diagnostics mode must refresh stale trace with a single deduplicated RPC',
        );
        expect(
          fake.calls.where((c) => c == 'run:A-diag-2').length,
          1,
          reason: 'Reactivating ticket tab in diagnostics mode must fetch new run archive',
        );

        // Unmount cleanly, flush Forui timers, and close manually owned BLoCs
        // before testWidgets asserts !timersPending (addTearDown runs after).
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
        unawaited(plansBloc.close());
        unawaited(sessionBloc.close());
        unawaited(detailBloc.close());
        unawaited(boardCubit.close());
        unawaited(govBloc.close());
        unawaited(dockCubit.close());
        unawaited(layoutCubit.close());
        unawaited(conn.close());
        await tester.pump();
      },
    );

    testWidgets(
      'switching back to ticket dock tab in raw mode skips run/stream catch-up when restricted == true',
      (tester) async {
        WorkerStreamTab.debugTailTimerCreationCount = 0;
        const ticket = TicketSummary(
          id: 'T-dock-restricted',
          shortName: 't-dock-restricted',
          title: 'Dock restricted stream',
          phase: TicketPhase.working,
        );
        final fake = FakeTransport()
          ..currentTickets = [ticket]
          ..ticketActivity['T-dock-restricted'] = [
            _makeActivity(1, target: 'init'),
          ]
          ..ticketTraces['T-dock-restricted'] = const [
            TraceEntryView(
              seq: 1,
              at: 1_700_000_000_000,
              kind: 'assignment.started',
              ticketId: 'T-dock-restricted',
              assignmentId: 'A-dock-restricted',
              data: {
                'assignee': {'profile': 'coder'},
              },
            ),
          ]
          ..runStreams['A-dock-restricted'] = const RunStreamChunk(
            assignmentId: 'A-dock-restricted',
            running: true,
            restricted: true,
            restrictionReason: 'admin required',
            events: [],
            stderr: '',
            nextOffset: 0,
            nextStderrOffset: 0,
          );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: conn);
        final govBloc = GovernanceBloc(connection: conn);
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
          pollInterval: const Duration(seconds: 2),
          connectedPollInterval: const Duration(seconds: 2),
        );
        final sessionBloc = MainSessionBloc(
          connection: conn,
          board: boardCubit,
          detail: detailBloc,
        );
        final plansBloc = PlansBloc(connection: conn);

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          unawaited(plansBloc.close());
          unawaited(sessionBloc.close());
          unawaited(detailBloc.close());
          unawaited(boardCubit.close());
          unawaited(govBloc.close());
          unawaited(dockCubit.close());
          unawaited(layoutCubit.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-dock-restricted',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);

        layoutCubit.selectInspectorTab(InspectorTab.execution);
        dockCubit.openTicketTab('T-dock-restricted');
        detailBloc.add(const TicketPanelOpened('T-dock-restricted'));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: dockCubit),
              BlocProvider<GovernanceBloc>.value(value: govBloc),
              BlocProvider<MainSessionBloc>.value(value: sessionBloc),
              BlocProvider<TicketBoardCubit>.value(value: boardCubit),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<PlansBloc>.value(value: plansBloc),
            ],
            child: _wrapWithForui(
              const SizedBox(
                width: 560,
                height: 820,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        await tester.tap(find.byKey(const Key('shell.execution.mode.raw')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final streamCallsAfterInitial = fake.calls
            .where((c) => c.startsWith('run/stream:'))
            .length;
        final timerCountAfterInitial =
            WorkerStreamTab.debugTailTimerCreationCount;
        expect(streamCallsAfterInitial, 1);

        // Hide ticket dock tab and then switch back.
        dockCubit.openFilesTab(rootPath: '/tmp/alpha', projectName: 'alpha');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        dockCubit.selectTab(RightPanelTab.ticketIdConst);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(seconds: 3));

        expect(
          fake.calls.where((c) => c.startsWith('run/stream:')).length,
          streamCallsAfterInitial,
          reason: 'Reactivating ticket tab must skip run/stream catch-up when restricted == true',
        );
        expect(
          WorkerStreamTab.debugTailTimerCreationCount,
          timerCountAfterInitial,
          reason: 'Restricted run stream must not start a new periodic tail timer on return',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
        unawaited(plansBloc.close());
        unawaited(sessionBloc.close());
        unawaited(detailBloc.close());
        unawaited(boardCubit.close());
        unawaited(govBloc.close());
        unawaited(dockCubit.close());
        unawaited(layoutCubit.close());
        unawaited(conn.close());
        await tester.pump();
      },
    );
  });
}
