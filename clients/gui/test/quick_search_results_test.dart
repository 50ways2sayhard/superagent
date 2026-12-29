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
        TicketDetailBloc.globalDeliverablesLimit,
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
    },
  );
}
