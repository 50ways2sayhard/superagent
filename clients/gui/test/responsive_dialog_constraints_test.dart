import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/integration_editor_dialog.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_install_dialog.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_logs_dialog.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_editor_dialog.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/memory_editor_dialog.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_editor_dialog.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_create_task_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/artifact_detail_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/execution_log_dialog.dart';

import 'support/fake_transport.dart';

Widget _buildProbeApp({
  required Size size,
  EdgeInsets viewInsets = EdgeInsets.zero,
  required Widget child,
}) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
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
        home: FTheme(
          data: systemCjkLightDesktopTheme,
          child: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FButton(
                  key: const Key('test.openDialog'),
                  onPress: onOpen(context),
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
      testWidgets('ExecutionLogDialog fits cleanly on $viewport', (
        tester,
      ) async {
        const ticket = TicketSummary(
          id: 'T-1',
          shortName: 'compact-log',
          title: 'Compact viewport execution log check',
          project: 'demo',
          role: 'coder',
          source: 'gui',
          phase: TicketPhase.working,
        );

        await _pumpDialogHost(
          tester,
          viewport: viewport,
          onOpen: (ctx) =>
              () => showExecutionLogDialog(ctx, ticket: ticket),
        );

        expect(tester.takeException(), isNull);
        _expectWithinViewport(
          tester,
          find.byKey(const Key('shell.executionLogDialog')),
          viewport,
          label: 'ExecutionLogDialog',
        );
      });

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
          find.byType(FDialog),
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
            find.byType(FDialog),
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
            find.byType(FDialog),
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
                dialogKey: const Key('test.govDialog'),
                builder: (_, _, _, onCancel, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Governance Form'),
                    const SizedBox(height: 12),
                    FButton(onPress: onCancel, child: const Text('取消')),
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
}
