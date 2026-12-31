import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/conversation_scroll_to_bottom_button.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/core/widgets/mermaid_code_block.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/integration_editor_dialog.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_auth_dialog.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_install_dialog.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_logs_dialog.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_editor_dialog.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/insights/ui/memory_editor_dialog.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/active_plans_composer_strip.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_editor_dialog.dart';
import 'package:superagent_gui/features/plans/ui/plan_hooks_panel.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_routing_bar.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';
import 'package:superagent_gui/features/shell/ui/dialogs/directory_picker_dialog.dart';
import 'package:superagent_gui/features/shell/ui/dialogs/quick_search_overlay.dart';
import 'package:superagent_gui/features/shell/ui/settings/settings_stage.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/terminal/ui/terminal_tab.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_create_task_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/detail/checkpoint_rewind_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/artifact_detail_dialog.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

Widget _buildProbeApp({
  required Size size,
  EdgeInsets viewInsets = EdgeInsets.zero,
  required Widget child,
}) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: MediaQuery(
        data: MediaQueryData(size: size, viewInsets: viewInsets),
        child: child,
      ),
    ),
  );
}

Future<
  ({
    ConnectionBloc conn,
    GovernanceBloc gov,
    InsightsBloc insights,
    PlansBloc plans,
    TicketBoardCubit board,
    TicketDetailBloc detail,
    MainSessionBloc mainSession,
  })
>
_createDialogBlocs(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final fake = FakeTransport(
    initialProjects: const [
      ProjectView(
        name: 'demo',
        kind: 'local',
        path: '/tmp/demo',
        ownerRole: 'coder',
      ),
    ],
  );
  final conn = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => fake,
    storage: storage,
  );
  final gov = GovernanceBloc(connection: conn);
  final insights = InsightsBloc(connection: conn);
  final plans = PlansBloc(connection: conn, pollInterval: null);
  final board = TicketBoardCubit(connection: conn);
  final detail = TicketDetailBloc(connection: conn, board: board);
  final mainSession = MainSessionBloc(
    connection: conn,
    board: board,
    detail: detail,
  );
  addTearDown(() async {
    await mainSession.close();
    await detail.close();
    await board.close();
    await plans.close();
    await insights.close();
    await gov.close();
    await conn.close();
  });
  return (
    conn: conn,
    gov: gov,
    insights: insights,
    plans: plans,
    board: board,
    detail: detail,
    mainSession: mainSession,
  );
}

