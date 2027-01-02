import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_stage.dart'
    show debugBoardListSortCount;
import 'package:superagent_gui/features/tickets/ui/shared/ticket_actions.dart';

import 'support/fake_transport.dart';

Future<
  ({
    ConnectionBloc bloc,
    ShellLayoutCubit layoutCubit,
    RightDockCubit dockCubit,
    BuildContext shellContext,
    FakeTransport fake,
  })
>
_pumpWorkShell(
  WidgetTester tester, {
  FakeTransport? fake,
  Size size = const Size(1440, 900),
}) async {
  SharedPreferences.setMockInitialValues(const {});
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final transport =
      fake ??
      FakeTransport(
        initialProjects: const [
          ProjectView(
            name: 'app',
            kind: 'local',
            path: '/tmp/app',
            ownerRole: 'coder',
          ),
          ProjectView(
            name: 'web',
            kind: 'local',
            path: '/tmp/web',
            ownerRole: 'coder',
          ),
        ],
        initialTickets: const [
          TicketSummary(
            id: 'T-app-1',
            shortName: 'auth-flow',
            title: 'Implement OAuth login',
            project: 'app',
            role: 'coder',
            phase: TicketPhase.working,
          ),
          TicketSummary(
            id: 'T-app-2',
            shortName: 'billing-ui',
            title: 'Review billing settings',
            project: 'app',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
          TicketSummary(
            id: 'T-web-1',
            shortName: 'landing-copy',
            title: 'Update landing page copy',
            project: 'web',
            role: 'coder',
            phase: TicketPhase.personAnswer,
          ),
        ],
      );
  final bloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
    storage: storage,
  );
  final layoutCubit = ShellLayoutCubit(storage: storage);

  tester.view.physicalSize = size;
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
      hubUrl: 'http://127.0.0.1:7788',
      token: 'alice-token',
    ),
  );
  await tester.pumpAndSettle();

  final shellContext = tester.element(
    find.byKey(const Key('shell.expandedLayout')),
  );
  return (
    bloc: bloc,
    layoutCubit: layoutCubit,
    dockCubit: shellContext.read<RightDockCubit>(),
    shellContext: shellContext,
    fake: transport,
  );
}

