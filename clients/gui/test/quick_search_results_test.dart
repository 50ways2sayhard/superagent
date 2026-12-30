import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/quick_search_results.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

void main() {
  group('buildQuickSearchItems', () {
    const tickets = [
      TicketSummary(
        id: 'T-app-1',
        shortName: 'oauth-login',
        title: 'Implement OAuth login',
        project: 'app',
        role: 'coder',
        phase: TicketPhase.working,
      ),
      TicketSummary(
        id: 'T-web-2',
        shortName: 'dark-theme',
        title: 'Polish dark theme',
        project: 'web',
        role: 'designer',
        phase: TicketPhase.idle,
      ),
    ];

    const plans = [
      PlanSummary(
        id: 10,
        slug: 'oauth-rollout',
        title: 'OAuth Rollout Plan',
        status: PlanStatus.executing,
        project: 'app',
      ),
      PlanSummary(
        id: 11,
        slug: 'perf-sprint',
        title: 'Performance Sprint',
        status: PlanStatus.drafting,
        project: 'web',
      ),
    ];

    const deliverables = [
      DeliverableView(
        reportId: 101,
        ticketId: 'T-app-1',
        assignmentId: 'A-1',
        role: 'coder',
        status: 'ready',
        kind: 'document',
        title: 'OAuth Architecture Spec',
        filePath: 'docs/oauth.md',
        at: 1700000001000,
      ),
      DeliverableView(
        reportId: 102,
        ticketId: 'T-app-1',
        assignmentId: 'A-1',
        role: 'coder',
        status: 'ready',
        kind: 'handoff',
        title: 'OAuth Internal Handoff',
        at: 1700000002000,
      ),
    ];

    test('filters across tickets, plans, and non-handoff deliverables', () {
      final items = buildQuickSearchItems(
        query: 'oauth',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
        activeWorkTargetLabel: '产物库',
      );

      expect(items.map((e) => e.id).toList(), [
        'ticket:T-app-1',
        'plan:10',
        'deliverable:101',
        'action:applyToWork',
      ]);
      expect(items.last.title, '在「产物库」中筛选「oauth」');
    });

    test('resolves deliverable project from originating ticket', () {
      final items = buildQuickSearchItems(
        query: 'project:app',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
      );

      expect(
        items.any((e) => e.id == 'deliverable:101'),
        isTrue,
        reason: 'Deliverable without direct project inherits ticket project',
      );
      expect(items.any((e) => e.id == 'deliverable:102'), isFalse);
    });

    test('returns applyToWork action even when no entities match', () {
      final items = buildQuickSearchItems(
        query: 'nonexistent-xyz',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
      );

      expect(items.length, 1);
      expect(items.single.kind, QuickSearchResultKind.applyToWork);
    });

    test('lists only commands when query starts with >', () {
      final commands = defaultShellQuickSearchCommands(isMacOs: true);
      final items = buildQuickSearchItems(
        query: '>',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
        commands: commands,
      );

      expect(items.length, commands.length);
      expect(
        items.every((e) => e.kind == QuickSearchResultKind.command),
        isTrue,
      );
      expect(items.first.command?.id, QuickSearchCommandId.toggleRightDock);
      expect(items.first.badge, '⌘⌥B');
    });

    test('filters > commands by Chinese and English keywords', () {
      final commands = defaultShellQuickSearchCommands(isMacOs: false);

      final terminalItems = buildQuickSearchItems(
        query: '> 终端',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
        commands: commands,
      );
      expect(terminalItems.map((e) => e.command?.id).toList(), [
        QuickSearchCommandId.newTerminalTab,
      ]);
      expect(terminalItems.single.badge, 'Ctrl+J');

      final dockItems = buildQuickSearchItems(
        query: '> right dock',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
        commands: commands,
      );
      expect(dockItems.map((e) => e.command?.id).toList(), [
        QuickSearchCommandId.toggleRightDock,
      ]);
    });

    test('omits newTerminalTab command when canCreateTerminal is false', () {
      final commands = defaultShellQuickSearchCommands(
        isMacOs: false,
        canCreateTerminal: false,
      );
      expect(
        commands.any((c) => c.id == QuickSearchCommandId.newTerminalTab),
        isFalse,
      );
    });

    test('matches command keywords in normal search queries too', () {
      final commands = defaultShellQuickSearchCommands(isMacOs: true);
      final items = buildQuickSearchItems(
        query: 'theme',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
        commands: commands,
      );

      expect(
        items.any(
          (e) =>
              e.kind == QuickSearchResultKind.command &&
              e.command?.id == QuickSearchCommandId.toggleTheme,
        ),
        isTrue,
      );
      expect(items.any((e) => e.id == 'ticket:T-web-2'), isTrue);
    });
  });

  testWidgets(
    'opening Quick Search triggers GlobalDeliverablesRequested on demand and displays deliverable matches',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport();
      fake.currentDeliverables = const [
        DeliverableView(
          reportId: 701,
          ticketId: 'T-701',
          ticketTitle: 'OAuth Login',
          assignmentId: 'A-701',
          role: 'coder',
          project: 'app',
          status: 'ready',
          kind: 'document',
          title: 'OAuth Architecture Spec',
          body: 'Detailed architecture notes.',
          at: 7000,
        ),
      ];

      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit(storage: storage);
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:4242',
          token: 'test-token',
        ),
      );
      await tester.pumpAndSettle();

      // Hub connect must not fetch global deliverables before Quick Search or library opens.
      expect(fake.deliverablesCalls, isEmpty);

      // Open Quick Search via Cmd+K -> triggers bounded summary fetch.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.quickSearch.overlay')),
        findsOneWidget,
      );
      expect(fake.deliverablesCalls.length, 1);
      expect(
        fake.deliverablesCalls.single.limit,
        TicketDetailBloc.globalDeliverablesLimit + 1,
      );
      expect(fake.deliverablesCalls.single.includeBody, isFalse);

      // Typing query displays matching deliverable summary.
      await tester.enterText(
        find.byKey(const Key('shell.quickSearch.input')),
        'OAuth',
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.quickSearch.item.deliverable.701')),
        findsOneWidget,
      );

      // Close Quick Search, push a new deliverable + hub.changed, reopen Cmd+K -> refreshes and finds it.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      fake.currentDeliverables = [
        ...fake.currentDeliverables,
        const DeliverableView(
          reportId: 702,
          ticketId: 'T-702',
          ticketTitle: 'New deliverable ticket',
          assignmentId: 'A-702',
          status: 'ready',
          kind: 'document',
          title: 'Freshly Published Spec',
          body: 'New body',
          at: 2000,
        ),
      ];
      fake.hubChangesController.add(
        const HubChangeEvent(kind: 'plan.artifact_published', planId: 2),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(fake.deliverablesCalls.where((c) => c.query == null).length, 2);
      expect(fake.deliverablesCalls.where((c) => c.query == 'OAuth').length, 1);
      await tester.enterText(
        find.byKey(const Key('shell.quickSearch.input')),
        'Freshly Published',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.quickSearch.item.deliverable.702')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'QuickSearchOverlay surfaces truncation notice when global deliverables are truncated',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport();
      final limit = TicketDetailBloc.globalDeliverablesLimit;
      fake.currentDeliverables = [
        for (var i = 0; i < limit + 3; i++)
          DeliverableView(
            reportId: 8000 + i,
            ticketId: 'T-$i',
            ticketTitle: 'Ticket $i',
            assignmentId: 'A-$i',
            status: 'ready',
            kind: 'document',
            title: 'Artifact #$i',
            body: 'Body $i',
            at: 2000000 - i,
          ),
      ];

      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit(storage: storage);
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:4242',
          token: 'test-token',
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.quickSearch.deliverablesTruncated')),
        findsOneWidget,
      );
      expect(find.text('产物仅含最近 $limit 条'), findsOneWidget);
    },
  );
}
