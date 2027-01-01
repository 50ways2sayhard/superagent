import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show PointMode;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/pasteboard_images.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/role_avatar.dart';
import 'package:superagent_gui/features/plans/ui/plan_conversation_tab.dart'
    show planSessionSummaryLine, splitPlanActivitiesByReply;
import 'package:superagent_gui/features/plans/ui/plan_detail_view.dart'
    show formatStepDescriptionMarkdown;
import 'package:superagent_gui/features/plans/ui/plan_steps_graph.dart';
import 'package:superagent_gui/features/conversation/ui/child_report_receipt_tile.dart'
    show cleanChildReportReceiptSummary;
import 'package:superagent_gui/features/conversation/state/card_summary_formatter.dart'
    show formatCardSummaryMarkdown;

import 'support/fake_transport.dart';

Future<({ConnectionBloc conn, FakeTransport transport})> _connectedHub({
  List<PlanDetailView>? plans,
  List<TicketSummary>? tickets,
}) async {
  SharedPreferences.setMockInitialValues({
    'superagent.hub_url': 'http://127.0.0.1:7777',
    'superagent.token': 'tok-test',
  });
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final transport = FakeTransport(
    initialTickets: tickets,
    initialProjects: const [
      ProjectView(
        name: 'demo',
        kind: 'local',
        path: '/tmp/demo',
        ownerRole: 'coder',
      ),
    ],
    initialRoles: const [
      RoleView(
        name: 'architect',
        prompt: 'Design plans',
        providerName: 'openai',
        providerKind: 'approved_saas',
        modelId: 'gpt-5.5',
        workers: ['w-arch'],
        collaboration: 'delegate',
      ),
      RoleView(
        name: 'coder',
        prompt: 'Write code',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        modelId: 'claude-opus-5-5',
        workers: ['w-coder'],
        collaboration: 'solo',
      ),
    ],
  );
  if (plans != null) {
    transport.currentPlans = List<PlanDetailView>.from(plans);
  }
  final conn = ConnectionBloc(
    storage: storage,
    clientFactory: ({required baseUrl, required token}) => transport,
  );
  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7777',
      token: 'tok-test',
    ),
  );
  await conn.stream.firstWhere((s) => s.isConnected);
  return (conn: conn, transport: transport);
}

PlanDetailView _samplePlan() => const PlanDetailView(
  id: 1,
  slug: 'auth-refactor',
  title: 'Auth Refactor Plan',
  summary: 'Split token service and middleware',
  bodyMarkdown: '# Auth Refactor\n\nDetailed plan body.',
  status: PlanStatus.pendingReview,
  project: 'demo',
  authorRole: 'architect',
  initiator: 'alice',
  version: 1,
  stepCount: 2,
  artifactCount: 1,
  roles: ['architect', 'coder'],
  steps: [
    PlanStepView(
      id: 1,
      stepKey: 'S1',
      order: 0,
      title: 'Build token service',
      description: 'JWT helper',
      role: 'coder',
    ),
    PlanStepView(
      id: 2,
      stepKey: 'S2',
      order: 1,
      title: 'Wire middleware',
      description: 'Auth guard',
      role: 'coder',
      dependsOn: ['S1'],
    ),
  ],
  artifacts: [
    DeliverableView(
      reportId: -1,
      ticketId: 'plan:auth-refactor',
      assignmentId: 'plan:1:v1',
      role: 'architect',
      status: 'pending_review',
      title: '计划文档 · Auth Refactor Plan (v1)',
      body: '# Auth Refactor\n\nDetailed plan body.',
      at: 1700000000000,
    ),
  ],
  roleDetails: [
    PlanRoleSummary(role: 'architect', isAuthor: true),
    PlanRoleSummary(role: 'coder', isExecutor: true),
  ],
  timeline: [
    PlanTimelineEntry(
      seq: 1,
      at: 1700000000000,
      kind: 'plan.created',
      data: {'by': 'alice'},
    ),
    PlanTimelineEntry(
      seq: 2,
      at: 1700000001000,
      kind: 'plan.saved_by_role',
      data: {'to': 'pending_review', 'role': 'architect', 'version': 1},
    ),
    PlanTimelineEntry(
      seq: 3,
      at: 1700000002000,
      kind: 'ticket.created',
      ticketId: 'T-step-1',
      data: {'stepKey': 'S1', 'role': 'coder'},
    ),
  ],
  createdAt: 1700000000000,
  updatedAt: 1700000001000,
);

Future<void> _openWorkPlansMode(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('shell.nav.work')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('shell.nav.plans')));
  await tester.pumpAndSettle();
}