Future<void> _pumpDialogHost(
  WidgetTester tester, {
  required Size viewport,
  required VoidCallback Function(BuildContext context) onOpen,
}) async {
  final blocs = await _createDialogBlocs(tester);

  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
  });

  await tester.pumpWidget(
    MultiBlocProvider(
      providers: [
        BlocProvider.value(value: blocs.conn),
        BlocProvider.value(value: blocs.gov),
        BlocProvider.value(value: blocs.insights),
        BlocProvider.value(value: blocs.plans),
        BlocProvider.value(value: blocs.board),
        BlocProvider.value(value: blocs.detail),
        BlocProvider.value(value: blocs.mainSession),
      ],
      child: MaterialApp(
        theme: ThemeData.light().copyWith(
          extensions: const [AppVisualTokens.light],
        ),
        home: AppTheme(
          data: systemCjkLightDesktopTheme,
          child: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: SaButton.custom(
                  key: const Key('test.openDialog'),
                  onPressed: onOpen(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('test.openDialog')));
  await tester.pumpAndSettle();
}

void _expectWithinViewport(
  WidgetTester tester,
  Finder finder,
  Size viewport, {
  required String label,
}) {
  expect(finder, findsOneWidget, reason: 'Expected to find $label');
  final rect = tester.getRect(finder);
  expect(
    rect.left,
    greaterThanOrEqualTo(0.0),
    reason: '$label left (${rect.left}) < 0 on $viewport',
  );
  expect(
    rect.right,
    lessThanOrEqualTo(viewport.width + 0.01),
    reason: '$label right (${rect.right}) > ${viewport.width} on $viewport',
  );
  expect(
    rect.top,
    greaterThanOrEqualTo(0.0),
    reason: '$label top (${rect.top}) < 0 on $viewport',
  );
  expect(
    rect.bottom,
    lessThanOrEqualTo(viewport.height + 0.01),
    reason: '$label bottom (${rect.bottom}) > ${viewport.height} on $viewport',
  );
}

void main() {
  group('responsiveDialogConstraints & responsiveDialogMaxHeight', () {
    testWidgets('preserves desktop dimensions on wide viewports', (
      tester,
    ) async {
      late BoxConstraints constraints1280;
      late double height1280;

      await tester.pumpWidget(
        _buildProbeApp(
          size: const Size(1280, 900),
          child: Builder(
            builder: (context) {
              constraints1280 = responsiveDialogConstraints(
                context,
                minWidth: 620,
                maxWidth: 820,
                maxHeight: 740,
              );
              height1280 = responsiveDialogMaxHeight(
                context,
                maxHeight: 600,
                reservedHeight: 38,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(constraints1280.debugAssertIsValid(), isTrue);
      expect(constraints1280.minWidth, 620.0);
      expect(constraints1280.maxWidth, 820.0);
      expect(constraints1280.maxHeight, 740.0);
      expect(height1280, 600.0);
    });

    testWidgets('clamps width and height on 390x600 and 420x500 viewports', (
      tester,
    ) async {
      for (final viewport in const [Size(390, 600), Size(420, 500)]) {
        late BoxConstraints constraints;
        late double bodyMaxHeight;

        await tester.pumpWidget(
          _buildProbeApp(
            size: viewport,
            child: Builder(
              builder: (context) {
                constraints = responsiveDialogConstraints(
                  context,
                  minWidth: 620,
                  maxWidth: 820,
                );
                bodyMaxHeight = responsiveDialogMaxHeight(
                  context,
                  maxHeight: 600,
                  reservedHeight: 38,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(constraints.debugAssertIsValid(), isTrue);
        expect(constraints.minWidth, lessThanOrEqualTo(constraints.maxWidth));
        expect(constraints.maxWidth, lessThanOrEqualTo(viewport.width - 32));
        expect(bodyMaxHeight, lessThanOrEqualTo(viewport.height * 0.88 - 38));
        expect(bodyMaxHeight, greaterThan(0));
      }
    });

    testWidgets(
      'guards BoxConstraints invariants with soft keyboard and tiny viewports',
      (tester) async {
        late BoxConstraints keyboardConstraints;
        late double keyboardHeight;
        late BoxConstraints tinyConstraints;
        late double tinyHeight;

        await tester.pumpWidget(
          _buildProbeApp(
            size: const Size(320, 400),
            viewInsets: const EdgeInsets.only(bottom: 300),
            child: Builder(
              builder: (context) {
                keyboardConstraints = responsiveDialogConstraints(
                  context,
                  minWidth: 520,
                  maxWidth: 400, // intentionally minWidth > maxWidth
                  maxHeight: 740,
                );
                keyboardHeight = responsiveDialogMaxHeight(
                  context,
                  maxHeight: 600,
                  reservedHeight: 38,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(keyboardConstraints.debugAssertIsValid(), isTrue);
        expect(
          keyboardConstraints.minWidth,
          lessThanOrEqualTo(keyboardConstraints.maxWidth),
        );
        expect(keyboardConstraints.maxHeight, lessThanOrEqualTo(52.0));
        expect(keyboardHeight, greaterThanOrEqualTo(0.0));
        expect(keyboardHeight, lessThanOrEqualTo(14.0));

        await tester.pumpWidget(
          _buildProbeApp(
            size: const Size(20, 20),
            child: Builder(
              builder: (context) {
                tinyConstraints = responsiveDialogConstraints(
                  context,
                  minWidth: 460,
                  maxWidth: 680,
                  maxHeight: 600,
                );
                tinyHeight = responsiveDialogMaxHeight(
                  context,
                  maxHeight: 600,
                  reservedHeight: 38,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(tinyConstraints.debugAssertIsValid(), isTrue);
        expect(tinyConstraints.minWidth, 0.0);
        expect(tinyConstraints.maxWidth, 0.0);
        expect(tinyConstraints.maxHeight, 0.0);
        expect(tinyHeight, 0.0);
      },
    );
  });

  group('Modal dialogs on compact viewports (390x600 and 420x500)', () {
    const compactViewports = [Size(390, 600), Size(420, 500)];

    for (final viewport in compactViewports) {
      testWidgets('IntegrationEditorDialog fits cleanly on $viewport', (
        tester,
      ) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showIntegrationEditorDialog(ctx),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'IntegrationEditorDialog',
        );
        _expectWithinViewport(
          tester,
          find.byKey(const Key('shell.integrations.editor.save')),
          viewport,
          label: 'IntegrationEditorDialog save button',
        );
      });

      testWidgets(
        'PlanEditorDialog fits cleanly and keeps footer visible on $viewport',
        (tester) async {
          await _pumpDialogHost(
            tester,
            viewport: viewport,
            onOpen: (ctx) =>
                () => showPlanEditorDialog(
                  ctx,
                  projects: const [
                    ProjectView(
                      name: 'demo',
                      kind: 'local',
                      path: '/tmp/demo',
                      ownerRole: 'coder',
                    ),
                  ],
                  roles: const [],
                ),
          );

          expect(tester.takeException(), isNull);
          _expectWithinViewport(
            tester,
            find.byType(SaDialog),
            viewport,
            label: 'PlanEditorDialog',
          );
          _expectWithinViewport(
            tester,
            find.byKey(const Key('plans.editor.saveButton')),
            viewport,
            label: 'PlanEditorDialog save button',
          );
        },
      );

      testWidgets('ArtifactDetailDialog fits cleanly on $viewport', (
        tester,
      ) async {
        const deliverable = DeliverableView(
          reportId: 101,
          ticketId: 'T-101',
          ticketTitle: 'Compact artifact check',
          assignmentId: 'A-1',
          role: 'coder',
          projectId: 'proj_demo',
          project: 'demo',
          sourceSessionKind: 'ticket',
          status: 'ready',
          kind: 'report',
          title: 'Audit Report',
          body: 'Detailed findings for compact viewport layout verification.',
          at: 3000,
        );

        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showArtifactDetailDialog(ctx, deliverable),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byKey(const Key('shell.artifactDialog')),
          viewport,
          label: 'ArtifactDetailDialog',
        );
      });

      testWidgets(
        'BoardCreateTaskDialog fits cleanly and keeps footer visible on $viewport',
        (tester) async {
          await _pumpDialogHost(
            tester,
            viewport: viewport,
            onOpen: (ctx) =>
                () => showBoardCreateTaskDialog(
                  ctx,
                  gov: const GovernanceState(),
                  existingTickets: const [],
                ),
          );

          expect(tester.takeException(), isNull);
          _expectWithinViewport(
            tester,
            find.byType(SaDialog),
            viewport,
            label: 'BoardCreateTaskDialog',
          );
          _expectWithinViewport(
            tester,
            find.byKey(const Key('shell.board.create.submitButton')),
            viewport,
            label: 'BoardCreateTaskDialog submit button',
          );
        },
      );

      testWidgets('GovernanceEditorDialog fits cleanly on $viewport', (
        tester,
      ) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showGovernanceEditorDialog(
                ctx,
                title: 'Governance Form',
                dialogKey: const Key('test.govDialog'),
                builder: (_, _, _, onCancel, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Governance Form'),
                    const SizedBox(height: 12),
                    SaButton.custom(
                      onPressed: onCancel,
                      child: const Text('取消'),
                    ),
                  ],
                ),
              ),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byKey(const Key('test.govDialog')),
          viewport,
          label: 'GovernanceEditorDialog',
        );
      });

      testWidgets('PluginInstallDialog fits cleanly on $viewport', (
        tester,
      ) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showPluginInstallDialog(ctx),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byKey(const Key('shell.plugins.installDialog')),
          viewport,
          label: 'PluginInstallDialog',
        );
      });

      testWidgets('PluginLogsDialog fits cleanly on $viewport', (tester) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showPluginLogsDialog(ctx, pluginId: 'demo-plugin'),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byKey(const Key('shell.plugins.logsDialog')),
          viewport,
          label: 'PluginLogsDialog',
        );
      });

      testWidgets('MemoryEditorDialog fits cleanly on $viewport', (
        tester,
      ) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showMemoryEditorDialog(
                ctx,
                projects: const [],
                roles: const [],
                profiles: const [],
              ),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byKey(const Key('shell.memories.editorDialog')),
          viewport,
          label: 'MemoryEditorDialog',
        );
      });
    }
  });

  group('WCAG 1.4.10 Reflow at 320x256 (dialogs, overlay, banners)', () {
    const reflowViewport = Size(320, 256);

    testWidgets('showDirectoryPickerDialog fits within 320x256', (
      tester,
    ) async {
      await _pumpDialogHost(
        tester,
        viewport: reflowViewport,
        onOpen: (ctx) =>
            () => showDirectoryPickerDialog(
              context: ctx,
              initialPath: '/tmp/workspace',
              listDirectories: ({path, showHidden = false}) async =>
                  const DirectoryListingView(
                    path: '/tmp/workspace',
                    home: '/tmp',
                    parent: '/tmp',
                    isGit: true,
                    truncated: false,
                    entries: [
                      DirectoryEntryView(
                        name: 'alpha',
                        path: '/tmp/workspace/alpha',
                        isGit: true,
                      ),
                      DirectoryEntryView(
                        name: 'beta',
                        path: '/tmp/workspace/beta',
                        isGit: false,
                      ),
                    ],
                  ),
            ),
      );

      expect(tester.takeException(), isNull);
      _expectWithinViewport(
        tester,
        find.byType(SaDialog),
        reflowViewport,
        label: 'DirectoryPickerDialog',
      );
    });

    testWidgets('showPluginAuthDialog fits within 320x256', (tester) async {
      const integration = IntegrationView(
        id: 'demo-plugin',
        name: 'Demo Plugin',
        kind: 'plugin',
        enabled: true,
        status: IntegrationRuntimeStatusView(state: 'disconnected'),
      );
      await _pumpDialogHost(
        tester,
        viewport: reflowViewport,
        onOpen: (ctx) =>
            () => showPluginAuthDialog(ctx, integration: integration),
      );

      expect(tester.takeException(), isNull);
      _expectWithinViewport(
        tester,
        find.byKey(const Key('shell.plugins.authDialog')),
        reflowViewport,
        label: 'PluginAuthDialog',
      );
    });

    testWidgets('showConfirmActionDialog fits within 320x256', (tester) async {
      await _pumpDialogHost(
        tester,
        viewport: reflowViewport,
        onOpen: (ctx) =>
            () => showConfirmActionDialog(
              ctx,
              title: '确认删除这个配置？',
              description: '删除后无法恢复，请确认是否继续执行该高风险操作。',
              confirmLabel: '确认删除',
              destructive: true,
            ),
      );

      expect(tester.takeException(), isNull);
      _expectWithinViewport(
        tester,
        find.byType(SaDialog),
        reflowViewport,
        label: 'ConfirmActionDialog',
      );
      _expectWithinViewport(
        tester,
        find.byKey(const Key('shell.confirmDialog.confirm')),
        reflowViewport,
        label: 'ConfirmActionDialog confirm button',
      );
    });

    testWidgets('HooksStage log dialog fits within 320x256', (tester) async {
      final blocs = await _createDialogBlocs(tester);
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      tester.view.physicalSize = reflowViewport;
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });

      const run = HookRunView(
        id: '42',
        hookId: 'hook-1',
        hookName: 'deploy-check',
        sourceScope: 'global',
        event: 'plan.accepted',
        entityId: '1',
        command: 'echo ok',
        cwd: '/tmp',
        status: 'succeeded',
        startedAt: 1000,
        logPath: '/tmp/hook-42.log',
      );

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: blocs.conn),
            BlocProvider.value(value: blocs.gov),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: HooksStage(
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    user: HubUser(login: 'admin', admin: true),
                  ),
                  gov: const GovernanceState(hookRuns: [run]),
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      await tester.pumpAndSettle();

      await tester.tap(find.text('日志'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      _expectWithinViewport(
        tester,
        find.byType(SaDialog),
        reflowViewport,
        label: 'HooksStage log dialog',
      );
    });

    testWidgets('PluginsStage setup dialog fits within 320x256', (
      tester,
    ) async {
      final blocs = await _createDialogBlocs(tester);
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      tester.view.physicalSize = reflowViewport;
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });

      const plugin = InstalledPluginView(
        id: 'demo-plugin',
        name: 'Demo Plugin',
        version: '1.0.0',
        command: 'node',
        installMode: 'managed',
        setupSteps: [
          PluginSetupStepView(
            label: 'Install deps',
            command: 'npm',
            args: ['ci'],
          ),
          PluginSetupStepView(
            label: 'Verify env',
            command: 'npm',
            args: ['test'],
          ),
        ],
        prerequisiteStatus: [
          PluginPrerequisiteStatusView(
            id: 'node',
            label: 'Node.js',
            command: 'node',
            status: 'missing',
            installCommand: 'brew install node',
          ),
        ],
      );

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: blocs.conn),
            BlocProvider.value(value: blocs.gov),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: PluginsStage(
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    user: HubUser(login: 'admin', admin: true),
                  ),
                  gov: const GovernanceState(installedPlugins: [plugin]),
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('shell.plugins.row.demo-plugin')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.plugins.setup.demo-plugin')),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      _expectWithinViewport(
        tester,
        find.byType(SaDialog),
        reflowViewport,
        label: 'PluginsStage setup dialog',
      );
    });

    testWidgets('QuickSearchOverlay fits within 320x256 without overflow', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final fake = FakeTransport(
        initialTickets: [
          for (var i = 1; i <= 12; i++)
            TicketSummary(
              id: 'T-$i',
              shortName: 'T-$i',
              title: 'Quick search ticket item $i',
              phase: TicketPhase.working,
              project: 'demo',
              updatedAt: 1000 + i,
            ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final plans = PlansBloc(connection: conn, pollInterval: null);
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await plans.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:4321',
          token: 'test-token',
        ),
      );
      await tester.pump();
      await board.refresh();

      tester.view.physicalSize = reflowViewport;
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: conn),
            BlocProvider.value(value: plans),
            BlocProvider.value(value: board),
            BlocProvider.value(value: detail),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: QuickSearchOverlay(
                  onDismiss: () {},
                  onSelectTicket: (_) {},
                  onSelectPlan: (_) {},
                  onSelectDeliverable: (_) {},
                  onApplyToWorkSearch: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('shell.quickSearch.item.ticket.T-1')),
        findsOneWidget,
      );
      _expectWithinViewport(
        tester,
        find.byKey(const Key('shell.quickSearch.overlay')),
        reflowViewport,
        label: 'QuickSearchOverlay',
      );
      _expectWithinViewport(
        tester,
        find.byKey(const Key('shell.quickSearch.input')),
        reflowViewport,
        label: 'QuickSearchOverlay input',
      );
    });

    testWidgets(
      'QuickSearchOverlay preserves minimum usable list height without overflow under tight keyboard viewInsets',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final fake = FakeTransport(
          initialTickets: [
            for (var i = 1; i <= 12; i++)
              TicketSummary(
                id: 'T-$i',
                shortName: 'T-$i',
                title: 'Quick search ticket item $i',
                phase: TicketPhase.working,
                project: 'demo',
                updatedAt: 1000 + i,
              ),
          ],
        );
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plans = PlansBloc(connection: conn, pollInterval: null);
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() async {
          await detail.close();
          await board.close();
          await plans.close();
          await conn.close();
        });
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:4321',
            token: 'test-token',
          ),
        );
        await tester.pump();
        await board.refresh();

        const tightViewport = Size(320, 256);
        const keyboardInsets = EdgeInsets.only(bottom: 130);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
            ],
            child: _buildProbeApp(
              size: tightViewport,
              viewInsets: keyboardInsets,
              child: Scaffold(
                resizeToAvoidBottomInset: false,
                body: QuickSearchOverlay(
                  onDismiss: () {},
                  onSelectTicket: (_) {},
                  onSelectPlan: (_) {},
                  onSelectDeliverable: (_) {},
                  onApplyToWorkSearch: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final overlayRect = tester.getRect(
          find.byKey(const Key('shell.quickSearch.overlay')),
        );
        expect(
          overlayRect.height,
          lessThanOrEqualTo(
            tightViewport.height - keyboardInsets.vertical - 16.0 + 0.01,
          ),
        );
        final resultsSize = tester.getSize(
          find.byKey(const Key('shell.quickSearch.resultsScroll')),
        );
        expect(resultsSize.height, equals(88.0));
      },
    );

    testWidgets(
      'HubUnreachableBanner and RealtimeDegradedBanner reflow cleanly at 320px width',
      (tester) async {
        final blocs = await _createDialogBlocs(tester);

        for (final textScale in const [1.0, 2.0]) {
          await tester.pumpWidget(
            BlocProvider.value(
              value: blocs.conn,
              child: MaterialApp(
                theme: ThemeData.light().copyWith(
                  extensions: const [AppVisualTokens.light],
                ),
                home: AppTheme(
                  data: systemCjkLightDesktopTheme,
                  child: MediaQuery(
                    data: MediaQueryData(
                      size: const Size(320, 600),
                      textScaler: TextScaler.linear(textScale),
                    ),
                    child: const Scaffold(
                      body: SizedBox(
                        width: 320,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            HubUnreachableBanner(
                              conn: HubConnectionState(
                                phase: HubConnectionPhase.connected,
                                hubUrl: 'http://127.0.0.1:4321',
                                hubReachable: false,
                                localHubSupported: true,
                                mode: HubConnectionMode.local,
                              ),
                            ),
                            RealtimeDegradedBanner(
                              conn: HubConnectionState(
                                phase: HubConnectionPhase.connected,
                                webSocketState:
                                    WebSocketConnectionState.degraded,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.hubOfflineBanner')),
              matching: find.byType(LiveStatusRegion),
            ),
            findsOneWidget,
          );
          _expectWithinViewport(
            tester,
            find.byKey(const Key('shell.hubRetryButton')),
            const Size(320, 600),
            label: 'HubUnreachableBanner retry button (scale $textScale)',
          );
          _expectWithinViewport(
            tester,
            find.byKey(const Key('shell.hubRestartLocalButton')),
            const Size(320, 600),
            label: 'HubUnreachableBanner restart button (scale $textScale)',
          );
          _expectWithinViewport(
            tester,
            find.byKey(const Key('shell.realtimeRefreshButton')),
            const Size(320, 600),
            label: 'RealtimeDegradedBanner refresh button (scale $textScale)',
          );
        }
      },
    );
  });

  group('WCAG 1.4.4 Resize Text at TextScaler.linear(2.0)', () {
    Widget wrapScaled(Widget child, {Size size = const Size(640, 480)}) {
      return MaterialApp(
        theme: ThemeData.light().copyWith(
          extensions: const [AppVisualTokens.light],
        ),
        home: AppTheme(
          data: systemCjkLightDesktopTheme,
          child: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: const TextScaler.linear(2.0),
            ),
            child: Scaffold(body: Center(child: child)),
          ),
        ),
      );
    }

    testWidgets(
      'ActivePlansComposerStrip plan row and action chip expand vertically at 2.0x',
      (tester) async {
        const plan = PlanSummary(
          id: 1,
          slug: 'p-scale',
          title: 'Resize text plan row',
          status: PlanStatus.pendingAcceptance,
          stepCount: 2,
          updatedAt: 1000,
        );
        await tester.pumpWidget(
          wrapScaled(
            SizedBox(
              width: 560,
              child: ActivePlansComposerStrip(
                plans: const PlansState(plans: [plan]),
                onCitePlan: (_) {},
                onOpenPlan: (_) {},
                onOpenAllPlans: () {},
                onAcceptPlan: (_) {},
                onExecutePlan: (_) {},
                onStartBacklog: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final rowSize = tester.getSize(
          find.byKey(const Key('shell.composer.activePlan.p-scale')),
        );
        final actionSize = tester.getSize(
          find.byKey(const Key('shell.composer.activePlan.accept.p-scale')),
        );
        expect(rowSize.height, greaterThan(36.0));
        expect(actionSize.height, greaterThan(24.0));
      },
    );

    testWidgets('MermaidCodeBlock fullscreen zoom controls expand at 2.0x', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrapScaled(
          const SizedBox(
            width: 560,
            height: 360,
            child: MermaidCodeBlock(source: 'graph TD\nA[Start] --> B[End]'),
          ),
          size: const Size(800, 600),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('markdown.mermaid.expand')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final fitSize = tester.getSize(
        find.byKey(const Key('markdown.mermaid.fullscreen.zoomFit')),
      );
      expect(fitSize.height, greaterThan(24.0));
    });

    testWidgets(
      'ComposerRoutingBar ticket pill and role selector pill expand at 2.0x',
      (tester) async {
        const role = RoleView(
          name: 'coder',
          prompt: 'Code worker',
          providerKind: 'openai',
          providerName: 'openai',
          modelId: 'gpt-4o',
          collaboration: 'single',
        );
        const ticket = TicketSummary(
          id: 'T-1',
          shortName: 'T-1',
          title: 'Demo ticket',
          phase: TicketPhase.working,
          project: 'demo',
          role: 'coder',
          updatedAt: 1000,
        );

        await tester.pumpWidget(
          wrapScaled(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ComposerRoutingBar(
                  isTicketMode: true,
                  openTicket: ticket,
                  draftText: '',
                  roles: const [role],
                  projects: const [],
                  onSelectRole: (_) {},
                ),
                const SizedBox(height: 12),
                ComposerRoutingBar(
                  isTicketMode: false,
                  draftText: '',
                  roles: const [role],
                  projects: const [],
                  onSelectRole: (_) {},
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final ticketPillSize = tester.getSize(
          find.byKey(const Key('shell.composer.routingBar')).first,
        );
        final routeTriggerSize = tester.getSize(
          find.byKey(const Key('shell.composer.routeTrigger')),
        );
        expect(ticketPillSize.height, greaterThan(28.0));
        expect(routeTriggerSize.height, greaterThan(30.0));
      },
    );

    testWidgets('TerminalTab toolbar expands vertically at 2.0x', (
      tester,
    ) async {
      final blocs = await _createDialogBlocs(tester);
      final registry = TerminalSessionRegistry(connection: blocs.conn);
      addTearDown(registry.dispose);

      await tester.pumpWidget(
        RepositoryProvider<TerminalSessionRegistry>.value(
          value: registry,
          child: wrapScaled(
            const SizedBox(
              width: 560,
              height: 300,
              child: TerminalTab(
                tabId: 'scale-tab',
                cwd: '/tmp/workspace',
                monoFontSize: 12,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);
      final toolbarSize = tester.getSize(
        find.byKey(const Key('shell.terminal.toolbar')),
      );
      expect(toolbarSize.height, greaterThan(32.0));
    });

    testWidgets(
      'ConversationScrollToBottomButton pill expands at 2.0x while icon-only stays 34x34',
      (tester) async {
        await tester.pumpWidget(
          wrapScaled(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConversationScrollToBottomButton(
                  key: const Key('test.scrollPill'),
                  unread: true,
                  unreadCount: 3,
                  onTap: () {},
                ),
                const SizedBox(height: 12),
                ConversationScrollToBottomButton(
                  key: const Key('test.scrollIconOnly'),
                  unread: false,
                  unreadCount: 0,
                  onTap: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final pillSize = tester.getSize(
          find.byKey(const Key('test.scrollPill')),
        );
        final iconSize = tester.getSize(
          find.byKey(const Key('test.scrollIconOnly')),
        );
        expect(pillSize.height, greaterThan(34.0));
        expect(iconSize, const Size(34, 34));
      },
    );

    testWidgets('SettingsStage nav item expands vertically at 2.0x', (
      tester,
    ) async {
      final blocs = await _createDialogBlocs(tester);
      final controllers = <String, ScrollController>{};
      addTearDown(() {
        for (final c in controllers.values) {
          c.dispose();
        }
      });

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: blocs.conn),
            BlocProvider.value(value: blocs.gov),
            BlocProvider.value(value: blocs.insights),
          ],
          child: wrapScaled(
            SizedBox(
              width: 960,
              height: 600,
              child: SettingsStage(
                layout: const ShellLayoutState(section: NavSection.projects),
                conn: const HubConnectionState(
                  phase: HubConnectionPhase.connected,
                ),
                gov: const GovernanceState(),
                sizeClass: WindowSizeClass.expanded,
                scrollControllerFor: (id) =>
                    controllers.putIfAbsent(id, ScrollController.new),
                onStartChatWithProject: (_) {},
              ),
            ),
            size: const Size(1024, 700),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final navSize = tester.getSize(
        find.byKey(const Key('shell.nav.projects')),
      );
      expect(navSize.height, greaterThan(36.0));
    });
  });

  group('Eight migrated feature dialogs on narrow & desktop viewports', () {
    const narrowViewports = [Size(320, 568), Size(320, 400)];
    const desktopViewport = Size(1280, 900);

    const samplePr = PullRequestInfoView(
      number: 42,
      title: 'Migrate feature dialogs to responsive constraints',
      url: 'https://github.com/org/repo/pull/42',
      state: 'OPEN',
      isDraft: false,
      mergeable: 'MERGEABLE',
      headRefName: 'feat/responsive-dialogs',
      baseRefName: 'master',
      checksTotal: 3,
      checksPassed: 2,
      checksFailed: 1,
      checksPending: 0,
      checks: [],
    );

    const sampleTicket = TicketSummary(
      id: 'T-rw-1',
      shortName: 'rw-1',
      title: 'Checkpoint rewind reflow test',
      phase: TicketPhase.personReview,
    );

    const sampleRun = HookRunView(
      id: '99',
      hookId: 'hook-plan-1',
      hookName: 'verify-build',
      sourceScope: 'plan',
      event: 'plan.completed',
      entityId: '1',
      command: 'echo ok',
      cwd: '/tmp/demo',
      status: 'succeeded',
      startedAt: 1000,
      logPath: '/tmp/hook-99.log',
    );

    const samplePlan = PlanDetailView(
      id: 1,
      slug: 'plan-hooks-reflow',
      title: 'Plan Hooks Reflow',
      status: PlanStatus.executing,
      project: 'demo',
      hookRuns: [sampleRun],
    );

    const sampleMemory = MemoryEntryView(
      id: 41,
      horizon: 'short',
      scopeKind: 'plan',
      scopeId: '1',
      trust: 'note',
      key: 'dialog.reflow',
      abstractText: 'All feature dialogs must reflow at 320px width',
    );

    Future<void> pumpPlanHooksPanel(
      WidgetTester tester, {
      required Size viewport,
    }) async {
      final blocs = await _createDialogBlocs(tester);
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: blocs.conn),
            BlocProvider.value(value: blocs.plans),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: const Scaffold(body: PlanHooksPanel(plan: samplePlan)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> pumpDecisionsStage(
      WidgetTester tester, {
      required Size viewport,
    }) async {
      final blocs = await _createDialogBlocs(tester);
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      });

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: blocs.conn),
            BlocProvider.value(value: blocs.gov),
            BlocProvider.value(value: blocs.insights),
          ],
          child: MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: DecisionsStage(
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    user: HubUser(login: 'admin', admin: true),
                  ),
                  gov: const GovernanceState(
                    projects: [
                      ProjectView(
                        name: 'demo',
                        kind: 'local',
                        path: '/tmp/demo',
                        ownerRole: 'coder',
                      ),
                    ],
                  ),
                  insights: const InsightsState(memories: [sampleMemory]),
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final viewport in narrowViewports) {
      testWidgets('showCommitAndPushDialog fits within $viewport', (
        tester,
      ) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showCommitAndPushDialog(
                ctx,
                branch: 'feat/responsive-dialogs',
                uncommittedCount: 3,
              ),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'showCommitAndPushDialog',
        );
      });

      testWidgets('showCreatePrDialog fits within $viewport', (tester) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showCreatePrDialog(
                ctx,
                branch: 'feat/responsive-dialogs',
                defaultBaseRef: 'master',
              ),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'showCreatePrDialog',
        );
      });

      testWidgets('showMergePrConfirmDialog fits within $viewport', (
        tester,
      ) async {
        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showMergePrConfirmDialog(ctx, pr: samplePr),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'showMergePrConfirmDialog',
        );
      });

      testWidgets('showCheckpointRewindDialog fits within $viewport', (
        tester,
      ) async {
        final blocs = await _createDialogBlocs(tester);
        blocs.detail.emit(
          TicketDetailState(
            ticket: sampleTicket,
            checkpointsIsGitWorkspace: true,
            checkpointsHasUncommittedChanges: true,
            checkpoints: const [
              TicketCheckpointView(
                id: 'cp_turn_1',
                ticketId: 'T-rw-1',
                assignmentId: 'A-1',
                ref: 'refs/superagent/checkpoints/T-rw-1/cp_turn_1',
                kind: 'turn',
                filesChanged: true,
                changedFileCount: 3,
                promptSnippet: 'Implement responsive dialog constraints',
                createdAt: 1730000000000,
              ),
              TicketCheckpointView(
                id: 'cp_turn_0',
                ticketId: 'T-rw-1',
                assignmentId: 'A-0',
                ref: 'refs/superagent/checkpoints/T-rw-1/cp_turn_0',
                kind: 'turn',
                filesChanged: false,
                changedFileCount: 0,
                createdAt: 1729999000000,
              ),
            ],
            checkpointDiffs: const {
              'cp_turn_1': TicketCheckpointDiff(
                ticketId: 'T-rw-1',
                checkpointId: 'cp_turn_1',
                totalAdditions: 25,
                totalDeletions: 9,
                files: [
                  CheckpointDiffFile(
                    path: 'lib/features/git_diff/ui/git_pr_action_bar.dart',
                    status: 'modified',
                    additions: 12,
                    deletions: 4,
                    diff: '@@ -1,2 +1,2 @@\n-old line\n+new line\n',
                  ),
                  CheckpointDiffFile(
                    path: 'lib/features/plans/ui/plan_hooks_panel.dart',
                    status: 'modified',
                    additions: 8,
                    deletions: 3,
                    diff: '@@ -1,2 +1,2 @@\n-a\n+b\n',
                  ),
                  CheckpointDiffFile(
                    path: 'lib/features/insights/ui/decisions_stage.dart',
                    status: 'modified',
                    additions: 5,
                    deletions: 2,
                    diff: '@@ -1,2 +1,2 @@\n-x\n+y\n',
                  ),
                ],
              ),
            },
          ),
        );

        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
        });

        await tester.pumpWidget(
          BlocProvider.value(
            value: blocs.detail,
            child: MaterialApp(
              theme: ThemeData.light().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: SaButton.custom(
                        key: const Key('test.openRewind'),
                        onPressed: () => showCheckpointRewindDialog(
                          ctx,
                          ticket: sampleTicket,
                        ),
                        child: const Text('Open'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('test.openRewind')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'showCheckpointRewindDialog',
        );
      });

      testWidgets('PlanHooksPanel addCustomHook dialog fits within $viewport', (
        tester,
      ) async {
        await pumpPlanHooksPanel(tester, viewport: viewport);
        await tester.tap(find.byKey(const Key('plans.hooks.addButton')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'PlanHooksPanel._addCustomHook',
        );
      });

      testWidgets('PlanHooksPanel addTarget dialog fits within $viewport', (
        tester,
      ) async {
        await pumpPlanHooksPanel(tester, viewport: viewport);
        await tester.ensureVisible(
          find.byKey(const Key('plans.targets.addButton')),
        );
        await tester.tap(find.byKey(const Key('plans.targets.addButton')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'PlanHooksPanel._addTarget',
        );
      });

      testWidgets('PlanHooksPanel showLog dialog fits within $viewport', (
        tester,
      ) async {
        await pumpPlanHooksPanel(tester, viewport: viewport);
        await tester.ensureVisible(
          find.byKey(const Key('plans.hooks.run.99.moreMenu')),
        );
        await tester.tap(find.byKey(const Key('plans.hooks.run.99.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.hooks.run.99.log')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'PlanHooksPanel._showLog',
        );
      });

      testWidgets('DecisionsStage promote dialog fits within $viewport', (
        tester,
      ) async {
        await pumpDecisionsStage(tester, viewport: viewport);
        await tester.ensureVisible(
          find.byKey(const Key('shell.memories.moreMenu.41')),
        );
        await tester.tap(find.byKey(const Key('shell.memories.moreMenu.41')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.memories.openPromote.41')),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byType(SaDialog),
          viewport,
          label: 'DecisionsStage._openPromoteDialog',
        );
      });
    }

    testWidgets(
      'all eight dialogs preserve desktop min/max widths on 1280x900',
      (tester) async {
        void expectDesktopWidths(double minWidth, double maxWidth) {
          final dialog = tester.widget<SaDialog>(find.byType(SaDialog));
          expect(dialog.constraints!.minWidth, minWidth);
          expect(dialog.constraints!.maxWidth, maxWidth);
        }

        await _pumpDialogHost(
          tester,
          viewport: desktopViewport,
          onOpen: (ctx) =>
              () => showCommitAndPushDialog(
                ctx,
                branch: 'feat/responsive-dialogs',
                uncommittedCount: 2,
              ),
        );
        expectDesktopWidths(360, 460);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        await _pumpDialogHost(
          tester,
          viewport: desktopViewport,
          onOpen: (ctx) =>
              () => showCreatePrDialog(
                ctx,
                branch: 'feat/responsive-dialogs',
                defaultBaseRef: 'master',
              ),
        );
        expectDesktopWidths(380, 480);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        await _pumpDialogHost(
          tester,
          viewport: desktopViewport,
          onOpen: (ctx) =>
              () => showMergePrConfirmDialog(ctx, pr: samplePr),
        );
        expectDesktopWidths(360, 440);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        await _pumpDialogHost(
          tester,
          viewport: desktopViewport,
          onOpen: (ctx) =>
              () => showCheckpointRewindDialog(ctx, ticket: sampleTicket),
        );
        expectDesktopWidths(280, 840);
        await tester.tap(find.byKey(const Key('shell.rewindDialog.close')));
        await tester.pumpAndSettle();

        await pumpPlanHooksPanel(tester, viewport: desktopViewport);
        await tester.tap(find.byKey(const Key('plans.hooks.addButton')));
        await tester.pumpAndSettle();
        expectDesktopWidths(340, 480);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.targets.addButton')));
        await tester.pumpAndSettle();
        expectDesktopWidths(320, 460);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('日志'));
        await tester.pumpAndSettle();
        expectDesktopWidths(340, 640);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();

        await pumpDecisionsStage(tester, viewport: desktopViewport);
        await tester.tap(find.byKey(const Key('shell.memories.moreMenu.41')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.memories.openPromote.41')),
        );
        await tester.pumpAndSettle();
        expectDesktopWidths(340, 500);
      },
    );
  });
}
