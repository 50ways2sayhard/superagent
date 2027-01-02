import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/protocol/superagent_client.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/error_callout.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_accept_hooks_dialog.dart';
import 'package:superagent_gui/features/plans/ui/plan_detail_view.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/ui_action_coordinator.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

void main() {
  group('Hook models JSON round-trip', () {
    test('parses HookConfigView, ResolvedPlanHookView, PlanTargetView, HookRunView, HookRunLogView, and PlanDetailView', () {
      const cfg = HookConfigView(
        id: 'clean-ws',
        name: '清理工作区',
        enabled: true,
        scope: 'project',
        projectId: 'prj_1',
        project: 'driver',
        on: ['plan.completed', 'plan.cancelled'],
        priority: 50,
        action: HookCommandActionView(
          command: './scripts/clean.sh',
          cwd: 'project',
          timeoutMs: 30000,
        ),
        visibility: 'summary',
        vars: {'mode': 'strict'},
      );
      expect(HookConfigView.fromJson(cfg.toJson()), cfg);

      final detail = PlanDetailView.fromJson({
        'id': 7,
        'slug': 'demo-hooks',
        'title': 'Demo Hooks',
        'status': 'pending_acceptance',
        'initiator': 'alice',
        'hooks': [
          {
            'id': 'proj-clean',
            'name': '项目清理',
            'sourceScope': 'project',
            'overridden': false,
            'enabled': true,
            'on': ['plan.completed'],
            'priority': 10,
            'command': './clean.sh',
            'cwd': '/tmp/driver',
            'timeoutMs': 60000,
            'visibility': 'summary',
            'origin': 'user',
            'approved': true,
            'requiresApproval': false,
          },
        ],
        'targets': [
          {
            'id': 1,
            'planId': 7,
            'key': 'ext-a',
            'path': '/tmp/ext-a',
            'kind': 'workspace',
            'note': 'External repo',
          },
        ],
        'hookRuns': [
          {
            'id': 'hr_1',
            'hookId': 'proj-clean',
            'hookName': '项目清理',
            'sourceScope': 'project',
            'event': 'plan.completed',
            'entityId': '7',
            'planId': 7,
            'command': './clean.sh',
            'cwd': '/tmp/driver',
            'status': 'failed',
            'exitCode': 1,
            'durationMs': 1200,
            'logPath': '/tmp/.hooks/hr_1.log',
          },
        ],
        'hookVars': {'env': 'staging'},
      });

      expect(detail.hooks, hasLength(1));
      expect(detail.hooks.first.sourceScopeLabel, '项目');
      expect(detail.targets, hasLength(1));
      expect(detail.targets.first.kindLabel, '工作区');
      expect(detail.hookRuns, hasLength(1));
      expect(detail.hookRuns.first.canRetry, isTrue);
      expect(detail.hookRuns.first.statusLabel, '失败');
      expect(detail.hookVars, {'env': 'staging'});

      final log = HookRunLogView.fromJson({
        'runId': 'hr_1',
        'logPath': '/tmp/.hooks/hr_1.log',
        'content': 'stderr detail',
        'truncated': true,
      });
      expect(log.runId, 'hr_1');
      expect(log.truncated, isTrue);
    });
  });

  group('HooksStage', () {
    testWidgets(
      'renders hooks and runs, saves via dialog, toggles enable, opens log, and retries',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.currentProjects = const [
          ProjectView(
            id: 'prj_1',
            name: 'driver',
            kind: 'local',
            path: '/tmp/driver',
          ),
        ];
        fake.currentHooks = [
          const HookConfigView(
            id: 'driver-clean',
            name: '驱动清理',
            enabled: true,
            scope: 'project',
            projectId: 'prj_1',
            project: 'driver',
            on: ['plan.completed'],
            action: HookCommandActionView(command: './clean.sh'),
          ),
        ];
        fake.currentHookRuns = [
          const HookRunView(
            id: 'hr_1',
            hookId: 'driver-clean',
            hookName: '驱动清理',
            sourceScope: 'project',
            event: 'plan.completed',
            entityId: '1',
            planId: 1,
            planSlug: 'demo',
            command: './clean.sh',
            cwd: '/tmp/driver',
            status: 'failed',
            error: 'exited with code 1',
            logPath: '/tmp/.hooks/hr_1.log',
            durationMs: 500,
          ),
        ];
        fake.hookRunLogs['hr_1'] = 'cleanup failed: permission denied';

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => HooksStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.hooks.card.driver-clean')),
          findsOneWidget,
        );
        expect(find.text('生命周期钩子（1）'), findsOneWidget);
        expect(find.textContaining('Hooks'), findsNothing);
        expect(find.byKey(const Key('shell.hooks.run.hr_1')), findsOneWidget);

        // Toggle disable on existing hook.
        await tester.tap(find.text('停用'));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('hooks/save:driver-clean'));
        expect(fake.currentHooks.first.enabled, isFalse);

        // Open log viewer.
        await tester.tap(find.text('日志'));
        await tester.pumpAndSettle();
        expect(find.text('cleanup failed: permission denied'), findsOneWidget);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();

        // Retry failed run.
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('hooks/retry:hr_1'));

        // Create new hook through HookEditorDialog.
        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        expect(find.text('钩子标识'), findsOneWidget);
        expect(find.text('Hook ID'), findsNothing);
        expect(
          find.textContaining('SA_HOOK_CONTEXT_FILE'),
          findsAtLeastNWidgets(1),
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'global-audit',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          '全局审计',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          'echo audit',
        );
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('hooks/save:global-audit'));
      },
    );

    for (final size in const [Size(1280, 900), Size(420, 800)]) {
      testWidgets(
        'HookEditorDialog renders clean header/sections on ${size.width.toInt()}x${size.height.toInt()} without overflow',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final storage = ConnectionStorage(
            await SharedPreferences.getInstance(),
          );
          final fake = FakeTransport(
            initialProjects: const [
              ProjectView(
                id: 'prj_1',
                name: 'superagent',
                kind: 'local',
                path: '/tmp/superagent',
              ),
            ],
          );
          final connBloc = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => fake,
            storage: storage,
          );
          final govBloc = GovernanceBloc(connection: connBloc);
          final scroll = ScrollController();

          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() async {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            scroll.dispose();
            await govBloc.close();
            await connBloc.close();
          });

          await tester.pumpWidget(
            MaterialApp(
              home: AppTheme(
                data: systemCjkDarkDesktopTheme,
                child: ActionToastHost(
                  child: MultiBlocProvider(
                    providers: [
                      BlocProvider.value(value: connBloc),
                      BlocProvider.value(value: govBloc),
                    ],
                    child: Scaffold(
                      body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                        builder: (_, conn) =>
                            BlocBuilder<GovernanceBloc, GovernanceState>(
                              builder: (_, gov) => HooksStage(
                                conn: conn,
                                gov: gov,
                                scrollController: scroll,
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          connBloc.add(
            const ConnectionRequested(
              hubUrl: 'http://127.0.0.1:7788',
              token: 'admin-token',
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byKey(const Key('hooks.editor.enabled')), findsOneWidget);
          expect(find.byKey(const Key('hooks.editor.scope')), findsOneWidget);
          expect(find.byKey(const Key('hooks.editor.project')), findsOneWidget);
          expect(
            find.byKey(const Key('hooks.editor.event.completed')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('hooks.editor.event.cancelled')),
            findsOneWidget,
          );
          expect(
            find.textContaining('SA_HOOK_CONTEXT_FILE'),
            findsAtLeastNWidgets(1),
          );
          expect(
            find.byKey(const Key('hooks.editor.advancedToggle')),
            findsOneWidget,
          );
          // Advanced options stay collapsed by default when creating a hook.
          expect(find.byKey(const Key('hooks.editor.cwd')), findsNothing);

          // Enabled label must stay on a single horizontal line (no vertical wrap).
          final enabledLabel = tester.getSize(
            find.descendant(
              of: find.byKey(const Key('hooks.editor.dialog')),
              matching: find.text('启用'),
            ),
          );
          expect(enabledLabel.height, lessThan(24));

          await tester.tap(find.byKey(const Key('hooks.editor.cancel')));
          await tester.pumpAndSettle();
        },
      );
    }

    testWidgets(
      'HookEditorDialog saves customized trigger events, enabled state, and advanced options',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              id: 'prj_1',
              name: 'superagent',
              kind: 'local',
              path: '/tmp/superagent',
            ),
          ],
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => HooksStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          '自定义清理',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'custom-cleanup',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          './scripts/custom.sh',
        );
        // Toggle enabled off, uncheck completed, check cancelled.
        await tester.tap(find.byKey(const Key('hooks.editor.enabled')));
        await tester.tap(find.byKey(const Key('hooks.editor.event.completed')));
        await tester.tap(find.byKey(const Key('hooks.editor.event.cancelled')));
        await tester.pumpAndSettle();

        // Expand advanced options and customize all four fields.
        await tester.tap(find.byKey(const Key('hooks.editor.advancedToggle')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('hooks.editor.cwd')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.cwd')),
          'hub_dir',
        );
        await tester.ensureVisible(
          find.byKey(const Key('hooks.editor.timeout')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.timeout')),
          '120',
        );
        await tester.ensureVisible(
          find.byKey(const Key('hooks.editor.priority')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.priority')),
          '25',
        );
        await tester.ensureVisible(
          find.byKey(const Key('hooks.editor.visibility')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('hooks.editor.visibility')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('仅失败时告警').last);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pumpAndSettle();

        final saved = fake.currentHooks.singleWhere(
          (h) => h.id == 'custom-cleanup',
        );
        expect(saved.name, '自定义清理');
        expect(saved.enabled, isFalse);
        expect(saved.scope, 'project');
        expect(saved.projectId, 'prj_1');
        expect(saved.on, ['plan.cancelled']);
        expect(saved.action.command, './scripts/custom.sh');
        expect(saved.action.cwd, 'hub_dir');
        expect(saved.action.timeoutMs, 120000);
        expect(saved.priority, 25);
        expect(saved.visibility, 'on_failure');
      },
    );

    testWidgets(
      'HookEditorDialog auto-expands advanced options when editing customized hook',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              id: 'prj_1',
              name: 'superagent',
              kind: 'local',
              path: '/tmp/superagent',
            ),
          ],
        );
        fake.currentHooks = const [
          HookConfigView(
            id: 'adv-hook',
            name: '高级钩子',
            enabled: true,
            scope: 'global',
            on: ['plan.completed'],
            priority: 42,
            action: HookCommandActionView(
              command: 'echo hi',
              cwd: 'hub_dir',
              timeoutMs: 90000,
            ),
            visibility: 'silent',
          ),
        ];
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => HooksStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(find.text('编辑生命周期 Hook'), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.cwd')), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.timeout')), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.priority')), findsOneWidget);
        expect(
          find.byKey(const Key('hooks.editor.visibility')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'shows unsupported warning banner on 404/501 and recovers when retry succeeds',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.hooksStatusCode = 404;

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => HooksStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(govBloc.state.hooksSupported, isFalse);
        expect(
          find.byKey(const Key('shell.hooks.unsupportedBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.unsupportedEmpty')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.hooks.createButton')), findsNothing);

        // 501 also marks hooks as unsupported.
        fake.hooksStatusCode = 501;
        govBloc.add(const GovernanceHooksReloadRequested());
        await tester.pumpAndSettle();
        expect(govBloc.state.hooksSupported, isFalse);

        // Clearing the error and tapping retry restores full functionality.
        fake.hooksStatusCode = null;
        await tester.tap(
          find.byKey(const Key('shell.hooks.unsupportedBanner.retry')),
        );
        await tester.pumpAndSettle();

        expect(govBloc.state.hooksSupported, isTrue);
        expect(
          find.byKey(const Key('shell.hooks.unsupportedBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.hooks.createButton')),
          findsOneWidget,
        );
      },
    );
  });

  group('PlanHooksPanel', () {
    testWidgets(
      'renders effective hooks, targets, and runs and dispatches plan hook/target actions',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        const plan = PlanDetailView(
          id: 11,
          slug: 'plan-hooks',
          title: 'Plan Hooks',
          status: PlanStatus.pendingAcceptance,
          initiator: 'alice',
          hooks: [
            ResolvedPlanHookView(
              id: 'proj-clean',
              name: '项目清理',
              sourceScope: 'project',
              enabled: true,
              command: './clean.sh',
            ),
          ],
          targets: [
            PlanTargetView(
              id: 1,
              planId: 11,
              key: 'ext-ws',
              path: '/tmp/ext-ws',
              kind: 'workspace',
            ),
          ],
          hookRuns: [
            HookRunView(
              id: 'hr_plan_1',
              hookId: 'proj-clean',
              hookName: '项目清理',
              sourceScope: 'project',
              event: 'plan.completed',
              entityId: '11',
              planId: 11,
              command: './clean.sh',
              cwd: '/tmp/driver',
              status: 'failed',
              logPath: '/tmp/.hooks/hr_plan_1.log',
            ),
          ],
        );
        fake.currentPlans = [plan];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );

        tester.view.physicalSize = const Size(520, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: boardCubit),
                    BlocProvider.value(value: detailBloc),
                    BlocProvider.value(value: mainSessionBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<PlansBloc, PlansState>(
                      builder: (_, ps) => PlanDetailPane(
                        data: PlanDetailPaneData(
                          detail: ps.detail ?? plan,
                          mutating: ps.mutating,
                        ),
                        gov: govBloc.state,
                        board: boardCubit.state,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();
        plansBloc.add(const PlanSelected(11));
        await tester.pumpAndSettle();

        expect(find.text('钩子 (1)'), findsOneWidget);
        expect(find.text('Hooks'), findsNothing);
        // Open plan-scoped Hooks panel from PlanDetailPane sub-header.
        await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const Key('plans.hooks.run.hr_plan_1')),
          300,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('plans.detail.blueprintView')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();

        expect(find.text('生效钩子（1）'), findsOneWidget);
        expect(
          find.byKey(const Key('plans.hooks.item.proj-clean')),
          findsOneWidget,
        );
        expect(find.text('ext-ws · 工作区'), findsOneWidget);
        expect(
          find.byKey(const Key('plans.hooks.run.hr_plan_1')),
          findsOneWidget,
        );

        await tester.tap(find.text('禁用'));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('plans/hooks/save:11:proj-clean'));

        await tester.tap(find.text('移除'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.textContaining('ext-ws'), findsWidgets);
        expect(find.textContaining('/tmp/ext-ws'), findsWidgets);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(fake.calls, isNot(contains('plans/targets/delete:11:ext-ws')));

        await tester.tap(find.text('移除'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('plans/targets/delete:11:ext-ws'));

        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('hooks/retry:hr_plan_1'));
      },
    );

    testWidgets(
      'PlanHooksPanel confirms custom hook delete and override reset before dispatching',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        const plan = PlanDetailView(
          id: 12,
          slug: 'hook-confirm-plan',
          title: 'Hook 确认弹窗计划',
          status: PlanStatus.pendingAcceptance,
          initiator: 'alice',
          hooks: [
            ResolvedPlanHookView(
              id: 'plan-clean',
              name: '清理临时目录',
              sourceScope: 'plan',
              enabled: true,
              command: 'rm -rf tmp',
            ),
            ResolvedPlanHookView(
              id: 'proj-lint',
              name: '项目校验',
              sourceScope: 'project',
              overridden: true,
              enabled: true,
              command: './lint.sh --strict',
            ),
          ],
        );
        fake.currentPlans = [plan];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );

        tester.view.physicalSize = const Size(520, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: boardCubit),
                    BlocProvider.value(value: detailBloc),
                    BlocProvider.value(value: mainSessionBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<PlansBloc, PlansState>(
                      builder: (_, ps) => PlanDetailPane(
                        data: PlanDetailPaneData(
                          detail: ps.detail ?? plan,
                          mutating: ps.mutating,
                        ),
                        gov: govBloc.state,
                        board: boardCubit.state,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();
        plansBloc.add(const PlanSelected(12));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const Key('plans.hooks.panel.12')),
          300,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('plans.detail.blueprintView')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();

        // 1. Custom plan-scoped hook: cancel leaves state untouched, confirm deletes.
        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text('删除计划 Hook「清理临时目录」？'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(fake.calls, isNot(contains('plans/hooks/delete:12:plan-clean')));

        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('plans/hooks/delete:12:plan-clean'));

        // 2. Overridden hook: cancel leaves state untouched, confirm resets override.
        await tester.tap(find.text('恢复'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text('恢复 Hook「项目校验」默认配置？'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(fake.calls, isNot(contains('plans/hooks/delete:12:proj-lint')));

        await tester.tap(find.text('恢复'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('plans/hooks/delete:12:proj-lint'));
      },
    );

    testWidgets(
      'empty PlanHooksPanel translates PlanSession and Hooks while preserving SA_HOOK_CONTEXT_FILE contract',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        const emptyPlan = PlanDetailView(
          id: 12,
          slug: 'plan-empty-hooks',
          title: 'Plan Empty Hooks',
          status: PlanStatus.executing,
          initiator: 'alice',
        );
        fake.currentPlans = [emptyPlan];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );

        tester.view.physicalSize = const Size(520, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: boardCubit),
                    BlocProvider.value(value: detailBloc),
                    BlocProvider.value(value: mainSessionBloc),
                  ],
                  child: Scaffold(
                    body: PlanDetailPane(
                      data: const PlanDetailPaneData(
                        detail: emptyPlan,
                        mutating: false,
                      ),
                      gov: govBloc.state,
                      board: boardCubit.state,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('钩子'), findsOneWidget);
        expect(find.text('Hooks'), findsNothing);
        await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const Key('plans.hooks.panel.12')),
          300,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('plans.detail.blueprintView')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('计划会话'), findsOneWidget);
        expect(find.textContaining('生命周期钩子'), findsOneWidget);
        expect(find.textContaining('PlanSession'), findsNothing);
        expect(find.textContaining('SA_HOOK_CONTEXT_FILE'), findsOneWidget);
        expect(find.textContaining('Hooks'), findsNothing);
      },
    );

    testWidgets(
      'tapping plans.detail.hooksLink scrolls PlanHooksPanel into view from both Execution and Blueprint modes with long body and 480px step graph',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        final longBody = List<String>.generate(
          40,
          (i) =>
              '## Section ${i + 1}\n\nParagraph ${i + 1} with enough content to push the 480px step graph and PlanHooksPanel well below the initial viewport cache extent.',
        ).join('\n\n');
        final plan = PlanDetailView(
          id: 15,
          slug: 'long-body-hooks-scroll',
          title: 'Long Body Hooks Scroll Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
          bodyMarkdown: longBody,
          steps: const [
            PlanStepView(
              id: 1,
              stepKey: 'S1',
              order: 0,
              title: 'Step 1',
              description: 'First step',
              role: 'coder',
            ),
            PlanStepView(
              id: 2,
              stepKey: 'S2',
              order: 1,
              title: 'Step 2',
              description: 'Second step',
              role: 'coder',
              dependsOn: ['S1'],
            ),
          ],
          hooks: const [
            ResolvedPlanHookView(
              id: 'proj-clean',
              name: '清理工作区',
              sourceScope: 'project',
              enabled: true,
              command: './clean.sh',
            ),
          ],
        );
        fake.currentPlans = [plan];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );

        tester.view.physicalSize = const Size(900, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: boardCubit),
                    BlocProvider.value(value: detailBloc),
                    BlocProvider.value(value: mainSessionBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<PlansBloc, PlansState>(
                      builder: (_, ps) => PlanDetailPane(
                        data: PlanDetailPaneData(
                          detail: ps.detail ?? plan,
                          mutating: ps.mutating,
                        ),
                        gov: govBloc.state,
                        board: boardCubit.state,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();
        plansBloc.add(const PlanSelected(15));
        await tester.pumpAndSettle();

        bool isHooksPanelVisible() {
          final viewportRect = tester.getRect(
            find.byKey(const Key('plans.detail.blueprintView')),
          );
          final panelFinder = find.byKey(const Key('plans.hooks.panel.15'));
          if (panelFinder.evaluate().isEmpty) return false;
          final panelRect = tester.getRect(panelFinder);
          return panelRect.top < viewportRect.bottom &&
              panelRect.bottom > viewportRect.top;
        }

        // 1. From Execution mode -> tap hooksLink -> switches to Blueprint,
        //    expands hooks, and scrolls PlanHooksPanel into the viewport.
        await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('plans.detail.blueprintView')),
          findsOneWidget,
        );
        expect(isHooksPanelVisible(), isTrue);

        // Collapse hooks and scroll back to the top of Blueprint mode.
        await tester.tap(
          find.byKey(const Key('plans.detail.blueprint.hooksToggle')),
        );
        await tester.pumpAndSettle();
        final listView = tester.widget<ListView>(
          find.byKey(const Key('plans.detail.blueprintView')),
        );
        expect(listView.controller, isNotNull);
        listView.controller!.jumpTo(0);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.panel.15')), findsNothing);

        // 2. While already in Blueprint mode (collapsed, at top) -> tap
        //    hooksLink -> expands hooks and scrolls PlanHooksPanel into view.
        await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
        await tester.pumpAndSettle();
        expect(isHooksPanelVisible(), isTrue);
        expect(
          find.byKey(const Key('plans.hooks.item.proj-clean')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'PlanHooksPanel _addCustomHook validates required fields inline, preserves inputs, clears error on edit, and saves when valid',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        const plan = PlanDetailView(
          id: 16,
          slug: 'hook-dialog-validation',
          title: 'Hook Dialog Validation Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
        );
        fake.currentPlans = [plan];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );

        tester.view.physicalSize = const Size(900, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: boardCubit),
                    BlocProvider.value(value: detailBloc),
                    BlocProvider.value(value: mainSessionBloc),
                  ],
                  child: Scaffold(
                    body: PlanDetailPane(
                      data: const PlanDetailPaneData(
                        detail: plan,
                        mutating: false,
                      ),
                      gov: govBloc.state,
                      board: boardCubit.state,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.hooks.addButton')));
        await tester.pumpAndSettle();

        // Fill name, command, cwd but leave ID blank.
        await tester.enterText(
          find.byKey(const Key('plans.hooks.addName')),
          '清理缓存',
        );
        await tester.enterText(
          find.byKey(const Key('plans.hooks.addCommand')),
          'rm -rf .cache',
        );
        await tester.enterText(
          find.byKey(const Key('plans.hooks.addCwd')),
          'workspace',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.hooks.addConfirm')));
        await tester.pumpAndSettle();

        // Dialog remains open with ErrorCallout and preserves all four fields.
        expect(find.byKey(const Key('plans.hooks.addConfirm')), findsOneWidget);
        expect(find.byKey(const Key('plans.hooks.addError')), findsOneWidget);
        expect(find.byType(ErrorCallout), findsOneWidget);
        expect(find.text('清理缓存'), findsOneWidget);
        expect(find.text('rm -rf .cache'), findsOneWidget);
        expect(find.text('workspace'), findsOneWidget);
        expect(
          fake.calls.where((c) => c.startsWith('plans/hooks/save:')),
          isEmpty,
        );

        // Editing required ID field clears the inline error.
        await tester.enterText(
          find.byKey(const Key('plans.hooks.addId')),
          'clean-cache',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addError')), findsNothing);

        // Clear required command field and confirm -> stays open with error and
        // retains ID, name, and cwd.
        await tester.enterText(
          find.byKey(const Key('plans.hooks.addCommand')),
          '   ',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.hooks.addConfirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addConfirm')), findsOneWidget);
        expect(find.byKey(const Key('plans.hooks.addError')), findsOneWidget);
        expect(find.text('clean-cache'), findsOneWidget);
        expect(find.text('清理缓存'), findsOneWidget);
        expect(find.text('workspace'), findsOneWidget);
        expect(
          fake.calls.where((c) => c.startsWith('plans/hooks/save:')),
          isEmpty,
        );

        // Fix command -> clears error -> confirm closes dialog and dispatches.
        await tester.enterText(
          find.byKey(const Key('plans.hooks.addCommand')),
          'rm -rf .cache',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addError')), findsNothing);

        await tester.tap(find.byKey(const Key('plans.hooks.addConfirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addConfirm')), findsNothing);
        expect(fake.calls, contains('plans/hooks/save:16:clean-cache'));
      },
    );

    testWidgets(
      'PlanHooksPanel _addTarget validates required fields inline, preserves inputs and kind, clears error on edit, and saves when valid',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        const plan = PlanDetailView(
          id: 17,
          slug: 'target-dialog-validation',
          title: 'Target Dialog Validation Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
        );
        fake.currentPlans = [plan];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );

        tester.view.physicalSize = const Size(900, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: boardCubit),
                    BlocProvider.value(value: detailBloc),
                    BlocProvider.value(value: mainSessionBloc),
                  ],
                  child: Scaffold(
                    body: PlanDetailPane(
                      data: const PlanDetailPaneData(
                        detail: plan,
                        mutating: false,
                      ),
                      gov: govBloc.state,
                      board: boardCubit.state,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.detail.hooksLink')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.targets.addButton')));
        await tester.pumpAndSettle();

        // Select 'temp' kind, fill path and note, leave key blank.
        await tester.tap(find.byKey(const Key('plans.targets.addKind.temp')));
        await tester.enterText(
          find.byKey(const Key('plans.targets.addPath')),
          '/tmp/build-artifacts',
        );
        await tester.enterText(
          find.byKey(const Key('plans.targets.addNote')),
          '临时构建目录',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.targets.addConfirm')));
        await tester.pumpAndSettle();

        // Dialog stays open, shows ErrorCallout, preserves path, note, and kind.
        expect(
          find.byKey(const Key('plans.targets.addConfirm')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('plans.targets.addError')), findsOneWidget);
        expect(find.byType(ErrorCallout), findsOneWidget);
        expect(find.text('/tmp/build-artifacts'), findsOneWidget);
        expect(find.text('临时构建目录'), findsOneWidget);
        final tempBtn = tester.widget<SaButton>(
          find.byKey(const Key('plans.targets.addKind.temp')),
        );
        expect(tempBtn.variant, SaButtonVariant.secondary);
        expect(
          fake.calls.where((c) => c.startsWith('plans/targets/save:')),
          isEmpty,
        );

        // Editing required key field clears ErrorCallout.
        await tester.enterText(
          find.byKey(const Key('plans.targets.addKey')),
          'build-tmp',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addError')), findsNothing);

        // Clear required path -> stays open with error and preserves key/note/kind.
        await tester.enterText(
          find.byKey(const Key('plans.targets.addPath')),
          '',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.targets.addConfirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('plans.targets.addConfirm')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('plans.targets.addError')), findsOneWidget);
        expect(find.text('build-tmp'), findsOneWidget);
        expect(find.text('临时构建目录'), findsOneWidget);
        final tempBtnAfter = tester.widget<SaButton>(
          find.byKey(const Key('plans.targets.addKind.temp')),
        );
        expect(tempBtnAfter.variant, SaButtonVariant.secondary);

        // Restore path -> clears error -> confirm closes dialog and dispatches.
        await tester.enterText(
          find.byKey(const Key('plans.targets.addPath')),
          '/tmp/build-artifacts',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addError')), findsNothing);

        await tester.tap(find.byKey(const Key('plans.targets.addConfirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addConfirm')), findsNothing);
        expect(fake.calls, contains('plans/targets/save:17:build-tmp'));
      },
    );

    testWidgets(
      'PlanDetailPane shows unsupported hooks notice, hides add/register actions, and recovers on retry',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.hooksStatusCode = 404;

        const plan = PlanDetailView(
          id: 18,
          slug: 'legacy-hub-plan',
          title: 'Legacy Hub Plan',
          status: PlanStatus.pendingAcceptance,
          initiator: 'admin',
        );
        fake.currentPlans = [plan];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );

        tester.view.physicalSize = const Size(960, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: boardCubit),
                    BlocProvider.value(value: detailBloc),
                    BlocProvider.value(value: mainSessionBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => BlocBuilder<PlansBloc, PlansState>(
                        builder: (_, ps) => PlanDetailPane(
                          data: PlanDetailPaneData(
                            detail: ps.detail ?? plan,
                            mutating: ps.mutating,
                          ),
                          gov: gov,
                          board: boardCubit.state,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();
        plansBloc.add(const PlanSelected(18));
        await tester.pumpAndSettle();

        expect(govBloc.state.hooksSupported, isFalse);
        expect(find.text('钩子 · 不支持'), findsOneWidget);

        await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
        await tester.pumpAndSettle();

        expect(find.textContaining('当前 Hub 不支持'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('plans.detail.blueprint.hooksToggle')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('plans.hooks.unsupportedBanner')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('plans.hooks.addButton')), findsNothing);
        expect(find.text('登记'), findsNothing);

        // Once the Hub responds normally, retry clears the warning and restores add/register.
        fake.hooksStatusCode = null;
        await tester.tap(
          find.byKey(const Key('plans.hooks.unsupportedBanner.retry')),
        );
        await tester.pumpAndSettle();

        expect(govBloc.state.hooksSupported, isTrue);
        expect(
          find.byKey(const Key('plans.hooks.unsupportedBanner')),
          findsNothing,
        );
        expect(find.byKey(const Key('plans.hooks.addButton')), findsOneWidget);
        expect(find.text('登记'), findsOneWidget);
      },
    );
  });

  group('confirmAndAcceptPlan dialog', () {
    testWidgets(
      'passes straight through when no active plan.completed hooks exist',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        const plan = PlanDetailView(
          id: 21,
          slug: 'no-hooks',
          title: 'No Hooks Plan',
          status: PlanStatus.pendingAcceptance,
          initiator: 'alice',
        );
        fake.currentPlans = [plan];
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: connBloc);
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider.value(
                value: plansBloc,
                child: Scaffold(
                  body: Builder(
                    builder: (ctx) => ElevatedButton(
                      onPressed: () => confirmAndAcceptPlan(ctx, plan),
                      child: const Text('ACCEPT'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('ACCEPT'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.accept.confirm')), findsNothing);
        expect(fake.calls, contains('plans/accept:21'));
      },
    );

    testWidgets(
      'shows preview checkboxes, defaults agent hook unchecked, and sends skipHookIds & approvedPlanHookIds',
      (tester) async {
        final capturedSkip = <String>[];
        final capturedApprove = <String>[];
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _RecordingAcceptTransport(
          onAccept: ({skipHookIds, approvedPlanHookIds}) {
            capturedSkip
              ..clear()
              ..addAll(skipHookIds ?? const []);
            capturedApprove
              ..clear()
              ..addAll(approvedPlanHookIds ?? const []);
          },
        );
        const plan = PlanDetailView(
          id: 22,
          slug: 'with-hooks',
          title: 'With Hooks Plan',
          status: PlanStatus.pendingAcceptance,
          initiator: 'alice',
          hooks: [
            ResolvedPlanHookView(
              id: 'proj-clean',
              name: '项目清理',
              sourceScope: 'project',
              enabled: true,
              on: ['plan.completed'],
              command: './clean.sh',
              origin: 'user',
              approved: true,
              requiresApproval: false,
            ),
            ResolvedPlanHookView(
              id: 'agent-clean',
              name: 'Agent 清理',
              sourceScope: 'plan',
              enabled: true,
              on: ['plan.completed'],
              command: 'rm -rf /tmp/agent',
              origin: 'agent',
              approved: false,
              requiresApproval: true,
            ),
          ],
        );
        fake.currentPlans = [plan];
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: connBloc);
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider.value(
                value: plansBloc,
                child: Scaffold(
                  body: Builder(
                    builder: (ctx) => ElevatedButton(
                      onPressed: () => confirmAndAcceptPlan(ctx, plan),
                      child: const Text('ACCEPT'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('ACCEPT'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('plans.accept.hook.proj-clean')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('plans.accept.hook.agent-clean')),
          findsOneWidget,
        );
        expect(find.text('Agent 提议 · 需确认'), findsOneWidget);

        // Uncheck user hook, check agent hook.
        await tester.tap(find.text('项目清理'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent 清理'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(capturedSkip, ['proj-clean']);
        expect(capturedApprove, ['agent-clean']);
      },
    );

    testWidgets(
      'disables requiresApproval hook checkbox for non-admin users and never sends approvedPlanHookIds',
      (tester) async {
        final capturedSkip = <String>[];
        final capturedApprove = <String>[];
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _RecordingAcceptTransport(
          onAccept: ({skipHookIds, approvedPlanHookIds}) {
            capturedSkip
              ..clear()
              ..addAll(skipHookIds ?? const []);
            capturedApprove
              ..clear()
              ..addAll(approvedPlanHookIds ?? const []);
          },
        )..user = const HubUser(login: 'alice', admin: false);
        const plan = PlanDetailView(
          id: 23,
          slug: 'non-admin-accept-hooks',
          title: 'Non-Admin Accept Hooks Plan',
          status: PlanStatus.pendingAcceptance,
          initiator: 'alice',
          hooks: [
            ResolvedPlanHookView(
              id: 'proj-clean',
              name: '项目清理',
              sourceScope: 'project',
              enabled: true,
              on: ['plan.completed'],
              command: './clean.sh',
              origin: 'user',
              approved: true,
              requiresApproval: false,
            ),
            ResolvedPlanHookView(
              id: 'agent-clean',
              name: 'Agent 清理',
              sourceScope: 'plan',
              enabled: true,
              on: ['plan.completed'],
              command: 'rm -rf /tmp/agent',
              origin: 'agent',
              approved: false,
              requiresApproval: true,
            ),
          ],
        );
        fake.currentPlans = [plan];
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: connBloc);
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider.value(
                value: plansBloc,
                child: Scaffold(
                  body: Builder(
                    builder: (ctx) => ElevatedButton(
                      onPressed: () => confirmAndAcceptPlan(ctx, plan),
                      child: const Text('ACCEPT'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'member-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('ACCEPT'));
        await tester.pumpAndSettle();

        final agentCheckbox = tester.widget<SaCheckbox>(
          find.byKey(const Key('plans.accept.hook.agent-clean.checkbox')),
        );
        expect(agentCheckbox.enabled, isFalse);
        expect(agentCheckbox.value, isFalse);
        expect(
          find.byKey(const Key('plans.accept.hook.agent-clean.adminOnlyHint')),
          findsOneWidget,
        );
        expect(find.textContaining('仅管理员可审批'), findsOneWidget);

        // Tapping the disabled agent hook must not toggle it on.
        await tester.tap(find.text('Agent 清理'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(capturedSkip, ['agent-clean']);
        expect(capturedApprove, isEmpty);
      },
    );
  });

  testWidgets('UiActionCoordinator navigate switches to NavSection.hooks', (
    tester,
  ) async {
    final layoutCubit = ShellLayoutCubit();
    addTearDown(layoutCubit.close);
    late BuildContext capturedContext;
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<ShellLayoutCubit>.value(
          value: layoutCubit,
          child: Builder(
            builder: (context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    layoutCubit.selectSection(NavSection.work);
    expect(layoutCubit.state.section, NavSection.work);

    UiActionCoordinator.dispatch(
      capturedContext,
      const UiActionEvent(
        actionId: 'nav-hooks',
        kind: 'navigate',
        payload: {'section': 'hooks'},
        at: 1,
      ),
      sizeClass: WindowSizeClass.expanded,
    );

    expect(layoutCubit.state.section, NavSection.hooks);
  });

  testWidgets(
    'HooksStage keeps short commands inline and collapses multi-line commands',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport();
      const multilineCommand = [
        'line 1: echo start',
        'line 2: echo step-a',
        'line 3: echo step-b',
        'line 4: echo step-c',
        'line 5: echo step-d',
        'line 6: echo done',
      ];
      final longCmd = multilineCommand.join('\n');
      fake.currentHooks = [
        const HookConfigView(
          id: 'short-hook',
          name: '短命令',
          enabled: true,
          scope: 'global',
          on: ['plan.completed'],
          action: HookCommandActionView(command: './clean.sh'),
        ),
        HookConfigView(
          id: 'long-hook',
          name: '长命令',
          enabled: true,
          scope: 'global',
          on: const ['plan.completed'],
          action: HookCommandActionView(command: longCmd),
        ),
      ];

      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      final scroll = ScrollController();

      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        scroll.dispose();
        await govBloc.close();
        await connBloc.close();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: ActionToastHost(
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: connBloc),
                  BlocProvider.value(value: govBloc),
                ],
                child: Scaffold(
                  body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (_, conn) =>
                        BlocBuilder<GovernanceBloc, GovernanceState>(
                          builder: (_, gov) => HooksStage(
                            conn: conn,
                            gov: gov,
                            scrollController: scroll,
                          ),
                        ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'admin-token',
        ),
      );
      await tester.pumpAndSettle();

      // Short single-line command shows no toggle.
      expect(
        find.byKey(const Key('shell.hooks.card.short-hook.commandToggle')),
        findsNothing,
      );
      expect(find.text('./clean.sh'), findsOneWidget);

      // Multi-line command starts collapsed with line-count label.
      final toggleKey = const Key('shell.hooks.card.long-hook.commandToggle');
      expect(find.byKey(toggleKey), findsOneWidget);
      expect(find.text('展开完整命令（共 6 行）'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);

      // Expanding renders full SelectableText and updates button label.
      await tester.tap(find.byKey(toggleKey));
      await tester.pumpAndSettle();
      expect(find.text('收起命令'), findsOneWidget);
      final expanded = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      expect(expanded.data, longCmd);

      // Collapsing restores summary view.
      await tester.tap(find.byKey(toggleKey));
      await tester.pumpAndSettle();
      expect(find.text('展开完整命令（共 6 行）'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);
    },
  );

  group('Hook dry-run test controls & inline result panel', () {
    test(
      'HookTestResultView.fromJson parses pass, fail, and timeout payloads',
      () {
        final pass = HookTestResultView.fromJson({
          'ok': true,
          'hookId': 'post-plan-cleanup',
          'hookName': '清理工作区',
          'event': 'plan.completed',
          'cwd': '/workspace/superagent-core',
          'status': 'succeeded',
          'exitCode': 0,
          'durationMs': 142,
          'timedOut': false,
          'stdout': 'OK: hook script verified\n',
          'stderr': '',
        });
        expect(pass.ok, isTrue);
        expect(pass.exitCode, 0);
        expect(pass.durationMs, 142);
        expect(pass.timedOut, isFalse);
        expect(pass.stdout, contains('OK: hook script verified'));

        final timeout = HookTestResultView.fromJson({
          'ok': false,
          'hookId': 'slow-hook',
          'hookName': '慢速钩子',
          'event': 'plan.cancelled',
          'cwd': '/workspace/superagent-core',
          'status': 'timed_out',
          'durationMs': 30000,
          'timedOut': true,
          'error': 'hook timed out after 30000ms',
        });
        expect(timeout.ok, isFalse);
        expect(timeout.timedOut, isTrue);
        expect(timeout.status, 'timed_out');
        expect(timeout.error, contains('30000ms'));
      },
    );

    testWidgets(
      'HooksStage card and HookEditorDialog show loading state and pass/fail/timeout inline result panels',
      (tester) async {
        final fake = FakeTransport();
        fake.currentProjects = const [
          ProjectView(
            id: 'prj_1',
            name: 'driver',
            kind: 'local',
            path: '/workspace/superagent-core',
          ),
        ];
        fake.currentHooks = [
          const HookConfigView(
            id: 'post-plan-cleanup',
            name: '清理工作区',
            enabled: true,
            scope: 'project',
            projectId: 'prj_1',
            project: 'driver',
            on: ['plan.completed'],
            action: HookCommandActionView(
              command: './scripts/cleanup-worktree.sh --check',
              cwd: 'project',
              timeoutMs: 30000,
            ),
          ),
        ];

        Completer<HookTestResultView>? pendingCompleter;
        fake.onTestHook = ({id, hook, event}) {
          final completer = pendingCompleter;
          if (completer != null) {
            pendingCompleter = null;
            return completer.future;
          }
          return Future.value(
            fake.nextHookTestResult ??
                const HookTestResultView(
                  ok: true,
                  hookId: 'post-plan-cleanup',
                  hookName: '清理工作区',
                  event: 'plan.completed',
                  cwd: '/workspace/superagent-core',
                  status: 'succeeded',
                  exitCode: 0,
                  durationMs: 142,
                  timedOut: false,
                  stdout: 'OK: hook script verified\n',
                ),
          );
        };

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          unawaited(govBloc.close());
          unawaited(connBloc.close());
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => HooksStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // 1. Test Hook from card in HooksStage: verify loading state then pass panel.
        final cardTestCompleter = Completer<HookTestResultView>();
        pendingCompleter = cardTestCompleter;
        await tester.tap(
          find.byKey(const Key('shell.hooks.card.post-plan-cleanup.test')),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.hooks.card.post-plan-cleanup.testing')),
          findsOneWidget,
        );
        expect(find.text('测试中…'), findsOneWidget);

        cardTestCompleter.complete(
          const HookTestResultView(
            ok: true,
            hookId: 'post-plan-cleanup',
            hookName: '清理工作区',
            event: 'plan.completed',
            cwd: '/workspace/superagent-core',
            status: 'succeeded',
            exitCode: 0,
            durationMs: 142,
            timedOut: false,
            stdout: '[dry-run] Validating plan.completed payload (plan #0 dry-run-sample)\nOK: hook script verified\n',
          ),
        );
        await tester.pumpAndSettle();

        expect(fake.calls, contains('hooks/test:post-plan-cleanup'));
        final cardResult = find.byKey(
          const Key('shell.hooks.card.post-plan-cleanup.testResult'),
        );
        expect(cardResult, findsOneWidget);
        expect(
          find.descendant(of: cardResult, matching: find.text('试运行通过')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: cardResult, matching: find.text('退出码 0 · 142ms')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: cardResult,
            matching: find.text('cwd: /workspace/superagent-core'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: cardResult,
            matching: find.textContaining('OK: hook script verified'),
          ),
          findsOneWidget,
        );

        // 2. Open HookEditorDialog and test failure outcome (non-zero exit + stderr).
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.test')), findsOneWidget);
        expect(
          find.byKey(const Key('hooks.editor.dryRunNotice')),
          findsOneWidget,
        );

        fake.nextHookTestResult = const HookTestResultView(
          ok: false,
          hookId: 'post-plan-cleanup',
          hookName: '清理工作区',
          event: 'plan.completed',
          cwd: '/workspace/superagent-core',
          status: 'failed',
          exitCode: 2,
          durationMs: 85,
          timedOut: false,
          stderr: 'fatal: worktree path missing\n',
          error: 'exited with code 2',
        );
        await tester.tap(find.byKey(const Key('hooks.editor.test')));
        await tester.pumpAndSettle();

        final dialogResult = find.byKey(const Key('hooks.editor.testResult'));
        expect(dialogResult, findsOneWidget);
        expect(
          find.descendant(of: dialogResult, matching: find.text('试运行失败')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: dialogResult,
            matching: find.text('退出码 2 · 85ms'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: dialogResult,
            matching: find.textContaining('fatal: worktree path missing'),
          ),
          findsOneWidget,
        );

        // 3. Test timeout outcome inside HookEditorDialog.
        fake.nextHookTestResult = const HookTestResultView(
          ok: false,
          hookId: 'post-plan-cleanup',
          hookName: '清理工作区',
          event: 'plan.completed',
          cwd: '/workspace/superagent-core',
          status: 'timed_out',
          durationMs: 30000,
          timedOut: true,
          error: 'hook timed out after 30000ms',
        );
        await tester.tap(find.byKey(const Key('hooks.editor.test')));
        await tester.pumpAndSettle();

        expect(
          find.descendant(of: dialogResult, matching: find.text('试运行超时')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: dialogResult, matching: find.text('已超时 · 30s')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: dialogResult,
            matching: find.text('hook timed out after 30000ms'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'HookEditorDialog dirty edit -> test hook -> edit clears stale result -> Cancel prompts discard (#53) and does not leak result to HooksStage card',
      (tester) async {
        final fake = FakeTransport();
        fake.currentProjects = const [
          ProjectView(
            id: 'prj_1',
            name: 'driver',
            kind: 'local',
            path: '/workspace/superagent-core',
          ),
        ];
        fake.currentHooks = [
          const HookConfigView(
            id: 'hook-a',
            name: 'Hook A',
            enabled: true,
            scope: 'project',
            projectId: 'prj_1',
            project: 'driver',
            on: ['plan.completed'],
            action: HookCommandActionView(
              command: './scripts/ok.sh',
              cwd: 'project',
              timeoutMs: 30000,
            ),
          ),
        ];
        fake.nextHookTestResult = const HookTestResultView(
          ok: false,
          hookId: 'hook-a',
          hookName: 'Hook A',
          event: 'plan.completed',
          cwd: '/workspace/superagent-core',
          status: 'failed',
          exitCode: 127,
          durationMs: 25,
          timedOut: false,
          stderr: 'broken-draft: command not found\n',
          error: 'exited with code 127',
        );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          unawaited(govBloc.close());
          unawaited(connBloc.close());
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => HooksStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Open editor for hook-a.
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // Make a dirty edit to command and test the broken draft.
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          './scripts/broken-draft.sh',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('hooks.editor.test')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('hooks.editor.testResult')),
          findsOneWidget,
        );

        // Editing command again clears the stale test result inside the dialog.
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          './scripts/broken-draft-2.sh',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.testResult')), findsNothing);

        // Test again, then click Cancel -> must prompt unsaved discard (#53).
        await tester.tap(find.byKey(const Key('hooks.editor.test')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('hooks.editor.testResult')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('hooks.editor.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        // Confirm discard closes editor and does NOT pollute hook-a card or GovernanceState.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
        expect(govBloc.state.lastHookTestResult, isNull);
        expect(
          find.byKey(const Key('shell.hooks.card.hook-a.testResult')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'HookEditorDialog preserves in-flight test and test result when focusing or moving selection without editing text',
      (tester) async {
        final fake = FakeTransport();
        fake.currentProjects = const [
          ProjectView(
            id: 'prj_1',
            name: 'driver',
            kind: 'local',
            path: '/workspace/superagent-core',
          ),
        ];
        fake.currentHooks = [
          const HookConfigView(
            id: 'hook-focus',
            name: 'Hook Focus',
            enabled: true,
            scope: 'project',
            projectId: 'prj_1',
            project: 'driver',
            on: ['plan.completed'],
            action: HookCommandActionView(
              command: './scripts/check.sh --verbose',
              cwd: 'project',
              timeoutMs: 30000,
            ),
          ),
        ];
        final testCompleter = Completer<HookTestResultView>();
        fake.onTestHook = ({id, hook, event}) => testCompleter.future;

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          unawaited(govBloc.close());
          unawaited(connBloc.close());
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => HooksStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Open HookEditorDialog.
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // 1. Start an in-flight test.
        await tester.tap(find.byKey(const Key('hooks.editor.test')));
        await tester.pump();
        expect(
          find.byKey(const Key('hooks.editor.testingBanner')),
          findsOneWidget,
        );

        // Focusing command field and moving selection without editing text
        // must NOT cancel the in-flight dry-run test.
        final commandFieldFinder = find.byKey(
          const Key('hooks.editor.command'),
        );
        await tester.ensureVisible(commandFieldFinder);
        await tester.pump();
        final commandEditableFinder = find.descendant(
          of: commandFieldFinder,
          matching: find.byType(EditableText),
        );
        await tester.tap(commandFieldFinder);
        await tester.pump();
        final commandEditable = tester.widget<EditableText>(
          commandEditableFinder,
        );
        expect(commandEditable.focusNode.hasFocus, isTrue);
        commandEditable.controller.selection = const TextSelection.collapsed(
          offset: 2,
        );
        await tester.pump();
        expect(
          find.byKey(const Key('hooks.editor.testingBanner')),
          findsOneWidget,
        );

        // Complete the in-flight test and verify result renders.
        testCompleter.complete(
          const HookTestResultView(
            ok: false,
            hookId: 'hook-focus',
            hookName: 'Hook Focus',
            event: 'plan.completed',
            cwd: '/workspace/superagent-core',
            status: 'failed',
            exitCode: 1,
            durationMs: 42,
            timedOut: false,
            stderr: 'lint error on line 12\n',
            error: 'exited with code 1',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('hooks.editor.testResult')),
          findsOneWidget,
        );

        // 2. Focusing/clicking/moving cursor or selecting text in command or
        // name fields without changing text must keep testResult visible.
        await tester.ensureVisible(commandFieldFinder);
        await tester.pumpAndSettle();
        await tester.tap(commandFieldFinder);
        await tester.pumpAndSettle();
        expect(
          tester.widget<EditableText>(commandEditableFinder).focusNode.hasFocus,
          isTrue,
        );
        commandEditable.controller.selection = const TextSelection(
          baseOffset: 0,
          extentOffset: 9,
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('hooks.editor.testResult')),
          findsOneWidget,
        );

        final nameFieldFinder = find.byKey(const Key('hooks.editor.name'));
        await tester.ensureVisible(nameFieldFinder);
        await tester.pumpAndSettle();
        await tester.tap(nameFieldFinder);
        await tester.pumpAndSettle();
        final nameEditableFinder = find.descendant(
          of: nameFieldFinder,
          matching: find.byType(EditableText),
        );
        expect(
          tester.widget<EditableText>(nameEditableFinder).focusNode.hasFocus,
          isTrue,
        );
        expect(
          find.byKey(const Key('hooks.editor.testResult')),
          findsOneWidget,
        );

        // 3. Actually changing the command text clears the stale test result.
        await tester.ensureVisible(commandFieldFinder);
        await tester.pumpAndSettle();
        await tester.enterText(commandFieldFinder, './scripts/check.sh --fix');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.testResult')), findsNothing);
      },
    );

    testWidgets('HooksStage hides card test button for non-admin users', (
      tester,
    ) async {
      final fake = FakeTransport(
        user: const HubUser(login: 'bob', admin: false),
      );
      fake.currentHooks = const [
        HookConfigView(
          id: 'hook-nonadmin',
          name: 'Hook NonAdmin',
          enabled: true,
          scope: 'global',
          on: ['plan.completed'],
          action: HookCommandActionView(command: 'echo hi'),
        ),
      ];

      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      final scroll = ScrollController();

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        scroll.dispose();
        unawaited(govBloc.close());
        unawaited(connBloc.close());
      });

      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: ActionToastHost(
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: connBloc),
                  BlocProvider.value(value: govBloc),
                ],
                child: Scaffold(
                  body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (_, conn) =>
                        BlocBuilder<GovernanceBloc, GovernanceState>(
                          builder: (_, gov) => HooksStage(
                            conn: conn,
                            gov: gov,
                            scrollController: scroll,
                          ),
                        ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'member-token',
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.hooks.card.hook-nonadmin')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.hooks.card.hook-nonadmin.test')),
        findsNothing,
      );
    });

    test('GovernanceBloc handles disconnect error, monotonic test sequencing, and clears stale test results on save/delete', () async {
      expect(
        SuperAgentClient.hookTestRequestTimeout,
        greaterThanOrEqualTo(const Duration(seconds: 40)),
      );

      final fake = FakeTransport();
      fake.currentHooks = const [
        HookConfigView(
          id: 'hook-1',
          name: 'Hook 1',
          enabled: true,
          scope: 'global',
          on: ['plan.completed'],
          action: HookCommandActionView(command: 'echo 1'),
        ),
        HookConfigView(
          id: 'hook-2',
          name: 'Hook 2',
          enabled: true,
          scope: 'global',
          on: ['plan.completed'],
          action: HookCommandActionView(command: 'echo 2'),
        ),
      ];

      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final govBloc = GovernanceBloc(connection: connBloc)
        ..add(const GovernanceSlicesActivated({GovernanceSlice.hooks}));
      addTearDown(() {
        unawaited(govBloc.close());
        unawaited(connBloc.close());
      });

      // 1. Disconnected (_client == null) emits explicit error instead of silent no-op.
      govBloc.add(const GovernanceHookTested(id: 'hook-1'));
      final disconnectedState = await govBloc.stream.firstWhere(
        (s) => s.lastHookTestResult != null,
      );
      expect(disconnectedState.lastHookTestResult!.ok, isFalse);
      expect(disconnectedState.lastHookTestResult!.error, contains('未连接到 Hub'));
      await expectLater(
        () => govBloc.testHookDraft(id: 'hook-1'),
        throwsA(isA<SuperAgentApiException>()),
      );

      // Connect and verify overlapping GovernanceHookTested respects monotonic _hookTestSeq.
      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'admin-token',
        ),
      );
      await govBloc.stream.firstWhere((s) => s.hooks.length == 2);

      final firstCompleter = Completer<HookTestResultView>();
      final secondCompleter = Completer<HookTestResultView>();
      var callCount = 0;
      fake.onTestHook = ({id, hook, event}) {
        callCount++;
        return callCount == 1 ? firstCompleter.future : secondCompleter.future;
      };

      govBloc.add(const GovernanceHookTested(id: 'hook-1'));
      await govBloc.stream.firstWhere((s) => s.testingHookId == 'hook-1');

      govBloc.add(const GovernanceHookTested(id: 'hook-2'));
      await govBloc.stream.firstWhere((s) => s.testingHookId == 'hook-2');

      // Completing the older first request must NOT clear testingHookId or overwrite result.
      firstCompleter.complete(
        const HookTestResultView(
          ok: true,
          hookId: 'hook-1',
          hookName: 'Hook 1',
          event: 'plan.completed',
          cwd: '/tmp',
          status: 'succeeded',
          exitCode: 0,
          durationMs: 10,
          timedOut: false,
          stdout: 'stale-1',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(govBloc.state.testingHookId, 'hook-2');
      expect(govBloc.state.lastHookTestResult, isNull);

      // Completing the newer second request updates lastHookTestResult.
      secondCompleter.complete(
        const HookTestResultView(
          ok: true,
          hookId: 'hook-2',
          hookName: 'Hook 2',
          event: 'plan.completed',
          cwd: '/tmp',
          status: 'succeeded',
          exitCode: 0,
          durationMs: 12,
          timedOut: false,
          stdout: 'fresh-2',
        ),
      );
      final settled = await govBloc.stream.firstWhere(
        (s) => s.testingHookId == null && s.lastHookTestResult != null,
      );
      expect(settled.lastHookTestResult!.hookId, 'hook-2');
      expect(settled.lastHookTestResult!.stdout, 'fresh-2');

      // Saving a hook clears lastHookTestResult.
      govBloc.add(
        GovernanceHookSaved(
          hook: fake.currentHooks.first.copyWith(name: 'Hook 1 Updated'),
        ),
      );
      final afterSave = await govBloc.stream.firstWhere(
        (s) => s.lastSaveAction == 'hook.save' && !s.isSaving,
      );
      expect(afterSave.lastHookTestResult, isNull);

      // Re-populate test result and verify deleting a hook clears lastHookTestResult.
      fake.onTestHook = ({id, hook, event}) async => const HookTestResultView(
        ok: true,
        hookId: 'hook-2',
        hookName: 'Hook 2',
        event: 'plan.completed',
        cwd: '/tmp',
        status: 'succeeded',
        exitCode: 0,
        durationMs: 5,
        timedOut: false,
      );
      govBloc.add(const GovernanceHookTested(id: 'hook-2'));
      await govBloc.stream.firstWhere((s) => s.lastHookTestResult != null);

      govBloc.add(const GovernanceHookDeleted('hook-2'));
      final afterDelete = await govBloc.stream.firstWhere(
        (s) => s.lastSaveAction == 'hook.delete' && !s.isSaving,
      );
      expect(afterDelete.lastHookTestResult, isNull);
    });
  });
}

class _RecordingAcceptTransport extends FakeTransport {
  final void Function({
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  })
  onAccept;

  _RecordingAcceptTransport({required this.onAccept});

  @override
  Future<PlanDetailView> acceptPlan(
    Object planRef, {
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) async {
    onAccept(
      skipHookIds: skipHookIds,
      approvedPlanHookIds: approvedPlanHookIds,
    );
    return super.acceptPlan(
      planRef,
      skipHookIds: skipHookIds,
      approvedPlanHookIds: approvedPlanHookIds,
    );
  }
}