void main() {
  group('Work Stage Consolidation', () {
    testWidgets(
      'unified Work stage switches across 4 modes (kanban, list, plans, deps) preserving project scope and search query',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'web',
              kind: 'local',
              path: '/tmp/web',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'auth-flow',
              title: 'Implement OAuth login',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
            ),
            TicketSummary(
              id: 'T-app-2',
              shortName: 'billing-ui',
              title: 'Review billing settings',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-web-1',
              shortName: 'landing-copy',
              title: 'Update landing page copy',
              project: 'web',
              role: 'coder',
              phase: TicketPhase.personAnswer,
            ),
          ],
        );
        fake.currentPlans = const [
          PlanDetailView(
            id: 1,
            slug: 'app-oauth-plan',
            title: 'App OAuth Rollout',
            project: 'app',
            status: PlanStatus.executing,
            completedTaskCount: 1,
            totalTaskCount: 2,
            createdAt: 1000,
            updatedAt: 2000,
          ),
          PlanDetailView(
            id: 2,
            slug: 'web-copy-plan',
            title: 'Web Copy Refresh',
            project: 'web',
            status: PlanStatus.pendingReview,
            completedTaskCount: 0,
            totalTaskCount: 1,
            createdAt: 1000,
            updatedAt: 2000,
          ),
        ];

        final env = await _pumpWorkShell(tester, fake: fake);

        // Split sidebar entries: Tasks ('shell.nav.work') and Plans ('shell.nav.plans').
        expect(find.byKey(const Key('shell.nav.work')), findsOneWidget);
        expect(find.byKey(const Key('shell.nav.board')), findsNothing);
        expect(find.byKey(const Key('shell.nav.plans')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.work);
        expect(env.layoutCubit.state.boardViewMode, 'kanban');
        expect(
          find.byKey(const Key('shell.board.card.T-app-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.card.T-app-2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.card.T-web-1')),
          findsOneWidget,
        );

        // Scope to project 'app' and enter a search query.
        final boardCubit = env.shellContext.read<TicketBoardCubit>();
        boardCubit.projectScopeChanged('app');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.card.T-web-1')), findsNothing);

        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          'OAuth',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.card.T-app-1')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.board.card.T-app-2')), findsNothing);

        // Switch to List mode -> scope & search preserved.
        await tester.tap(find.byKey(const Key('shell.board.view.list')));
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.boardViewMode, 'list');
        expect(boardCubit.state.selectedProjectScope, 'app');
        expect(boardCubit.state.searchQuery, 'OAuth');
        expect(
          find.byKey(const Key('shell.board.list.row.T-app-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-app-2')),
          findsNothing,
        );

        // Switch to Plans nav -> project scope preserved (only app plan visible).
        await tester.tap(find.byKey(const Key('shell.nav.plans')));
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.plans);
        expect(
          find.byKey(const Key('plans.item.app-oauth-plan')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('plans.item.web-copy-plan')), findsNothing);

        // Plans has no inline deps/artifacts switcher anymore; Artifacts is top-level.
        expect(find.byKey(const Key('shell.plans.view.deps')), findsNothing);
        expect(
          find.byKey(const Key('shell.plans.view.artifacts')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('shell.nav.artifacts')));
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.artifacts);
        expect(boardCubit.state.selectedProjectScope, 'app');
        expect(boardCubit.state.searchQuery, 'OAuth');

        // Back to Tasks Kanban -> still filtered to T-app-1.
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.view.kanban')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.view.kanban')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.card.T-app-1')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.board.card.T-app-2')), findsNothing);
      },
    );

    testWidgets(
      'inline 4-tab TicketInspectorPane opens and closes inside Work stage without disturbing Right Dock active tab',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-101',
              shortName: 'auth-flow',
              title: 'Implement OAuth login',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
          ],
          initialActivity: const {
            'T-101': [
              TicketActivity(
                id: 1,
                assignmentId: 'A-1',
                kind: 'tool',
                text: 'Edited lib/auth.dart',
                at: 1000,
              ),
            ],
          },
        );

        final env = await _pumpWorkShell(tester, fake: fake);

        // Open a Files tab in Right Dock and keep Right Dock open.
        final filesTab = env.dockCubit.openFilesTab(
          rootPath: '/tmp/app',
          projectName: 'app',
        );
        expect(filesTab, isNotNull);
        env.layoutCubit.openInspector();
        await tester.pumpAndSettle();
        expect(env.dockCubit.state.activeTabId, filesTab!.id);

        // Navigate to Work stage and tap a ticket card to open inline TicketInspectorPane.
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();

        final inspector = find.byKey(const Key('shell.ticketInspector'));
        expect(inspector, findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );

        // Ticket tab becomes active inside the unified Right Dock while the
        // Files tab remains mounted and one tap away.
        expect(env.dockCubit.state.activeTabId, RightPanelTab.ticketIdConst);
        expect(env.layoutCubit.state.rightInspectorOpen, isTrue);

        // Cycle through the 3 deduplicated ticket inspector tabs: 对话, 产物, 执行过程.
        for (final key in const [
          Key('shell.inspectorTab.artifacts'),
          Key('shell.inspectorTab.execution'),
          Key('shell.inspectorTab.tasks'),
        ]) {
          await tester.tap(
            find.descendant(of: inspector, matching: find.byKey(key)),
          );
          await tester.pumpAndSettle();
        }
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.context')),
          findsNothing,
        );

        // Closing the ticket tab returns the Right Dock to the preserved Files tab.
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();
        expect(inspector, findsNothing);
        expect(env.dockCubit.state.activeTabId, filesTab.id);
        expect(env.layoutCubit.state.rightInspectorOpen, isTrue);
      },
    );

    testWidgets(
      'Right Dock starts empty with launcher menu and opens Context/Files/Terminal on demand',
      (tester) async {
        final env = await _pumpWorkShell(tester);

        // Open Right Dock -> shows launcher menu with no pinned context tab.
        env.layoutCubit.openInspector();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.rightInspector')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightDock.launcher')),
          findsOneWidget,
        );
        expect(env.dockCubit.state.tabs, isEmpty);

        // Launch Active Context on demand.
        await tester.tap(
          find.byKey(const Key('shell.rightDock.launch.context')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightDock.activeContext')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.tasksTab')),
          findsNothing,
        );
        expect(
          env.dockCubit.state.tabs.map((t) => t.kind).toList(),
          equals([RightPanelTabKind.context]),
        );

        // Opening a terminal tab adds a tool tab alongside Active Context.
        final termTab = env.dockCubit.openTerminalTab(
          cwd: '/tmp/app',
          projectName: 'app',
        );
        expect(termTab, isNotNull);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(env.dockCubit.state.tabs.length, 2);
        expect(env.dockCubit.state.activeTabId, termTab!.id);

        // On-demand Active Context tab and terminal tab can both be closed.
        env.dockCubit.closeTab(RightPanelTab.contextId);
        expect(env.dockCubit.state.tabs.length, 1);
        expect(env.dockCubit.state.activeTabId, termTab.id);
        env.dockCubit.closeTab(termTab.id);
        expect(env.dockCubit.state.tabs, isEmpty);
        expect(env.dockCubit.state.activeTabId, isEmpty);

        // Opening a ticket shows TicketInspectorPane in the unified Right Dock.
        env.layoutCubit.openWork(mode: 'kanban');
        openTicketInRightPanel(env.shellContext, 'T-app-1');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(env.layoutCubit.state.section, NavSection.work);
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
      },
    );

    testWidgets(
      'TicketInspectorPane artifacts tab badge excludes handoff deliverables and ContextSnapshotView avoids duplicate keys with Right Dock',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-101',
              shortName: 'auth-flow',
              title: 'Implement OAuth login',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
          ],
        );
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 1,
            ticketId: 'T-101',
            ticketTitle: 'Implement OAuth login',
            assignmentId: 'A-1',
            role: 'coder',
            project: 'app',
            status: 'ready',
            kind: 'report',
            title: 'Visible Report',
            body: 'Body',
            at: 2000,
          ),
          DeliverableView(
            reportId: 2,
            ticketId: 'T-101',
            ticketTitle: 'Implement OAuth login',
            assignmentId: 'A-2',
            role: 'coder',
            project: 'app',
            status: 'ready',
            kind: 'handoff',
            title: 'Hidden Handoff',
            body: 'Internal',
            at: 3000,
          ),
        ];

        final env = await _pumpWorkShell(tester, fake: fake);

        // Keep Right Dock open on Active Context tab.
        env.layoutCubit.openInspector();
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();

        // Tab badge counts only non-handoff deliverables: 产物 (1), not 产物 (2).
        expect(find.text('产物 (1)'), findsOneWidget);
        expect(find.text('产物 (2)'), findsNothing);

        // Open Context explicitly from Dock `+` menu alongside the ticket tab.
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.context')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightDock.activeContext')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.context')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Ctrl+K opens non-destructive quick-search over PlanDetailPane and TicketInspectorPane and Escape restores context',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'auth-flow',
              title: 'Implement OAuth login',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
            ),
          ],
        );
        fake.currentPlans = const [
          PlanDetailView(
            id: 10,
            slug: 'auth-rollout',
            title: 'Auth Rollout Plan',
            status: PlanStatus.executing,
            project: 'app',
            completedTaskCount: 0,
            totalTaskCount: 1,
            updatedAt: 1700000010000,
          ),
        ];
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 301,
            ticketId: 'T-app-1',
            assignmentId: 'A-1',
            project: 'app',
            role: 'coder',
            status: 'ready',
            kind: 'document',
            title: 'OAuth Architecture Spec',
            filePath: 'docs/oauth.md',
            at: 1700000020000,
          ),
        ];
        final env = await _pumpWorkShell(tester, fake: fake);
        env.layoutCubit.openWork(mode: 'plans');
        await tester.pumpAndSettle();

        // Drill into Plan #10.
        final plansBloc = env.shellContext.read<PlansBloc>();
        plansBloc.add(const PlanSelected(10));
        await tester.pumpAndSettle();
        expect(plansBloc.state.selectedPlanId, 10);
        expect(find.byKey(const Key('plans.searchField')), findsNothing);

        // Press Ctrl+K -> opens quick-search overlay with immediate input focus
        // without clearing selectedPlanId or changing section.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        expect(plansBloc.state.selectedPlanId, 10);
        expect(env.layoutCubit.state.section, NavSection.plans);
        expect(fake.calls.contains('deliverables:*'), isTrue);
        final quickSearchEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.quickSearch.input')),
            matching: find.byType(EditableText),
          ),
        );
        expect(quickSearchEditable.focusNode.hasFocus, isTrue);

        // Press Escape -> closes overlay and keeps Plan #10 open.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(plansBloc.state.selectedPlanId, 10);
        expect(env.layoutCubit.state.section, NavSection.plans);

        // Open TicketInspectorPane in the unified Right Dock on narrow viewport.
        final ticketDetailBloc = env.shellContext.read<TicketDetailBloc>();
        tester.view.physicalSize = const Size(760, 900);
        await tester.pumpAndSettle();
        final narrowCtx = tester.element(
          find.byKey(const Key('shell.centerStage')),
        );
        openTicketInRightPanel(narrowCtx, 'T-app-1');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
        expect(ticketDetailBloc.state.openTicketId, 'T-app-1');

        // Press Ctrl+K -> opens overlay without closing TicketInspectorPane.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        expect(ticketDetailBloc.state.openTicketId, 'T-app-1');

        // Press Escape -> dismisses overlay and leaves TicketInspectorPane intact.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
        expect(ticketDetailBloc.state.openTicketId, 'T-app-1');
      },
    );

    testWidgets(
      'quick-search aggregates tickets, plans, and deliverables, navigates on Enter, and focuses Deliverables search bar',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'oauth-login',
              title: 'OAuth Login Ticket',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
            ),
          ],
        );
        fake.currentPlans = const [
          PlanDetailView(
            id: 10,
            slug: 'oauth-plan',
            title: 'OAuth Rollout Plan',
            status: PlanStatus.executing,
            project: 'app',
            completedTaskCount: 0,
            totalTaskCount: 1,
            updatedAt: 1700000010000,
          ),
        ];
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 401,
            ticketId: 'T-app-1',
            assignmentId: 'A-1',
            project: 'app',
            role: 'coder',
            status: 'ready',
            kind: 'document',
            title: 'OAuth Design Spec',
            filePath: 'docs/oauth-spec.md',
            at: 1700000020000,
          ),
          DeliverableView(
            reportId: 402,
            ticketId: 'T-app-1',
            assignmentId: 'A-1',
            project: 'app',
            role: 'coder',
            status: 'ready',
            kind: 'handoff',
            title: 'OAuth Internal Handoff',
            at: 1700000021000,
          ),
        ];
        final env = await _pumpWorkShell(tester, fake: fake);

        // Open quick-search from Workbench (Main Session) with Cmd+K.
        env.layoutCubit.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );

        // Type 'OAuth' -> shows ticket, plan, and non-handoff deliverable (excludes handoff).
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'OAuth',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.item.ticket.T-app-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.quickSearch.item.plan.10')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.quickSearch.item.deliverable.401')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.quickSearch.item.deliverable.402')),
          findsNothing,
        );

        // ArrowDown moves highlight from ticket (index 0) to plan (index 1); Enter opens Plan #10.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(env.layoutCubit.state.section, NavSection.plans);
        expect(env.shellContext.read<PlansBloc>().state.selectedPlanId, 10);

        // Switch to Artifacts nav, open quick-search, type a query,
        // and confirm applyToWork to verify Deliverables searchFocusNode wiring.
        env.shellContext.read<PlansBloc>().add(const PlanCleared());
        env.layoutCubit.openWork(mode: 'artifacts');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.artifactsSearch')),
          findsOneWidget,
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'Design',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.quickSearch.applyToWork')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(env.layoutCubit.state.section, NavSection.artifacts);
        final artifactsEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.artifactsSearch')),
            matching: find.byType(EditableText),
          ),
        );
        expect(artifactsEditable.controller.text, 'Design');
        expect(artifactsEditable.focusNode.hasFocus, isTrue);
      },
    );

    testWidgets(
      'applyToWork from Workbench routes query to persisted artifacts or plans Work search bar',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'oauth-login',
              title: 'OAuth Login Ticket',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
            ),
          ],
        );
        fake.currentPlans = const [
          PlanDetailView(
            id: 10,
            slug: 'oauth-plan',
            title: 'OAuth Rollout Plan',
            status: PlanStatus.executing,
            project: 'app',
            completedTaskCount: 0,
            totalTaskCount: 1,
            updatedAt: 1700000010000,
          ),
        ];
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 401,
            ticketId: 'T-app-1',
            assignmentId: 'A-1',
            project: 'app',
            role: 'coder',
            status: 'ready',
            kind: 'document',
            title: 'OAuth Design Spec',
            filePath: 'docs/oauth-spec.md',
            at: 1700000020000,
          ),
        ];
        final env = await _pumpWorkShell(tester, fake: fake);

        // 1. Navigate to Artifacts, then navigate to Workbench.
        env.layoutCubit.openWork(mode: 'artifacts');
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.artifacts);
        env.layoutCubit.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.workbench);

        // Open quick-search from Workbench, type 'Spec', and invoke applyToWork.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'Spec',
        );
        await tester.pumpAndSettle();
        expect(find.text('在「看板」中筛选「Spec」'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.quickSearch.applyToWork')),
        );
        await tester.pumpAndSettle();

        expect(env.layoutCubit.state.section, NavSection.work);
        expect(
          env.shellContext.read<TicketBoardCubit>().state.searchQuery,
          'Spec',
        );
        final boardEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.board.searchField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(boardEditable.controller.text, 'Spec');
        expect(boardEditable.focusNode.hasFocus, isTrue);

        // 2. From Artifacts section, Quick Search routes query to artifactsSearch.
        env.layoutCubit.selectSection(NavSection.artifacts);
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.artifacts);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'Spec',
        );
        await tester.pumpAndSettle();
        expect(find.text('在「产物」中筛选「Spec」'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.quickSearch.applyToWork')),
        );
        await tester.pumpAndSettle();
        expect(
          env.shellContext.read<TicketBoardCubit>().state.artifactsSearchQuery,
          'Spec',
        );

        // 3. From Plans, Quick Search routes query to plans.searchField.
        env.layoutCubit.openPlans();
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'Rollout',
        );
        await tester.pumpAndSettle();
        expect(find.text('在「计划」中筛选「Rollout」'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.quickSearch.applyToWork')),
        );
        await tester.pumpAndSettle();

        expect(env.layoutCubit.state.section, NavSection.plans);
        expect(env.shellContext.read<PlansBloc>().state.searchQuery, 'Rollout');
        final plansEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('plans.searchField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(plansEditable.controller.text, 'Rollout');
        expect(plansEditable.focusNode.hasFocus, isTrue);
      },
    );

    testWidgets(
      'quick-search scrolls bidirectionally, handles wrap-around, resets scroll on query/clear, keeps focus on interior tap, and ignores stationary cursor during scroll',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: [
            for (var i = 0; i < 5; i++)
              TicketSummary(
                id: 'T-qs-$i',
                shortName: 'qs-$i',
                title: 'Quick Search Ticket $i',
                project: 'app',
                role: 'coder',
                phase: TicketPhase.working,
              ),
          ],
        );
        fake.currentPlans = [
          for (var i = 0; i < 5; i++)
            PlanDetailView(
              id: 100 + i,
              slug: 'qs-plan-$i',
              title: 'Quick Search Plan $i',
              status: PlanStatus.executing,
              project: 'app',
              completedTaskCount: 0,
              totalTaskCount: 1,
              updatedAt: 1700000010000 + i,
            ),
        ];
        fake.currentDeliverables = [
          for (var i = 0; i < 5; i++)
            DeliverableView(
              reportId: 500 + i,
              ticketId: 'T-qs-0',
              assignmentId: 'A-1',
              project: 'app',
              role: 'coder',
              status: 'ready',
              kind: 'document',
              title: 'Quick Search Deliverable $i',
              filePath: 'docs/qs-$i.md',
              at: 1700000020000 + i,
            ),
        ];
        final rowKeys = <Key>[
          for (var i = 0; i < 5; i++)
            Key('shell.quickSearch.item.ticket.T-qs-$i'),
          for (var i = 0; i < 5; i++)
            Key('shell.quickSearch.item.plan.${100 + i}'),
          for (var i = 0; i < 5; i++)
            Key('shell.quickSearch.item.deliverable.${500 + i}'),
          const Key('shell.quickSearch.applyToWork'),
        ];

        bool isRowSelected(Key rowKey) {
          final container = tester.widget<Container>(
            find
                .descendant(
                  of: find.byKey(rowKey),
                  matching: find.byType(Container),
                )
                .first,
          );
          final decoration = container.decoration as BoxDecoration?;
          return decoration?.color != null &&
              decoration!.color != Colors.transparent;
        }

        await _pumpWorkShell(tester, fake: fake);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        final scrollableFinder = find.descendant(
          of: find.byKey(const Key('shell.quickSearch.resultsScroll')),
          matching: find.byType(Scrollable),
        );
        expect(scrollableFinder, findsOneWidget);
        ScrollPosition scrollPos() =>
            tester.state<ScrollableState>(scrollableFinder).position;
        Rect scrollRect() => tester.getRect(scrollableFinder);

        expect(scrollPos().maxScrollExtent, greaterThan(0));
        expect(scrollPos().pixels, 0);
        expect(isRowSelected(rowKeys[0]), isTrue);

        // Downward navigation past viewport bottom scrolls selected row into view.
        for (var i = 0; i < 14; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        expect(isRowSelected(rowKeys[14]), isTrue);
        expect(scrollPos().pixels, greaterThan(0));
        final row14Rect = tester.getRect(find.byKey(rowKeys[14]));
        expect(row14Rect.top, greaterThanOrEqualTo(scrollRect().top - 0.5));
        expect(row14Rect.bottom, lessThanOrEqualTo(scrollRect().bottom + 0.5));

        // Upward navigation step-by-step keeps every newly selected row inside viewport.
        for (var i = 13; i >= 0; i--) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pumpAndSettle();
          expect(isRowSelected(rowKeys[i]), isTrue);
          final rect = tester.getRect(find.byKey(rowKeys[i]));
          expect(
            rect.top,
            greaterThanOrEqualTo(scrollRect().top - 0.5),
            reason: 'row $i top must remain visible above viewport top',
          );
          expect(
            rect.bottom,
            lessThanOrEqualTo(scrollRect().bottom + 0.5),
            reason: 'row $i bottom must remain visible above viewport bottom',
          );
        }
        expect(scrollPos().pixels, 0);

        // Wrap-around: ArrowUp from first -> jumps to last (applyToWork).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(isRowSelected(rowKeys.last), isTrue);
        expect(scrollPos().pixels, scrollPos().maxScrollExtent);
        final lastRect = tester.getRect(find.byKey(rowKeys.last));
        expect(lastRect.bottom, lessThanOrEqualTo(scrollRect().bottom + 0.5));

        // Wrap-around: ArrowDown from last -> jumps back to first.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(isRowSelected(rowKeys.first), isTrue);
        expect(scrollPos().pixels, 0);
        final firstRect = tester.getRect(find.byKey(rowKeys.first));
        expect(firstRect.top, greaterThanOrEqualTo(scrollRect().top - 0.5));

        // Typing a query and clearing resets scroll position back to top.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(scrollPos().pixels, scrollPos().maxScrollExtent);
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'Quick',
        );
        await tester.pumpAndSettle();
        expect(scrollPos().pixels, 0);
        expect(isRowSelected(rowKeys.first), isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(scrollPos().pixels, greaterThan(0));
        await tester.tap(find.byKey(const Key('shell.quickSearch.clear')));
        await tester.pumpAndSettle();
        expect(scrollPos().pixels, 0);
        expect(isRowSelected(rowKeys.first), isTrue);

        // Tapping non-interactive interior padding keeps input focused for keyboard nav.
        final overlayRect = tester.getRect(
          find.byKey(const Key('shell.quickSearch.overlay')),
        );
        await tester.tapAt(overlayRect.topLeft + const Offset(8, 8));
        await tester.pumpAndSettle();
        final searchEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.quickSearch.input')),
            matching: find.byType(EditableText),
          ),
        );
        expect(searchEditable.focusNode.hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(isRowSelected(rowKeys[1]), isTrue);

        // Stationary mouse cursor parked over a visible row must not steal selection during scroll.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(
          location: tester.getCenter(find.byKey(rowKeys[2])),
        );
        await mouse.moveTo(tester.getCenter(find.byKey(rowKeys[2])));
        await tester.pumpAndSettle();
        expect(isRowSelected(rowKeys[2]), isTrue);

        for (var i = 3; i <= 14; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
          expect(
            isRowSelected(rowKeys[i]),
            isTrue,
            reason: 'stationary cursor must not hijack selection on step $i',
          );
        }
        expect(scrollPos().pixels, greaterThan(0));
      },
    );

    testWidgets(
      'Cmd+K works with no input focused, after composer unfocus, when focus escapes to route/root scope, and stays blocked behind modal dialogs',
      (tester) async {
        final env = await _pumpWorkShell(tester);
        env.layoutCubit.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();

        // Focus composer, then tap outside so onTapOutside unfocuses it.
        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.tap(composerField);
        await tester.pumpAndSettle();
        final composerEditable = tester.widget<EditableText>(
          find.descendant(
            of: composerField,
            matching: find.byType(EditableText),
          ),
        );
        expect(composerEditable.focusNode.hasFocus, isTrue);

        await tester.tap(find.byKey(const Key('shell.centerStageHeader')));
        await tester.pumpAndSettle();
        expect(composerEditable.focusNode.hasFocus, isFalse);

        // Cmd+K opens quick-search with no input focused.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        // Explicitly unfocus out to route/root scope; late key handler still catches Cmd+K.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        // Modal dialog above shell blocks Cmd+K until dismissed.
        showDialog<void>(
          context: env.shellContext,
          builder: (ctx) => const AlertDialog(
            key: Key('test.blockingModalDialog'),
            content: Text('Modal'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('test.blockingModalDialog')),
          findsOneWidget,
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        Navigator.of(env.shellContext).pop();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.blockingModalDialog')), findsNothing);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'openTicketInRightPanel keeps plans mode when already in Work plans, and switches to kanban from outside Work',
      (tester) async {
        final env = await _pumpWorkShell(tester);

        // Inside Work -> plans mode: opening a ticket keeps boardViewMode == 'plans'.
        env.layoutCubit.openWork(mode: 'plans');
        await tester.pumpAndSettle();
        openTicketInRightPanel(env.shellContext, 'T-app-1');
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.plans);
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);

        // Navigate away to Workbench.
        env.layoutCubit.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();

        // Opening a ticket from outside Work stays on Workbench and opens it in Right Dock.
        openTicketInRightPanel(env.shellContext, 'T-app-1');
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.workbench);
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
      },
    );

    testWidgets(
      'un-scoped standalone questions/proposals stay visible under active project scope and Pass-4 unloaded plan questions render in 待你决定',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'web',
              kind: 'local',
              path: '/tmp/web',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'app-1',
              title: 'App review ticket',
              project: 'app',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-web-1',
              shortName: 'web-1',
              title: 'Web review ticket',
              project: 'web',
              phase: TicketPhase.personReview,
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 501,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Need decision',
              at: 1700000001000,
              questionCard: QuestionCardMeta(
                questionId: 'q-unscoped-1',
                callerKind: 'router',
                status: 'pending',
                title: 'Unscoped question',
                questions: [
                  QuestionItemMeta(id: 'q1', prompt: 'Should we deploy now?'),
                ],
              ),
            ),
            ConversationItemView(
              id: 502,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Need proposal approval',
              at: 1700000002000,
              proposalCard: ControlProposalCardMeta(
                proposalId: 'prop-unscoped-1',
                domain: 'config',
                action: 'update',
                riskLevel: 'medium',
                summary: 'Unscoped proposal',
                status: 'pending',
                expiresAt: 0,
              ),
            ),
            ConversationItemView(
              id: 503,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Unloaded plan question',
              at: 1700000003000,
              questionCard: QuestionCardMeta(
                questionId: 'q-unloaded-plan-99',
                callerKind: 'plan',
                planId: 99,
                status: 'pending',
                title: 'Plan 99 clarification',
                questions: [
                  QuestionItemMeta(id: 'q1', prompt: 'Confirm rollout order?'),
                ],
              ),
            ),
          ],
        );

        final env = await _pumpWorkShell(tester, fake: fake);

        // Select project scope 'app' and open Work Kanban.
        env.shellContext.read<TicketBoardCubit>().projectScopeChanged('app');
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        // 'app' ticket is visible; 'web' ticket is filtered out.
        expect(
          find.byKey(const Key('shell.board.card.T-app-1')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.board.card.T-web-1')), findsNothing);

        // Un-scoped standalone question, proposal, and unloaded-plan question
        // remain visible (matching attention_summary.dart's un-scoped semantics).
        expect(
          find.byKey(const Key('shell.questionAttentionTile.q-unscoped-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.proposalAttentionTile.prop-unscoped-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.questionAttentionTile.q-unloaded-plan-99'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Plans tab search is decoupled from TicketBoardCubit while preserving selectedProjectScope across tabs',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'web',
              kind: 'local',
              path: '/tmp/web',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'auth-flow',
              title: 'Implement OAuth login',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
            ),
            TicketSummary(
              id: 'T-web-1',
              shortName: 'landing-copy',
              title: 'Update landing page copy',
              project: 'web',
              role: 'coder',
              phase: TicketPhase.personAnswer,
            ),
          ],
        );
        fake.currentPlans = const [
          PlanDetailView(
            id: 1,
            slug: 'app-oauth-plan',
            title: 'App OAuth Rollout',
            project: 'app',
            status: PlanStatus.executing,
            completedTaskCount: 1,
            totalTaskCount: 2,
            createdAt: 1000,
            updatedAt: 2000,
          ),
          PlanDetailView(
            id: 2,
            slug: 'app-billing-plan',
            title: 'App Billing Cleanup',
            project: 'app',
            status: PlanStatus.pendingReview,
            completedTaskCount: 0,
            totalTaskCount: 1,
            createdAt: 1000,
            updatedAt: 2000,
          ),
          PlanDetailView(
            id: 3,
            slug: 'web-copy-plan',
            title: 'Web Copy Refresh',
            project: 'web',
            status: PlanStatus.pendingReview,
            completedTaskCount: 0,
            totalTaskCount: 1,
            createdAt: 1000,
            updatedAt: 2000,
          ),
        ];

        final env = await _pumpWorkShell(tester, fake: fake);

        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();

        final boardCubit = env.shellContext.read<TicketBoardCubit>();
        final plansBloc = env.shellContext.read<PlansBloc>();
        boardCubit.projectScopeChanged('app');
        await tester.pumpAndSettle();

        // Enter a non-matching search query on Kanban.
        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          'zzz-no-match',
        );
        await tester.pumpAndSettle();
        expect(boardCubit.state.searchQuery, 'zzz-no-match');
        expect(plansBloc.state.searchQuery, isEmpty);
        expect(find.byKey(const Key('shell.board.card.T-app-1')), findsNothing);

        // Switch to Plans -> all plans in 'app' appear, 'web' plan stays scoped out,
        // and plans.searchField is empty.
        await tester.tap(find.byKey(const Key('shell.nav.plans')));
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.plans);
        final plansEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('plans.searchField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(plansEditable.controller.text, isEmpty);
        expect(find.byKey(const Key('plans.clearFilters')), findsNothing);
        expect(
          find.byKey(const Key('plans.item.app-oauth-plan')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('plans.item.app-billing-plan')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('plans.item.web-copy-plan')), findsNothing);

        // Filter Plans to an empty state and tap plans.clearFilters.
        await tester.enterText(
          find.byKey(const Key('plans.searchField')),
          'no-such-plan',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('plans.item.app-oauth-plan')),
          findsNothing,
        );
        expect(find.byKey(const Key('plans.clearFilters')), findsOneWidget);

        await tester.tap(find.byKey(const Key('plans.clearFilters')));
        await tester.pumpAndSettle();
        expect(plansBloc.state.searchQuery, isEmpty);
        expect(find.byKey(const Key('plans.clearFilters')), findsNothing);
        expect(
          find.byKey(const Key('plans.item.app-oauth-plan')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('plans.item.app-billing-plan')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('plans.item.web-copy-plan')), findsNothing);

        // Returning to Tasks List and Kanban preserves board searchQuery and project scope.
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        for (final mode in const ['list', 'kanban']) {
          await tester.tap(find.byKey(Key('shell.board.view.$mode')));
          await tester.pumpAndSettle();
          expect(env.layoutCubit.state.boardViewMode, mode);
          expect(boardCubit.state.selectedProjectScope, 'app');
          expect(boardCubit.state.searchQuery, 'zzz-no-match');
        }
        // Switching to Artifacts also preserves board searchQuery and project scope.
        await tester.tap(find.byKey(const Key('shell.nav.artifacts')));
        await tester.pumpAndSettle();
        expect(env.layoutCubit.state.section, NavSection.artifacts);
        expect(boardCubit.state.selectedProjectScope, 'app');
        expect(boardCubit.state.searchQuery, 'zzz-no-match');
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.view.kanban')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.card.T-app-1')), findsNothing);
      },
    );

    testWidgets(
      'Work list view sorts tickets by timestamp descending and collapses archived tickets at bottom',
      (tester) async {
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-old',
              shortName: 'old-task',
              title: 'Older active task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.ended,
              endedReason: 'ready',
              createdAt: 1000,
              updatedAt: 2000,
            ),
            TicketSummary(
              id: 'T-arc-old',
              shortName: 'arc-old',
              title: 'Older archived task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.archived,
              createdAt: 500,
              updatedAt: 1500,
              archivedAt: 1500,
            ),
            TicketSummary(
              id: 'T-mid',
              shortName: 'mid-task',
              title: 'Middle active task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
              createdAt: 1200,
              updatedAt: 3000,
            ),
            TicketSummary(
              id: 'T-arc-new',
              shortName: 'arc-new',
              title: 'Newer archived task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.archived,
              createdAt: 3500,
              updatedAt: 5000,
              archivedAt: 5000,
            ),
            TicketSummary(
              id: 'T-new',
              shortName: 'new-task',
              title: 'Newest active task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.personReview,
              createdAt: 2000,
              updatedAt: 4000,
            ),
          ],
        );

        await _pumpWorkShell(tester, fake: fake);
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.view.list')));
        await tester.pumpAndSettle();

        final yNew = tester
            .getTopLeft(find.byKey(const Key('shell.board.list.row.T-new')))
            .dy;
        final yMid = tester
            .getTopLeft(find.byKey(const Key('shell.board.list.row.T-mid')))
            .dy;
        final yOld = tester
            .getTopLeft(find.byKey(const Key('shell.board.list.row.T-old')))
            .dy;
        // No separate collapsible archived bar in the list.
        expect(
          find.byKey(const Key('shell.board.list.archivedToggle')),
          findsNothing,
        );

        // Active tickets sorted descending by timestamp.
        expect(yNew, lessThan(yMid));
        expect(yMid, lessThan(yOld));

        // Archived tickets are hidden by default until toggled in Display Prefs.
        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-new')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-old')),
          findsNothing,
        );

        // Turn on 显示已归档 inside 显示偏好 popover -> archived rows appear below active rows, descending.
        await tester.tap(
          find.byKey(const Key('shell.board.viewOptionsButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.board.toggleShowArchived')),
        );
        await tester.pumpAndSettle();

        final yArcNew = tester
            .getTopLeft(find.byKey(const Key('shell.board.list.row.T-arc-new')))
            .dy;
        final yArcOld = tester
            .getTopLeft(find.byKey(const Key('shell.board.list.row.T-arc-old')))
            .dy;
        expect(yOld, lessThan(yArcNew));
        expect(yArcNew, lessThan(yArcOld));

        // Turn off again -> archived rows hidden.
        await tester.tap(
          find.byKey(const Key('shell.board.toggleShowArchived')),
        );
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-new')),
          findsNothing,
        );

        // Explicit status:archived search auto-shows archived rows, clearing restores hidden.
        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          'status:archived',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-new')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-old')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-new')),
          findsNothing,
        );

        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          '',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-new')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Work list view virtualizes large active and archived lists and mounts offscreen rows on scroll',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: [
            for (var i = 0; i < 100; i++)
              TicketSummary(
                id: 'T-act-$i',
                shortName: 'act-$i',
                title: 'Active task $i',
                project: 'app',
                role: 'coder',
                phase: TicketPhase.working,
                createdAt: 1000 + i,
                updatedAt: 2000 + i,
              ),
            for (var i = 0; i < 100; i++)
              TicketSummary(
                id: 'T-arc-$i',
                shortName: 'arc-$i',
                title: 'Archived task $i',
                project: 'app',
                role: 'coder',
                phase: TicketPhase.archived,
                createdAt: 500 + i,
                updatedAt: 1000 + i,
                archivedAt: 1000 + i,
              ),
          ],
        );

        await _pumpWorkShell(tester, fake: fake);
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.view.list')));
        await tester.pumpAndSettle();

        // Enable archived rows so all 200 tickets are in the list view.
        await tester.tap(
          find.byKey(const Key('shell.board.viewOptionsButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.board.toggleShowArchived')),
        );
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        final rowFinder = find.byWidgetPredicate((w) {
          final k = w.key;
          return k is ValueKey<String> &&
              k.value.startsWith('shell.board.list.row.');
        });
        final initialMountedCount = tester.widgetList(rowFinder).length;
        expect(initialMountedCount, greaterThan(0));
        expect(initialMountedCount, lessThan(40));

        // Top active row is mounted; far-offscreen rows are not mounted yet.
        expect(
          find.byKey(const Key('shell.board.list.row.T-act-99')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-act-0')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-0')),
          findsNothing,
        );

        // Scroll to the bottom -> offscreen archived rows mount and top rows recycle.
        final listScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const Key('shell.board.listView')),
            matching: find.byType(Scrollable),
          ),
        );
        listScrollable.position.jumpTo(listScrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.board.list.row.T-arc-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-act-99')),
          findsNothing,
        );
        expect(tester.widgetList(rowFinder).length, lessThan(40));
      },
    );

    testWidgets(
      'Work list view memoizes sorted lists across unrelated rebuilds and re-sorts on ticket updates',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-low',
              shortName: 'low',
              title: 'Low timestamp task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
              createdAt: 1000,
              updatedAt: 1000,
            ),
            TicketSummary(
              id: 'T-tie-b',
              shortName: 'tie-b',
              title: 'Tie B task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
              createdAt: 2000,
              updatedAt: 3000,
            ),
            TicketSummary(
              id: 'T-tie-a',
              shortName: 'tie-a',
              title: 'Tie A task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
              createdAt: 2000,
              updatedAt: 3000,
            ),
            TicketSummary(
              id: 'T-tie-newer',
              shortName: 'tie-newer',
              title: 'Tie newer createdAt task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
              createdAt: 2500,
              updatedAt: 3000,
            ),
            TicketSummary(
              id: 'T-high',
              shortName: 'high',
              title: 'High timestamp task',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.working,
              createdAt: 1000,
              updatedAt: 5000,
            ),
          ],
        );

        final harness = await _pumpWorkShell(tester, fake: fake);
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();

        debugBoardListSortCount = 0;
        await tester.tap(find.byKey(const Key('shell.board.view.list')));
        await tester.pumpAndSettle();

        expect(debugBoardListSortCount, 1);

        List<double> rowYs() => [
          tester
              .getTopLeft(find.byKey(const Key('shell.board.list.row.T-high')))
              .dy,
          tester
              .getTopLeft(
                find.byKey(const Key('shell.board.list.row.T-tie-newer')),
              )
              .dy,
          tester
              .getTopLeft(find.byKey(const Key('shell.board.list.row.T-tie-a')))
              .dy,
          tester
              .getTopLeft(find.byKey(const Key('shell.board.list.row.T-tie-b')))
              .dy,
          tester
              .getTopLeft(find.byKey(const Key('shell.board.list.row.T-low')))
              .dy,
        ];

        final initialYs = rowYs();
        for (var i = 0; i < initialYs.length - 1; i++) {
          expect(initialYs[i], lessThan(initialYs[i + 1]));
        }

        // Trigger unrelated rebuilds: selecting different rows and toggling token pills.
        await tester.tap(find.byKey(const Key('shell.board.list.row.T-high')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.list.row.T-low')));
        await tester.pumpAndSettle();
        harness.layoutCubit.setBoardShowTokens(true);
        await tester.pumpAndSettle();
        harness.layoutCubit.setBoardShowTokens(false);
        await tester.pumpAndSettle();

        // Sort count must remain unchanged across unrelated rebuilds.
        expect(debugBoardListSortCount, 1);
        final afterUnrelatedYs = rowYs();
        for (var i = 0; i < afterUnrelatedYs.length - 1; i++) {
          expect(afterUnrelatedYs[i], lessThan(afterUnrelatedYs[i + 1]));
        }

        // Updating a ticket's timestamp must trigger a re-sort and move T-low to top.
        harness.shellContext.read<TicketBoardCubit>().upsertTickets(const [
          TicketSummary(
            id: 'T-low',
            shortName: 'low',
            title: 'Low timestamp task',
            project: 'app',
            role: 'coder',
            phase: TicketPhase.working,
            createdAt: 1000,
            updatedAt: 99999,
          ),
        ]);
        await tester.pumpAndSettle();

        expect(debugBoardListSortCount, greaterThan(1));
        final yLowAfter = tester
            .getTopLeft(find.byKey(const Key('shell.board.list.row.T-low')))
            .dy;
        final yHighAfter = tester
            .getTopLeft(find.byKey(const Key('shell.board.list.row.T-high')))
            .dy;
        expect(yLowAfter, lessThan(yHighAfter));
      },
    );
  });
}