void main() {
  test(
    'PlansBloc loads, creates, executes (backlog & auto), and exports plans',
    () async {
      final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
      final bloc = PlansBloc(connection: conn);
      addTearDown(() async {
        await bloc.close();
        await conn.close();
      });

      await bloc.stream.firstWhere((s) => s.plans.isNotEmpty);
      expect(bloc.state.plans.first.slug, 'auth-refactor');

      bloc.add(const PlanSelected(1));
      await bloc.stream.firstWhere((s) => s.detail?.id == 1);
      expect(bloc.state.detail!.steps.length, 2);

      bloc.add(const PlanExecuted(1, mode: 'backlog'));
      await bloc.stream.firstWhere((s) => s.detail?.backlogTaskCount == 2);
      expect(transport.calls, contains('plans/execute:1:backlog'));

      bloc.add(const PlanBacklogStarted(1));
      await bloc.stream.firstWhere(
        (s) => s.detail?.status == PlanStatus.executing,
      );
      expect(transport.calls, contains('plans/start-backlog:1'));

      bloc.add(const PlanExported(1, writeToProject: true));
      await bloc.stream.firstWhere((s) => s.lastExport != null);
      expect(
        bloc.state.lastExport!.writtenPath,
        contains('.superagent/plans/auth-refactor.md'),
      );

      bloc.add(
        const PlanCreated(
          title: 'Blank Manual Plan',
          summary: 'Manual',
          bodyMarkdown: '# Manual',
          project: 'demo',
        ),
      );
      await bloc.stream.firstWhere(
        (s) => s.plans.any((p) => p.title == 'Blank Manual Plan'),
      );

      final createdId = bloc.state.plans
          .firstWhere((p) => p.title == 'Blank Manual Plan')
          .id;
      bloc.add(PlanDeleted(createdId));
      await bloc.stream.firstWhere(
        (s) => !s.plans.any((p) => p.id == createdId),
      );
      expect(transport.calls, contains('plans/delete:$createdId'));
    },
  );

  testWidgets(
    'GUI sidebar Plans entry opens list, detail tabs, DAG graph, timeline, approve, and overflow cite',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
      addTearDown(conn.close);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Fixed sidebar entry exists and opens unified Work -> Plans mode
      expect(find.byKey(const Key('shell.nav.work')), findsOneWidget);
      await _openWorkPlansMode(tester);

      expect(find.byKey(const Key('shell.plansStage')), findsOneWidget);
      expect(find.byKey(const Key('plans.item.auth-refactor')), findsOneWidget);

      // Open Plan Detail (defaults to Conversation tab for active/pending plans)
      await tester.tap(find.byKey(const Key('plans.item.auth-refactor')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.auth-refactor')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.conversation.list')),
        findsOneWidget,
      );

      // Blueprint mode shows detailed plan body and interactive DAG together
      await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.blueprintView')),
        findsOneWidget,
      );
      expect(find.textContaining('Detailed plan body.'), findsOneWidget);

      // Primary execution button (single CTA, no generateBacklog) + overflow menu in merged header; cite is inside overflow menu
      expect(
        find.byKey(const Key('plans.detail.approveExecute')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.generateBacklog')),
        findsNothing,
      );
      expect(find.byKey(const Key('plans.detail.moreMenu')), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.citeButton')), findsNothing);
      // Old secondary tabs are removed in favor of the unified 2-mode canvas.
      expect(find.byKey(const Key('plans.detail.tab.tasks')), findsNothing);
      expect(find.byKey(const Key('plans.detail.tab.artifacts')), findsNothing);
      expect(find.byKey(const Key('plans.detail.tab.roles')), findsNothing);
      expect(find.byKey(const Key('plans.detail.tab.timeline')), findsNothing);

      // Blueprint mode hosts the canonical clickable DAG graph without auto-opening
      // the right floating detail sheet until a node is clicked.
      await tester.ensureVisible(
        find.byKey(const Key('plans.detail.stepsGraph')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.stepsGraph')), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.stepNode.S1')), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.stepNode.S2')), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.stepDetail')), findsNothing);
      expect(find.text('点击节点查看详情'), findsOneWidget);
      expect(find.textContaining('结构化步骤清单'), findsNothing);
      expect(find.text('Build token service'), findsWidgets);
      expect(find.text('Wire middleware'), findsWidgets);

      // Clicking node S1 opens the right floating detail sheet.
      await tester.tap(find.byKey(const Key('plans.detail.stepNode.S1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.stepDetail.S1')),
        findsOneWidget,
      );

      // Clicking node S2 in the DAG switches the floating detail sheet to S2.
      await tester.tap(find.byKey(const Key('plans.detail.stepNode.S2')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.stepDetail.S2')),
        findsOneWidget,
      );
      expect(find.textContaining('Auth guard'), findsWidgets);

      // Clicking upstream dependency chip S1 jumps selection back to S1.
      await tester.tap(find.byKey(const Key('plans.detail.stepDetail.dep.S1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.stepDetail.S1')),
        findsOneWidget,
      );

      // Clicking close button dismisses the floating detail sheet.
      await tester.tap(find.byKey(const Key('plans.detail.stepDetail.close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.stepDetail')), findsNothing);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(find.byKey(const Key('plans.detail.stepNode.S1'))),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.textContaining('JWT helper'), findsWidgets);

      // Expand metadata strip to inspect plan roles.
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.metaStrip')), findsOneWidget);
      expect(find.text('起草计划'), findsOneWidget);
      expect(find.text('执行任务'), findsOneWidget);

      // Collapse metadata strip and expand timeline inside Blueprint mode.
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('plans.detail.blueprint.timelineToggle')),
        300,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('plans.detail.blueprintView')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('plans.detail.blueprint.timelineToggle')),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('plans.detail.timelineView')),
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('plans.detail.blueprintView')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.timelineView')),
        findsOneWidget,
      );
      expect(find.text('创建计划'), findsOneWidget);
      expect(find.text('角色提交计划草案'), findsOneWidget);
      expect(find.text('创建执行任务'), findsOneWidget);
      expect(find.text('S1'), findsWidgets);
      expect(find.text('Build token service'), findsWidgets);
      expect(find.textContaining('待确认'), findsWidgets);

      // Switch back to Execute mode: PlanExecutionDrawer is now automatically
      // opened in the unified Right Dock (`plan` tab) with no duplicate drawer.
      await tester.tap(find.byKey(const Key('plans.detail.mode.execute')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.executionDrawer')),
        findsOneWidget,
      );
      expect(find.text('计划文档 · Auth Refactor Plan (v1)'), findsOneWidget);

      // Opening Active Context from the Dock `+` menu shows ActiveContextDockTab (on-demand, no nested plan scope switch).
      await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.rightDock.add.context')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.rightDock.activeContext')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.inspector.contextTab')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.rightDock.scope.currentPlan')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.rightDock.scope.sessionContext')),
        findsNothing,
      );

      // Approve & Execute
      await tester.tap(find.byKey(const Key('plans.detail.approveExecute')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(transport.calls, contains('plans/execute:1:auto'));

      // Open overflow menu and cite plan in main session
      await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('plans.detail.citeButton')), findsOneWidget);
      await tester.tap(find.byKey(const Key('plans.detail.citeButton')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('shell.plansStage')), findsNothing);
      expect(find.textContaining('@plan:auth-refactor'), findsOneWidget);
    },
  );

  testWidgets('Plans list keeps both create actions behind one + menu', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final hub = await _connectedHub(plans: [_samplePlan()]);
    final conn = hub.conn;
    addTearDown(conn.close);

    await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
    await tester.pumpAndSettle();
    await _openWorkPlansMode(tester);

    // One trigger only: neither action is a standalone button any more.
    expect(find.byKey(const Key('plans.moreMenu')), findsOneWidget);
    expect(find.byKey(const Key('plans.createButton')), findsNothing);
    expect(find.byKey(const Key('plans.draftWithSlashButton')), findsNothing);

    await tester.tap(find.byKey(const Key('plans.moreMenu')));
    await tester.pumpAndSettle();
    final create = find.byKey(const Key('plans.createButton'));
    final draft = find.byKey(const Key('plans.draftWithSlashButton'));
    expect(create, findsOneWidget);
    expect(draft, findsOneWidget);
    // 新建计划 stays the first, highest-priority item.
    expect(tester.getTopLeft(create).dy, lessThan(tester.getTopLeft(draft).dy));

    // 用 /plan 起草 closes the menu and hands over to the main session.
    await tester.tap(draft);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shell.plansStage')), findsNothing);
    expect(create, findsNothing);

    await _openWorkPlansMode(tester);
    await tester.tap(find.byKey(const Key('plans.moreMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('plans.createButton')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('plans.editor.titleField')), findsOneWidget);
    expect(find.text('新建计划'), findsOneWidget);
    expect(find.byKey(const Key('plans.draftWithSlashButton')), findsNothing);
  });

  test(
    'Composer mention helpers support /plan slash command and @plan:<slug>',
    () {
      final plan = _samplePlan();
      final slash = findActiveProjectMention('/pl', 3);
      expect(slash, isNotNull);
      expect(slash!.query, '/pl');
      final slashCandidates = buildComposerMentionCandidates(
        query: slash.query,
        projects: const [],
        roles: const [],
        files: const [],
        plans: [plan],
      );
      expect(slashCandidates.single.kind, ComposerMentionKind.slashCommand);
      expect(
        slashCandidates.single.tokenToInsert(allProjects: const []),
        '/plan',
      );

      final planMention = findActiveProjectMention('请执行 @plan:auth', 14);
      expect(planMention, isNotNull);
      final planCandidates = buildComposerMentionCandidates(
        query: planMention!.query,
        projects: const [],
        roles: const [],
        files: const [],
        plans: [plan],
      );
      expect(planCandidates.single.kind, ComposerMentionKind.plan);
      expect(
        planCandidates.single.tokenToInsert(allProjects: const []),
        '@plan:auth-refactor',
      );

      final ctx = extractComposerContextMentions(
        text: '/plan @plan:auth-refactor 迭代一下',
        projects: const [],
        roles: const [],
        plans: [plan],
      );
      expect(ctx.isPlanMode, isTrue);
      expect(ctx.plans, ['auth-refactor']);
      expect(
        removeMentionTokenFromText(
          '/plan @plan:auth-refactor 迭代一下',
          kind: ComposerMentionKind.plan,
          target: 'auth-refactor',
        ),
        '/plan 迭代一下',
      );
    },
  );

  testWidgets(
    'Main Session renders interactive Plan Card and navigates to plan detail',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
      addTearDown(conn.close);
      transport.currentConversation = [
        const ConversationItemView(
          id: 50,
          speaker: 'role',
          author: 'architect',
          role: 'architect',
          text: '方案已输出，请确认。',
          at: 1700000002000,
          planCard: PlanCardMeta(
            planId: 1,
            slug: 'auth-refactor',
            title: 'Auth Refactor Plan',
            summary: 'Split token service and middleware',
            status: PlanStatus.pendingReview,
            version: 1,
            stepCount: 2,
            roles: ['architect', 'coder'],
            project: 'demo',
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.conversation.planCard.auth-refactor')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.planCard.approve.auth-refactor')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('shell.planCard.open.auth-refactor')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.auth-refactor')),
        findsOneWidget,
      );

      // Execute the plan from Plans Detail, then return to Main Session:
      // the inline Plan Card must sync live status ("执行中"), show task progress,
      // and hide the approve/backlog buttons.
      await tester.tap(find.byKey(const Key('plans.detail.approveExecute')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('主会话').first);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.conversation.planCard.auth-refactor')),
        findsOneWidget,
      );
      expect(find.text('执行中'), findsWidgets);
      expect(find.textContaining('任务 0/2'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.planCard.approve.auth-refactor')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.planCard.backlog.auth-refactor')),
        findsNothing,
      );
    },
  );

  test(
    'computePlanStepLayers handles multi-branch DAG, unknown deps, and cycles',
    () {
      final steps = const [
        PlanStepView(
          id: 1,
          stepKey: 'composer-quote-insert',
          order: 0,
          title: 'Composer insertQuoteAtCaret',
        ),
        PlanStepView(
          id: 2,
          stepKey: 'quote-scope',
          order: 1,
          title: 'QuoteIntentScope',
          dependsOn: ['non-existent-step'],
        ),
        PlanStepView(
          id: 3,
          stepKey: 'selection-area-quote',
          order: 2,
          title: 'SelectionArea quote button',
          dependsOn: ['quote-scope'],
        ),
        PlanStepView(
          id: 4,
          stepKey: 'wire-center-stage',
          order: 3,
          title: 'Wire CenterStagePane',
          dependsOn: ['composer-quote-insert', 'selection-area-quote'],
        ),
        PlanStepView(
          id: 5,
          stepKey: 'verify',
          order: 4,
          title: 'Verify tests',
          dependsOn: ['wire-center-stage'],
        ),
      ];

      final layers = computePlanStepLayers(steps);
      expect(layers.map((l) => l.map((s) => s.stepKey).toList()).toList(), [
        ['composer-quote-insert', 'quote-scope'],
        ['selection-area-quote'],
        ['wire-center-stage'],
        ['verify'],
      ]);

      // Cycle fallback terminates and includes every step
      final cyclic = const [
        PlanStepView(
          id: 1,
          stepKey: 'A',
          order: 0,
          title: 'A',
          dependsOn: ['B'],
        ),
        PlanStepView(
          id: 2,
          stepKey: 'B',
          order: 1,
          title: 'B',
          dependsOn: ['A'],
        ),
      ];
      final cyclicLayers = computePlanStepLayers(cyclic);
      expect(cyclicLayers.length, 1);
      expect(cyclicLayers.single.map((s) => s.stepKey).toList(), ['A', 'B']);
    },
  );

  test('computePlanStepLayers preserves order on ties, partial cycles, single-layer, and empty inputs', () {
    expect(computePlanStepLayers(const []), isEmpty);

    const singleLayer = [
      PlanStepView(id: 2, stepKey: 'B', order: 2, title: 'B'),
      PlanStepView(id: 1, stepKey: 'A', order: 1, title: 'A'),
    ];
    expect(
      computePlanStepLayers(singleLayer)
          .map((l) => l.map((s) => s.stepKey).toList())
          .toList(),
      [
        ['A', 'B'],
      ],
    );

    // Multi-branch with equal-order ties, self-loop, unknown dep, and cyclic tail
    const complex = [
      PlanStepView(
        id: 1,
        stepKey: 'root',
        order: 0,
        title: 'Root',
        dependsOn: ['root', 'missing'],
      ),
      PlanStepView(
        id: 2,
        stepKey: 'branch-a',
        order: 1,
        title: 'Branch A',
        dependsOn: ['root'],
      ),
      PlanStepView(
        id: 3,
        stepKey: 'branch-b',
        order: 1,
        title: 'Branch B',
        dependsOn: ['root'],
      ),
      PlanStepView(
        id: 4,
        stepKey: 'branch-c',
        order: 2,
        title: 'Branch C',
        dependsOn: ['root'],
      ),
      PlanStepView(
        id: 5,
        stepKey: 'join',
        order: 3,
        title: 'Join',
        dependsOn: ['branch-a', 'branch-b', 'branch-c'],
      ),
      PlanStepView(
        id: 6,
        stepKey: 'cyc-1',
        order: 4,
        title: 'Cycle 1',
        dependsOn: ['join', 'cyc-2'],
      ),
      PlanStepView(
        id: 7,
        stepKey: 'cyc-2',
        order: 5,
        title: 'Cycle 2',
        dependsOn: ['cyc-1'],
      ),
    ];
    expect(
      computePlanStepLayers(complex)
          .map((l) => l.map((s) => s.stepKey).toList())
          .toList(),
      [
        ['root'],
        ['branch-a', 'branch-b', 'branch-c'],
        ['join'],
        ['cyc-1', 'cyc-2'],
      ],
    );
  });

  testWidgets(
    'PlanStepsGraphView caches layout and isolates dot-grid paints across zoom, hover, and equal-step rebuilds',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var steps = const [
        PlanStepView(id: 1, stepKey: 'S1', order: 0, title: 'Step 1'),
        PlanStepView(
          id: 2,
          stepKey: 'S2',
          order: 1,
          title: 'Step 2',
          dependsOn: ['S1'],
        ),
        PlanStepView(
          id: 3,
          stepKey: 'S3',
          order: 2,
          title: 'Step 3',
          dependsOn: ['S2'],
        ),
      ];
      String? selectedStepKey;
      var fillAvailableSpace = true;
      var darkMode = false;
      late StateSetter updateHost;

      debugPlanStepsGraphLayoutCount = 0;
      debugPlanStepsGraphDotGridPaintCount = 0;
      debugPlanStepsGraphEdgePaintCount = 0;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setHostState) {
            updateHost = setHostState;
            return MaterialApp(
              theme: (darkMode ? ThemeData.dark() : ThemeData.light()).copyWith(
                extensions: [
                  darkMode ? AppVisualTokens.dark : AppVisualTokens.light,
                ],
              ),
              home: AppTheme(
                data: darkMode
                    ? systemCjkDarkDesktopTheme
                    : systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: SizedBox(
                    width: 900,
                    height: 500,
                    child: PlanStepsGraphView(
                      steps: steps,
                      selectedStepKey: selectedStepKey,
                      fillAvailableSpace: fillAvailableSpace,
                      onSelectStep: (k) => setHostState(() {
                        selectedStepKey = selectedStepKey == k ? null : k;
                      }),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      expect(debugPlanStepsGraphLayoutCount, 1);
      final dotPaintsAfterMount = debugPlanStepsGraphDotGridPaintCount;
      final edgePaintsAfterMount = debugPlanStepsGraphEdgePaintCount;
      expect(dotPaintsAfterMount, greaterThanOrEqualTo(1));
      expect(edgePaintsAfterMount, greaterThanOrEqualTo(1));

      // Zoom interactions update _GraphZoomBar without recomputing layout or repainting canvas
      await tester.tap(find.byKey(const Key('plans.detail.stepsGraph.zoomIn')));
      await tester.pump();
      expect(find.text('115%'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('plans.detail.stepsGraph.zoomReset')),
      );
      await tester.pump();
      expect(find.text('100%'), findsOneWidget);
      expect(debugPlanStepsGraphLayoutCount, 1);
      expect(debugPlanStepsGraphDotGridPaintCount, dotPaintsAfterMount);
      expect(debugPlanStepsGraphEdgePaintCount, edgePaintsAfterMount);

      // Hovering highlights edges without recomputing layout or repainting dot grid
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(find.byKey(const Key('plans.detail.stepNode.S1'))),
      );
      await tester.pump();
      expect(debugPlanStepsGraphLayoutCount, 1);
      expect(debugPlanStepsGraphDotGridPaintCount, dotPaintsAfterMount);
      expect(
        debugPlanStepsGraphEdgePaintCount,
        greaterThan(edgePaintsAfterMount),
      );

      final edgePaintsAfterHover = debugPlanStepsGraphEdgePaintCount;
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 200));
      expect(debugPlanStepsGraphLayoutCount, 1);
      expect(debugPlanStepsGraphDotGridPaintCount, dotPaintsAfterMount);
      expect(
        debugPlanStepsGraphEdgePaintCount,
        greaterThan(edgePaintsAfterHover),
      );

      // Passing a freshly allocated List with equal PlanStepView items + selection change
      // does NOT recompute layout or repaint dot grid
      updateHost(() {
        steps = [
          const PlanStepView(id: 1, stepKey: 'S1', order: 0, title: 'Step 1'),
          const PlanStepView(
            id: 2,
            stepKey: 'S2',
            order: 1,
            title: 'Step 2',
            dependsOn: ['S1'],
          ),
          const PlanStepView(
            id: 3,
            stepKey: 'S3',
            order: 2,
            title: 'Step 3',
            dependsOn: ['S2'],
          ),
        ];
        selectedStepKey = 'S2';
      });
      await tester.pump();
      expect(debugPlanStepsGraphLayoutCount, 1);
      expect(debugPlanStepsGraphDotGridPaintCount, dotPaintsAfterMount);

      // Updating step contents invalidates and recomputes cached layout
      updateHost(() {
        steps = [
          ...steps,
          const PlanStepView(
            id: 4,
            stepKey: 'S4',
            order: 3,
            title: 'Step 4',
            dependsOn: ['S3'],
          ),
        ];
      });
      await tester.pump();
      expect(debugPlanStepsGraphLayoutCount, 2);

      // Switching theme repaints dot grid and edges cleanly
      final dotPaintsBeforeTheme = debugPlanStepsGraphDotGridPaintCount;
      final edgePaintsBeforeTheme = debugPlanStepsGraphEdgePaintCount;
      updateHost(() {
        darkMode = true;
      });
      await tester.pumpAndSettle();
      expect(
        debugPlanStepsGraphDotGridPaintCount,
        greaterThan(dotPaintsBeforeTheme),
      );
      expect(
        debugPlanStepsGraphEdgePaintCount,
        greaterThan(edgePaintsBeforeTheme),
      );

      // Toggling fillAvailableSpace recomputes layout
      updateHost(() {
        fillAvailableSpace = false;
      });
      await tester.pump();
      expect(debugPlanStepsGraphLayoutCount, 3);
    },
  );

  testWidgets(
    'PlanStepsGraphView batches dot-grid and edge canvas paint calls on 100-step DAG',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // 20 layers x 5 rows = 100 steps, 190 edges
      final steps = <PlanStepView>[];
      var id = 1;
      for (var layer = 0; layer < 20; layer++) {
        for (var row = 0; row < 5; row++) {
          final deps = <String>[];
          if (layer > 0) {
            deps.add('L${layer - 1}_R$row');
            deps.add('L${layer - 1}_R${(row + 1) % 5}');
          }
          steps.add(
            PlanStepView(
              id: id,
              stepKey: 'L${layer}_R$row',
              order: id - 1,
              title: 'Step L$layer R$row',
              dependsOn: deps,
            ),
          );
          id++;
        }
      }

      Future<({int dotCircle, int dotRawPoints, int edgePaths})>
      measurePaintCalls({String? selectedStepKey}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: SizedBox(
                  width: 1200,
                  height: 700,
                  child: PlanStepsGraphView(
                    steps: steps,
                    selectedStepKey: selectedStepKey,
                    fillAvailableSpace: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final dotCanvas = _PlanGraphCountingCanvas();
        final edgeCanvas = _PlanGraphCountingCanvas();
        final customPaints = tester.widgetList<CustomPaint>(
          find.descendant(
            of: find.byKey(const Key('plans.detail.stepsGraph')),
            matching: find.byType(CustomPaint),
          ),
        );
        for (final cp in customPaints) {
          final painter = cp.painter;
          if (painter == null) continue;
          final name = painter.runtimeType.toString();
          if (name.contains('DotGrid')) {
            painter.paint(dotCanvas, const Size(4800, 900));
          } else if (name.contains('Edges')) {
            painter.paint(edgeCanvas, const Size(4800, 900));
          }
        }
        return (
          dotCircle: dotCanvas.drawCircleCount,
          dotRawPoints: dotCanvas.drawRawPointsCount,
          edgePaths: edgeCanvas.drawPathCount,
        );
      }

      final defaultCounts = await measurePaintCalls();
      expect(defaultCounts.dotCircle, 0);
      expect(defaultCounts.dotRawPoints, 1);
      expect(defaultCounts.edgePaths, 2);

      final activeCounts = await measurePaintCalls(selectedStepKey: 'L5_R2');
      expect(activeCounts.dotCircle, 0);
      expect(activeCounts.dotRawPoints, 1);
      expect(activeCounts.edgePaths, 4);
    },
  );

  testWidgets(
    'PlanStepsGraphView handles empty, single-layer, and cyclic step lists cleanly',
    (tester) async {
      Widget wrap(List<PlanStepView> steps) => MaterialApp(
        theme: ThemeData.light().copyWith(
          extensions: const [AppVisualTokens.light],
        ),
        home: AppTheme(
          data: systemCjkLightDesktopTheme,
          child: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: PlanStepsGraphView(steps: steps, fillAvailableSpace: true),
            ),
          ),
        ),
      );

      // Empty steps
      await tester.pumpWidget(wrap(const []));
      await tester.pump();
      expect(find.byKey(const Key('plans.detail.stepsGraph')), findsNothing);

      // Single-layer graph omits layer headers
      await tester.pumpWidget(
        wrap(const [
          PlanStepView(id: 1, stepKey: 'S1', order: 0, title: 'Step 1'),
          PlanStepView(id: 2, stepKey: 'S2', order: 1, title: 'Step 2'),
        ]),
      );
      await tester.pump();
      expect(find.byKey(const Key('plans.detail.stepsGraph')), findsOneWidget);
      expect(find.text('第 1 层'), findsNothing);
      expect(find.byKey(const Key('plans.detail.stepNode.S1')), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.stepNode.S2')), findsOneWidget);

      // Cyclic graph renders all nodes safely
      await tester.pumpWidget(
        wrap(const [
          PlanStepView(
            id: 1,
            stepKey: 'A',
            order: 0,
            title: 'A',
            dependsOn: ['B'],
          ),
          PlanStepView(
            id: 2,
            stepKey: 'B',
            order: 1,
            title: 'B',
            dependsOn: ['A'],
          ),
        ]),
      );
      await tester.pump();
      expect(find.byKey(const Key('plans.detail.stepNode.A')), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.stepNode.B')), findsOneWidget);
    },
  );

  testWidgets('Plan detail overflow menu deletes plan after confirmation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
    addTearDown(conn.close);

    await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
    await tester.pumpAndSettle();

    await _openWorkPlansMode(tester);
    await tester.tap(find.byKey(const Key('plans.item.auth-refactor')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('plans.detail.deleteButton')), findsOneWidget);
    await tester.tap(find.byKey(const Key('plans.detail.deleteButton')));
    await tester.pumpAndSettle();

    // Confirm deletion in dialog
    expect(find.text('确认删除'), findsOneWidget);
    await tester.tap(find.text('确认删除'));
    await tester.pumpAndSettle();

    expect(transport.calls, contains('plans/delete:1'));
    expect(find.byKey(const Key('plans.detail.auth-refactor')), findsNothing);
    expect(find.byKey(const Key('plans.item.auth-refactor')), findsNothing);
  });

  testWidgets('Plan editor edits Forui fields, selects role, and saves', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
    addTearDown(conn.close);

    await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
    await tester.pumpAndSettle();
    await _openWorkPlansMode(tester);
    await tester.tap(find.byKey(const Key('plans.item.auth-refactor')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('plans.detail.editButton')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('plans.editor.titleField')), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('plans.editor.titleField')),
        matching: find.byType(EditableText),
      ),
      'Updated Auth Plan',
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('plans.editor.projectDropdown')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('demo').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('plans.editor.stepRoleDropdown.0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('architect').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('plans.editor.saveButton')));
    await tester.pumpAndSettle();

    expect(transport.calls, contains('plans/update:1'));
    final updated = transport.currentPlans.singleWhere((p) => p.id == 1);
    expect(updated.title, 'Updated Auth Plan');
    expect(updated.steps.first.role, 'architect');
  });

  testWidgets(
    'Completed plan opens directly on 结项总结 tab with completion banner and summary markdown',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const completedPlan = PlanDetailView(
        id: 7,
        slug: 'quote-done',
        title: 'Quote Selection Finished',
        summary: 'Quote interaction shipped',
        bodyMarkdown: '# Original Blueprint',
        completionSummary:
            '# 结项总结 · Quote Selection Finished\n\n所有 5 个步骤已验证通过。',
        completedAt: 1700000100000,
        durationMs: 125000,
        status: PlanStatus.completed,
        project: 'demo',
        authorRole: 'architect',
        version: 1,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 2,
        totalTaskCount: 2,
        steps: [
          PlanStepView(id: 1, stepKey: 'S1', order: 0, title: 'Step 1'),
          PlanStepView(
            id: 2,
            stepKey: 'S2',
            order: 1,
            title: 'Step 2',
            dependsOn: ['S1'],
          ),
        ],
      );

      final (:conn, :transport) = await _connectedHub(plans: [completedPlan]);
      addTearDown(conn.close);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.quote-done')));
      await tester.pumpAndSettle();

      // Lands directly on 蓝图 mode showing both the completion summary and the original spec
      expect(
        find.byKey(const Key('plans.detail.mode.blueprint')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('plans.detail.summaryView')), findsOneWidget);
      expect(find.text('计划已验收完成'), findsOneWidget);
      expect(find.textContaining('2m 05s'), findsOneWidget);
      expect(find.textContaining('所有 5 个步骤已验证通过。'), findsOneWidget);
      expect(find.textContaining('Original Blueprint'), findsOneWidget);
    },
  );

  testWidgets('Unfinished plan orders 对话 before 结项总结 and opens on it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const awaitingPlan = PlanDetailView(
      id: 11,
      slug: 'quote-awaiting',
      title: 'Quote Selection Awaiting',
      summary: 'All steps finished',
      bodyMarkdown: '# Original Blueprint',
      completionSummary: '# 结项总结 · Quote Selection Awaiting\n\n等待人工验收。',
      status: PlanStatus.pendingAcceptance,
      project: 'demo',
      authorRole: 'architect',
      version: 1,
      stepCount: 2,
      expandedStepCount: 2,
      completedTaskCount: 2,
      totalTaskCount: 2,
    );

    final (:conn, :transport) = await _connectedHub(plans: [awaitingPlan]);
    addTearDown(conn.close);

    await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
    await tester.pumpAndSettle();

    await _openWorkPlansMode(tester);
    await tester.tap(find.byKey(const Key('plans.item.quote-awaiting')));
    await tester.pumpAndSettle();

    // Opens on the conversation, not the completion summary.
    expect(
      find.byKey(const Key('plans.detail.conversationView.quote-awaiting')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('plans.detail.summaryView')), findsNothing);

    // 执行 is the first mode; 蓝图 stays available right after it.
    final executeX = tester
        .getTopLeft(find.byKey(const Key('plans.detail.mode.execute')))
        .dx;
    final blueprintX = tester
        .getTopLeft(find.byKey(const Key('plans.detail.mode.blueprint')))
        .dx;
    expect(executeX, lessThan(blueprintX));
  });

  testWidgets(
    'Pending acceptance plan leads with 对话, keeps 结项总结 for 验收通过, and transitions to completed',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const pendingAcceptPlan = PlanDetailView(
        id: 8,
        slug: 'quote-accept',
        title: 'Quote Selection Ready',
        summary: 'All steps finished',
        bodyMarkdown: '# Original Blueprint',
        completionSummary: '# 结项总结 · Quote Selection Ready\n\n等待人工验收。',
        completedAt: 1700000100000,
        durationMs: 90000,
        status: PlanStatus.pendingAcceptance,
        project: 'demo',
        authorRole: 'architect',
        version: 1,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 2,
        totalTaskCount: 2,
      );

      final (:conn, :transport) = await _connectedHub(
        plans: [pendingAcceptPlan],
      );
      addTearDown(conn.close);
      transport.currentConversation = [
        const ConversationItemView(
          id: 80,
          speaker: 'router',
          author: 'router',
          text:
              '计划「Quote Selection Ready」（@plan:quote-accept）的全部任务已执行完成，请验收确认。',
          at: 1700000100000,
          planCard: PlanCardMeta(
            planId: 8,
            slug: 'quote-accept',
            title: 'Quote Selection Ready',
            summary: 'All steps finished',
            status: PlanStatus.pendingAcceptance,
            version: 1,
            stepCount: 2,
            roles: ['architect', 'coder'],
            project: 'demo',
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Main session inline card shows 验收通过 for pending_acceptance
      expect(
        find.byKey(const Key('shell.planCard.accept.quote-accept')),
        findsOneWidget,
      );

      // Open detail via card -> an unfinished plan leads with 对话, and the
      // 结项总结 tab still carries the amber acceptance banner.
      await tester.tap(
        find.byKey(const Key('shell.planCard.open.quote-accept')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.conversationView.quote-accept')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('plans.detail.summaryView')), findsNothing);

      await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
      await tester.pumpAndSettle();
      expect(find.text('全部步骤已执行完毕，等待验收'), findsOneWidget);
      expect(
        find.byKey(const Key('plans.detail.acceptButton')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.summaryAccept')),
        findsOneWidget,
      );

      // Click 验收通过 -> calls plans/accept and updates banner to 计划已验收完成
      await tester.tap(find.byKey(const Key('plans.detail.summaryAccept')));
      await tester.pumpAndSettle();
      expect(transport.calls, contains('plans/accept:8'));
      expect(find.text('计划已验收完成'), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.acceptButton')), findsNothing);
    },
  );

  testWidgets(
    'Executing plan with stale completionSummary hides 结项总结 tab and completed banner',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const executingReworkPlan = PlanDetailView(
        id: 9,
        slug: 'quote-rework-exec',
        title: 'Quote Selection Rework',
        summary: 'Rework in progress',
        bodyMarkdown: '# Original Blueprint',
        completionSummary: '# 结项总结 · Quote Selection Rework\n\n上一轮完成总结。',
        completedAt: 1700000100000,
        status: PlanStatus.executing,
        project: 'demo',
        authorRole: 'architect',
        version: 1,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 2,
        totalTaskCount: 3,
      );

      final (:conn, :transport) = await _connectedHub(
        plans: [executingReworkPlan],
      );
      addTearDown(conn.close);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.quote-rework-exec')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('plans.detail.summaryView')), findsNothing);
      expect(find.text('计划已验收完成'), findsNothing);
      await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.summaryView')), findsNothing);
      expect(find.text('计划已验收完成'), findsNothing);
      expect(find.textContaining('Original Blueprint'), findsOneWidget);
    },
  );

  testWidgets(
    'composer strip execute button label follows execution state: approve before start, expand-remaining after',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final seededPlans = [
        const PlanDetailView(
          id: 31,
          slug: 'plan-not-started',
          title: 'Approved Never Started',
          status: PlanStatus.pendingReview,
          stepCount: 2,
          expandedStepCount: 0,
          updatedAt: 3000,
        ),
        const PlanDetailView(
          id: 32,
          slug: 'plan-mid-exec',
          title: 'Executing With Added Steps',
          status: PlanStatus.executing,
          stepCount: 5,
          expandedStepCount: 3,
          completedTaskCount: 1,
          totalTaskCount: 3,
          updatedAt: 4000,
        ),
      ];

      final (:conn, :transport) = await _connectedHub(plans: seededPlans);
      addTearDown(conn.close);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Not yet started: the button approves and executes.
      expect(
        find.descendant(
          of: find.byKey(
            const Key('shell.composer.activePlan.execute.plan-not-started'),
          ),
          matching: find.text('批准并执行'),
        ),
        findsOneWidget,
      );

      // Already executing with unexpanded steps: nothing left to approve — the
      // button expands the remaining steps, and must say so.
      expect(
        find.descendant(
          of: find.byKey(
            const Key('shell.composer.activePlan.execute.plan-mid-exec'),
          ),
          matching: find.text('执行剩余步骤'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Main Session composer strip shows up to 3 active plans, supports cite/accept/open/more, and hides when none active',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final seededPlans = [
        const PlanDetailView(
          id: 21,
          slug: 'plan-accept',
          title: 'Acceptance Ready Plan',
          status: PlanStatus.pendingAcceptance,
          stepCount: 2,
          expandedStepCount: 2,
          completedTaskCount: 2,
          totalTaskCount: 2,
          updatedAt: 5000,
        ),
        const PlanDetailView(
          id: 22,
          slug: 'plan-exec',
          title: 'Active Executing Plan',
          status: PlanStatus.executing,
          stepCount: 3,
          expandedStepCount: 3,
          completedTaskCount: 1,
          totalTaskCount: 3,
          updatedAt: 4000,
        ),
        const PlanDetailView(
          id: 23,
          slug: 'plan-review',
          title: 'Pending Review Plan',
          status: PlanStatus.pendingReview,
          stepCount: 2,
          expandedStepCount: 0,
          updatedAt: 3000,
        ),
        const PlanDetailView(
          id: 24,
          slug: 'plan-draft',
          title: 'Older Drafting Plan',
          status: PlanStatus.drafting,
          stepCount: 1,
          expandedStepCount: 0,
          updatedAt: 2000,
        ),
        const PlanDetailView(
          id: 25,
          slug: 'plan-done',
          title: 'Already Completed Plan',
          status: PlanStatus.completed,
          stepCount: 1,
          expandedStepCount: 1,
          completedTaskCount: 1,
          totalTaskCount: 1,
          updatedAt: 9000,
        ),
      ];

      final (:conn, :transport) = await _connectedHub(plans: seededPlans);
      addTearDown(conn.close);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Strip shows top 3 active plans by updatedAt DESC, excludes completed and 4th oldest active
      expect(
        find.byKey(const Key('shell.composer.activePlans')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlan.plan-accept')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlan.plan-exec')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlan.plan-review')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlan.plan-draft')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlan.plan-done')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlans.more')),
        findsOneWidget,
      );
      expect(find.textContaining('还有 1 个进行中计划'), findsOneWidget);

      // Cite button prefills @plan:plan-exec in composer
      await tester.tap(
        find.byKey(const Key('shell.composer.activePlan.cite.plan-exec')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('@plan:plan-exec '), findsOneWidget);

      // Accept button on pendingAcceptance plan completes it, removes it from strip, and surfaces 4th plan
      await tester.tap(
        find.byKey(const Key('shell.composer.activePlan.accept.plan-accept')),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('plans/accept:21'));
      expect(
        find.byKey(const Key('shell.composer.activePlan.plan-accept')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlan.plan-draft')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.composer.activePlans.more')),
        findsNothing,
      );

      // Tapping a row opens its Plan Detail
      await tester.tap(
        find.byKey(const Key('shell.composer.activePlan.plan-exec')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.plan-exec')), findsOneWidget);
    },
  );

  testWidgets(
    'composer strip ink canvas is clipped to the rounded card, renders quiet status text, and collapses cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const activePlan = PlanDetailView(
        id: 40,
        slug: 'plan-hover',
        title: 'Hover Clip Plan',
        status: PlanStatus.pendingReview,
        stepCount: 1,
        expandedStepCount: 0,
      );
      final (:conn, :transport) = await _connectedHub(plans: [activePlan]);
      addTearDown(conn.close);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // The nearest Material above a row must be the rounded, clipped card
      // itself — otherwise row hover/ripple ink paints past the rounded corners.
      final rowKey = const Key('shell.composer.activePlan.plan-hover');
      expect(find.byKey(rowKey), findsOneWidget);
      final material = tester.widget<Material>(
        find
            .ancestor(of: find.byKey(rowKey), matching: find.byType(Material))
            .first,
      );
      expect(material.clipBehavior, Clip.antiAlias);
      final shape = material.shape;
      expect(shape, isA<RoundedRectangleBorder>());
      final radius = (shape! as RoundedRectangleBorder).borderRadius;
      expect(radius, BorderRadius.circular(AppVisualTokens.radiusLg));

      // Hovering the top row exercises the ink path without throwing.
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: tester.getCenter(find.byKey(rowKey)));
      await tester.pump();
      await gesture.removePointer();

      // Status renders as quiet inline text without a stadium pill capsule.
      final statusFinder = find.descendant(
        of: find.byKey(rowKey),
        matching: find.text('待确认'),
      );
      expect(statusFinder, findsOneWidget);
      expect(
        find.ancestor(
          of: statusFinder,
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.decoration is BoxDecoration,
          ),
        ),
        findsNothing,
      );

      // Drawer header toggle folds and expands the active plan rows.
      await tester.tap(
        find.byKey(const Key('shell.composer.activePlans.toggle')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.composer.activePlans')),
        findsOneWidget,
      );
      expect(find.byKey(rowKey), findsNothing);

      await tester.tap(
        find.byKey(const Key('shell.composer.activePlans.toggle')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(rowKey), findsOneWidget);
    },
  );

  testWidgets('Main Session composer strip hides when no active plans exist', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const completedOnly = PlanDetailView(
      id: 30,
      slug: 'finished-only',
      title: 'Finished Plan',
      status: PlanStatus.completed,
      stepCount: 1,
      expandedStepCount: 1,
      completedTaskCount: 1,
      totalTaskCount: 1,
    );

    final (:conn, :transport) = await _connectedHub(plans: [completedOnly]);
    addTearDown(conn.close);

    await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('shell.composer.activePlans')), findsNothing);
  });

  testWidgets(
    'needs-attention banner rows have padded rounded hover hit area',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const attentionPlan = PlanDetailView(
        id: 31,
        slug: 'plan-attention',
        title: 'Attention Plan',
        status: PlanStatus.executing,
        stepCount: 1,
        bodyMarkdown: '# Body',
        tasks: [
          TicketSummary(
            id: 'T-attn-1',
            shortName: 't-attn-1',
            title: 'Break down steps',
            phase: TicketPhase.personReview,
          ),
        ],
      );

      final (:conn, :transport) = await _connectedHub(plans: [attentionPlan]);
      addTearDown(conn.close);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.plan-attention')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
      await tester.pumpAndSettle();

      expect(find.textContaining('1 个关联任务等待人工介入'), findsOneWidget);
      final rowText = find.descendant(
        of: find.byKey(const Key('plans.detail.blueprintView')),
        matching: find.textContaining('Break down steps'),
      );
      expect(rowText, findsOneWidget);

      final inkFinder = find.ancestor(
        of: rowText,
        matching: find.byType(InkWell),
      );
      final inkwell = tester.widget<InkWell>(inkFinder.first);
      expect(inkwell.borderRadius, isNotNull);

      // The hover hit area must breathe around the glyphs instead of hugging
      // the bare text line height.
      final inkSize = tester.getSize(inkFinder.first);
      final textSize = tester.getSize(rowText);
      expect(inkSize.height, greaterThan(textSize.height + 8));
    },
  );

  test('ProjectView, PlanSummary, PlanCardMeta, TicketSummary, and CronJobView round-trip projectId', () async {
    final project = ProjectView.fromJson({
      'id': 'prj_112233445566',
      'name': 'superagent',
      'kind': 'local',
      'path': '/tmp/superagent',
    });
    expect(project.id, 'prj_112233445566');
    expect(project.toJson()['id'], 'prj_112233445566');

    final card = PlanCardMeta.fromJson({
      'planId': 1,
      'slug': 'demo-plan',
      'title': 'Demo',
      'status': 'executing',
      'projectId': 'prj_112233445566',
      'project': 'superagent',
    });
    expect(card.projectId, 'prj_112233445566');

    final summary = PlanSummary.fromJson({
      'id': 1,
      'slug': 'demo-plan',
      'title': 'Demo',
      'status': 'executing',
      'projectId': 'prj_112233445566',
      'project': 'superagent',
    });
    expect(summary.projectId, 'prj_112233445566');

    final ticket = TicketSummary.fromJson({
      'id': 'T-1',
      'shortName': 't-1',
      'phase': 'working',
      'projectId': 'prj_112233445566',
      'project': 'superagent',
    });
    expect(ticket.projectId, 'prj_112233445566');

    final cron = CronJobView.fromJson({
      'job': 'nightly',
      'project_id': 'prj_112233445566',
      'project': 'superagent',
    });
    expect(cron.projectId, 'prj_112233445566');
    expect(cron.toJson()['projectId'], 'prj_112233445566');

    final gov = GovernanceState(projects: [project]);
    expect(gov.projectById('prj_112233445566'), project);

    final fake = FakeTransport()..currentProjects = [project];
    final renamed = await fake.saveProject(
      const ProjectView(
        id: 'prj_112233445566',
        name: 'superagent-v2',
        kind: 'local',
        path: '/tmp/superagent',
      ),
    );
    expect(renamed.length, 1);
    expect(renamed.first.id, 'prj_112233445566');
    expect(renamed.first.name, 'superagent-v2');

    final afterDelete = await fake.deleteProject(
      'stale-name',
      projectId: 'prj_112233445566',
    );
    expect(afterDelete, isEmpty);
  });

  test(
    'ConversationItemView parses taskCard and planNotice payloads cleanly',
    () {
      final item = ConversationItemView.fromJson({
        'id': 501,
        'speaker': 'role',
        'author': 'coder',
        'role': 'coder',
        'ticketId': 'T-9001',
        'status': 'waiting',
        'text': 'Need schema decision',
        'at': 1700000100000,
        'taskCard': {
          'ticketId': 'T-9001',
          'title': 'Migrate DB',
          'role': 'coder',
          'phase': 'person/answer',
          'event': 'waiting',
          'planId': 12,
          'planSlug': 'tracking-issues',
          'stepKey': 'S2',
          'project': 'superagent',
          'summary': 'Need schema decision',
          'links': ['https://github.com/acme/repo/pull/101'],
          'needsPerson': true,
          'hasFullReport': true,
        },
      });
      expect(item.taskCard, isNotNull);
      expect(item.taskCard!.ticketId, 'T-9001');
      expect(item.taskCard!.phase, TicketPhase.personAnswer);
      expect(item.taskCard!.planSlug, 'tracking-issues');
      expect(item.taskCard!.stepKey, 'S2');
      expect(item.taskCard!.needsPerson, isTrue);
      expect(item.taskCard!.hasFullReport, isTrue);
      expect(item.taskCard!.links, ['https://github.com/acme/repo/pull/101']);

      final noticeItem = ConversationItemView.fromJson({
        'id': 502,
        'speaker': 'router',
        'author': 'router',
        'text': 'Plan finished',
        'at': 1700000200000,
        'planNotice': {
          'planId': 12,
          'slug': 'tracking-issues',
          'title': 'Tracking Issues',
          'status': 'pending_acceptance',
          'noticeKind': 'pending_acceptance',
          'summary': '全部 2/2 个任务已执行完毕，等待验收。',
          'completedTaskCount': 2,
          'totalTaskCount': 2,
          'project': 'superagent',
        },
      });
      expect(noticeItem.planNotice, isNotNull);
      expect(noticeItem.planNotice!.slug, 'tracking-issues');
      expect(noticeItem.planNotice!.status, PlanStatus.pendingAcceptance);
      expect(noticeItem.planNotice!.completedTaskCount, 2);
      expect(noticeItem.planNotice!.totalTaskCount, 2);
    },
  );

  testWidgets(
    'Main Session task card echoes the worker that actually ran the ticket',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final (:conn, :transport) = await _connectedHub();
      addTearDown(conn.close);
      transport.currentTickets = const [
        TicketSummary(
          id: 'T-ran-1',
          shortName: 'ran-step',
          title: 'Ran Step',
          role: 'coder',
          phase: TicketPhase.personReview,
          worker: TicketWorker(profile: 'codex', agent: 'codex', kind: 'work'),
        ),
      ];
      transport.currentConversation = const [
        ConversationItemView(
          id: 1,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-ran-1',
          status: 'ready',
          text: 'Done.',
          at: 1700000001000,
          taskCard: TaskCardMeta(
            ticketId: 'T-ran-1',
            title: 'Ran Step',
            role: 'coder',
            phase: TicketPhase.personReview,
            event: 'ready',
            summary: 'Done.',
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-ran-1')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('shell.conversation.taskCard.T-ran-1')),
          matching: find.byKey(const Key('shell.taskCard.worker.T-ran-1')),
        ),
        findsOneWidget,
      );
      expect(find.text('codex'), findsWidgets);
    },
  );

  testWidgets(
    'Main Session Inbox Phase 1: InlineTaskCard, PlanNoticeCard, needs-attention filter, and non-interrupting unread pill',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const pendingPlan = PlanDetailView(
        id: 21,
        slug: 'tracking-issues',
        title: 'Tracking Issues Plan',
        summary: 'All steps finished cleanly.',
        bodyMarkdown: '# Tracking Issues',
        completionSummary: '# 结项总结 · Tracking Issues Plan',
        status: PlanStatus.pendingAcceptance,
        project: 'demo',
        authorRole: 'coder',
        version: 1,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 2,
        totalTaskCount: 2,
      );

      final (:conn, :transport) = await _connectedHub(plans: [pendingPlan]);
      addTearDown(conn.close);
      transport.currentTickets = [
        const TicketSummary(
          id: 'T-ended-1',
          shortName: 'short-check',
          title: 'Short Check',
          role: 'coder',
          phase: TicketPhase.ended,
        ),
        const TicketSummary(
          id: 'T-attn-1',
          shortName: 'blocked-step',
          title: 'Migration Step',
          role: 'coder',
          phase: TicketPhase.personAnswer,
        ),
      ];
      transport.currentConversation = [
        const ConversationItemView(
          id: 1,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-ended-1',
          status: 'ready',
          text: 'All 3 checks passed.',
          at: 1700000001000,
          taskCard: TaskCardMeta(
            ticketId: 'T-ended-1',
            title: 'Short Check',
            role: 'coder',
            phase: TicketPhase.ended,
            event: 'ready',
            summary: 'All 3 checks passed.',
            links: ['https://example.com/pr/42', '@plan:tracking-issues'],
            needsPerson: false,
            hasFullReport: false,
          ),
        ),
        const ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-attn-1',
          status: 'waiting',
          text: 'Need decision on migration strategy.',
          at: 1700000002000,
          taskCard: TaskCardMeta(
            ticketId: 'T-attn-1',
            title: 'Migration Step',
            role: 'coder',
            phase: TicketPhase.personAnswer,
            event: 'waiting',
            planId: 21,
            planSlug: 'tracking-issues',
            stepKey: 'S1',
            summary: 'Need decision on migration strategy.',
            needsPerson: true,
            hasFullReport: true,
          ),
        ),
        const ConversationItemView(
          id: 3,
          speaker: 'router',
          author: 'router',
          text: '计划「Tracking Issues Plan」已完成。',
          at: 1700000003000,
          planNotice: PlanNoticeMeta(
            planId: 21,
            slug: 'tracking-issues',
            title: 'Tracking Issues Plan',
            status: PlanStatus.pendingAcceptance,
            noticeKind: 'pending_acceptance',
            summary: '全部 2/2 个任务已执行完毕，等待验收。',
            completedTaskCount: 2,
            totalTaskCount: 2,
            project: 'demo',
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Both task cards and the plan notice card render in main session.
      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-ended-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.taskCard.open.T-ended-1')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-attn-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.taskCard.open.T-attn-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.conversation.planNotice.tracking-issues')),
        findsOneWidget,
      );

      // Toggle header filter to '待我处理' -> settled T-ended-1 hides, attention items stay visible.
      await tester.tap(
        find.byKey(const Key('shell.header.filterNeedsAttention')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-ended-1')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-attn-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.conversation.planNotice.tracking-issues')),
        findsOneWidget,
      );

      // Switch back to '全部'.
      await tester.tap(find.byKey(const Key('shell.header.filterAll')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-ended-1')),
        findsOneWidget,
      );

      // Background push arrives and overflows below the viewport -> shows a
      // compact '有 1 条新通知' pill without stealing scroll.
      final shellCtx = tester.element(find.byType(MaterialApp));
      transport.currentConversation = [
        ...transport.currentConversation,
        const ConversationItemView(
          id: 4,
          speaker: 'router',
          author: 'router',
          text:
              '后台新摘要到达。\n\n'
              '这是一段足够长的后台回复，用来确保它超出视口高度，'
              '从而触发「有 1 条新通知」悬浮胶囊。\n\n'
              '第二段继续补充细节：路由已经完成分单，角色正在执行。\n\n'
              '第三段说明后续动作与验收标准，避免文案过短导致内容恰好塞进屏幕。',
          at: 1700000004000,
        ),
      ];
      shellCtx.read<MainSessionBloc>().add(const MainSessionPolled());
      await tester.pumpAndSettle();

      final pillFinder = find.byKey(const Key('shell.scrollToBottomPill'));
      expect(pillFinder, findsOneWidget);
      expect(find.text('有 1 条新通知'), findsOneWidget);
      // Pill must shrink-wrap tightly instead of expanding across the viewport.
      expect(tester.getSize(pillFinder).width, lessThan(240.0));

      // Tapping the unread pill scrolls to bottom and clears it.
      await tester.tap(pillFinder);
      await tester.pumpAndSettle();
      expect(find.text('有 1 条新通知'), findsNothing);

      // Push another overflowing message so '有 1 条新通知' appears again, then
      // resize the viewport taller (without scrolling): ScrollMetricsNotification
      // must automatically clear the pill once everything fits on screen.
      transport.currentConversation = [
        ...transport.currentConversation,
        const ConversationItemView(
          id: 5,
          speaker: 'router',
          author: 'router',
          text: '窗口拉高后无需滚动即可完整展示的新通知。',
          at: 1700000005000,
        ),
      ];
      shellCtx.read<MainSessionBloc>().add(const MainSessionPolled());
      await tester.pumpAndSettle();
      expect(find.text('有 1 条新通知'), findsOneWidget);

      tester.view.physicalSize = const Size(1440, 1800);
      await tester.pumpAndSettle();
      expect(find.text('有 1 条新通知'), findsNothing);
      tester.view.physicalSize = const Size(1440, 900);
      await tester.pumpAndSettle();

      // Tapping '验收通过' on planNotice dispatches plans/accept.
      await tester.tap(
        find.byKey(const Key('shell.planNotice.accept.tracking-issues')),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('plans/accept:21'));

      // Tapping '去处理' opens the inline ticket inspector in the Work stage.
      await tester.tap(find.byKey(const Key('shell.taskCard.open.T-attn-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
    },
  );

  testWidgets(
    'only the newest plan card per plan stays live; earlier cards render as history without actions',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const plan = PlanDetailView(
        id: 21,
        slug: 'tracking-issues',
        title: 'Tracking Issues Plan',
        summary: 'All steps finished cleanly.',
        bodyMarkdown: '# Tracking Issues',
        status: PlanStatus.pendingAcceptance,
        project: 'demo',
        authorRole: 'coder',
        initiator: 'alice',
        version: 1,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 2,
        totalTaskCount: 2,
      );
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      addTearDown(conn.close);
      transport.currentConversation = const [
        // Submitted for approval while the plan was 待确认; the Hub has since
        // re-hydrated it to the live 待验收.
        ConversationItemView(
          id: 801,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          planId: 21,
          to: 'main',
          text: '计划已提交审批。',
          at: 1700000001000,
          planCard: PlanCardMeta(
            planId: 21,
            slug: 'tracking-issues',
            title: 'Tracking Issues Plan',
            summary: 'All steps finished cleanly.',
            status: PlanStatus.pendingAcceptance,
            version: 1,
            stepCount: 2,
            emittedStatus: PlanStatus.pendingReview,
            emittedVersion: 1,
            emittedStepCount: 2,
          ),
        ),
        ConversationItemView(
          id: 802,
          speaker: 'router',
          author: 'router',
          planId: 21,
          to: 'main',
          text: '计划「Tracking Issues Plan」全部 2/2 个任务已执行完毕，等待验收。',
          at: 1700000002000,
          planNotice: PlanNoticeMeta(
            planId: 21,
            slug: 'tracking-issues',
            title: 'Tracking Issues Plan',
            status: PlanStatus.pendingAcceptance,
            noticeKind: 'pending_acceptance',
            summary: '全部 2/2 个任务已执行完毕，等待验收。',
            completedTaskCount: 2,
            totalTaskCount: 2,
            emittedStatus: PlanStatus.pendingAcceptance,
            emittedCompletedTaskCount: 2,
            emittedTotalTaskCount: 2,
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Both rows still render...
      expect(
        find.byKey(const Key('shell.conversation.planCard.tracking-issues')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.conversation.planNotice.tracking-issues')),
        findsOneWidget,
      );

      // ...but only the newest one carries the live status and the accept action.
      expect(
        find.byKey(const Key('shell.planNotice.accept.tracking-issues')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.planCard.accept.tracking-issues')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.planCard.approve.tracking-issues')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.planCard.open.tracking-issues')),
        findsNothing,
      );

      // The superseded card shows what it said when it was written (待确认) and
      // is marked 历史; the live 任务 2/2 count only appears on the notice.
      expect(find.text('待确认'), findsOneWidget);
      expect(find.textContaining('个步骤 · demo · 历史'), findsOneWidget);
      expect(find.textContaining('任务 2/2'), findsOneWidget);

      // '待我处理' keeps only the live card.
      await tester.tap(
        find.byKey(const Key('shell.header.filterNeedsAttention')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.conversation.planCard.tracking-issues')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.conversation.planNotice.tracking-issues')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'InlineQuestionCard handles single-select 1-tap, multi-select, multi-question progress/switching, free text, and settles in-place without extra person bubbles',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final (:conn, :transport) = await _connectedHub();
      addTearDown(conn.close);
      transport.currentTickets = const [
        TicketSummary(
          id: 'T-q-1',
          shortName: 'reclaim-g8',
          title: 'G8 回收',
          role: 'coder',
          phase: TicketPhase.personAnswer,
        ),
      ];
      transport.currentConversation = const [
        ConversationItemView(
          id: 7,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-q-1',
          status: 'waiting',
          text: 'G8 回收确认',
          at: 1700000001000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-single',
            callerKind: 'role',
            role: 'coder',
            ticketId: 'T-q-1',
            title: 'G8 回收确认',
            status: 'pending',
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '请选择回收方案',
                options: [
                  QuestionOptionMeta(key: 'A', label: '两槽都回收（默认）'),
                  QuestionOptionMeta(key: 'B', label: '只收一个'),
                ],
              ),
            ],
          ),
        ),
        ConversationItemView(
          id: 8,
          speaker: 'router',
          author: 'router',
          status: 'waiting',
          text: '发布前确认',
          at: 1700000002000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-multi',
            callerKind: 'router',
            title: '发布前确认',
            status: 'pending',
            questions: [
              QuestionItemMeta(
                id: 'env',
                prompt: '发布到哪些环境？',
                multiSelect: true,
                options: [
                  QuestionOptionMeta(key: 'staging', label: '预发环境'),
                  QuestionOptionMeta(key: 'prod', label: '生产环境'),
                ],
              ),
              QuestionItemMeta(
                id: 'mode',
                prompt: '切换策略？',
                options: [
                  QuestionOptionMeta(key: 'canary', label: '灰度切换'),
                  QuestionOptionMeta(key: 'all', label: '全量切换'),
                ],
              ),
              QuestionItemMeta(id: 'note', prompt: '补充发布备注'),
            ],
          ),
        ),
        ConversationItemView(
          id: 9,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          status: 'waiting',
          text: '已关闭问题',
          at: 1700000003000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-dismissed',
            callerKind: 'role',
            role: 'coder',
            title: '已关闭问题',
            status: 'dismissed',
            questions: [QuestionItemMeta(id: 'q1', prompt: '历史问题')],
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Dismissed card hides interactive controls and shows dismissed notice.
      expect(
        find.byKey(const Key('shell.questionCard.dismissed.Q-dismissed')),
        findsOneWidget,
      );

      // 1) Single-question single-select 1-tap: settles in-place, never calls instruct.
      // Option keys are internal selection ids; the card only shows a neutral
      // positional marker (A, B, …) that never leaks `staging`-style keys.
      expect(
        find.descendant(
          of: find.byKey(const Key('shell.questionCard.option.Q-single.q1.A')),
          matching: find.text('A'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const Key('shell.questionCard.option.Q-single.q1.A')),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(transport.calls, contains('questions/answer:Q-single'));
      expect(
        transport.calls.where((c) => c.startsWith('instruct')),
        isEmpty,
        reason: 'answering a questionCard must not emit a duplicate instruct/person bubble',
      );
      expect(
        find.byKey(const Key('shell.questionCard.answered.Q-single')),
        findsOneWidget,
      );
      expect(find.textContaining('A · 两槽都回收（默认）'), findsOneWidget);

      // 2) Multi-question card: top-right progress & switching, multi-select + free text.
      expect(
        find.byKey(const Key('shell.questionCard.progress.Q-multi')),
        findsOneWidget,
      );
      expect(find.text('1 / 3 · 已答 0'), findsOneWidget);

      // Model-authored option keys (`staging`, `prod`) stay internal: the rows
      // only show the neutral positional marker.
      expect(
        find.descendant(
          of: find.byKey(
            const Key('shell.questionCard.option.Q-multi.env.staging'),
          ),
          matching: find.text('A'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(
            const Key('shell.questionCard.option.Q-multi.env.prod'),
          ),
          matching: find.text('B'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('staging'), findsNothing);

      // Q1 (multi-select): pick both staging and prod + add free text.
      await tester.tap(
        find.byKey(const Key('shell.questionCard.option.Q-multi.env.staging')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('shell.questionCard.option.Q-multi.env.prod')),
      );
      await tester.pump();
      expect(find.text('1 / 3 · 已答 1'), findsOneWidget);

      // Switch to Q2 via top-right next button.
      await tester.tap(
        find.byKey(const Key('shell.questionCard.next.Q-multi')),
      );
      await tester.pump();
      expect(find.text('2 / 3 · 已答 1'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('shell.questionCard.option.Q-multi.mode.canary')),
      );
      await tester.pump();
      expect(find.text('2 / 3 · 已答 2'), findsOneWidget);

      // Switch to Q3 (free-text only) and type note.
      await tester.tap(
        find.byKey(const Key('shell.questionCard.next.Q-multi')),
      );
      await tester.pump();
      final q3Input = find.byKey(
        const Key('shell.questionCard.input.Q-multi.note'),
      );
      await tester.enterText(q3Input, '先观察 10 分钟');
      await tester.pump();
      expect(find.text('3 / 3 · 已答 3'), findsOneWidget);

      // Failed submit keeps all selections and typed text for retry.
      transport.answerQuestionError = const SuperAgentApiException(500, 'boom');
      await tester.tap(
        find.byKey(const Key('shell.questionCard.submit.Q-multi')),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        find.byKey(const Key('shell.questionCard.error.Q-multi')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: q3Input, matching: find.byType(EditableText)),
            )
            .controller
            .text,
        '先观察 10 分钟',
      );

      // Retry succeeds and settles card in-place showing all 3 answers.
      transport.answerQuestionError = null;
      await tester.tap(
        find.byKey(const Key('shell.questionCard.submit.Q-multi')),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        find.byKey(const Key('shell.questionCard.answered.Q-multi')),
        findsOneWidget,
      );
      expect(find.textContaining('先观察 10 分钟'), findsOneWidget);
      final multiSubmission = transport.answeredQuestions.last;
      expect(multiSubmission.questionId, 'Q-multi');
      expect(multiSubmission.answers, const [
        QuestionAnswerMeta(
          questionId: 'env',
          selectedKeys: ['staging', 'prod'],
        ),
        QuestionAnswerMeta(questionId: 'mode', selectedKeys: ['canary']),
        QuestionAnswerMeta(questionId: 'note', text: '先观察 10 分钟'),
      ]);
    },
  );

  testWidgets(
    'an agent question card is read-only, and a Router decline shows its reason',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final (:conn, :transport) = await _connectedHub();
      addTearDown(conn.close);
      transport.currentTickets = const [];
      transport.currentConversation = const [
        ConversationItemView(
          id: 21,
          speaker: 'role',
          author: 'architect',
          role: 'architect',
          status: 'waiting',
          text: '计划向 Router 提问',
          at: 1700000010000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-agent',
            callerKind: 'plan',
            targetKind: 'router',
            planId: 21,
            planSlug: 'oncall',
            title: '拆分计划',
            status: 'pending',
            questions: [
              QuestionItemMeta(
                id: 'split',
                prompt: '要不要拆成两个计划？',
                options: [
                  QuestionOptionMeta(key: 'yes', label: '拆'),
                  QuestionOptionMeta(key: 'no', label: '不拆'),
                ],
              ),
            ],
          ),
        ),
        ConversationItemView(
          id: 22,
          speaker: 'role',
          author: 'architect',
          role: 'architect',
          status: 'waiting',
          text: '归属项目',
          at: 1700000011000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-declined',
            callerKind: 'plan',
            targetKind: 'router',
            planId: 21,
            planSlug: 'oncall',
            title: '归属项目',
            status: 'declined',
            declineReason: '这个要人来拍板',
            questions: [QuestionItemMeta(id: 'q1', prompt: '归哪个项目？')],
          ),
        ),
        ConversationItemView(
          id: 23,
          speaker: 'role',
          author: 'architect',
          role: 'architect',
          status: 'ready',
          text: '执行顺序',
          at: 1700000012000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-answered',
            callerKind: 'plan',
            targetKind: 'router',
            planId: 21,
            planSlug: 'oncall',
            title: '执行顺序',
            status: 'answered',
            answeredBy: 'router',
            answers: [
              QuestionAnswerMeta(questionId: 'q1', selectedKeys: ['b']),
            ],
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '先做哪步？',
                options: [
                  QuestionOptionMeta(key: 'a', label: 'A 步'),
                  QuestionOptionMeta(key: 'b', label: 'B 步'),
                ],
              ),
            ],
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Pending: the person reads the question, with no option buttons, input, or submit.
      expect(
        find.byKey(const Key('shell.questionCard.agentPending.Q-agent')),
        findsOneWidget,
      );
      expect(find.text('要不要拆成两个计划？'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.questionCard.option.Q-agent.split.yes')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.questionCard.input.Q-agent.split')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.questionCard.submit.Q-agent')),
        findsNothing,
      );

      // Declined: the main session's reason is what the person reads.
      expect(
        find.byKey(const Key('shell.questionCard.declined.Q-declined')),
        findsOneWidget,
      );
      expect(find.text('主会话拒答：这个要人来拍板'), findsOneWidget);
      expect(find.text('等待主会话回答…'), findsOneWidget);

      // Answered by the Router: settled body, still no controls.
      expect(
        find.byKey(const Key('shell.questionCard.answered.Q-answered')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.questionCard.option.Q-answered.q1.a')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'a question card the person no longer wants can be dismissed, and an already-settled card refreshes instead of showing the raw Hub error',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final (:conn, :transport) = await _connectedHub();
      addTearDown(conn.close);
      transport.currentTickets = const [];
      transport.currentConversation = const [
        ConversationItemView(
          id: 41,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          status: 'waiting',
          text: '本单下一步？',
          at: 1700000020000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-close',
            callerKind: 'role',
            role: 'coder',
            title: '本单下一步？',
            status: 'pending',
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '下一步？',
                options: [
                  QuestionOptionMeta(key: 'A', label: '保持现状'),
                  QuestionOptionMeta(key: 'B', label: '先不关'),
                ],
              ),
            ],
          ),
        ),
        ConversationItemView(
          id: 42,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          status: 'waiting',
          text: '已结算',
          at: 1700000021000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-settled',
            callerKind: 'role',
            role: 'coder',
            title: '已结算',
            status: 'pending',
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '还要继续吗？',
                options: [QuestionOptionMeta(key: 'A', label: '继续')],
              ),
            ],
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Dismissing settles the card in-place without emitting a person bubble.
      await tester.tap(
        find.byKey(const Key('shell.questionCard.dismiss.Q-close')),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(transport.calls, contains('questions/dismiss:Q-close'));
      expect(
        find.byKey(const Key('shell.questionCard.dismissed.Q-close')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.questionCard.option.Q-close.q1.A')),
        findsNothing,
      );
      expect(transport.calls.where((c) => c.startsWith('instruct')), isEmpty);

      // A card the Hub already settled (ticket ended) answers with 409 and no
      // card: the person reads that, not the raw English Hub error, and the
      // owning bloc re-reads the row, which then renders as settled with no
      // controls left.
      transport.dismissQuestionError = const SuperAgentApiException(
        409,
        'question Q-settled is already dismissed',
      );
      transport.currentConversation = [
        for (final item in transport.currentConversation)
          if (item.questionCard?.questionId == 'Q-settled')
            item.copyWith(
              questionCard: item.questionCard!.copyWith(
                status: 'dismissed',
                answeredAt: 1700000022000,
              ),
            )
          else
            item,
      ];
      await tester.tap(
        find.byKey(const Key('shell.questionCard.dismiss.Q-settled')),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        find.text('question Q-settled is already dismissed'),
        findsNothing,
      );
      expect(
        transport.calls,
        contains('conversation:before=43:limit=1'),
        reason: 'the row carrying the settled card is re-read by id',
      );
      expect(
        find.byKey(const Key('shell.questionCard.dismissed.Q-settled')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.questionCard.option.Q-settled.q1.A')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'InlineQuestionCard renders short context inline, folds tall pending context, collapses settled context, and jumps via source chips',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final seededPlans = const [
        PlanDetailView(
          id: 42,
          slug: 'cmp-ax-tree',
          title: 'ComposeCore AX Tree Plan',
          status: PlanStatus.executing,
          stepCount: 2,
          expandedStepCount: 2,
          updatedAt: 5000,
        ),
      ];
      final (:conn, :transport) = await _connectedHub(plans: seededPlans);
      addTearDown(conn.close);
      transport.currentTickets = const [
        TicketSummary(
          id: 'T-own-1',
          shortName: 'ax-bridge',
          title: 'iOS 无障碍桥接调研',
          role: 'coder',
          phase: TicketPhase.personAnswer,
        ),
        TicketSummary(
          id: 'T-rel-1',
          shortName: 'android-check',
          title: 'Android 树节点验证',
          role: 'coder',
          phase: TicketPhase.ended,
        ),
      ];
      final longContext = List.generate(
        18,
        (i) =>
            '- 第 ${i + 1} 条背景说明：iOS/Android 无障碍桥接走 unmerged 树，需要确认回退策略与验收路径。',
      ).join('\n');
      transport.currentConversation = [
        ConversationItemView(
          id: 51,
          speaker: 'role',
          author: 'PlanOrchestrator',
          role: 'PlanOrchestrator',
          ticketId: 'T-own-1',
          status: 'waiting',
          text: '短背景确认',
          at: 1700000030000,
          questionCard: const QuestionCardMeta(
            questionId: 'Q-short-ctx',
            callerKind: 'plan',
            role: 'PlanOrchestrator',
            planId: 42,
            planSlug: 'cmp-ax-tree',
            ticketId: 'T-own-1',
            relatedTicketIds: ['T-rel-1'],
            title: '短背景问题',
            context: '简短背景：只改动 **iOS** 桥接透传，不动 Android。',
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '是否按此方案继续？',
                options: [QuestionOptionMeta(key: 'yes', label: '继续')],
              ),
            ],
          ),
        ),
        ConversationItemView(
          id: 52,
          speaker: 'role',
          author: 'PlanOrchestrator',
          role: 'PlanOrchestrator',
          status: 'waiting',
          text: '长背景确认',
          at: 1700000031000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-long-ctx',
            callerKind: 'plan',
            role: 'PlanOrchestrator',
            planId: 42,
            planSlug: 'cmp-ax-tree',
            title: '长背景问题',
            context: longContext,
            questions: const [
              QuestionItemMeta(
                id: 'q1',
                prompt: '是否按上面的方案开工？',
                options: [QuestionOptionMeta(key: 'yes', label: '开工')],
              ),
            ],
          ),
        ),
        const ConversationItemView(
          id: 53,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          status: 'ready',
          text: '已答复问题',
          at: 1700000032000,
          questionCard: QuestionCardMeta(
            questionId: 'Q-settled-ctx',
            callerKind: 'role',
            role: 'coder',
            title: '已完成决策',
            context: 'SETTLED_BG_UNIQUE_TEXT: 已核对两处回调实现并给出取舍。',
            status: 'answered',
            answers: [
              QuestionAnswerMeta(questionId: 'q1', selectedKeys: ['yes']),
            ],
            answeredBy: 'alice',
            answeredAt: 1700000033000,
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '采用哪种实现？',
                options: [QuestionOptionMeta(key: 'yes', label: '方案 A')],
              ),
            ],
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      // 1) Short pending context renders directly with NO toggle button.
      expect(
        find.byKey(const Key('shell.questionCard.context.Q-short-ctx')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.questionCard.contextToggle.Q-short-ctx')),
        findsNothing,
      );

      // 2) Tall pending context clips and toggles cleanly in both directions.
      expect(
        find.byKey(const Key('shell.questionCard.context.Q-long-ctx')),
        findsOneWidget,
      );
      final longToggle = find.byKey(
        const Key('shell.questionCard.contextToggle.Q-long-ctx'),
      );
      expect(longToggle, findsOneWidget);
      expect(
        find.descendant(of: longToggle, matching: find.text('展开完整背景')),
        findsOneWidget,
      );
      await tester.tap(longToggle);
      await tester.pump();
      expect(
        find.descendant(of: longToggle, matching: find.text('收起背景')),
        findsOneWidget,
      );
      await tester.tap(longToggle);
      await tester.pump();
      expect(
        find.descendant(of: longToggle, matching: find.text('展开完整背景')),
        findsOneWidget,
      );

      // 3) Settled card starts collapsed and expands/collapses symmetrically.
      final settledToggle = find.byKey(
        const Key('shell.questionCard.contextToggle.Q-settled-ctx'),
      );
      expect(settledToggle, findsOneWidget);
      expect(
        find.descendant(of: settledToggle, matching: find.text('查看提问背景')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.questionCard.context.Q-settled-ctx')),
        findsNothing,
      );
      await tester.tap(settledToggle);
      await tester.pump();
      expect(
        find.byKey(const Key('shell.questionCard.context.Q-settled-ctx')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: settledToggle, matching: find.text('收起提问背景')),
        findsOneWidget,
      );
      await tester.tap(settledToggle);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.questionCard.context.Q-settled-ctx')),
        findsNothing,
      );

      // 4) Source jump chips open own ticket, related ticket, and plan.
      final ownChip = find.byKey(
        const Key('shell.questionCard.openTicket.Q-short-ctx.T-own-1'),
      );
      final relChip = find.byKey(
        const Key('shell.questionCard.relatedTicket.Q-short-ctx.T-rel-1'),
      );
      final planChip = find.byKey(
        const Key('shell.questionCard.openPlan.Q-short-ctx'),
      );
      expect(ownChip, findsOneWidget);
      expect(relChip, findsOneWidget);
      expect(planChip, findsOneWidget);

      await tester.tap(relChip);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(transport.calls.any((c) => c.contains('T-rel-1')), isTrue);

      // Return to main session before tapping ownChip.
      await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
      await tester.pumpAndSettle();
      await tester.tap(ownChip);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(transport.calls.any((c) => c.contains('T-own-1')), isTrue);

      // Return to main session before tapping planChip.
      await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
      await tester.pumpAndSettle();
      await tester.tap(planChip.first);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('ComposeCore AX Tree Plan'), findsWidgets);
    },
  );

  testWidgets(
    'the plans strip marks a plan with a question waiting for the person, not one the Router answers',
    (tester) async {
      final seededPlans = const [
        PlanDetailView(
          id: 31,
          slug: 'plan-human',
          title: 'Human Question Plan',
          status: PlanStatus.executing,
          stepCount: 1,
          expandedStepCount: 1,
          updatedAt: 5000,
        ),
        PlanDetailView(
          id: 32,
          slug: 'plan-agent',
          title: 'Agent Question Plan',
          status: PlanStatus.executing,
          stepCount: 1,
          expandedStepCount: 1,
          updatedAt: 4000,
        ),
      ];
      final (:conn, :transport) = await _connectedHub(plans: seededPlans);
      addTearDown(conn.close);
      transport.currentQuestions = const [
        QuestionCardMeta(
          questionId: 'Q-human',
          callerKind: 'plan',
          planId: 31,
          planSlug: 'plan-human',
          questions: [QuestionItemMeta(id: 'q1', prompt: '要不要现在验收？')],
        ),
        QuestionCardMeta(
          questionId: 'Q-agent',
          callerKind: 'plan',
          targetKind: 'router',
          planId: 32,
          planSlug: 'plan-agent',
          questions: [QuestionItemMeta(id: 'q1', prompt: '要不要拆？')],
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const Key('shell.composer.activePlan.pendingQuestion.plan-human'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const Key('shell.composer.activePlan.pendingQuestion.plan-agent'),
        ),
        findsNothing,
      );

      // Even when only one row has 待你回答, all plan titles stay left-aligned.
      final humanTitle = find.descendant(
        of: find.byKey(const Key('shell.composer.activePlan.plan-human')),
        matching: find.text('Human Question Plan'),
      );
      final agentTitle = find.descendant(
        of: find.byKey(const Key('shell.composer.activePlan.plan-agent')),
        matching: find.text('Agent Question Plan'),
      );
      expect(
        tester.getRect(humanTitle).left,
        closeTo(tester.getRect(agentTitle).left, 0.5),
      );
    },
  );

  testWidgets(
    'Main Session Inbox suppresses unread pill when background reply fits inside viewport',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final (:conn, :transport) = await _connectedHub();
      addTearDown(conn.close);
      transport.currentConversation = [
        const ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: '@superagent 创建一个测试方案',
          at: 1700000001000,
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      final shellCtx = tester.element(find.byType(MaterialApp));
      transport.currentConversation = [
        ...transport.currentConversation,
        const ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-short-1',
          status: 'ready',
          text: '测试方案已创建。',
          at: 1700000002000,
          taskCard: TaskCardMeta(
            ticketId: 'T-short-1',
            title: '创建一个测试方案',
            role: 'coder',
            phase: TicketPhase.ended,
            event: 'ready',
            summary: '测试方案已创建。',
            links: ['https://example.com/pr/1'],
            needsPerson: false,
            hasFullReport: false,
          ),
        ),
      ];
      shellCtx.read<MainSessionBloc>().add(const MainSessionPolled());
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-short-1')),
        findsOneWidget,
      );
      expect(find.text('有 1 条新通知'), findsNothing);
    },
  );

  testWidgets(
    'PlanDetailPane shows source ticket chip when planningTicketId is set and opens ticket on tap, omits when null',
    (tester) async {
      const workTicket = TicketSummary(
        id: 'T-work1234',
        shortName: 'patrol-check',
        title: '巡检排查任务',
        phase: TicketPhase.ended,
        role: 'coder',
      );
      const adoptedPlan = PlanDetailView(
        id: 31,
        slug: 'patrol-plan',
        title: 'Patrol Plan',
        summary: 'Adopted from work ticket',
        bodyMarkdown: '# Patrol Plan',
        status: PlanStatus.pendingReview,
        authorRole: 'coder',
        planningTicketId: 'T-work1234',
        initiator: 'alice',
        version: 1,
        stepCount: 1,
        roles: ['coder'],
      );
      const manualPlan = PlanDetailView(
        id: 32,
        slug: 'manual-no-source',
        title: 'Manual Plan',
        summary: 'No originating ticket',
        bodyMarkdown: '# Manual Plan',
        status: PlanStatus.pendingReview,
        initiator: 'alice',
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(
        plans: [adoptedPlan, manualPlan],
      );
      transport.currentTickets = [workTicket];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Open Work -> Plans -> Manual Plan (no planningTicketId) -> chip must be absent in metadata strip.
      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.manual-no-source')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.manual-no-source')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.sourceTicketLink')),
        findsNothing,
      );

      // Go back and open Patrol Plan (planningTicketId: T-work1234) -> chip renders in metadata strip.
      await tester.tap(find.byKey(const Key('plans.detail.backButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('plans.item.patrol-plan')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.patrol-plan')), findsOneWidget);
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.sourceTicketLink')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('plans.detail.sourceTicketLink')),
          matching: find.text('T-work1234'),
        ),
        findsOneWidget,
      );

      // Tapping the provenance chip opens T-work1234 in the inline TicketInspectorPane.
      await tester.tap(find.byKey(const Key('plans.detail.sourceTicketLink')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.rightPanel.taskDetail')),
        findsOneWidget,
      );
      expect(transport.calls, contains('messages:T-work1234'));

      // Closing the ticket tab in the unified Right Dock restores the plan tab.
      final closeTicketBtn = find.byKey(
        const Key('shell.rightDock.close.ticket'),
      );
      await tester.ensureVisible(closeTicketBtn);
      await tester.pumpAndSettle();
      await tester.tap(closeTicketBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.ticketInspector')), findsNothing);
      expect(find.byKey(const Key('plans.detail.patrol-plan')), findsOneWidget);
      expect(
        find.byKey(const Key('plans.detail.sourceTicketLink')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Work-ticket role bubble with taskCard and open_plan uiLinks renders clickable chip that opens plan detail',
    (tester) async {
      const adoptedPlan = PlanDetailView(
        id: 41,
        slug: 'adopted-from-work',
        title: 'Adopted From Work',
        summary: 'Created by work ticket',
        bodyMarkdown: '# Adopted Plan Body',
        status: PlanStatus.pendingReview,
        authorRole: 'coder',
        planningTicketId: 'T-work41',
        initiator: 'alice',
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [adoptedPlan]);
      transport.currentConversation = [
        const ConversationItemView(
          id: 401,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-work41',
          status: 'ready',
          taskCard: TaskCardMeta(
            ticketId: 'T-work41',
            title: '线上巡检',
            role: 'coder',
            phase: TicketPhase.ended,
            event: 'ready',
            summary: '巡检完成，已提交修复计划 @plan:adopted-from-work',
          ),
          uiLinks: [
            UiActionLink(
              kind: 'open_plan',
              label: '查看计划：Adopted From Work',
              payload: {'planId': 41, 'slug': 'adopted-from-work'},
            ),
          ],
          text: '巡检完成，已提交修复计划 @plan:adopted-from-work',
          at: 1700000005000,
        ),
      ];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // The open_plan uiLink chip renders alongside the work ticket's taskCard.
      final chip = find.byKey(const Key('shell.conversation.uiLink.401.0'));
      expect(chip, findsOneWidget);
      expect(find.text('查看计划：Adopted From Work'), findsOneWidget);

      // Tapping the chip switches to Plans and opens the adopted plan detail.
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.adopted-from-work')),
        findsOneWidget,
      );
      // Opening the adopted plan reveals its provenance chip inside the top metadata strip.
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.sourceTicketLink')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('plans.detail.sourceTicketLink')),
          matching: find.text('T-work41'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Main Session Inbox Phase 2: PlanDetailPane conversation tab loads plan:<id>, submits scoped follow-up, and hot-updates on hub.changed',
    (tester) async {
      const plan = PlanDetailView(
        id: 51,
        slug: 'phase2-channel',
        title: 'Phase 2 Channel Plan',
        summary: 'Dedicated channel test',
        bodyMarkdown: '# Blueprint',
        status: PlanStatus.executing,
        project: 'demo',
        authorRole: 'coder',
        version: 1,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 1,
        totalTaskCount: 2,
        steps: [
          PlanStepView(
            id: 1,
            stepKey: 'S1',
            order: 1,
            title: 'Implement core',
            role: 'coder',
            ticketId: 'T-step-1',
            ticketPhase: TicketPhase.ended,
          ),
        ],
      );
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      transport.currentConversation = [
        const ConversationItemView(
          id: 501,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-step-1',
          to: 'plan:51',
          status: 'ready',
          text: '步骤 S1 完整执行报告：所有核心单测已通过。',
          at: 1700000001000,
        ),
        const ConversationItemView(
          id: 502,
          speaker: 'router',
          author: 'router',
          to: 'main',
          text: '主会话无关消息',
          at: 1700000002000,
        ),
      ];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Open plan from sidebar active plans shortcut.
      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.phase2-channel')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.phase2-channel')),
        findsOneWidget,
      );

      // Execute mode is active by default -> renders plan:51 message and excludes main message.
      expect(
        find.byKey(const Key('plans.detail.conversationView.phase2-channel')),
        findsOneWidget,
      );
      expect(find.textContaining('步骤 S1 完整执行报告'), findsOneWidget);
      expect(find.text('主会话无关消息'), findsNothing);

      // Submit a follow-up from the plan-bound composer -> sends directly to plans/message without auto @plan: prefix.
      await tester.enterText(
        find.descendant(
          of: find.byKey(const Key('plans.detail.conversation.composer')),
          matching: find.byKey(const Key('shell.composerField')),
        ),
        '请补充压测指标',
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('plans.detail.conversation.composer')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        ),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('plans/message:51:请补充压测指标'));
      expect(transport.calls.any((c) => c.startsWith('instruct:')), isFalse);
      expect(
        transport.calls.any((c) => c.contains('@plan:phase2-channel')),
        isFalse,
      );

      // Live hub.changed('conversation', to: 'plan:51') hot-appends new role reply.
      transport.currentConversation = [
        ...transport.currentConversation,
        const ConversationItemView(
          id: 505,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          to: 'plan:51',
          text: '已补充 P99 压测结果，延迟稳定在 12ms。',
          at: 1700000005000,
        ),
      ];
      transport.emitHubChange('conversation', planId: 51, to: 'plan:51');
      await tester.pumpAndSettle();
      expect(find.textContaining('P99 压测结果'), findsOneWidget);
    },
  );

  testWidgets(
    'Main Session Inbox Phase 2: LeftSidebarPane active plan shortcuts show single leading status signal, compact elapsed time, unread badge, and collapse-only header attention dot',
    (tester) async {
      final recentUpdatedAt = DateTime.now()
          .subtract(const Duration(minutes: 5))
          .millisecondsSinceEpoch;
      final execPlan = PlanDetailView(
        id: 61,
        slug: 'sidebar-exec',
        title: 'Sidebar Exec Plan',
        status: PlanStatus.executing,
        stepCount: 5,
        expandedStepCount: 5,
        completedTaskCount: 3,
        totalTaskCount: 5,
        updatedAt: recentUpdatedAt,
      );
      const attnPlan = PlanDetailView(
        id: 62,
        slug: 'sidebar-attn',
        title: 'Sidebar Attention Plan',
        status: PlanStatus.needsAttention,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 1,
        totalTaskCount: 2,
        needsAttentionCount: 1,
        updatedAt: 4000,
      );
      final (:conn, :transport) = await _connectedHub(
        plans: [execPlan, attnPlan],
      );
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Active plans drop noisy task ratios (3/5, 1/2), show leading status icon + compact elapsed time.
      final execTile = find.byKey(const Key('shell.sidebar.plan.sidebar-exec'));
      final attnTile = find.byKey(const Key('shell.sidebar.plan.sidebar-attn'));
      expect(execTile, findsOneWidget);
      expect(attnTile, findsOneWidget);
      expect(
        find.descendant(of: execTile, matching: find.text('3/5')),
        findsNothing,
      );
      expect(
        find.descendant(of: execTile, matching: find.text('5m')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.sidebar.plan.sidebar-attn.attention')),
        findsOneWidget,
      );
      // Parent 计划 attention dot stays hidden while expanded.
      expect(
        find.byKey(const Key('shell.nav.plans.attentionDot')),
        findsNothing,
      );

      // Incoming plan:61 conversation event increments unread badge (replacing elapsed time) while not viewing plan 61.
      transport.emitHubChange('conversation', planId: 61, to: 'plan:61');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.sidebar.plan.sidebar-exec.unread')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('shell.sidebar.plan.sidebar-exec.unread')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: execTile, matching: find.text('5m')),
        findsNothing,
      );

      // Collapse bubbles attention dot up to 计划 header; re-expand hides it again.
      await tester.tap(find.byKey(const Key('shell.nav.plans.expandToggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.sidebar.plan.sidebar-exec')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.nav.plans.attentionDot')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('shell.nav.plans.expandToggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.sidebar.plan.sidebar-exec')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.nav.plans.attentionDot')),
        findsNothing,
      );

      // Tapping sidebar-exec opens its PlanDetailPane and clears its unread badge.
      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.sidebar-exec')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.sidebar-exec')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.sidebar.plan.sidebar-exec.unread')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Main Session Inbox Phase 2: aggregated multi-task digest (taskCards) renders headline + stacked cards and obeys needs-attention filter',
    (tester) async {
      final (:conn, :transport) = await _connectedHub();
      addTearDown(conn.close);
      transport.currentTickets = const [
        TicketSummary(
          id: 'T-agg-1',
          shortName: 'agg-1',
          title: 'Aggregated Done Task',
          role: 'coder',
          phase: TicketPhase.ended,
        ),
        TicketSummary(
          id: 'T-agg-2',
          shortName: 'agg-2',
          title: 'Aggregated Review Task',
          role: 'coder',
          phase: TicketPhase.personReview,
        ),
      ];
      transport.currentConversation = const [
        ConversationItemView(
          id: 701,
          speaker: 'router',
          author: 'router',
          text: '刚刚完成了 2 项独立任务。',
          at: 1700000010000,
          taskCards: [
            TaskCardMeta(
              ticketId: 'T-agg-1',
              title: 'Aggregated Done Task',
              role: 'coder',
              phase: TicketPhase.ended,
              event: 'ready',
              summary: '已完成缓存优化。',
            ),
            TaskCardMeta(
              ticketId: 'T-agg-2',
              title: 'Aggregated Review Task',
              role: 'coder',
              phase: TicketPhase.personReview,
              event: 'ready',
              summary: '等待确认 PR 合并。',
              needsPerson: true,
              hasFullReport: true,
            ),
          ],
        ),
      ];

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.conversation.taskCardsGroup.701')),
        findsOneWidget,
      );
      expect(find.text('刚刚完成了 2 项独立任务。'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-agg-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.conversation.taskCard.T-agg-2')),
        findsOneWidget,
      );

      // Needs-attention filter retains the digest because T-agg-2 is in person/review.
      await tester.tap(
        find.byKey(const Key('shell.header.filterNeedsAttention')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.conversation.taskCardsGroup.701')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'PlanCard never falsely shows 已删除 when PlansBloc has not yet fetched a new plan, and ConnectionBloc reconnects dropped WebSocket on health tick',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const existingPlan = PlanDetailView(
        id: 1,
        slug: 'existing-plan',
        title: 'Existing Plan',
        summary: 'Already loaded in PlansBloc',
        bodyMarkdown: '# Existing',
        status: PlanStatus.completed,
        version: 1,
        stepCount: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [existingPlan]);
      addTearDown(conn.close);

      // Conversation contains a brand-new planId=99 that PlansBloc has NOT
      // loaded yet (e.g. arrived before PlansBloc refreshed or while WS was down).
      transport.currentConversation = [
        const ConversationItemView(
          id: 801,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          ticketId: 'T-new-plan',
          status: 'ready',
          text: '已创建新方案 @plan:fresh-plan-99。',
          at: 1700000001000,
          planCard: PlanCardMeta(
            planId: 99,
            slug: 'fresh-plan-99',
            title: 'Fresh Plan 99',
            summary: 'Newly submitted plan',
            status: PlanStatus.pendingReview,
            version: 1,
            stepCount: 4,
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Must show 待确认 (never falsely 已删除) even though PlansBloc.hasLoaded
      // is true and only contains planId=1.
      expect(
        find.byKey(const Key('shell.conversation.planCard.fresh-plan-99')),
        findsOneWidget,
      );
      expect(find.text('已删除'), findsNothing);
      expect(find.text('待确认'), findsOneWidget);
      expect(find.text('批准并执行'), findsOneWidget);

      // Simulate Hub restart dropping the WebSocket while HTTP status still succeeds:
      // health-check tick must reconnect WS and bump syncGeneration so PlansBloc resyncs.
      final prevSyncGen = conn.state.syncGeneration;
      final prevWsCount = transport.wsConnectCount;
      transport.isWebSocketConnected = false;
      conn.add(const ConnectionHealthCheckTicked());
      await tester.pumpAndSettle();
      expect(transport.wsConnectCount, greaterThan(prevWsCount));
      expect(transport.isWebSocketConnected, isTrue);
      expect(conn.state.syncGeneration, greaterThan(prevSyncGen));

      // Now explicitly delete plan 1 via PlansBloc -> deletedPlanIds marks it deleted.
      final shellCtx = tester.element(find.byType(MaterialApp));
      final plansBloc = shellCtx.read<PlansBloc>();
      plansBloc.add(const PlanDeleted(1));
      await tester.pumpAndSettle();
      expect(plansBloc.state.deletedPlanIds, contains(1));
    },
  );

  testWidgets(
    'Replying to a PlanCard message in Main Session routes through Router instruct instead of reopening the ended drafting ticket',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const pendingPlan = PlanDetailView(
        id: 103,
        slug: 'inbox-test-plan-3',
        title: 'Inbox 功能测试方案 3',
        summary: '对 SuperAgent inbox 功能进行端到端测试验证的计划',
        bodyMarkdown: '# Inbox Test Plan 3',
        status: PlanStatus.pendingReview,
        version: 1,
        stepCount: 4,
      );
      final (:conn, :transport) = await _connectedHub(plans: [pendingPlan]);
      addTearDown(conn.close);

      transport.currentTickets = [
        const TicketSummary(
          id: 'T-cc9f327c',
          shortName: '再给我制定一个计划，测试一下 inbox',
          title: '再给我制定一个计划，测试一下 inbox',
          source: 'gui',
          role: 'coder',
          phase: TicketPhase.ended,
          endedReason: 'done',
        ),
      ];
      transport.currentConversation = [
        const ConversationItemView(
          id: 161,
          speaker: 'role',
          author: 'Coder',
          role: 'coder',
          ticketId: 'T-cc9f327c',
          status: 'ready',
          text: '计划已创建并提交审批：@plan:inbox-test-plan-3',
          at: 1700000001000,
          planCard: PlanCardMeta(
            planId: 103,
            slug: 'inbox-test-plan-3',
            title: 'Inbox 功能测试方案 3',
            summary: '对 SuperAgent inbox 功能进行端到端测试验证的计划',
            status: PlanStatus.pendingReview,
            version: 1,
            stepCount: 4,
          ),
        ),
      ];

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Click Reply on the PlanCard message (#161).
      final replyBtn = find.byKey(const Key('shell.conversation.reply.161'));
      expect(replyBtn, findsOneWidget);
      await tester.tap(replyBtn);
      await tester.pumpAndSettle();

      // Composer reply bar shows plan badge instead of the ticket reopen/fork toggle.
      expect(find.byKey(const Key('shell.composerReplyBar')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.composerReplyPlanBadge')),
        findsOneWidget,
      );
      expect(find.text('处理计划 · @plan:inbox-test-plan-3'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.composerReplyModeToggle')),
        findsNothing,
      );

      // Type "开始吧" and submit -> must call instruct (replyToId=161, fork=false), NOT reopen.
      final composerInput = find.byKey(const Key('shell.composerField'));
      expect(composerInput, findsOneWidget);
      await tester.enterText(composerInput, '开始吧');
      await tester.pump();
      await tester.tap(find.byKey(const Key('shell.composerSendButton')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(transport.calls, contains('instruct:开始吧'));
      expect(transport.calls, contains('instruct-meta:direct:161:开始吧'));
      expect(transport.calls.where((c) => c.startsWith('reopen:')), isEmpty);
    },
  );

  testWidgets(
    'PlanSession Phase 2: PlanConversationTab renders collapsible activities, compact planChangeReceipt, and sends via plans/message',
    (tester) async {
      const plan = PlanDetailView(
        id: 61,
        slug: 'plan-sess-activity',
        title: 'PlanSession Activity Plan',
        summary: 'Test PlanSession activities and change receipts',
        bodyMarkdown: '# Body',
        status: PlanStatus.executing,
        project: 'demo',
        orchestratorRoleId: 'role_orch0001',
        orchestratorRole: 'PlanOrchestrator',
        sessionId: 'plan_sess_000000000061',
        version: 2,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 1,
        totalTaskCount: 2,
      );
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      transport.currentPlanActivities[61] = const [
        PlanActivityEntry(
          id: 1,
          planId: 61,
          turnId: 'turn-1',
          kind: 'tool',
          text: 'inspect_task T-step-1',
          at: 1700000001000,
        ),
        PlanActivityEntry(
          id: 2,
          planId: 61,
          turnId: 'turn-1',
          kind: 'tool',
          text: 'patch_plan_step S2',
          at: 1700000002000,
        ),
      ];
      transport.currentConversation = [
        const ConversationItemView(
          id: 601,
          speaker: 'router',
          author: 'PlanOrchestrator',
          planId: 61,
          to: 'plan:61',
          text: '已更新步骤 S2',
          at: 1700000003000,
          planChangeReceipt: PlanChangeReceiptMeta(
            planId: 61,
            slug: 'plan-sess-activity',
            version: 2,
            changeSummary: '将 S2 验证范围扩充至 iOS 模拟器',
            updatedFields: ['steps'],
            stepsChanged: ['S2'],
          ),
        ),
      ];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.plan-sess-activity')),
      );
      await tester.pumpAndSettle();

      // Expand top metadata strip to check orchestratorRole badge.
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.orchestratorRole')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('plans.detail.orchestratorRole')),
          matching: find.text('PlanOrchestrator'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();

      // Pinned top activities card is gone; PlanSession steps now sit between
      // input and output as a collapsible summary row (symmetrically reversible).
      expect(
        find.byKey(const Key('plans.detail.conversation.activities')),
        findsNothing,
      );
      final turnSummary = find.byKey(
        const Key('plans.detail.conversation.turnSummary.601'),
      );
      expect(turnSummary, findsOneWidget);
      expect(find.text('调用了 2 个工具'), findsOneWidget);
      expect(find.text('inspect_task'), findsNothing);
      expect(find.text('T-step-1'), findsNothing);

      final changeReceiptFinder = find.byKey(
        const Key('plans.detail.conversation.changeReceipt.601'),
      );
      expect(
        tester.getTopLeft(turnSummary).dy,
        lessThan(tester.getTopLeft(changeReceiptFinder).dy),
      );

      await tester.tap(turnSummary);
      await tester.pumpAndSettle();
      expect(find.text('inspect_task'), findsOneWidget);
      expect(find.text('T-step-1'), findsOneWidget);
      expect(find.text('patch_plan_step'), findsOneWidget);
      expect(find.text('S2'), findsOneWidget);

      await tester.tap(turnSummary);
      await tester.pumpAndSettle();
      expect(find.text('inspect_task'), findsNothing);
      expect(changeReceiptFinder, findsOneWidget);
      expect(
        find.ancestor(
          of: changeReceiptFinder,
          matching: find.byType(EditorialReceiptSurface),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.conversation.time.601')),
        findsOneWidget,
      );
      expect(find.text('计划变更回执 · v2'), findsOneWidget);
      expect(find.text('将 S2 验证范围扩充至 iOS 模拟器'), findsOneWidget);
      expect(find.text('步骤变更：S2'), findsOneWidget);

      // PlanSession composer shows destination chrome and attach button, but
      // hides Main-Session routing and project-scope pills even with a scope set.
      final composerCtx = tester.element(
        find.byKey(const Key('plans.detail.conversation.composer')),
      );
      composerCtx.read<TicketBoardCubit>().projectScopeChanged('demo');
      await tester.pumpAndSettle();
      final planComposer = find.byKey(
        const Key('plans.detail.conversation.composer'),
      );
      expect(
        find.descendant(
          of: planComposer,
          matching: find.byKey(const Key('shell.composer.attachMenuButton')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: planComposer, matching: find.text('仅发送至本计划频道')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: planComposer,
          matching: find.byKey(const Key('shell.composer.routingBar')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: planComposer,
          matching: find.byKey(const Key('shell.composer.responderHint')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: planComposer,
          matching: find.byKey(const Key('shell.composer.projectScopePill')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: planComposer, matching: find.text('将由主会话自动分派')),
        findsNothing,
      );

      // Sending a message routes directly through plans/message with no @plan: prefix.
      await tester.enterText(
        find.descendant(
          of: find.byKey(const Key('plans.detail.conversation.composer')),
          matching: find.byKey(const Key('shell.composerField')),
        ),
        '好，继续验证吧',
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const Key('plans.detail.conversation.composer')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        ),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('plans/message:61:好，继续验证吧'));
      expect(transport.calls.any((c) => c.startsWith('instruct:')), isFalse);
    },
  );

  testWidgets(
    'PlanSession Phase 2: mid-execution re-approval renders banner in PlanConversationTab and 待重审 cards in Main Session',
    (tester) async {
      const plan = PlanDetailView(
        id: 62,
        slug: 'pivot-reapproval',
        title: 'Pivot Reapproval Plan',
        summary: 'Major pivot requires human re-approval',
        bodyMarkdown: '# Body',
        status: PlanStatus.pendingReview,
        project: 'demo',
        pendingReapprovalReason: '发现跨组接口不兼容，需要调整方案并变更依赖模块',
        version: 3,
        stepCount: 2,
        expandedStepCount: 2,
        completedTaskCount: 1,
        totalTaskCount: 2,
      );
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      transport.currentConversation = [
        const ConversationItemView(
          id: 701,
          speaker: 'router',
          author: 'PlanOrchestrator',
          planId: 62,
          to: 'main',
          text: '计划需要重新审批',
          at: 1700000001000,
          planCard: PlanCardMeta(
            planId: 62,
            slug: 'pivot-reapproval',
            title: 'Pivot Reapproval Plan',
            summary: 'Major pivot requires human re-approval',
            status: PlanStatus.pendingReview,
            version: 3,
            stepCount: 2,
            reapprovalReason: '发现跨组接口不兼容，需要调整方案并变更依赖模块',
          ),
        ),
        const ConversationItemView(
          id: 702,
          speaker: 'router',
          author: 'PlanOrchestrator',
          planId: 62,
          to: 'main',
          text: '重审通知',
          at: 1700000002000,
          planNotice: PlanNoticeMeta(
            planId: 62,
            slug: 'pivot-reapproval',
            title: 'Pivot Reapproval Plan',
            status: PlanStatus.pendingReview,
            noticeKind: 'reapproval_required',
            summary: '已暂停派发新步骤，等待人工确认',
            completedTaskCount: 1,
            totalTaskCount: 2,
            needsPerson: true,
            reapprovalReason: '发现跨组接口不兼容，需要调整方案并变更依赖模块',
          ),
        ),
      ];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Main Session shows 待重审 badge, reason, and 批准变更并继续 button on PlanCard & PlanNotice.
      expect(
        find.byKey(const Key('shell.conversation.planCard.pivot-reapproval')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.conversation.planNotice.pivot-reapproval')),
        findsOneWidget,
      );
      expect(find.text('待重审'), findsWidgets);
      expect(find.textContaining('重审原因：发现跨组接口不兼容，需要调整方案并变更依赖模块'), findsWidgets);
      // The re-approval notice is the newest card for this plan, so it is the
      // only actionable one; the PlanCard that a newer card replaced is history.
      expect(
        find.byKey(const Key('shell.planCard.approve.pivot-reapproval')),
        findsNothing,
      );
      expect(find.textContaining('v3 · 2 个步骤 · demo · 历史'), findsOneWidget);
      expect(
        find.byKey(
          const Key('shell.planNotice.approveReapproval.pivot-reapproval'),
        ),
        findsOneWidget,
      );

      // Open plan detail -> Execute mode shows re-approval banner and approve button triggers plans/execute.
      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.pivot-reapproval')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('plans.detail.reapprovalBanner')),
        findsOneWidget,
      );
      expect(find.text('重大变更待重审'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('plans.detail.reapprovalBanner.approve')),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('plans/execute:62:auto'));
    },
  );

  testWidgets(
    'PlanSession Phase 2: PlanEditorDialog allows selecting orchestratorRole when editing a plan',
    (tester) async {
      const plan = PlanDetailView(
        id: 63,
        slug: 'edit-orch-role',
        title: 'Editable Orchestrator Plan',
        summary: 'Summary',
        bodyMarkdown: '# Body',
        status: PlanStatus.pendingReview,
        project: 'demo',
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      transport.currentRoles = const [
        RoleView(
          id: 'role_coder001',
          name: 'coder',
          prompt: 'Code',
          providerKind: 'anthropic',
          providerName: 'anthropic',
          modelId: 'claude-sonnet',
          collaboration: 'solo',
        ),
        RoleView(
          id: 'role_orch0002',
          name: 'PlanOrchestrator',
          prompt: 'Orchestrate',
          providerKind: 'anthropic',
          providerName: 'anthropic',
          modelId: 'claude-sonnet',
          collaboration: 'solo',
        ),
      ];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.edit-orch-role')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('plans.detail.orchestratorRole')),
        findsNothing,
      );

      // Open overflow menu -> edit plan.
      await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('plans.detail.editButton')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('plans.editor.orchestratorRole')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('plans.editor.orchestratorRole')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('PlanOrchestrator').last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('plans.editor.saveButton')));
      await tester.pumpAndSettle();

      expect(transport.calls, contains('plans/update:63'));
      expect(
        find.byKey(const Key('plans.detail.orchestratorRole')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('plans.detail.orchestratorRole')),
          matching: find.text('PlanOrchestrator'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'PlanSession: a pasted image rides along to plans/message and echoes as a thumbnail in the plan channel',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      // 1x1 PNG bytes used as pasteboard content.
      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
      );
      String? clipboardText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardText = (call.arguments as Map?)?['text'] as String?;
              return null;
            }
            if (call.method == 'Clipboard.getData') {
              return <String, dynamic>{'text': clipboardText ?? ''};
            }
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(NativePasteboardImages.channel, (
            call,
          ) async {
            if (call.method == 'readImages') {
              return <dynamic>[
                <String, dynamic>{'bytes': pngBytes, 'mimeType': 'image/png'},
              ];
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativePasteboardImages.channel, null);
      });

      const plan = PlanDetailView(
        id: 64,
        slug: 'plan-image-echo',
        title: 'Plan Image Echo',
        summary: 'Pasted images must reach the plan channel',
        bodyMarkdown: '# Body',
        status: PlanStatus.executing,
        project: 'demo',
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      transport.currentConversation = [];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.plan-image-echo')),
      );
      await tester.pumpAndSettle();

      final composer = find.byKey(
        const Key('plans.detail.conversation.composer'),
      );
      await tester.tap(
        find.descendant(
          of: composer,
          matching: find.byKey(const Key('shell.composerField')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.composerImageRemove.0')),
        findsOneWidget,
      );

      await tester.enterText(
        find.descendant(
          of: composer,
          matching: find.byKey(const Key('shell.composerField')),
        ),
        '这两个卡着的任务，应该可以过来？',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: composer,
          matching: find.byKey(const Key('shell.composerSendButton')),
        ),
      );
      await tester.pumpAndSettle();

      // The image left the composer for the Hub, not the bin.
      expect(transport.lastPlanMessageImages, isNotNull);
      expect(transport.lastPlanMessageImages!.length, 1);
      expect(transport.lastPlanMessageImages!.first.mimeType, 'image/png');
      expect(transport.calls, contains('plans/message:64:这两个卡着的任务，应该可以过来？'));

      // The plan channel echoes the message with its thumbnail.
      expect(
        find.byKey(const Key('shell.conversation.images.1')),
        findsOneWidget,
      );
    },
  );

  test('formatCardSummaryMarkdown strips broken table fragments, raw headings, and generic labels', () {
    const raw = '''
# 真机首轮：**A PASS、P2 PASS**
一句话结论
巡检完了：**5 台全占**（低于 `min_free_slots: 1`）。
| 槽位 | 判词 | 分支 |
|---|---|---|
''';
    final cleaned = formatCardSummaryMarkdown(raw, maxLines: 4);
    expect(cleaned, contains('真机首轮：**A PASS、P2 PASS**'));
    expect(cleaned, contains('巡检完了：**5 台全占**'));
    expect(cleaned, isNot(contains('# ')));
    expect(cleaned, isNot(contains('|---|')));
    expect(cleaned, isNot(contains('| 槽位 |')));
    expect(cleaned, isNot(contains('一句话结论')));
  });

  testWidgets(
    'PlanConversationTab with 150 messages settles visibly (opacity 1.0) and never stays blank',
    (tester) async {
      final largePlan = PlanDetailView(
        id: 70,
        slug: 'large-chat-plan',
        title: 'Large Chat Plan',
        status: PlanStatus.executing,
        orchestratorRole: 'PlanOrchestrator',
        stepCount: 2,
        expandedStepCount: 2,
        totalTaskCount: 2,
        completedTaskCount: 1,
        updatedAt: 9000,
      );

      final (:conn, :transport) = await _connectedHub(plans: [largePlan]);
      transport.currentConversation = [
        for (var i = 1; i <= 150; i++)
          ConversationItemView(
            id: 1000 + i,
            speaker: i.isOdd ? 'person' : 'role',
            author: i.isOdd ? 'alice' : 'PlanOrchestrator',
            role: i.isOdd ? null : 'PlanOrchestrator',
            planId: 70,
            to: 'plan:70',
            text: 'Plan conversation message #$i',
            at: 10000 + (i ~/ 2), // intentionally colliding timestamps
          ),
      ];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.large-chat-plan')),
      );
      await tester.pumpAndSettle();

      // Opens directly on the Conversation tab with 150 messages visible.
      final listFinder = find.byKey(
        const Key('plans.detail.conversation.list'),
      );
      expect(listFinder, findsOneWidget);

      // Every Opacity ancestor around the conversation list must be settled at 1.0.
      final opacities = tester.widgetList<Opacity>(
        find.ancestor(of: listFinder, matching: find.byType(Opacity)),
      );
      for (final op in opacities) {
        expect(op.opacity, equals(1.0));
      }
      expect(
        find.textContaining('Plan conversation message #150'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Standalone PlanNotice in Main Session does not hijack unrelated user quote or show 待补充 header badge',
    (tester) async {
      const noticedPlan = PlanDetailView(
        id: 71,
        slug: 'notice-clean-plan',
        title: 'Clean Plan Notice',
        status: PlanStatus.needsAttention,
        orchestratorRole: 'PlanOrchestrator',
        stepCount: 2,
        expandedStepCount: 2,
        totalTaskCount: 2,
        completedTaskCount: 1,
        updatedAt: 9100,
      );

      final (:conn, :transport) = await _connectedHub(plans: [noticedPlan]);
      transport.currentConversation = const [
        ConversationItemView(
          id: 501,
          speaker: 'person',
          author: 'alice',
          text: '完全无关的上一条消息',
          at: 5000,
        ),
        ConversationItemView(
          id: 502,
          speaker: 'role',
          author: 'PlanOrchestrator',
          role: 'PlanOrchestrator',
          planId: 71,
          status: 'waiting',
          text: '# 需要拍板\n请确认 **方案 A**',
          planNotice: PlanNoticeMeta(
            planId: 71,
            slug: 'notice-clean-plan',
            title: 'Clean Plan Notice',
            status: PlanStatus.needsAttention,
            noticeKind: 'attention',
            summary: '# 需要拍板\n请确认 **方案 A**',
            completedTaskCount: 1,
            totalTaskCount: 2,
            needsPerson: true,
          ),
          at: 6000,
        ),
      ];
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const Key('shell.conversation.planNotice.notice-clean-plan'),
        ),
        findsOneWidget,
      );
      // Must NOT attach the unrelated user message as a quote on the plan notice.
      expect(
        find.byKey(const Key('shell.conversation.quote.502')),
        findsNothing,
      );
      // Must NOT duplicate status as a confusing "待补充" header pill.
      expect(find.text('待补充'), findsNothing);
      // Card status badge is shown and raw "#" heading hash is stripped.
      expect(find.text('待介入'), findsWidgets);
      expect(find.textContaining('# 需要拍板'), findsNothing);
    },
  );

  testWidgets(
    'Right Dock can be toggled open from Plans, Board, and other non-workbench sections',
    (tester) async {
      final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Switch to Work -> Plans mode and open the Right Dock from the header button.
      await _openWorkPlansMode(tester);
      expect(find.byKey(const Key('shell.plansStage')), findsOneWidget);
      expect(find.byKey(const Key('shell.rightDock.tabBar')), findsNothing);

      final toggleBtn = find.byKey(
        const Key('shell.toggleRightInspectorButton'),
      );
      expect(toggleBtn, findsOneWidget);
      await tester.tap(toggleBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell.rightDock.tabBar')), findsOneWidget);
      expect(find.byKey(const Key('shell.plansStage')), findsOneWidget);

      // Switching to Tasks Kanban keeps the Right Dock open and interactive.
      // Even with the Right Dock open, List/Board stays directly reachable (icon-only).
      await tester.tap(find.byKey(const Key('shell.nav.work')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.board.view.kanban')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.rightDock.tabBar')), findsOneWidget);

      // Tapping toggle collapses it cleanly from Work stage.
      await tester.tap(toggleBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.rightDock.tabBar')), findsNothing);
    },
  );

  testWidgets(
    'Conversation role and router avatars keep a uniform 18px bottom signature with or without step chips',
    (tester) async {
      final plan = _samplePlan();
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      addTearDown(conn.close);
      transport.currentConversation = [
        ConversationItemView(
          id: 701,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          planId: plan.id,
          to: 'plan:${plan.id}',
          text: '无步骤标签的普通回复',
          at: 10001,
        ),
        ConversationItemView(
          id: 702,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          planId: plan.id,
          to: 'plan:${plan.id}',
          ticketId: 'T-10',
          text: '带步骤标签的工单回复',
          at: 10002,
        ),
        ConversationItemView(
          id: 703,
          speaker: 'router',
          author: 'SuperAgent',
          planId: plan.id,
          to: 'plan:${plan.id}',
          text: '路由回复',
          at: 10003,
        ),
      ];

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(Key('shell.sidebar.plan.${plan.slug}')));
      await tester.pumpAndSettle();

      final ticketChipFinder = find.byKey(
        const Key('plans.detail.conversation.ticketChip.702'),
      );
      expect(ticketChipFinder, findsOneWidget);
      expect(
        find.byKey(const Key('shell.conversation.openTicket.702')),
        findsNothing,
      );

      final roleAvatar702Finder = find.descendant(
        of: find.byKey(const Key('shell.roleBubble.702')),
        matching: find.byType(RoleAvatar),
      );
      expect(roleAvatar702Finder, findsOneWidget);

      final bodyRect = tester.getRect(find.text('带步骤标签的工单回复'));
      final avatarRect = tester.getRect(roleAvatar702Finder);
      final chipRect = tester.getRect(ticketChipFinder);
      final copyRect = tester.getRect(
        find.byKey(const Key('shell.conversation.copy.702')),
      );
      expect(avatarRect.top, greaterThanOrEqualTo(bodyRect.bottom));
      expect(chipRect.top, greaterThanOrEqualTo(bodyRect.bottom));
      expect((chipRect.center.dy - avatarRect.center.dy).abs(), lessThan(12));
      // The copy action shares the signature line (trailing side) instead of
      // stacking a second row of chrome underneath it.
      expect((copyRect.center.dy - avatarRect.center.dy).abs(), lessThan(12));
      expect(copyRect.left, greaterThan(avatarRect.right));

      final roleAvatars = tester
          .widgetList<RoleAvatar>(
            find.descendant(
              of: find.byKey(const Key('plans.detail.conversation.list')),
              matching: find.byType(RoleAvatar),
            ),
          )
          .toList();
      expect(roleAvatars.length, 2);
      for (final avatar in roleAvatars) {
        expect(avatar.size, kConversationAvatarSize);
        expect(avatar.size, 18);
      }

      final defaultAvatars = tester
          .widgetList<DefaultAgentAvatar>(
            find.descendant(
              of: find.byKey(const Key('plans.detail.conversation.list')),
              matching: find.byType(DefaultAgentAvatar),
            ),
          )
          .toList();
      expect(defaultAvatars.length, 1);
      expect(defaultAvatars.single.size, kConversationAvatarSize);
    },
  );

  testWidgets(
    'PlanSession live card shows only the steps between the last ask and the reply',
    (tester) async {
      const plan = PlanDetailView(
        id: 76,
        slug: 'plan-turn-range',
        title: 'Turn Range Plan',
        summary: 'Turn range test',
        bodyMarkdown: '# Body',
        status: PlanStatus.pendingReview,
        project: 'demo',
        orchestratorRole: 'Coder',
        sessionActive: true,
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      addTearDown(conn.close);
      transport.currentConversation = const [
        ConversationItemView(
          id: 901,
          speaker: 'person',
          author: 'alice',
          planId: 76,
          to: 'plan:76',
          text: '第一轮提问',
          at: 20000,
        ),
        ConversationItemView(
          id: 902,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          planId: 76,
          to: 'plan:76',
          text: '第一轮回复',
          at: 21000,
        ),
        ConversationItemView(
          id: 903,
          speaker: 'person',
          author: 'alice',
          planId: 76,
          to: 'plan:76',
          text: '第二轮提问',
          at: 22000,
        ),
      ];
      transport.currentPlanActivities[76] = const [
        PlanActivityEntry(
          id: 21,
          planId: 76,
          turnId: 'turn-1',
          kind: 'tool',
          text: 'first_turn_step',
          at: 20500,
        ),
        PlanActivityEntry(
          id: 22,
          planId: 76,
          turnId: 'turn-2',
          kind: 'tool',
          text: 'second_turn_step',
          at: 22500,
        ),
      ];

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.plan-turn-range')),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      // The turn still open is the second ask: its tool call is counted, the
      // first turn's step (answered already) is not.
      final liveCard = find.byKey(
        const Key('plans.detail.conversation.liveProgress.76'),
      );
      expect(liveCard, findsOneWidget);
      expect(
        find.descendant(
          of: liveCard,
          matching: find.text('正在处理计划 · 已调用 1 个工具'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: liveCard,
          matching: find.textContaining('second_turn_step'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: liveCard,
          matching: find.textContaining('first_turn_step'),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'PlanSession working state shows unmistakable bottom live card, header badge, and sidebar spinner',
    (tester) async {
      const workingPlan = PlanDetailView(
        id: 75,
        slug: 'plan-working-live',
        title: 'Live Working Plan',
        summary: 'Active PlanSession indicator test',
        bodyMarkdown: '# Body',
        status: PlanStatus.pendingReview,
        project: 'demo',
        orchestratorRole: 'Coder',
        sessionActive: true,
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [workingPlan]);
      addTearDown(conn.close);
      transport.currentConversation = const [
        ConversationItemView(
          id: 801,
          speaker: 'person',
          author: 'alice',
          planId: 75,
          to: 'plan:75',
          text: '继续修改点东西',
          at: 20000,
        ),
      ];
      transport.currentPlanActivities[75] = const [
        PlanActivityEntry(
          id: 11,
          planId: 75,
          turnId: 'turn-live',
          kind: 'tool',
          text: 'update_plan',
          at: 20500,
        ),
      ];

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      // Sidebar shows working spinner for the active plan.
      expect(
        find.byKey(const Key('shell.sidebar.plan.plan-working-live.working')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.plan-working-live')),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      // Header shimmers the plan title instead of stacking an extra status pill.
      expect(
        find.byKey(const Key('plans.detail.titleShimmer')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.sessionActiveBadge')),
        findsNothing,
      );

      // Conversation bottom shows the live working card with orchestrator headline & current-turn activity count.
      final liveCard = find.byKey(
        const Key('plans.detail.conversation.liveProgress.75'),
      );
      expect(liveCard, findsOneWidget);
      expect(
        find.descendant(of: liveCard, matching: find.text('Coder')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: liveCard,
          matching: find.text('正在处理计划 · 已调用 1 个工具'),
        ),
        findsOneWidget,
      );
    },
  );

  test('PlansBloc catch-up poll heals a stale sessionActive after a dropped hub.changed event', () async {
    const workingPlan = PlanDetailView(
      id: 77,
      slug: 'plan-stale-session-active',
      title: 'Stale Session Active Plan',
      summary: 'Reply already landed',
      bodyMarkdown: '# Body',
      status: PlanStatus.executing,
      project: 'demo',
      orchestratorRole: 'Coder',
      sessionActive: true,
      version: 3,
    );
    final (:conn, :transport) = await _connectedHub(plans: [workingPlan]);
    final bloc = PlansBloc(
      connection: conn,
      pollInterval: const Duration(milliseconds: 50),
    );
    addTearDown(() async {
      await bloc.close();
      await conn.close();
    });

    await bloc.stream.firstWhere((s) => s.plans.isNotEmpty);
    bloc.add(const PlanSelected(77));
    await bloc.stream.firstWhere((s) => s.detail?.id == 77);
    expect(bloc.state.detail!.sessionActive, isTrue);

    // The hub ended the session, but the `hub.changed` plan event never
    // arrived. Without a catch-up poll the cached detail would keep
    // `sessionActive` true and the conversation footer would claim the plan
    // is still being processed forever.
    transport.currentPlans = [
      PlanDetailView(
        id: workingPlan.id,
        slug: workingPlan.slug,
        title: workingPlan.title,
        summary: workingPlan.summary,
        bodyMarkdown: workingPlan.bodyMarkdown,
        status: workingPlan.status,
        project: workingPlan.project,
        orchestratorRole: workingPlan.orchestratorRole,
        sessionActive: false,
        version: workingPlan.version,
      ),
    ];

    await bloc.stream.firstWhere(
      (s) => s.detail?.id == 77 && s.detail!.sessionActive == false,
    );
    expect(bloc.state.detail!.sessionActive, isFalse);
  });

  test('ConversationItemView parses explicit origin, originMeta, and effectiveOrigin fallbacks', () {
    final childItem = ConversationItemView.fromJson({
      'id': 1,
      'speaker': 'role',
      'author': 'Coder',
      'role': 'Coder',
      'ticketId': 'T-step-1',
      'planId': 12,
      'to': 'plan:12',
      'origin': 'child_report',
      'originMeta': {
        'sourceKind': 'role',
        'ticketId': 'T-step-1',
        'stepKey': 'core-tests',
        'stepTitle': '核心测试',
        'planId': 12,
        'planSlug': 'inbox-test',
        'role': 'Coder',
        'reportId': 99,
        'summary': '核心测试全部通过',
      },
      'status': 'ready',
      'text': '完整测试报告正文',
      'at': 1000,
    });
    expect(childItem.origin, ConversationOrigin.childReport);
    expect(childItem.effectiveOrigin, ConversationOrigin.childReport);
    expect(childItem.originMeta?.stepKey, 'core-tests');
    expect(childItem.originMeta?.summary, '核心测试全部通过');
    expect(childItem.originMeta?.reportId, 99);

    final legacyPlanNotice = ConversationItemView.fromJson({
      'id': 2,
      'speaker': 'role',
      'author': 'Coder',
      'to': 'main',
      'text': '需要确认',
      'at': 1001,
      'planNotice': {
        'planId': 12,
        'slug': 'inbox-test',
        'title': 'Inbox',
        'status': 'executing',
        'noticeKind': 'attention',
        'summary': '需要确认',
      },
    });
    expect(legacyPlanNotice.origin, isNull);
    expect(legacyPlanNotice.effectiveOrigin, ConversationOrigin.forwarded);

    final legacyDirect = ConversationItemView.fromJson({
      'id': 3,
      'speaker': 'router',
      'author': 'router',
      'text': '直接回复',
      'at': 1002,
    });
    expect(legacyDirect.effectiveOrigin, ConversationOrigin.direct);
  });

  testWidgets(
    'PlanConversationTab collapses child_report to 1-line receipt (expandable on tap) and renders system strip without RoleAvatar',
    (tester) async {
      const plan = PlanDetailView(
        id: 76,
        slug: 'plan-origin-ui',
        title: 'Provenance UI Plan',
        summary: 'Verify three-tier visual provenance',
        status: PlanStatus.executing,
        orchestratorRole: 'Coder',
        sessionId: 'plan_sess_76',
        version: 2,
        stepCount: 1,
        steps: [
          PlanStepView(
            id: 1,
            stepKey: 'core-tests',
            title: '执行核心测试',
            order: 0,
            role: 'Coder',
            ticketId: 'T-76-1',
          ),
        ],
      );

      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      addTearDown(conn.close);

      transport.currentConversation = const [
        ConversationItemView(
          id: 801,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          ticketId: 'T-76-1',
          planId: 76,
          to: 'plan:76',
          origin: ConversationOrigin.childReport,
          originMeta: ConversationOriginMeta(
            sourceKind: 'role',
            ticketId: 'T-76-1',
            stepKey: 'core-tests',
            stepTitle: '执行核心测试',
            planId: 76,
            role: 'Coder',
            summary: '核心测试 12/12 全部通过',
          ),
          status: 'ready',
          text: '详细正文：只有在展开后才应该看到这段长报告内容。',
          at: 30001,
        ),
        ConversationItemView(
          id: 802,
          speaker: 'router',
          author: 'Coder',
          role: 'Coder',
          planId: 76,
          to: 'plan:76',
          origin: ConversationOrigin.system,
          originMeta: ConversationOriginMeta(sourceKind: 'system', planId: 76),
          status: 'failed',
          text: '计划编排会话临时中断，已自动记录。',
          at: 30002,
        ),
        ConversationItemView(
          id: 803,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          planId: 76,
          to: 'plan:76',
          origin: ConversationOrigin.direct,
          text: '已核实 core-tests 结果，现在继续下一阶段。',
          at: 30003,
        ),
      ];

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.sidebar.plan.plan-origin-ui')),
      );
      await tester.pumpAndSettle();

      // 1. child_report renders collapsed by default as a flat 1-line receipt
      // (no filled card surface) and hides full body.
      final childReportFinder = find.byKey(
        const Key('shell.conversation.childReport.801'),
      );
      expect(childReportFinder, findsOneWidget);
      expect(
        find.ancestor(
          of: childReportFinder,
          matching: find.byType(EditorialReceiptSurface),
        ),
        findsNothing,
      );
      expect(find.text('核心测试 12/12 全部通过'), findsOneWidget);
      expect(find.text('· core-tests'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.conversation.childReport.body.801')),
        findsNothing,
      );
      expect(find.textContaining('只有在展开后才应该看到这段长报告内容'), findsNothing);

      // Tapping toggles expansion to reveal full markdown body.
      await tester.tap(
        find.byKey(const Key('shell.conversation.childReport.toggle.801')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.conversation.childReport.body.801')),
        findsOneWidget,
      );
      expect(find.textContaining('只有在展开后才应该看到这段长报告内容'), findsOneWidget);

      // 2. system strip renders inside EditorialReceiptSurface without RoleAvatar / DefaultAgentAvatar.
      final systemStrip = find.byKey(
        const Key('shell.conversation.systemStrip.802'),
      );
      expect(systemStrip, findsOneWidget);
      expect(
        find.ancestor(
          of: systemStrip,
          matching: find.byType(EditorialReceiptSurface),
        ),
        findsOneWidget,
      );
      final sysLabel = find.descendant(
        of: systemStrip,
        matching: find.text('系统通知'),
      );
      expect(sysLabel, findsOneWidget);
      final sysIcon = find.descendant(
        of: systemStrip,
        matching: find.byIcon(LucideIcons.triangleAlert),
      );
      expect(sysIcon, findsOneWidget);
      expect(
        tester.getCenter(sysIcon).dy,
        closeTo(tester.getCenter(sysLabel).dy, 1.0),
      );
      expect(
        find.descendant(of: systemStrip, matching: find.byType(RoleAvatar)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: systemStrip,
          matching: find.byType(DefaultAgentAvatar),
        ),
        findsNothing,
      );

      // 3. direct reply renders normally as a top-level bubble.
      expect(find.text('已核实 core-tests 结果，现在继续下一阶段。'), findsOneWidget);
    },
  );

  testWidgets(
    'Main Session shows explicit provenance eyebrow for forwarded planNotice/taskCard and omits it for direct Router reply',
    (tester) async {
      final (:conn, :transport) = await _connectedHub();
      addTearDown(conn.close);
      transport.currentConversation = const [
        ConversationItemView(
          id: 901,
          speaker: 'router',
          author: 'router',
          origin: ConversationOrigin.direct,
          text: '这是主会话 Router 的直接回复。',
          at: 40001,
        ),
        ConversationItemView(
          id: 902,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          planId: 76,
          to: 'main',
          origin: ConversationOrigin.forwarded,
          originMeta: ConversationOriginMeta(
            sourceKind: 'plan',
            planId: 76,
            planSlug: 'plan-origin-ui',
            role: 'Coder',
          ),
          planNotice: PlanNoticeMeta(
            planId: 76,
            slug: 'plan-origin-ui',
            title: 'Provenance UI Plan',
            status: PlanStatus.executing,
            noticeKind: 'attention',
            summary: '需要人类拍板',
            needsPerson: true,
          ),
          text: '需要人类拍板',
          at: 40002,
        ),
        ConversationItemView(
          id: 903,
          speaker: 'role',
          author: 'Coder',
          role: 'Coder',
          ticketId: 'T-solo-9',
          to: 'main',
          origin: ConversationOrigin.forwarded,
          originMeta: ConversationOriginMeta(
            sourceKind: 'role',
            ticketId: 'T-solo-9',
            role: 'Coder',
          ),
          taskCard: TaskCardMeta(
            ticketId: 'T-solo-9',
            title: '独立修复任务',
            role: 'Coder',
            phase: TicketPhase.ended,
            event: 'ready',
            summary: '修复已完成。',
          ),
          text: '修复已完成。',
          at: 40003,
        ),
      ];

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Direct Router reply has NO provenance eyebrow.
      expect(
        find.byKey(const Key('shell.conversation.provenance.901')),
        findsNothing,
      );

      // Forwarded planNotice shows plan provenance.
      final planProv = find.byKey(
        const Key('shell.conversation.provenance.902'),
      );
      expect(planProv, findsOneWidget);
      expect(
        find.descendant(
          of: planProv,
          matching: find.textContaining('转发自 @plan:plan-origin-ui'),
        ),
        findsOneWidget,
      );

      // Forwarded taskCard shows task provenance.
      final taskProv = find.byKey(
        const Key('shell.conversation.provenance.903'),
      );
      expect(taskProv, findsOneWidget);
      expect(
        find.descendant(
          of: taskProv,
          matching: find.textContaining('来自任务 · Coder · T-solo-9'),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'PlanDetailPane layers core artifacts above collapsible stepReports and opens workspace file in RightDock',
    (tester) async {
      const layeredPlan = PlanDetailView(
        id: 77,
        slug: 'layered-artifacts',
        title: 'Layered Artifacts Plan',
        summary: 'Test layered artifact presentation',
        bodyMarkdown: '# Layered Plan',
        status: PlanStatus.executing,
        project: 'demo',
        authorRole: 'architect',
        initiator: 'alice',
        version: 1,
        stepCount: 2,
        artifactCount: 1,
        roles: ['architect', 'coder'],
        artifacts: [
          DeliverableView(
            reportId: -1000001,
            ticketId: 'T-step-1',
            assignmentId: 'plan:77:artifact:spec',
            role: 'architect',
            status: 'ready',
            kind: 'file',
            curated: true,
            artifactKey: 'spec',
            filePath: '/tmp/demo/docs/spec.md',
            title: 'Verified Spec Doc',
            body: 'Final spec',
            at: 1700000002000,
          ),
        ],
        stepReports: [
          DeliverableView(
            reportId: 501,
            ticketId: 'T-step-2',
            assignmentId: 'A-501',
            role: 'coder',
            status: 'waiting',
            kind: 'handoff',
            title: 'S2 Handoff To PlanSession',
            body: 'Intermediate handoff body',
            files: ['/tmp/demo/docs/handoff.md'],
            at: 1700000001000,
          ),
        ],
      );

      final (:conn, :transport) = await _connectedHub(
        plans: const [layeredPlan],
      );
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.layered-artifacts')));
      await tester.pumpAndSettle();
      // Inline execution drawer is docked in Execute mode when pane width >= 940px.
      expect(
        find.byKey(const Key('plans.detail.executionDrawer')),
        findsOneWidget,
      );

      // Core artifact renders, while stepReports remain collapsed by default.
      expect(find.text('核心产物 (1)'), findsOneWidget);
      expect(find.text('Verified Spec Doc'), findsOneWidget);
      expect(
        find.byKey(const Key('plans.detail.artifacts.stepReportsToggle')),
        findsOneWidget,
      );
      expect(find.text('步骤过程报告 (1)'), findsOneWidget);
      expect(find.text('S2 Handoff To PlanSession'), findsNothing);
      expect(
        find.byKey(const Key('shell.inspector.deliverable.501')),
        findsNothing,
      );

      // Expand stepReports -> muted row and waiting/file badges appear.
      await tester.tap(
        find.byKey(const Key('plans.detail.artifacts.stepReportsToggle')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.inspector.deliverable.501')),
        findsOneWidget,
      );
      expect(find.text('S2 Handoff To PlanSession'), findsOneWidget);
      expect(find.text('等待确认'), findsOneWidget);
      expect(find.text('1 文件'), findsAtLeastNWidgets(1));

      // Tap row -> open artifact dialog -> open verified file in RightDock.
      await tester.tap(
        find.byKey(const Key('shell.inspector.deliverable.501')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.artifactDialog')), findsOneWidget);
      expect(find.text('Intermediate handoff body'), findsOneWidget);
      final openFileBtn = find.byKey(
        const Key('shell.artifactDialog.openFile.0'),
      );
      expect(openFileBtn, findsOneWidget);
      expect(
        find.descendant(of: openFileBtn, matching: find.text('handoff.md')),
        findsOneWidget,
      );

      await tester.tap(openFileBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell.artifactDialog')), findsNothing);
      final dock = tester
          .element(find.byKey(const Key('plans.detail.layered-artifacts')))
          .read<RightDockCubit>();
      expect(dock.state.activeTab?.kind, RightPanelTabKind.files);
      expect(
        dock.state.activeTab?.previewFilePath,
        '/tmp/demo/docs/handoff.md',
      );
    },
  );

  test('formatStepDescriptionMarkdown preserves structured Markdown, promotes single newlines, and segments legacy walls of text', () {
    // Short single-line descriptions stay untouched.
    expect(formatStepDescriptionMarkdown('简短步骤说明'), '简短步骤说明');

    // Multi-line prose gets hard line breaks while lists and fenced code stay verbatim.
    const multiLine =
        '第一行背景说明\n第二行补充说明\n\n- 要点一\n- 要点二\n\n```dart\nfinal a = 1;\nfinal b = 2;\n```';
    expect(
      formatStepDescriptionMarkdown(multiLine),
      '第一行背景说明  \n第二行补充说明\n\n- 要点一\n- 要点二\n\n```dart\nfinal a = 1;\nfinal b = 2;\n```',
    );

    // Legacy long single-line Chinese wall of text is split at section labels while sparing inline code.
    const legacyWall =
        '【调试能力 · 需重新审批】背景：用户询问 `entryData` 为空能否调试模拟，当前来自服务端接口 `FTOptV2RedDotAPI`（无本地假数据）。核实结论：不能，但可在 `getRedDotModel()` 内加短路，避免写成 `func(); 背景：noop`。拟加（仅调试面板）：①加一行开关；②补充可选单测。硬约束：必须 `#if DEBUG` 且默认关闭；验证：打开开关跑单测并检查一次可见埋点。';
    final formatted = formatStepDescriptionMarkdown(legacyWall);
    expect(formatted, contains('【调试能力 · 需重新审批】\n\n**背景**：用户询问'));
    expect(formatted, contains('。\n\n**核实结论**：不能'));
    expect(formatted, contains('`func(); 背景：noop`'));
    expect(formatted, contains('。\n\n**拟加（仅调试面板）**：'));
    expect(formatted, contains('。\n\n**硬约束**：必须'));
    expect(formatted, contains('；\n\n**验证**：打开开关'));
  });

  testWidgets(
    'Steps tab renders full-space interactive DAG with zoom bar and floating step drawer aggregating artifacts and timeline',
    (tester) async {
      const richPlan = PlanDetailView(
        id: 78,
        slug: 'rich-step-drawer',
        title: 'Rich Step Drawer Plan',
        status: PlanStatus.executing,
        authorRole: 'architect',
        initiator: 'alice',
        version: 2,
        stepCount: 2,
        expandedStepCount: 2,
        roles: ['architect', 'coder'],
        steps: [
          PlanStepView(
            id: 1,
            stepKey: 'S1',
            order: 0,
            title: 'Implement core parser',
            role: 'coder',
            ticketId: 'T-rich-1',
            ticketPhase: TicketPhase.ended,
            description: '背景：先实现核心解析。\n验证：执行单元测试全部通过。',
          ),
          PlanStepView(
            id: 2,
            stepKey: 'S2',
            order: 1,
            title: 'Wire UI integration',
            role: 'coder',
            dependsOn: ['S1'],
            ticketId: 'T-rich-2',
            ticketPhase: TicketPhase.working,
            description: '串联界面展示逻辑。',
          ),
        ],
        tasks: [
          TicketSummary(
            id: 'T-rich-1',
            shortName: 'rich-1',
            title: 'Implement core parser',
            role: 'coder',
            phase: TicketPhase.ended,
            endedReason: 'merged',
          ),
          TicketSummary(
            id: 'T-rich-2',
            shortName: 'rich-2',
            title: 'Wire UI integration',
            role: 'coder',
            phase: TicketPhase.working,
          ),
        ],
        artifacts: [
          DeliverableView(
            reportId: -2001,
            ticketId: 'T-rich-1',
            assignmentId: 'A-rich-1',
            role: 'coder',
            status: 'ready',
            kind: 'file',
            curated: true,
            filePath: '/tmp/demo/parser.ts',
            title: 'Parser Deliverable',
            body: 'Core parser complete',
            at: 1700000005000,
          ),
        ],
        stepReports: [
          DeliverableView(
            reportId: 901,
            ticketId: 'T-rich-1',
            assignmentId: 'A-rich-1',
            role: 'coder',
            status: 'ready',
            kind: 'handoff',
            title: 'S1 Handoff Note',
            body: 'Unit tests 18/18 passed.',
            at: 1700000006000,
          ),
        ],
        timeline: [
          PlanTimelineEntry(
            seq: 1,
            at: 1700000004000,
            kind: 'ticket.started',
            ticketId: 'T-rich-1',
            data: {'stepKey': 'S1', 'role': 'coder'},
          ),
          PlanTimelineEntry(
            seq: 2,
            at: 1700000007000,
            kind: 'ticket.ended',
            ticketId: 'T-rich-1',
            data: {'stepKey': 'S1', 'role': 'coder'},
          ),
        ],
      );

      final (:conn, :transport) = await _connectedHub(plans: const [richPlan]);
      addTearDown(conn.close);

      await tester.binding.setSurfaceSize(const Size(1320, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.rich-step-drawer')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('plans.detail.stepsGraph')),
      );
      await tester.pumpAndSettle();

      // Zoom controls are present and detail sheet stays closed initially.
      expect(
        find.byKey(const Key('plans.detail.stepsGraph.zoomOut')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.stepsGraph.zoomIn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.stepsGraph.zoomReset')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.stepsGraph.zoomFit')),
        findsOneWidget,
      );
      expect(find.text('100%'), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.stepDetail')), findsNothing);

      // Zooming out updates zoom percentage chip.
      await tester.tap(
        find.byKey(const Key('plans.detail.stepsGraph.zoomOut')),
      );
      await tester.pumpAndSettle();
      expect(find.text('85%'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('plans.detail.stepsGraph.zoomReset')),
      );
      await tester.pumpAndSettle();
      expect(find.text('100%'), findsOneWidget);

      // Tapping S1 opens floating drawer with artifacts and timeline scoped to S1.
      await tester.tap(find.byKey(const Key('plans.detail.stepNode.S1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.stepDetail.S1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.stepDetail.artifacts')),
        findsOneWidget,
      );
      expect(find.text('交付产物 (2)'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('plans.detail.stepDetail.artifacts')),
          matching: find.text('Parser Deliverable'),
        ),
        findsOneWidget,
      );
      expect(find.text('S1 Handoff Note'), findsOneWidget);
      expect(
        find.byKey(const Key('plans.detail.stepDetail.timeline')),
        findsOneWidget,
      );
      expect(find.text('执行记录 (2)'), findsOneWidget);
      expect(find.text('启动执行任务'), findsOneWidget);
      expect(find.text('任务结束'), findsOneWidget);

      // Re-clicking S1 toggles the floating drawer closed.
      await tester.tap(find.byKey(const Key('plans.detail.stepNode.S1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.stepDetail')), findsNothing);
    },
  );

  test('cleanChildReportReceiptSummary removes redundant leading stepTag prefixes without clipping real content', () {
    expect(
      cleanChildReportReceiptSummary(
        'detail-false-start 验收通过 · growth@bbddf6a0',
        stepTag: 'detail-false-start',
      ),
      '验收通过 · growth@bbddf6a0',
    );
    expect(
      cleanChildReportReceiptSummary(
        'detail-false-start：已合并 · MR#901',
        stepTag: 'detail-false-start',
      ),
      '已合并 · MR#901',
    );
    expect(
      cleanChildReportReceiptSummary(
        'core-tests-v2 全部通过',
        stepTag: 'core-tests',
      ),
      'core-tests-v2 全部通过',
    );
    expect(
      cleanChildReportReceiptSummary('核心测试 12/12 全部通过', stepTag: 'core-tests'),
      '核心测试 12/12 全部通过',
    );
    expect(
      cleanChildReportReceiptSummary('core-tests', stepTag: 'core-tests'),
      'core-tests',
    );
  });

  testWidgets(
    'PlanDetailPane shows pending plan memory promotion strip and promotes or dismisses',
    (tester) async {
      const plan = PlanDetailView(
        id: 12,
        slug: 'promo-plan',
        title: 'Promotion Candidate Plan',
        summary: 'Verify promotion banner in plan detail',
        project: 'acme/ios',
        status: PlanStatus.pendingAcceptance,
        createdAt: 1000,
        updatedAt: 2000,
        completionSummary: 'Done',
      );

      final (:conn, :transport) = await _connectedHub(plans: const [plan]);
      addTearDown(conn.close);
      transport.currentMemories = [
        const MemoryEntryView(
          id: 71,
          horizon: 'short',
          scopeKind: 'plan',
          scopeId: '12',
          trust: 'note',
          key: 'verify.device',
          abstractText: 'iPhone 16',
          promotionProposal: MemoryPromotionProposal(
            targetScopeKind: 'project',
            targetScopeId: 'acme/ios',
            key: 'verify.device',
            abstractText: '统一真机 iPhone 16 验证',
            reason: '后续 iOS 任务均可直接复用',
          ),
        ),
        const MemoryEntryView(
          id: 72,
          horizon: 'short',
          scopeKind: 'plan',
          scopeId: '12',
          trust: 'note',
          key: 'env.port',
          abstractText: '本地端口 8899',
          promotionProposal: MemoryPromotionProposal(
            targetScopeKind: 'global',
            key: 'env.port',
            abstractText: '本地调试端口 8899',
          ),
        ),
      ];

      await tester.binding.setSurfaceSize(const Size(1320, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.promo-plan')));
      await tester.pumpAndSettle();

      // Memory promotions no longer inflate the header on the default `对话` tab,
      // and secondary `反馈修改` buttons are removed.
      expect(
        find.byKey(const Key('plans.detail.memoryPromotions.12')),
        findsNothing,
      );
      expect(find.byKey(const Key('plans.detail.reworkButton')), findsNothing);

      // Option 1: promotions live below the completion summary inside `蓝图`.
      await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.summaryRework')), findsNothing);
      expect(
        find.byKey(const Key('plans.detail.memoryPromotions.12')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('plans.detail.promoteMemory.71')));
      await tester.pumpAndSettle();
      expect(transport.calls, contains('memories/promote:71'));

      await tester.tap(
        find.byKey(const Key('plans.detail.dismissPromotion.72')),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('memories/dismiss-promotion:72'));
      expect(
        find.byKey(const Key('plans.detail.memoryPromotions.12')),
        findsNothing,
      );
    },
  );

  test('splitPlanActivitiesByReply & planSessionSummaryLine group PlanSession steps per reply without stealing child reports', () {
    const items = [
      ConversationItemView(
        id: 1,
        speaker: 'person',
        author: 'alice',
        text: '列一个计划',
        at: 1000,
      ),
      ConversationItemView(
        id: 2,
        speaker: 'router',
        author: 'PlanOrchestrator',
        origin: ConversationOrigin.childReport,
        text: '子任务回执',
        at: 1500,
      ),
      ConversationItemView(
        id: 3,
        speaker: 'router',
        author: 'PlanOrchestrator',
        text: '计划已提交',
        at: 2000,
      ),
      ConversationItemView(
        id: 4,
        speaker: 'person',
        author: 'alice',
        text: '再补一步',
        at: 3000,
      ),
    ];
    const acts = [
      PlanActivityEntry(
        id: 11,
        planId: 9,
        turnId: 't1',
        kind: 'tool',
        text: 'read_file docs/a.md',
        at: 1200,
      ),
      PlanActivityEntry(
        id: 12,
        planId: 9,
        turnId: 't1',
        kind: 'tool',
        text: 'create_plan foo',
        at: 1800,
      ),
      PlanActivityEntry(
        id: 13,
        planId: 9,
        turnId: 't2',
        kind: 'tool',
        text: 'patch_plan_step S2',
        at: 3200,
      ),
    ];

    final grouped = splitPlanActivitiesByReply(items, acts);
    expect(grouped.byItem.keys, [3]);
    expect(grouped.byItem[3]!.map((a) => a.id).toList(), [11, 12]);
    expect(grouped.trailing.map((a) => a.id).toList(), [13]);
    expect(planSessionSummaryLine(grouped.byItem[3]!), '读取了 1 个文件，调用了 1 个工具');
    expect(planSessionSummaryLine(grouped.trailing), '调用了 1 个工具');
  });

  testWidgets(
    'Board opens unified 4-tab Right Dock without deps mode, and PlanDetailPane hosts dependency topology view',
    (tester) async {
      final samplePlan = _samplePlan();
      final (:conn, transport: _) = await _connectedHub(
        plans: [samplePlan],
        tickets: [
          TicketSummary(
            id: 'T-dep-1',
            shortName: 'Define shared API schema',
            title: 'Define shared API schema',
            projectId: 'demo',
            planId: samplePlan.id,
            phase: TicketPhase.ended,
            role: 'architect',
            updatedAt: 1700000100000,
          ),
          TicketSummary(
            id: 'T-dep-2',
            shortName: 'Implement client integration',
            title: 'Implement client integration',
            projectId: 'demo',
            planId: samplePlan.id,
            phase: TicketPhase.personReview,
            role: 'coder',
            dependsOn: ['T-dep-1'],
            updatedAt: 1700000200000,
          ),
        ],
      );
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // 1. Unified Work stage offers all 4 modes: Kanban, List, Plans, and Deps.
      await tester.tap(find.byKey(const Key('shell.nav.work')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
      expect(find.byKey(const Key('shell.board.view.kanban')), findsOneWidget);
      expect(find.byKey(const Key('shell.board.view.list')), findsOneWidget);
      // Split nav: Work hosts kanban/list; Plans hosts list/deps/artifacts.
      expect(find.byKey(const Key('shell.board.view.kanban')), findsOneWidget);
      expect(find.byKey(const Key('shell.board.view.list')), findsOneWidget);
      expect(find.byKey(const Key('shell.board.view.plans')), findsNothing);
      expect(find.byKey(const Key('shell.board.view.deps')), findsNothing);
      expect(find.byKey(const Key('shell.nav.plans')), findsOneWidget);

      // 2. Selecting a ticket from Work opens the inline 4-tab TicketInspectorPane.
      await tester.tap(find.byKey(const Key('shell.board.card.T-dep-2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
      expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.rightPanel.taskDetail')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.inspectorTab.tasks')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.inspectorTab.execution')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.inspectorTab.artifacts')),
        findsOneWidget,
      );
      // Duplicate Context tab moved out of TicketInspectorPane to the Dock.
      expect(find.byKey(const Key('shell.inspectorTab.context')), findsNothing);
      expect(find.byKey(const Key('shell.inspectorTab.roles')), findsNothing);

      // 3. Closing the ticket tab in the unified Right Dock returns cleanly to the Work stage.
      await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.ticketInspector')), findsNothing);

      // 4. Unified Work stage hosts Plans (without duplicate plans.mode.deps toggle) and Dependency Topology modes.
      await tester.tap(find.byKey(const Key('shell.nav.plans')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.plansStage')), findsOneWidget);
      expect(find.byKey(const Key('plans.mode.plans')), findsNothing);
      expect(find.byKey(const Key('plans.mode.deps')), findsNothing);

      // 5. Opening a plan and switching to 蓝图 displays the canonical step DAG and ticket deps topology.
      await tester.tap(find.byKey(const Key('plans.item.auth-refactor')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.stepsGraph')), findsOneWidget);
      final ticketDepsCard = find.byKey(
        const Key('shell.board.deps.card.T-dep-1'),
      );
      await tester.ensureVisible(ticketDepsCard);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.ticketDeps')), findsOneWidget);

      // 6. Ticket Dependency Topology inside PlanDetailPane opens clicked ticket in inline TicketInspectorPane.
      await tester.tap(ticketDepsCard);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
    },
  );

  testWidgets(
    'PlanDetailPane collapses inline execution drawer based on pane width, supports Escape dismissal, and opens PlanHooksPanel + Hooks settings',
    (tester) async {
      final plan = _samplePlan();
      final (:conn, :transport) = await _connectedHub(plans: [plan]);
      transport.currentWatches = const [
        ExternalWatchView(
          id: 'w-plan-1',
          ownerKind: 'plan',
          ownerId: '1',
          integrationId: 'gh',
          mode: 'mcp_poll',
          label: 'PR #101',
          status: 'active',
        ),
      ];
      addTearDown(conn.close);

      // 1280x800 with both left sidebar (~240px) and right dock (~320px) open leaves
      // ~718px for center pane (< 940px pane breakpoint), so drawer must collapse to overlay sheet.
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.toggleRightInspectorButton')),
      );
      await tester.pumpAndSettle();

      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.auth-refactor')));
      await tester.pumpAndSettle();

      // Unified Right Dock automatically opens and selects `plan` tab on plan detail.
      expect(
        find.byKey(const Key('plans.detail.mode.execute')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plans.detail.mode.blueprint')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.rightDock.tab.plan')), findsOneWidget);
      expect(
        find.byKey(const Key('plans.detail.executionDrawer')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('plans.detail.drawerToggle')), findsNothing);

      // Closing the `plan` tab removes it from the Dock and shows the launcher menu.
      await tester.tap(find.byKey(const Key('shell.rightDock.close.plan')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.executionDrawer')),
        findsNothing,
      );
      expect(find.byKey(const Key('shell.rightDock.launcher')), findsOneWidget);

      // Reopen via launcher menu.
      await tester.tap(find.byKey(const Key('shell.rightDock.launch.plan')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('plans.detail.executionDrawer')),
        findsOneWidget,
      );

      // Expand metadata strip: shows roles and watches (without duplicate global Hooks chip).
      await tester.tap(find.byKey(const Key('plans.detail.metaToggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.metaStrip')), findsOneWidget);
      expect(find.byKey(const Key('plans.detail.watches.1')), findsOneWidget);
      expect(
        find.byKey(const Key('plans.detail.metaStrip.hooksLink')),
        findsNothing,
      );
      expect(find.byKey(const Key('shell.header.hooksButton')), findsNothing);

      // Tapping sub-header Hooks chip opens PlanHooksPanel inside Blueprint mode and offers global settings link.
      await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('plans.hooks.openSettings')),
        300,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('plans.detail.blueprintView')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.hooks.panel.1')), findsOneWidget);

      await tester.tap(find.byKey(const Key('plans.hooks.openSettings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.hooksStage')), findsOneWidget);
    },
  );

  testWidgets(
    'RightDockPane stays strictly tools-only on plan detail and preserves Files/Terminal tabs across section switches',
    (tester) async {
      final (:conn, transport: _) = await _connectedHub(plans: [_samplePlan()]);
      addTearDown(conn.close);

      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();

      // Open Right Dock and add a Files tab.
      await tester.tap(
        find.byKey(const Key('shell.toggleRightInspectorButton')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.searchField')),
        findsOneWidget,
      );

      // Switch to Work -> Plans and open a plan detail: RightDock auto-selects `plan` tab
      // while preserving the existing Files tab for one-click return.
      await _openWorkPlansMode(tester);
      await tester.tap(find.byKey(const Key('plans.item.auth-refactor')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.rightDock.tab.plan')), findsOneWidget);
      expect(
        find.byKey(const Key('plans.detail.executionDrawer')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.rightDock.scope.currentPlan')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.rightDock.scope.sessionContext')),
        findsNothing,
      );

      // Open the Files tab back -> preserved with its search field intact.
      final dockCubit = BlocProvider.of<RightDockCubit>(
        tester.element(find.byKey(const Key('shell.centerStage'))),
      );
      final filesTab = dockCubit.state.tabs.firstWhere(
        (t) => t.kind == RightPanelTabKind.files,
      );
      await tester.tap(find.byKey(Key('shell.rightDock.tab.${filesTab.id}')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.searchField')),
        findsOneWidget,
      );

      // Opening Active Context from `+` menu shows ContextSnapshotView (never PlanInspectorPane).
      await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.rightDock.add.context')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.rightDock.activeContext')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.inspector.contextTab')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.rightDock.scope.currentPlan')),
        findsNothing,
      );
    },
  );

  group('PlansBloc parallelization and hub.changed deduplication', () {
    Future<void> drainMicrotasks() async {
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    int countCalls(FakeTransport transport, String exact) =>
        transport.calls.where((c) => c == exact).length;

    int countPrefix(FakeTransport transport, String prefix) =>
        transport.calls.where((c) => c.startsWith(prefix)).length;

    test('PlansRequested starts questions fetch in parallel with plans and preserves 404 degradation', () async {
      SharedPreferences.setMockInitialValues({
        'superagent.hub_url': 'http://127.0.0.1:7777',
        'superagent.token': 'tok-test',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final transport = _GatedPlansTransport()..currentPlans = [_samplePlan()];
      final plansGate = Completer<void>();
      transport.plansGate = plansGate;

      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      // Wait until plans() has been invoked and is suspended on plansGate.
      await transport.plansEntered.future;
      await drainMicrotasks();

      // questions:pending must already have been started before plans() completes.
      expect(countCalls(transport, 'plans'), 1);
      expect(countCalls(transport, 'questions:pending'), 1);
      expect(bloc.state.loading, isTrue);

      plansGate.complete();
      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      expect(bloc.state.plans.length, 1);

      // 404 on plans() degrades gracefully without error banner or unhandled rejection.
      transport.plansGate = null;
      transport.nextPlansError = SuperAgentApiException(
        404,
        'plans not supported',
      );
      bloc.add(const PlansRequested());
      await bloc.stream.firstWhere((s) => !s.loading);
      await drainMicrotasks();
      expect(conn.state.errorMessage, isNull);
    });

    test('snooze hub.changed fetches each endpoint once with zero activity calls and optional single conversation reset', () async {
      final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      bloc.add(const PlanSelected(1));
      await bloc.stream.firstWhere(
        (s) => s.detail?.id == 1 && !s.loadingDetail && !s.loadingConversation,
      );
      await drainMicrotasks();

      // 1) snooze without questionId: 1 plans, 1 questions, 1 detail, 0 conversation, 0 activity.
      transport.calls.clear();
      final loadingDetailFlags = <bool>[];
      final sub = bloc.stream.listen((s) {
        loadingDetailFlags.add(s.loadingDetail);
      });
      addTearDown(() => unawaited(sub.cancel()));

      transport.emitHubChange('snooze', planId: 1);
      await drainMicrotasks();

      expect(countCalls(transport, 'plans'), 1);
      expect(countCalls(transport, 'questions:pending'), 1);
      expect(countCalls(transport, 'plans/detail:1'), 1);
      expect(countPrefix(transport, 'conversation:'), 0);
      expect(countPrefix(transport, 'plans/activity:'), 0);
      expect(loadingDetailFlags, everyElement(isFalse));

      // 2) snooze with questionId: adds exactly 1 conversation reset, still 0 activity.
      transport.calls.clear();
      loadingDetailFlags.clear();
      transport.emitHubChange('snooze', planId: 1, questionId: 'q-42');
      await drainMicrotasks();

      expect(countCalls(transport, 'plans'), 1);
      expect(countCalls(transport, 'questions:pending'), 1);
      expect(countCalls(transport, 'plans/detail:1'), 1);
      expect(countCalls(transport, 'conversation:0'), 1);
      expect(countPrefix(transport, 'plans/activity:'), 0);
      expect(loadingDetailFlags, everyElement(isFalse));
    });

    test('hooks, hook_run, plan hub.changed and PlanHookRunRetried refresh detail without conversation or activity fan-out', () async {
      final (:conn, :transport) = await _connectedHub(plans: [_samplePlan()]);
      transport.currentHookRuns = const [
        HookRunView(
          id: 'run-1',
          hookId: 'h-1',
          hookName: 'post-check',
          sourceScope: 'plan',
          event: 'plan.completed',
          entityId: '1',
          planId: 1,
          planSlug: 'auth-refactor',
          command: 'echo ok',
          cwd: '/tmp/demo',
          status: 'failed',
          createdAt: 1700000000000,
        ),
      ];
      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      bloc.add(const PlanSelected(1));
      await bloc.stream.firstWhere(
        (s) => s.detail?.id == 1 && !s.loadingDetail && !s.loadingConversation,
      );
      await drainMicrotasks();

      final loadingDetailFlags = <bool>[];
      final sub = bloc.stream.listen((s) {
        loadingDetailFlags.add(s.loadingDetail);
      });
      addTearDown(() => unawaited(sub.cancel()));

      // hooks -> only planDetail once.
      transport.calls.clear();
      loadingDetailFlags.clear();
      transport.emitHubChange('hooks', planId: 1);
      await drainMicrotasks();
      expect(transport.calls, ['plans/detail:1']);
      expect(loadingDetailFlags, everyElement(isFalse));

      // hook_run -> only planDetail once.
      transport.calls.clear();
      loadingDetailFlags.clear();
      transport.emitHubChange('hook_run', planId: 1);
      await drainMicrotasks();
      expect(transport.calls, ['plans/detail:1']);
      expect(loadingDetailFlags, everyElement(isFalse));

      // plan -> plans + questions + planDetail once each, zero conversation/activity.
      transport.calls.clear();
      loadingDetailFlags.clear();
      transport.emitHubChange('plan', planId: 1);
      await drainMicrotasks();
      expect(countCalls(transport, 'plans'), 1);
      expect(countCalls(transport, 'questions:pending'), 1);
      expect(countCalls(transport, 'plans/detail:1'), 1);
      expect(countPrefix(transport, 'conversation:'), 0);
      expect(countPrefix(transport, 'plans/activity:'), 0);
      expect(loadingDetailFlags, everyElement(isFalse));

      // PlanHookRunRetried -> retryHookRun once + single planDetail via local hook_run event.
      transport.calls.clear();
      loadingDetailFlags.clear();
      bloc.add(const PlanHookRunRetried(runId: 'run-1', planId: 1));
      await drainMicrotasks();
      expect(countCalls(transport, 'hooks/retry:run-1'), 1);
      expect(countCalls(transport, 'plans/detail:1'), 1);
      expect(countPrefix(transport, 'conversation:'), 0);
      expect(countPrefix(transport, 'plans/activity:'), 0);
      expect(loadingDetailFlags, everyElement(isFalse));
    });

    test('rapid hub.changed bursts and in-flight refreshes coalesce, and stale detail responses are discarded', () async {
      SharedPreferences.setMockInitialValues({
        'superagent.hub_url': 'http://127.0.0.1:7777',
        'superagent.token': 'tok-test',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final transport = _GatedPlansTransport()..currentPlans = [_samplePlan()];
      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      bloc.add(const PlanSelected(1));
      await bloc.stream.firstWhere(
        (s) => s.detail?.id == 1 && !s.loadingDetail && !s.loadingConversation,
      );
      await drainMicrotasks();

      // 1) Burst of hook_run events while planDetail is in-flight coalesces to at most 1 trailing rerun.
      transport.calls.clear();
      final hookGate = Completer<void>();
      transport.detailGate = hookGate;
      transport.resetEntered();

      transport.emitHubChange('hook_run', planId: 1);
      await transport.detailEntered.future;
      for (var i = 0; i < 4; i++) {
        transport.emitHubChange('hook_run', planId: 1);
      }
      await drainMicrotasks();
      expect(countCalls(transport, 'plans/detail:1'), 1);

      transport.detailGate = null;
      hookGate.complete();
      await drainMicrotasks();
      expect(countCalls(transport, 'plans/detail:1'), 2);

      // 2) Repeated plan events while plans + planDetail are in-flight coalesce to at most 1 trailing rerun.
      transport.calls.clear();
      final plansGate = Completer<void>();
      final detailGate = Completer<void>();
      transport.plansGate = plansGate;
      transport.detailGate = detailGate;
      transport.resetEntered();

      transport.emitHubChange('plan', planId: 1);
      await transport.plansEntered.future;
      await transport.detailEntered.future;

      // Fire 3 more events while both requests are still in-flight.
      transport.emitHubChange('plan', planId: 1);
      transport.emitHubChange('plan', planId: 1);
      transport.emitHubChange('plan', planId: 1);
      await drainMicrotasks();
      expect(countCalls(transport, 'plans'), 1);
      expect(countCalls(transport, 'plans/detail:1'), 1);

      // Release gates so in-flight + single trailing refresh complete.
      transport.plansGate = null;
      transport.detailGate = null;
      plansGate.complete();
      detailGate.complete();
      await drainMicrotasks();

      expect(countCalls(transport, 'plans'), 2);
      expect(countCalls(transport, 'questions:pending'), 2);
      expect(countCalls(transport, 'plans/detail:1'), 2);

      // 3) Clearing selection while _PlanDetailRefreshed is in-flight discards stale detail.
      final staleGate = Completer<void>();
      transport.detailGate = staleGate;
      transport.resetEntered();
      transport.emitHubChange('hook_run', planId: 1);
      await transport.detailEntered.future;

      bloc.add(const PlanCleared());
      await bloc.stream.firstWhere(
        (s) => s.selectedPlanId == null && s.detail == null,
      );
      transport.detailGate = null;
      staleGate.complete();
      await drainMicrotasks();

      expect(bloc.state.selectedPlanId, isNull);
      expect(bloc.state.detail, isNull);
    });

    test('PlansRequested queued after disconnect and fast reconnect runs when stale Session A completes or throws', () async {
      SharedPreferences.setMockInitialValues({
        'superagent.hub_url': 'http://127.0.0.1:7777',
        'superagent.token': 'tok-test',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);

      final sessionAPlan = const PlanDetailView(
        id: 101,
        slug: 'session-a',
        title: 'Session A Plan',
        status: PlanStatus.executing,
      );
      final sessionBPlan = const PlanDetailView(
        id: 202,
        slug: 'session-b',
        title: 'Session B Plan',
        status: PlanStatus.executing,
      );
      final sessionCPlan = const PlanDetailView(
        id: 303,
        slug: 'session-c',
        title: 'Session C Plan',
        status: PlanStatus.executing,
      );

      final transportA = _GatedPlansTransport()
        ..currentPlans = [sessionAPlan]
        ..plansGate = Completer<void>();
      final transportB = _GatedPlansTransport()
        ..currentPlans = [sessionBPlan]
        ..plansGate = Completer<void>();
      final transportC = _GatedPlansTransport()..currentPlans = [sessionCPlan];

      var connectCount = 0;
      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) {
          connectCount++;
          if (connectCount == 1) return transportA;
          if (connectCount == 2) return transportB;
          return transportC;
        },
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      // 1) Session A's PlansRequested is in-flight.
      await transportA.plansEntered.future;
      await drainMicrotasks();

      // Disconnect triggers _PlansReset (_resetSeq++), then fast reconnect to
      // Session B queues PlansRequested while Session A is still in-flight.
      conn.add(const ConnectionDisconnected());
      await conn.stream.firstWhere((s) => !s.isConnected);
      await drainMicrotasks();
      expect(bloc.state.hasLoaded, isFalse);
      expect(bloc.state.plans, isEmpty);

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);
      await drainMicrotasks();

      // Release Session A (normal return): stale Session A results must be
      // skipped, and queued Session B PlansRequested must run instead of being
      // dropped in finally.
      final gateA = transportA.plansGate!;
      transportA.plansGate = null;
      gateA.complete();

      await transportB.plansEntered.future;
      await drainMicrotasks();
      expect(bloc.state.plans.map((p) => p.id), isNot(contains(101)));

      // 2) While Session B is in-flight, disconnect and reconnect to Session C,
      // then fail Session B with an error: stale error must be skipped and
      // Session C's queued PlansRequested must still run.
      conn.add(const ConnectionDisconnected());
      await conn.stream.firstWhere((s) => !s.isConnected);
      await drainMicrotasks();

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);
      await drainMicrotasks();

      final gateB = transportB.plansGate!;
      transportB.plansGate = null;
      gateB.completeError(SuperAgentApiException(500, 'stale session error'));

      await bloc.stream.firstWhere(
        (s) => s.hasLoaded && !s.loading && s.plans.any((p) => p.id == 303),
      );
      await drainMicrotasks();
      expect(bloc.state.plans.map((p) => p.id).toList(), [303]);
      expect(conn.state.errorMessage, isNull);
    });

    test('_onDetailRefreshed skips stale seq response but still drains trailing hub.changed refresh', () async {
      SharedPreferences.setMockInitialValues({
        'superagent.hub_url': 'http://127.0.0.1:7777',
        'superagent.token': 'tok-test',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final planV1 = const PlanDetailView(
        id: 1,
        slug: 'auth-refactor',
        title: 'Plan v1',
        status: PlanStatus.executing,
      );
      final planV2 = const PlanDetailView(
        id: 1,
        slug: 'auth-refactor',
        title: 'Plan v2',
        status: PlanStatus.executing,
      );
      final planV3 = const PlanDetailView(
        id: 1,
        slug: 'auth-refactor',
        title: 'Plan v3',
        status: PlanStatus.executing,
      );
      final transport = _GatedPlansTransport()..currentPlans = [planV1];
      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      bloc.add(const PlanSelected(1));
      await bloc.stream.firstWhere(
        (s) => s.detail?.title == 'Plan v1' && !s.loadingDetail,
      );
      await drainMicrotasks();

      // Start R1 (_PlanDetailRefreshed(1)) suspended on r1Gate (captured v1).
      final r1Gate = Completer<void>();
      transport.detailGate = r1Gate;
      transport.resetEntered();
      transport.emitHubChange('hook_run', planId: 1);
      await transport.detailEntered.future;

      // While R1 is in-flight, re-selecting PlanSelected(1) advances
      // _detailLoadSeq and loads v2 immediately.
      transport.detailGate = null;
      transport.currentPlans = [planV2];
      bloc.add(const PlanSelected(1));
      await bloc.stream.firstWhere(
        (s) => s.detail?.title == 'Plan v2' && !s.loadingDetail,
      );
      await drainMicrotasks();

      // A real hub.changed now arrives for plan 1 with v3 while R1 is still
      // in-flight, queuing 1 into _trailingDetailRefreshIds.
      final observedTitlesAfterV2 = <String?>[];
      final sub = bloc.stream.listen((s) {
        observedTitlesAfterV2.add(s.detail?.title);
      });
      addTearDown(() => unawaited(sub.cancel()));

      transport.currentPlans = [planV3];
      transport.emitHubChange('hook_run', planId: 1);
      await drainMicrotasks();

      // Complete stale R1: its v1 payload must NOT be emitted, and the queued
      // trailing refresh must run to bring detail to v3.
      r1Gate.complete();
      await bloc.stream.firstWhere((s) => s.detail?.title == 'Plan v3');
      await drainMicrotasks();

      expect(observedTitlesAfterV2, isNot(contains('Plan v1')));
      expect(bloc.state.detail?.title, 'Plan v3');
    });

    test('coalesced PlansRequested does not downgrade queued includeArchived from true to false', () async {
      SharedPreferences.setMockInitialValues({
        'superagent.hub_url': 'http://127.0.0.1:7777',
        'superagent.token': 'tok-test',
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final transport = _GatedPlansTransport()..currentPlans = [_samplePlan()];
      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      await drainMicrotasks();

      transport.plansIncludeArchivedCalls.clear();
      final gate = Completer<void>();
      transport.plansGate = gate;
      transport.resetEntered();

      bloc.add(const PlansRequested(includeArchived: false));
      await transport.plansEntered.future;

      // Queue includeArchived: true, then includeArchived: false while in-flight.
      bloc.add(const PlansRequested(includeArchived: true));
      bloc.add(const PlansRequested(includeArchived: false));
      await drainMicrotasks();

      transport.plansGate = null;
      gate.complete();
      await drainMicrotasks();

      expect(transport.plansIncludeArchivedCalls, [false, true]);
    });
  });

  group('Plan chat failed-draft recovery and Hub reply threading', () {
    test('PlansBloc emits failed-draft fields on send error, forwards replyToId, and clears on success or plan switch', () async {
      const planA = PlanDetailView(
        id: 71,
        slug: 'plan-a',
        title: 'Plan A',
        summary: 'Plan A summary',
        bodyMarkdown: '# Plan A',
        status: PlanStatus.executing,
        project: 'demo',
        version: 1,
      );
      const planB = PlanDetailView(
        id: 72,
        slug: 'plan-b',
        title: 'Plan B',
        summary: 'Plan B summary',
        bodyMarkdown: '# Plan B',
        status: PlanStatus.executing,
        project: 'demo',
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [planA, planB]);
      final bloc = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      bloc.add(const PlanSelected(71));
      await bloc.stream.firstWhere(
        (s) => s.selectedPlanId == 71 && !s.loadingDetail,
      );

      final img = ImageAttachmentView.fromBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        ),
        'image/png',
      );
      const target = ComposerReplyTarget(
        conversationId: 501,
        planId: 71,
        planSlug: 'plan-a',
        author: 'orchestrator',
        preview: 'Earlier plan message',
        defaultFork: false,
        isFork: false,
        jumpTargetId: 'planConv:501',
      );

      // 1. Trigger a Hub error on send -> failed-draft fields populated.
      transport.planMessageError = SuperAgentApiException(
        503,
        'hub unreachable',
      );
      bloc.add(
        PlanMessageSubmitted(
          planId: 71,
          planSlug: 'plan-a',
          text: 'Retry this message',
          project: 'demo',
          images: [img],
          replyTarget: target,
        ),
      );
      await bloc.stream.firstWhere(
        (s) => !s.sendingMessage && s.failedDraftFor(71)?.nonce == 1,
      );

      expect(transport.lastPlanMessageReplyToId, 501);
      final failed71 = bloc.state.failedDraftFor(71);
      expect(failed71, isNotNull);
      expect(failed71!.text, 'Retry this message');
      expect(failed71.images, [img]);
      expect(failed71.replyTarget, target);
      expect(bloc.state.failedDraftFor(72), isNull);

      // 2. Switching to another plan preserves Plan 71's unconsumed failed draft
      //    without cross-contaminating Plan 72.
      bloc.add(const PlanSelected(72));
      await bloc.stream.firstWhere(
        (s) => s.selectedPlanId == 72 && !s.loadingDetail,
      );
      expect(bloc.state.failedDraftFor(72), isNull);
      expect(bloc.state.failedDraftFor(71)?.text, 'Retry this message');

      // 3. Subsequent send on plan 71 fails with incremented nonce, then succeeds and clears it.
      bloc.add(const PlanSelected(71));
      await bloc.stream.firstWhere(
        (s) => s.selectedPlanId == 71 && !s.loadingDetail,
      );
      bloc.add(
        PlanMessageSubmitted(
          planId: 71,
          planSlug: 'plan-a',
          text: 'Fail once more',
          project: 'demo',
          replyTarget: target,
        ),
      );
      await bloc.stream.firstWhere(
        (s) => !s.sendingMessage && s.failedDraftFor(71)?.nonce == 2,
      );
      expect(bloc.state.failedDraftFor(71)?.text, 'Fail once more');

      transport.planMessageError = null;
      bloc.add(
        PlanMessageSubmitted(
          planId: 71,
          planSlug: 'plan-a',
          text: 'Succeeded send',
          project: 'demo',
          images: [img],
          replyTarget: target,
        ),
      );
      await bloc.stream.firstWhere(
        (s) => !s.sendingMessage && s.failedDraftFor(71) == null,
      );
      expect(bloc.state.failedDraftsByPlanId, isEmpty);
      expect(transport.lastPlanMessageReplyToId, 501);
    });

    test('PlansBloc failed-draft nonce stays monotonic across disconnect/reconnect reset', () async {
      const planA = PlanDetailView(
        id: 71,
        slug: 'plan-a',
        title: 'Plan A',
        summary: 'Plan A summary',
        bodyMarkdown: '# Plan A',
        status: PlanStatus.executing,
        project: 'demo',
        version: 1,
      );
      final (:conn, :transport) = await _connectedHub(plans: [planA]);
      final bloc = PlansBloc(connection: conn);
      final controller = WorkbenchComposerController();
      addTearDown(() {
        controller.dispose();
        unawaited(bloc.close());
        unawaited(conn.close());
      });

      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);
      bloc.add(const PlanSelected(71));
      await bloc.stream.firstWhere(
        (s) => s.selectedPlanId == 71 && !s.loadingDetail,
      );

      // 1. First failure before disconnect consumes nonce 1 on the shell controller.
      transport.planMessageError = const SuperAgentApiException(
        503,
        'hub unreachable',
      );
      bloc.add(
        const PlanMessageSubmitted(
          planId: 71,
          planSlug: 'plan-a',
          text: 'Before disconnect',
          project: 'demo',
        ),
      );
      await bloc.stream.firstWhere(
        (s) => !s.sendingMessage && s.failedDraftFor(71) != null,
      );
      final firstDraft = bloc.state.failedDraftFor(71)!;
      expect(firstDraft.nonce, 1);
      controller.markFailedDraftConsumed('plan:71', firstDraft.nonce);
      expect(controller.hasConsumedFailedDraft('plan:71', 1), isTrue);

      // 2. Disconnect triggers _PlansReset (clearing PlansState), then reconnect.
      conn.add(const ConnectionDisconnected());
      await bloc.stream.firstWhere(
        (s) => !s.hasLoaded && s.failedDraftsByPlanId.isEmpty,
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await bloc.stream.firstWhere((s) => s.hasLoaded && !s.loading);

      // 3. Another failed send after reconnect must emit a fresh nonce (> 1)
      //    so the persistent controller does not drop it as already consumed.
      bloc.add(
        const PlanMessageSubmitted(
          planId: 71,
          planSlug: 'plan-a',
          text: 'After reconnect',
          project: 'demo',
        ),
      );
      await bloc.stream.firstWhere(
        (s) => !s.sendingMessage && s.failedDraftFor(71) != null,
      );
      final secondDraft = bloc.state.failedDraftFor(71)!;
      expect(secondDraft.nonce, greaterThan(firstDraft.nonce));
      expect(secondDraft.text, 'After reconnect');
      expect(
        controller.hasConsumedFailedDraft('plan:71', secondDraft.nonce),
        isFalse,
      );
    });

    testWidgets(
      'PlanConversationTab restores text, pasted image, and reply target on send failure, and sends replyToId with rendered quote preview on success',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        );
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativePasteboardImages.channel, (
              call,
            ) async {
              if (call.method == 'readImages') {
                return <dynamic>[
                  <String, dynamic>{'bytes': pngBytes, 'mimeType': 'image/png'},
                ];
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(NativePasteboardImages.channel, null);
        });

        const planA = PlanDetailView(
          id: 81,
          slug: 'plan-alpha',
          title: 'Plan Alpha',
          summary: 'Alpha summary',
          bodyMarkdown: '# Alpha',
          status: PlanStatus.executing,
          project: 'demo',
          version: 1,
        );
        const planB = PlanDetailView(
          id: 82,
          slug: 'plan-beta',
          title: 'Plan Beta',
          summary: 'Beta summary',
          bodyMarkdown: '# Beta',
          status: PlanStatus.executing,
          project: 'demo',
          version: 1,
        );
        final (:conn, :transport) = await _connectedHub(plans: [planA, planB]);
        transport.currentConversation = [
          ConversationItemView(
            id: 901,
            speaker: 'role',
            author: 'plan_orchestrator',
            role: 'plan_orchestrator',
            planId: 81,
            to: 'plan:81',
            text: 'First bubble in Plan Alpha',
            at: 1700000000000,
          ),
        ];
        addTearDown(() {
          unawaited(conn.close());
        });

        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.plan-alpha')),
        );
        await tester.pumpAndSettle();

        // Click Reply on the existing bubble.
        await tester.tap(find.byKey(const Key('plans.conversation.reply.901')));
        await tester.pumpAndSettle();

        final composer = find.byKey(
          const Key('plans.detail.conversation.composer'),
        );
        final field = find.descendant(
          of: composer,
          matching: find.byKey(const Key('shell.composerField')),
        );

        // Paste an image and type a message.
        await tester.tap(field);
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        await tester.enterText(field, 'Keep this draft across switch and fail');
        await tester.pumpAndSettle();

        // Switch to Plan Beta and back to Plan Alpha -> text, image, and reply target survive!
        await tester.tap(find.byKey(const Key('shell.sidebar.plan.plan-beta')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: composer,
            matching: find.text('Keep this draft across switch and fail'),
          ),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.plan-alpha')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: composer,
            matching: find.text('Keep this draft across switch and fail'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: composer, matching: find.byType(Image)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: composer,
            matching: find.byKey(const Key('shell.composerReplyQuote')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: composer,
            matching: find.textContaining(
              'First bubble in Plan Alpha',
              findRichText: true,
            ),
          ),
          findsOneWidget,
        );

        // Simulate a Hub failure on send -> draft text, pasted image, and reply target are restored!
        transport.planMessageError = SuperAgentApiException(
          503,
          'temporary outage',
        );
        await tester.tap(
          find.descendant(
            of: composer,
            matching: find.byKey(const Key('shell.composerSendButton')),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: composer,
            matching: find.text('Keep this draft across switch and fail'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: composer, matching: find.byType(Image)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: composer,
            matching: find.byKey(const Key('shell.composerReplyQuote')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: composer,
            matching: find.textContaining(
              'First bubble in Plan Alpha',
              findRichText: true,
            ),
          ),
          findsOneWidget,
        );

        // Now clear the error and retry -> sends replyToId and renders quoted preview on the posted bubble!
        transport.planMessageError = null;
        await tester.tap(
          find.descendant(
            of: composer,
            matching: find.byKey(const Key('shell.composerSendButton')),
          ),
        );
        await tester.pumpAndSettle();

        expect(transport.lastPlanMessageReplyToId, 901);
        expect(transport.lastPlanMessageImages, isNotNull);
        expect(transport.lastPlanMessageImages!.length, 1);

        // The posted bubble (id 902) renders its quoted reply preview.
        expect(
          find.byKey(const Key('plans.conversation.quote.902')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'PlanConversationTab restores unconsumed failed draft on mount after returning from Main Session without flashing previous session draft',
      (tester) async {
        const planA = PlanDetailView(
          id: 91,
          slug: 'plan-unmounted',
          title: 'Plan Unmounted',
          summary: 'Unmounted fail test',
          bodyMarkdown: '# Unmounted',
          status: PlanStatus.executing,
          project: 'demo',
          version: 1,
        );
        final (:conn, :transport) = await _connectedHub(plans: [planA]);
        addTearDown(() {
          unawaited(conn.close());
        });

        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
        await tester.pumpAndSettle();

        // Type a draft in Main Session so we verify synchronous switchSession does
        // not flash Main Session text into PlanConversationTab on frame 1.
        final mainField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(mainField, 'Main session draft only');
        await tester.pumpAndSettle();

        // Simulate a plan message send failing while PlanConversationTab is unmounted.
        transport.planMessageError = SuperAgentApiException(503, 'offline');
        final shellCtx = tester.element(find.byType(MaterialApp));
        const replyTarget = ComposerReplyTarget(
          conversationId: 777,
          planId: 91,
          planSlug: 'plan-unmounted',
          author: 'plan_orchestrator',
          preview: 'Waiting for your confirmation',
          defaultFork: false,
          isFork: false,
          jumpTargetId: 'planConv:777',
        );
        shellCtx.read<PlansBloc>().add(
          const PlanMessageSubmitted(
            planId: 91,
            planSlug: 'plan-unmounted',
            text: 'Restored after unmount',
            project: 'demo',
            replyTarget: replyTarget,
          ),
        );
        await tester.pumpAndSettle();

        // Main Session still has its own draft untouched.
        expect(find.text('Main session draft only'), findsOneWidget);

        // Now navigate to Plan Unmounted: PlanConversationTab mounts and
        // immediately restores the unconsumed failed draft in initState.
        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.plan-unmounted')),
        );
        await tester.pumpAndSettle();

        final planComposer = find.byKey(
          const Key('plans.detail.conversation.composer'),
        );
        expect(
          find.descendant(
            of: planComposer,
            matching: find.text('Main session draft only'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: planComposer,
            matching: find.text('Restored after unmount'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: planComposer,
            matching: find.byKey(const Key('shell.composerReplyQuote')),
          ),
          findsOneWidget,
        );

        // Clear the restored draft, leave to Main Session, and return ->
        // the already-consumed failed draft nonce must NOT re-restore.
        final planField = find.descendant(
          of: planComposer,
          matching: find.byKey(const Key('shell.composerField')),
        );
        await tester.enterText(planField, '');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();
        expect(find.text('Main session draft only'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.plan-unmounted')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: planComposer,
            matching: find.text('Restored after unmount'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Plans summary mode: plans/detail passes includeArtifactBodies: false, pinned artifacts resolve locally with 0 RPCs, and execution/step reports lazy-load, cache, and retry',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final plan = PlanDetailView(
          id: 19,
          slug: 'lazy-artifacts-plan',
          title: 'Lazy Artifacts Plan',
          summary: 'Summary mode test plan',
          bodyMarkdown:
              '# Pinned Plan Doc Body\n\nLoaded from top-level bodyMarkdown.',
          completionSummary: '# Pinned Completion Summary\n\nLoaded from top-level completionSummary.',
          status: PlanStatus.pendingAcceptance,
          version: 1,
          createdAt: 1000,
          updatedAt: 2000,
          steps: const [
            PlanStepView(
              id: 1,
              stepKey: 'S1',
              order: 1,
              title: 'Step 1',
              description: 'Execute step 1',
              role: 'coder',
              ticketId: 'T-19',
            ),
          ],
          artifacts: const [
            DeliverableView(
              reportId: -(19 * 1000 + 1),
              ticketId: 'plan:lazy-artifacts-plan',
              ticketTitle: 'Lazy Artifacts Plan',
              assignmentId: 'plan:19:summary',
              status: 'completed',
              kind: 'summary',
              title: '结项总结 · Lazy Artifacts Plan',
              body: null,
              hasBody: true,
              at: 2002,
            ),
            DeliverableView(
              reportId: -19,
              ticketId: 'plan:lazy-artifacts-plan',
              ticketTitle: 'Lazy Artifacts Plan',
              assignmentId: 'plan:19:v1',
              status: 'completed',
              kind: 'plan_doc',
              title: '计划文档 · Lazy Artifacts Plan (v1)',
              body: null,
              hasBody: true,
              at: 2001,
            ),
            DeliverableView(
              reportId: 501,
              ticketId: 'T-19',
              ticketTitle: 'Step 1',
              assignmentId: 'A-501',
              role: 'coder',
              status: 'ready',
              kind: 'report',
              title: 'Execution Deliverable 501',
              body: null,
              hasBody: true,
              at: 2000,
            ),
          ],
          stepReports: const [
            DeliverableView(
              reportId: 502,
              ticketId: 'T-19',
              ticketTitle: 'Step 1',
              assignmentId: 'A-502',
              role: 'coder',
              status: 'blocked',
              kind: 'handoff',
              title: 'Blocked Step Report 502',
              body: null,
              hasBody: true,
              at: 1999,
            ),
          ],
        );
        final (:conn, transport: fake) = await _connectedHub(plans: [plan]);
        addTearDown(() {
          unawaited(conn.close());
        });
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 501,
            ticketId: 'T-19',
            ticketTitle: 'Step 1',
            assignmentId: 'A-501',
            role: 'coder',
            status: 'ready',
            kind: 'report',
            title: 'Execution Deliverable 501',
            body: 'Lazy fetched deliverable 501 markdown body.',
            hasBody: true,
            at: 2000,
          ),
          DeliverableView(
            reportId: 502,
            ticketId: 'T-19',
            ticketTitle: 'Step 1',
            assignmentId: 'A-502',
            role: 'coder',
            status: 'blocked',
            kind: 'handoff',
            title: 'Blocked Step Report 502',
            body: 'Lazy fetched blocked step report 502 markdown body.',
            hasBody: true,
            at: 1999,
          ),
        ];

        await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
        await tester.pumpAndSettle();

        // Open plan from sidebar -> verifies plans/detail sent includeArtifactBodies: false
        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.lazy-artifacts-plan')),
        );
        await tester.pumpAndSettle();

        expect(fake.planDetailRequests, isNotEmpty);
        expect(
          fake.planDetailRequests.every(
            (r) => r.includeArtifactBodies == false,
          ),
          isTrue,
        );
        fake.deliverablesCalls.clear();

        // 1. Pinned plan_doc opens immediately from plan.bodyMarkdown with 0 deliverables RPCs
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.-19')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Loaded from top-level bodyMarkdown.'),
          findsOneWidget,
        );
        expect(fake.deliverablesCalls, isEmpty);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 2. Pinned summary opens immediately from plan.completionSummary with 0 deliverables RPCs
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.-19001')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Loaded from top-level completionSummary.'),
          findsOneWidget,
        );
        expect(fake.deliverablesCalls, isEmpty);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 3. Ready execution deliverable lazy-loads once and caches in TicketDetailBloc
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.501')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Lazy fetched deliverable 501 markdown body.'),
          findsOneWidget,
        );
        expect(fake.deliverablesCalls.length, 1);
        expect(fake.deliverablesCalls.single.reportId, 501);
        expect(fake.deliverablesCalls.single.includeBody, isTrue);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Re-opening uses cache -> still 1 RPC
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.501')),
        );
        await tester.pumpAndSettle();
        expect(fake.deliverablesCalls.length, 1);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 4. Expand collapsed step reports and test error + retry on non-ready step report 502
        await tester.tap(
          find.byKey(const Key('plans.detail.artifacts.stepReportsToggle')),
        );
        await tester.pumpAndSettle();

        fake.deliverablesError = SuperAgentApiException(
          503,
          'temporary failure',
        );
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.502')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.artifactDialog.bodyError')),
          findsOneWidget,
        );

        // Retry succeeds and renders full body
        final callsBeforeRetry = fake.deliverablesCalls
            .where((c) => c.reportId == 502)
            .length;
        fake.deliverablesError = null;
        await tester.tap(
          find.byKey(const Key('shell.artifactDialog.bodyRetry')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            'Lazy fetched blocked step report 502 markdown body.',
          ),
          findsOneWidget,
        );
        final callsAfterRetry = fake.deliverablesCalls
            .where((c) => c.reportId == 502)
            .length;
        expect(callsAfterRetry, callsBeforeRetry + 1);

        // Closing and re-opening 502 uses cache -> zero additional RPCs
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.502')),
        );
        await tester.pumpAndSettle();
        expect(
          fake.deliverablesCalls.where((c) => c.reportId == 502).length,
          callsAfterRetry,
        );
      },
    );

    testWidgets(
      'curated plan_artifact re-fetches updated body after in-place update via hub.changed and via refresh without WS event, while scoping lazy loads with planId',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const curatedReportId = -1000005;
        const execReportId = 601;

        PlanDetailView makePlan({
          required String curatedTitle,
          required int curatedAt,
        }) => PlanDetailView(
          id: 21,
          slug: 'curated-update-plan',
          title: 'Curated Update Plan',
          summary: 'Tests in-place curated artifact updates',
          bodyMarkdown: '# Plan 21',
          status: PlanStatus.executing,
          version: 1,
          createdAt: 1000,
          updatedAt: curatedAt,
          artifacts: [
            DeliverableView(
              reportId: curatedReportId,
              ticketId: 'plan:curated-update-plan',
              ticketTitle: 'Curated Update Plan',
              assignmentId: 'plan_artifact:5',
              status: 'ready',
              kind: 'pr',
              title: curatedTitle,
              pr: 'https://github.com/org/repo/pull/777',
              body: null,
              hasBody: true,
              curated: true,
              planId: 21,
              at: curatedAt,
            ),
            const DeliverableView(
              reportId: execReportId,
              ticketId: 'T-21',
              ticketTitle: 'Exec Step',
              assignmentId: 'A-601',
              role: 'coder',
              status: 'ready',
              kind: 'report',
              title: 'Immutable Exec Report 601',
              body: null,
              hasBody: true,
              planId: 21,
              at: 1500,
            ),
          ],
        );

        SharedPreferences.setMockInitialValues({
          'superagent.hub_url': 'http://127.0.0.1:7777',
          'superagent.token': 'tok-test',
        });
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final fake = _CrossPlanCollisionTransport(
          plans: [
            makePlan(curatedTitle: 'Curated Artifact v1', curatedAt: 2000),
          ],
        );
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: curatedReportId,
            ticketId: 'plan:curated-update-plan',
            ticketTitle: 'Curated Update Plan',
            assignmentId: 'plan_artifact:5',
            status: 'ready',
            kind: 'pr',
            title: 'Curated Artifact v1',
            pr: 'https://github.com/org/repo/pull/777',
            body: 'Curated body v1',
            hasBody: true,
            curated: true,
            planId: 21,
            at: 2000,
          ),
          DeliverableView(
            reportId: execReportId,
            ticketId: 'T-21',
            ticketTitle: 'Exec Step',
            assignmentId: 'A-601',
            role: 'coder',
            status: 'ready',
            kind: 'report',
            title: 'Immutable Exec Report 601',
            body: 'Immutable exec body 601',
            hasBody: true,
            planId: 21,
            at: 1500,
          ),
        ];

        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7777',
            token: 'tok-test',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        addTearDown(() {
          unawaited(conn.close());
        });

        await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.curated-update-plan')),
        );
        await tester.pumpAndSettle();
        fake.deliverablesCalls.clear();

        // 1. Open curated artifact v1 -> passes planId: 21 (avoiding cross-plan PR collision) and renders v1.
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.-1000005')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Curated body v1'), findsOneWidget);
        expect(fake.deliverablesCalls.length, 1);
        expect(fake.deliverablesCalls.last.reportId, curatedReportId);
        expect(fake.deliverablesCalls.last.planId, 21);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Also cache positive immutable execution report 601 to verify it stays cached across plan updates.
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.601')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Immutable exec body 601'), findsOneWidget);
        expect(fake.deliverablesCalls.last.reportId, execReportId);
        expect(fake.deliverablesCalls.last.planId, 21);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        final execCallsBeforeInvalidation = fake.deliverablesCalls
            .where((c) => c.reportId == execReportId)
            .length;

        // 2. In-place update to v2 via WS hub.changed(kind: 'plan') -> evicts curated cache and renders v2.
        fake.currentPlans = [
          makePlan(curatedTitle: 'Curated Artifact v2', curatedAt: 3000),
        ];
        fake.currentDeliverables = [
          const DeliverableView(
            reportId: curatedReportId,
            ticketId: 'plan:curated-update-plan',
            ticketTitle: 'Curated Update Plan',
            assignmentId: 'plan_artifact:5',
            status: 'ready',
            kind: 'pr',
            title: 'Curated Artifact v2',
            pr: 'https://github.com/org/repo/pull/777',
            body: 'Curated body v2',
            hasBody: true,
            curated: true,
            planId: 21,
            at: 3000,
          ),
          fake.currentDeliverables[1],
        ];
        fake.hubChangesController.add(
          const HubChangeEvent(kind: 'plan', planId: 21),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.-1000005')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Curated body v2'), findsOneWidget);
        expect(find.textContaining('Curated body v1'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Immutable positive report 601 must still be cached (0 extra RPCs).
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.601')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Immutable exec body 601'), findsOneWidget);
        expect(
          fake.deliverablesCalls
              .where((c) => c.reportId == execReportId)
              .length,
          execCallsBeforeInvalidation,
        );
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 3. In-place update to v3 via refresh/poll WITHOUT any WS hub.changed event ->
        //    versioned deliverableBodyAt detects cachedAt (3000) < base.at (4000) and renders v3.
        fake.currentPlans = [
          makePlan(curatedTitle: 'Curated Artifact v3', curatedAt: 4000),
        ];
        fake.currentDeliverables = [
          const DeliverableView(
            reportId: curatedReportId,
            ticketId: 'plan:curated-update-plan',
            ticketTitle: 'Curated Update Plan',
            assignmentId: 'plan_artifact:5',
            status: 'ready',
            kind: 'pr',
            title: 'Curated Artifact v3',
            pr: 'https://github.com/org/repo/pull/777',
            body: 'Curated body v3',
            hasBody: true,
            curated: true,
            planId: 21,
            at: 4000,
          ),
          fake.currentDeliverables[1],
        ];
        final plansContext = tester.element(
          find.byKey(const Key('shell.inspector.deliverable.-1000005')),
        );
        plansContext.read<PlansBloc>().add(const PlanSelected(21));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.-1000005')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Curated body v3'), findsOneWidget);
        expect(find.textContaining('Curated body v2'), findsNothing);
        expect(fake.deliverablesCalls.last.planId, 21);
      },
    );
  });
}

class _CrossPlanCollisionTransport extends FakeTransport {
  _CrossPlanCollisionTransport({required List<PlanDetailView> plans}) {
    currentPlans = plans;
  }

  @override
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  }) async {
    // Simulate a cross-plan PR collision: without planId scoping, curated reportId -1000005
    // gets merged into a newer plan's artifact and returns [] (empty).
    if (reportId == -1000005 && planId == null) {
      deliverablesCalls.add((
        ticketId: ticketId,
        planId: planId,
        project: project,
        query: query,
        limit: limit,
        includeBody: includeBody,
        reportId: reportId,
      ));
      return const [];
    }
    return super.deliverables(
      ticketId: ticketId,
      planId: planId,
      project: project,
      query: query,
      limit: limit,
      includeBody: includeBody,
      reportId: reportId,
    );
  }
}

class _GatedPlansTransport extends FakeTransport {
  Completer<void>? plansGate;
  Completer<void>? detailGate;
  Completer<void> plansEntered = Completer<void>();
  Completer<void> detailEntered = Completer<void>();
  Object? nextPlansError;
  final List<bool> plansIncludeArchivedCalls = [];

  void resetEntered() {
    plansEntered = Completer<void>();
    detailEntered = Completer<void>();
  }

  @override
  Future<List<PlanSummary>> plans({
    String? project,
    String? status,
    bool includeArchived = false,
  }) async {
    plansIncludeArchivedCalls.add(includeArchived);
    final gate = plansGate;
    final err = nextPlansError;
    nextPlansError = null;
    if (!plansEntered.isCompleted) {
      plansEntered.complete();
    }
    if (gate != null) {
      calls.add('plans');
      await gate.future;
      if (err != null) throw err;
      return currentPlans.where((p) {
        if (project != null && project.isNotEmpty && p.project != project) {
          return false;
        }
        if (status != null && status.isNotEmpty && p.status.wire != status) {
          return false;
        }
        if (!includeArchived && p.status == PlanStatus.archived) {
          return false;
        }
        return true;
      }).toList();
    }
    if (err != null) {
      calls.add('plans');
      throw err;
    }
    return super.plans(
      project: project,
      status: status,
      includeArchived: includeArchived,
    );
  }

  @override
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  }) async {
    final gate = detailGate;
    if (!detailEntered.isCompleted) {
      detailEntered.complete();
    }
    if (gate != null) {
      calls.add('plans/detail:$planRef');
      planDetailRequests.add((
        planRef: planRef,
        includeArtifactBodies: includeArtifactBodies,
      ));
      final snapshot = currentPlans.where((p) => p.id == planRef).firstOrNull;
      await gate.future;
      if (snapshot == null) {
        throw SuperAgentApiException(404, 'no such plan $planRef');
      }
      return snapshot;
    }
    return super.planDetail(
      planRef,
      includeArtifactBodies: includeArtifactBodies,
    );
  }
}

class _PlanGraphCountingCanvas implements Canvas {
  int drawCircleCount = 0;
  int drawRawPointsCount = 0;
  int drawPathCount = 0;

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    drawCircleCount++;
  }

  @override
  void drawRawPoints(PointMode pointMode, Float32List points, Paint paint) {
    drawRawPointsCount++;
  }

  @override
  void drawPath(Path path, Paint paint) {
    drawPathCount++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
