import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_accept_hooks_dialog.dart';
import 'package:superagent_gui/features/plans/ui/plan_detail_view.dart';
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
            home: FTheme(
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
              home: FTheme(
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
            home: FTheme(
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
            home: FTheme(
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
            home: FTheme(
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
            home: FTheme(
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
            home: FTheme(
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
            home: FTheme(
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
            home: FTheme(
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
            home: FTheme(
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

        final agentCheckbox = tester.widget<FCheckbox>(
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
