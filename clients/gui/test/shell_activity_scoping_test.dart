import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_conversation_view.dart';
import 'package:superagent_gui/features/shell/state/attention_summary.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_scroll_adapter.dart';
import 'package:superagent_gui/features/shell/ui/dock/active_context_dock_tab.dart';
import 'package:superagent_gui/features/shell/ui/sidebar/left_sidebar_pane.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

TicketActivity _makeActivity(
  int id, {
  String status = 'running',
  String? target,
}) {
  return TicketActivity(
    id: id,
    assignmentId: 'A-1',
    kind: 'tool',
    text: 'Bash',
    meta: ActivityMeta(
      callId: 'call-$id',
      tool: 'Bash',
      target: target ?? 'step-$id',
      status: status,
    ),
    at: 1_700_000_000_000 + id * 1000,
  );
}

void main() {
  group('TicketBoardCubit stable tickets identity on ticket.activity', () {
    test('100 consecutive ticket.activity events keep identical(prev.tickets, next.tickets) true and preserve live metadata', () async {
      final fake = FakeTransport();
      fake.currentTickets = [
        const TicketSummary(
          id: 'T-501',
          shortName: 't-501',
          title: 'Streaming worker task',
          role: 'coder',
          phase: TicketPhase.working,
        ),
      ];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final board = TicketBoardCubit(connection: conn);
      addTearDown(() async {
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

      final initialTicketsRef = board.state.tickets;
      final initialTicket = board.state.tickets.first;

      for (var i = 1; i <= 100; i++) {
        final prevBoard = board.state;
        fake.emitHubChange(
          'ticket.activity',
          ticketId: 'T-501',
          activity: _makeActivity(i),
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          identical(prevBoard.tickets, board.state.tickets),
          isTrue,
          reason: 'tickets list reference changed on chunk #$i',
        );
        expect(
          WorkbenchScrollAdapter.chatContentChanged(
            prevDetail: const TicketDetailState(),
            nextDetail: const TicketDetailState(),
            prevSession: const MainSessionState(),
            nextSession: const MainSessionState(),
            prevBoard: prevBoard,
            nextBoard: board.state,
          ),
          isTrue,
          reason: 'WorkbenchScrollAdapter must still detect new activity #$i',
        );
      }

      expect(identical(initialTicketsRef, board.state.tickets), isTrue);
      expect(board.state.activitiesFor('T-501').length, 100);
      expect(board.state.activityCountFor(initialTicket), 100);
      expect(board.state.latestActivityFor(initialTicket)?.id, 100);
      expect(board.state.byId('T-501')?.activityCount, 100);
      expect(board.state.byId('T-501')?.latestActivity?.id, 100);

      // Refresh with a slightly older server snapshot must not drop live metadata.
      fake.currentTickets = [
        TicketSummary(
          id: 'T-501',
          shortName: 't-501',
          title: 'Streaming worker task',
          role: 'coder',
          phase: TicketPhase.working,
          activityCount: 40,
          latestActivity: _makeActivity(40),
        ),
      ];
      await board.refresh();
      final refreshedTicket = board.state.tickets.first;
      expect(board.state.activityCountFor(refreshedTicket), 100);
      expect(board.state.latestActivityFor(refreshedTicket)?.id, 100);

      // Disconnect resets both activities and liveActivityMeta.
      conn.add(const ConnectionDisconnected());
      await conn.stream.firstWhere((s) => !s.isConnected);
      await Future<void>.delayed(Duration.zero);
      expect(board.state.activities, isEmpty);
      expect(board.state.liveActivityMeta, isEmpty);
    });
  });

  group('computeAttentionSummary memoization', () {
    setUp(debugResetAttentionSummaryCache);

    test('reuses cached summary on identical collections and invalidates on snooze/proposal expiry', () {
      final tickets = <TicketSummary>[
        const TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'Needs decision',
          phase: TicketPhase.personReview,
          snoozedUntil: 5000,
        ),
      ];
      const plans = <PlanSummary>[];
      final conversationItems = <ConversationItemView>[
        const ConversationItemView(
          id: 1,
          at: 1000,
          speaker: 'router',
          author: 'router',
          role: 'router',
          text: 'Proposal',
          proposalCard: ControlProposalCardMeta(
            proposalId: 'prop-1',
            domain: 'roles',
            action: 'update',
            riskLevel: 'low',
            status: 'pending',
            summary: 'Run migration',
            expiresAt: 8000,
          ),
        ),
      ];
      const deletedPlanIds = <int>{};
      const pendingQuestions = <int, int>{};

      // At t=2000: ticket is snoozed (until 5000), proposal is pending (expires 8000).
      final s1 = computeAttentionSummary(
        tickets: tickets,
        plans: plans,
        conversationItems: conversationItems,
        deletedPlanIds: deletedPlanIds,
        pendingPlanHumanQuestionCounts: pendingQuestions,
        nowMs: 2000,
      );
      expect(s1.totalCount, 1);
      expect(debugAttentionSummaryComputeCount, 1);

      // At t=4000 (< 5000): cache hit, zero extra compute.
      final s2 = computeAttentionSummary(
        tickets: tickets,
        plans: plans,
        conversationItems: conversationItems,
        deletedPlanIds: deletedPlanIds,
        pendingPlanHumanQuestionCounts: pendingQuestions,
        nowMs: 4000,
      );
      expect(identical(s1, s2), isTrue);
      expect(debugAttentionSummaryComputeCount, 1);

      // At t=5000 (ticket snooze expired): cache miss, recomputes with totalCount = 2.
      final s3 = computeAttentionSummary(
        tickets: tickets,
        plans: plans,
        conversationItems: conversationItems,
        deletedPlanIds: deletedPlanIds,
        pendingPlanHumanQuestionCounts: pendingQuestions,
        nowMs: 5000,
      );
      expect(s3.totalCount, 2);
      expect(debugAttentionSummaryComputeCount, 2);

      // At t=7000 (< 8000): cache hit.
      final s4 = computeAttentionSummary(
        tickets: tickets,
        plans: plans,
        conversationItems: conversationItems,
        deletedPlanIds: deletedPlanIds,
        pendingPlanHumanQuestionCounts: pendingQuestions,
        nowMs: 7000,
      );
      expect(identical(s3, s4), isTrue);
      expect(debugAttentionSummaryComputeCount, 2);

      // At t=8000 (proposal expired): cache miss, recomputes with totalCount = 1.
      final s5 = computeAttentionSummary(
        tickets: tickets,
        plans: plans,
        conversationItems: conversationItems,
        deletedPlanIds: deletedPlanIds,
        pendingPlanHumanQuestionCounts: pendingQuestions,
        nowMs: 8000,
      );
      expect(s5.totalCount, 1);
      expect(debugAttentionSummaryComputeCount, 3);
    });
  });

  group('Shell activity scoping widget benchmarks', () {
    testWidgets(
      'expanded shell: 100 streamed ticket.activity events cause zero rebuilds in unrelated panes, zero computeAttentionSummary scans, and zero _timelinePlan rebuilds',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-on-timeline',
            shortName: 't-on-timeline',
            title: 'Active timeline task',
            role: 'coder',
            phase: TicketPhase.working,
          ),
          const TicketSummary(
            id: 'T-off-timeline',
            shortName: 't-off-timeline',
            title: 'Background worker task',
            role: 'coder',
            phase: TicketPhase.working,
          ),
          const TicketSummary(
            id: 'T-attention',
            shortName: 't-attention',
            title: 'Pending human decision',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
        ];
        fake.currentConversation = [
          const ConversationItemView(
            id: 10,
            at: 1_700_000_000_000,
            speaker: 'person',
            author: 'alice',
            role: 'person',
            ticketId: 'T-on-timeline',
            text: 'Please implement feature X',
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

        // Open the tools-only Right Dock so ActiveContextDockTab is mounted.
        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.byKey(const Key('shell.leftSidebar')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.centerStageHeader')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.rightInspector')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.conversation.workingReply.10')),
          findsOneWidget,
        );

        var leftSidebarRebuilds = 0;
        var centerHeaderRebuilds = 0;
        var composerRebuilds = 0;
        var rightInspectorRebuilds = 0;
        var routerConversationRebuilds = 0;

        debugResetAttentionSummaryCache();
        RouterConversationView.debugTimelinePlanBuildCount = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          if (w is LeftSidebarPane) leftSidebarRebuilds++;
          if (w.runtimeType.toString() == '_CenterHeaderSlot') {
            centerHeaderRebuilds++;
          }
          if (w is WorkbenchComposer) composerRebuilds++;
          if (w is ActiveContextDockTab) rightInspectorRebuilds++;
          if (w is RouterConversationView) routerConversationRebuilds++;
        };

        // Pump 100 consecutive off-timeline ticket.activity events.
        for (var i = 1; i <= 100; i++) {
          fake.emitHubChange(
            'ticket.activity',
            ticketId: 'T-off-timeline',
            activity: _makeActivity(i, target: 'off-step-$i'),
          );
          await tester.pump();
        }

        expect(
          leftSidebarRebuilds,
          0,
          reason: 'LeftSidebarPane must not rebuild',
        );
        expect(
          centerHeaderRebuilds,
          0,
          reason: '_CenterHeaderSlot must not rebuild',
        );
        expect(
          composerRebuilds,
          0,
          reason: 'WorkbenchComposer must not rebuild',
        );
        expect(
          rightInspectorRebuilds,
          0,
          reason: 'ActiveContextDockTab must not rebuild',
        );
        expect(
          routerConversationRebuilds,
          0,
          reason: 'RouterConversationView must not rebuild',
        );
        expect(
          debugAttentionSummaryComputeCount,
          0,
          reason: 'computeAttentionSummary must not run during activity-only stream',
        );
        expect(
          RouterConversationView.debugTimelinePlanBuildCount,
          0,
          reason: '_timelinePlan must stay warm for off-timeline activity',
        );

        // Stream on-timeline ticket.activity events: active card updates without
        // rebuilding unrelated shell panes or _timelinePlan.
        fake.emitHubChange(
          'ticket.activity',
          ticketId: 'T-on-timeline',
          activity: _makeActivity(201, target: 'on-timeline-cmd-1'),
        );
        await tester.pump();
        await tester.pump();

        expect(leftSidebarRebuilds, 0);
        expect(centerHeaderRebuilds, 0);
        expect(composerRebuilds, 0);
        expect(rightInspectorRebuilds, 0);
        expect(routerConversationRebuilds, 0);
        expect(RouterConversationView.debugTimelinePlanBuildCount, 0);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.workingReply.10')),
            matching: find.text('正在处理 · 已调用 1 个工具'),
          ),
          findsOneWidget,
        );

        fake.emitHubChange(
          'ticket.activity',
          ticketId: 'T-on-timeline',
          activity: _makeActivity(202, target: 'on-timeline-cmd-2'),
        );
        await tester.pump();
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.workingReply.10')),
            matching: find.text('正在处理 · 已调用 2 个工具'),
          ),
          findsOneWidget,
        );

        // Verify TicketBoardCubit tracked the 100 off-timeline activity events
        // in-place without rebuilding unrelated panes.
        final boardState = BlocProvider.of<TicketBoardCubit>(
          tester.element(find.byKey(const Key('shell.centerStage'))),
        ).state;
        final offTicket = boardState.tickets.firstWhere(
          (t) => t.id == 'T-off-timeline',
        );
        expect(
          boardState.latestActivityFor(offTicket)?.meta?.target,
          'off-step-100',
        );
        expect(boardState.activityCountFor(offTicket), 100);
      },
    );

    testWidgets(
      'compact shell: 100 streamed ticket.activity events cause zero rebuilds in _CompactBottomNav, _CenterHeaderSlot, and WorkbenchComposer',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = [
          const TicketSummary(
            id: 'T-off-timeline',
            shortName: 't-off-timeline',
            title: 'Background worker task',
            role: 'coder',
            phase: TicketPhase.working,
          ),
          const TicketSummary(
            id: 'T-attention',
            shortName: 't-attention',
            title: 'Pending human decision',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
        ];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(420, 800);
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

        expect(
          find.byKey(const Key('shell.bottomNavigationBar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.nav.workbenchBadge')),
          findsOneWidget,
        );

        var compactBottomNavRebuilds = 0;
        var centerHeaderRebuilds = 0;
        var composerRebuilds = 0;

        debugResetAttentionSummaryCache();
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          final name = w.runtimeType.toString();
          if (name == '_CompactBottomNav') compactBottomNavRebuilds++;
          if (name == '_CenterHeaderSlot') centerHeaderRebuilds++;
          if (w is WorkbenchComposer) composerRebuilds++;
        };

        for (var i = 1; i <= 100; i++) {
          fake.emitHubChange(
            'ticket.activity',
            ticketId: 'T-off-timeline',
            activity: _makeActivity(i, target: 'compact-step-$i'),
          );
          await tester.pump();
        }

        expect(
          compactBottomNavRebuilds,
          0,
          reason: '_CompactBottomNav must not rebuild',
        );
        expect(
          centerHeaderRebuilds,
          0,
          reason: '_CenterHeaderSlot must not rebuild',
        );
        expect(
          composerRebuilds,
          0,
          reason: 'WorkbenchComposer must not rebuild',
        );
        expect(debugAttentionSummaryComputeCount, 0);
      },
    );
  });

  group('Regression guards for TicketBoardCubit and shell selectors', () {
    test('TicketBoardCubit._applyPushedActivity never allocates or replaces state.tickets', () {
      final source = File('lib/features/tickets/state/ticket_board_cubit.dart')
          .readAsStringSync();
      final start = source.indexOf('void _applyPushedActivity(');
      expect(start, greaterThan(0));
      final end = source.indexOf('void searchChanged(', start);
      expect(end, greaterThan(start));
      final body = source.substring(start, end);
      expect(
        body.contains('tickets:'),
        isFalse,
        reason: '_applyPushedActivity must not replace state.tickets on pushed activity',
      );
    });

    test('shell panes do not reintroduce unscoped context.watch<TicketBoardCubit>()', () {
      const filesToGuard = [
        'lib/features/shell/ui/sidebar/left_sidebar_pane.dart',
        'lib/features/shell/ui/lobe_shell_view.dart',
        'lib/features/shell/ui/dock/right_dock_pane.dart',
        'lib/features/shell/ui/dock/active_context_dock_tab.dart',
        'lib/features/shell/ui/dialogs/quick_search_overlay.dart',
      ];
      final ticketBoardWatch = RegExp(
        r'context\.watch<TicketBoardCubit\??>\(\)',
      );
      for (final path in filesToGuard) {
        final src = File(path).readAsStringSync();
        expect(
          ticketBoardWatch.hasMatch(src),
          isFalse,
          reason: '$path must use scoped context.select on TicketBoardCubit',
        );
      }

      final quickSearchSrc = File(
        'lib/features/shell/ui/dialogs/quick_search_overlay.dart',
      ).readAsStringSync();
      expect(
        quickSearchSrc.contains('context.watch<'),
        isFalse,
        reason: 'quick_search_overlay.dart must use scoped context.select instead of context.watch',
      );

      // In center_stage_pane.dart, NavSection.workbench, WorkbenchComposer,
      // and _CenterHeaderSlot must not call context.watch<TicketBoardCubit>().
      final centerSrc = File(
        'lib/features/shell/ui/center/center_stage_pane.dart',
      ).readAsStringSync();
      final workbenchStart = centerSrc.indexOf('NavSection.workbench =>');
      final workStart = centerSrc.indexOf('NavSection.work =>', workbenchStart);
      expect(
        centerSrc
            .substring(workbenchStart, workStart)
            .contains('context.watch<TicketBoardCubit>()'),
        isFalse,
        reason: 'NavSection.workbench must use scoped context.select',
      );
      final composerStart =
          centerSrc.indexOf('return WorkbenchComposer(') - 700;
      final headerEnd = centerSrc.length;
      expect(
        centerSrc
            .substring(composerStart, headerEnd)
            .contains('context.watch<TicketBoardCubit>()'),
        isFalse,
        reason: 'WorkbenchComposer and _CenterHeaderSlot must use scoped context.select',
      );
    });
  });
}
