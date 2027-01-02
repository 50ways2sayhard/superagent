import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/quick_search_results.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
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

      for (final keyword in const ['preview', '预览', 'browser', 'web']) {
        final previewItems = buildQuickSearchItems(
          query: '> $keyword',
          tickets: tickets,
          plans: plans,
          deliverables: deliverables,
          commands: commands,
        );
        expect(previewItems.map((e) => e.command?.id).toList(), [
          QuickSearchCommandId.openPreviewTab,
        ], reason: 'Expected > $keyword to match openPreviewTab');
      }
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

    test('caps per-group matches lazily and handles empty deliverables', () {
      debugResetQuickSearchBuildCount();
      final manyTickets = [
        for (var i = 0; i < 100; i++)
          TicketSummary(
            id: 'T-$i',
            shortName: 'task-$i',
            title: 'OAuth Task $i',
            project: 'app',
            role: 'coder',
            phase: TicketPhase.idle,
          ),
      ];
      final manyPlans = [
        for (var i = 0; i < 50; i++)
          PlanSummary(
            id: i + 1,
            slug: 'plan-$i',
            title: 'OAuth Plan $i',
            status: PlanStatus.executing,
            project: 'app',
          ),
      ];

      final items = buildQuickSearchItems(
        query: 'oauth',
        tickets: manyTickets,
        plans: manyPlans,
        deliverables: const [],
      );

      expect(debugQuickSearchBuildCount, 1);
      expect(
        items.where((i) => i.kind == QuickSearchResultKind.ticket).length,
        8,
      );
      expect(
        items.where((i) => i.kind == QuickSearchResultKind.plan).length,
        8,
      );
      expect(
        items.where((i) => i.kind == QuickSearchResultKind.deliverable),
        isEmpty,
      );
      expect(items.last.kind, QuickSearchResultKind.applyToWork);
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

  testWidgets(
    'QuickSearchOverlay does not recompute search results on hover, arrow keys, parent rebuilds, or unrelated BLoC/Cubit emissions',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport();
      fake.currentTickets = [
        for (var i = 0; i < 200; i++)
          TicketSummary(
            id: 'T-$i',
            shortName: 'task-$i',
            title: 'Implement feature $i with OAuth flow',
            project: i.isEven ? 'app' : 'web',
            role: 'coder',
            phase: i == 0 ? TicketPhase.working : TicketPhase.idle,
          ),
      ];
      fake.currentPlans = [
        for (var i = 0; i < 50; i++)
          PlanDetailView(
            id: i + 1,
            slug: 'plan-$i',
            title: 'OAuth Rollout Plan $i',
            status: PlanStatus.executing,
            project: i.isEven ? 'app' : 'web',
          ),
      ];
      fake.currentDeliverables = [
        for (var i = 0; i < 200; i++)
          DeliverableView(
            reportId: 1000 + i,
            ticketId: 'T-$i',
            ticketTitle: 'Implement feature $i with OAuth flow',
            assignmentId: 'A-$i',
            role: 'coder',
            project: i.isEven ? 'app' : 'web',
            status: 'ready',
            kind: 'document',
            title: 'OAuth Spec Document $i',
            body: 'Detailed architecture notes for item $i',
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

      await tester.enterText(
        find.byKey(const Key('shell.quickSearch.input')),
        'oauth',
      );
      await tester.pumpAndSettle();

      bool isRowSelected(String keyValue) {
        final control = tester.widget<FocusableInteractiveControl>(
          find.byKey(Key(keyValue)),
        );
        return control.selected == true;
      }

      expect(isRowSelected('shell.quickSearch.item.ticket.T-0'), isTrue);
      expect(isRowSelected('shell.quickSearch.item.ticket.T-1'), isFalse);

      debugResetQuickSearchBuildCount();

      // 1. Hovering across rows updates visual selection with 0 search recomputations.
      final row0Center = tester.getCenter(
        find.byKey(const Key('shell.quickSearch.item.ticket.T-0')),
      );
      final row1Center = tester.getCenter(
        find.byKey(const Key('shell.quickSearch.item.ticket.T-1')),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      for (var i = 0; i < 10; i++) {
        await mouse.moveTo(i.isEven ? row1Center : row0Center);
        await tester.pump();
      }
      await mouse.moveTo(row1Center);
      await tester.pump();
      expect(isRowSelected('shell.quickSearch.item.ticket.T-1'), isTrue);
      expect(isRowSelected('shell.quickSearch.item.ticket.T-0'), isFalse);
      expect(
        debugQuickSearchBuildCount,
        0,
        reason: 'Hover transitions must not recompute buildQuickSearchItems',
      );

      // 2. Arrow keys (including repeat) move selection with 0 search recomputations.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(isRowSelected('shell.quickSearch.item.ticket.T-3'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(isRowSelected('shell.quickSearch.item.ticket.T-2'), isTrue);
      expect(
        debugQuickSearchBuildCount,
        0,
        reason: 'Arrow navigation must not recompute buildQuickSearchItems',
      );

      // 3. Unrelated TicketBoardCubit activity emissions trigger 0 recomputations.
      for (var i = 1; i <= 20; i++) {
        fake.emitHubChange(
          'ticket.activity',
          ticketId: 'T-0',
          activity: TicketActivity(
            id: i,
            assignmentId: 'A-0',
            kind: 'tool',
            text: 'Bash',
            meta: ActivityMeta(
              callId: 'call-$i',
              tool: 'Bash',
              target: 'step-$i',
              status: 'running',
            ),
            at: 1700000000000 + i * 1000,
          ),
        );
        await tester.pump();
      }
      expect(
        debugQuickSearchBuildCount,
        0,
        reason: 'Unrelated TicketBoardCubit activity updates must not recompute search',
      );

      // 4. Unrelated ShellLayoutCubit update (also rebuilding LobeShellView and
      //    allocating a fresh commands list) triggers 0 recomputations.
      layoutCubit.toggleLeftSidebar();
      await tester.pumpAndSettle();
      expect(
        debugQuickSearchBuildCount,
        0,
        reason: 'Unrelated ShellLayoutCubit changes and equal command list reallocation must not recompute search',
      );

      // 5. Unrelated TicketDetailBloc and PlansBloc emissions trigger 0 recomputations.
      final overlayCtx = tester.element(
        find.byKey(const Key('shell.quickSearch.overlay')),
      );
      overlayCtx.read<TicketDetailBloc>().add(const TicketPanelOpened('T-0'));
      overlayCtx.read<PlansBloc>().add(
        const PlanFilterChanged(searchQuery: 'status:executing'),
      );
      await tester.pumpAndSettle();
      expect(
        debugQuickSearchBuildCount,
        0,
        reason: 'Unrelated TicketDetailBloc/PlansBloc emissions must not recompute search',
      );

      // 6. Switching to Artifacts DOES recompute and updates the applyToWork label.
      layoutCubit.selectSection(NavSection.artifacts);
      await tester.pumpAndSettle();
      expect(debugQuickSearchBuildCount, 1);
      expect(find.text('在「产物」中筛选「oauth」'), findsOneWidget);

      // 7. Narrowing the query DOES recompute and resets selection to 0:
      //    once immediately for local matches, and once more when the debounced
      //    Hub remoteDeliverables response arrives and invalidates the cache.
      debugResetQuickSearchBuildCount();
      await tester.enterText(
        find.byKey(const Key('shell.quickSearch.input')),
        'T-199',
      );
      await tester.pump();
      expect(debugQuickSearchBuildCount, 1);
      await tester.pumpAndSettle();
      expect(debugQuickSearchBuildCount, 2);
      expect(isRowSelected('shell.quickSearch.item.ticket.T-199'), isTrue);

      // 8. Shrinking the ticket dataset while selection is at the end clamps selection
      //    safely without throwing on Enter activation.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(isRowSelected('shell.quickSearch.applyToWork'), isTrue);

      fake.currentTickets = const [
        TicketSummary(
          id: 'T-only',
          shortName: 'only',
          title: 'Only remaining ticket',
          project: 'app',
          role: 'coder',
          phase: TicketPhase.idle,
        ),
      ];
      await overlayCtx.read<TicketBoardCubit>().refresh();
      await tester.pumpAndSettle();
      // T-199 ticket no longer matches; only deliverable 1199 + applyToWork remain
      // (or applyToWork alone). Selection must stay valid and in bounds.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.quickSearch.overlay')), findsNothing);
    },
  );
}
