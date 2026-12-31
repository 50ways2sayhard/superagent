import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/shared/main_session_activation_form.dart';
import 'package:superagent_gui/features/governance/ui/stages/main_session_stage.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';

import 'support/fake_transport.dart';

void main() {
  group('Workbench Readiness Checklist & In-App Activation', () {
    Future<({ConnectionBloc bloc, ShellLayoutCubit layout})> pumpConnectedApp(
      WidgetTester tester,
      FakeTransport fake,
    ) async {
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final layout = ShellLayoutCubit();

      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layout.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layout),
      );
      await tester.pumpAndSettle();

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'test-token',
        ),
      );
      await tester.pumpAndSettle();
      return (bloc: bloc, layout: layout);
    }

    testWidgets(
      'fresh degraded admin workspace shows 3-step checklist, inline activation, direct sidebar project button, and restores welcome once ready',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [],
          initialProfiles: const [],
        );
        fake.currentHealth = const HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'degraded',
          degradedReasons: ['no_api_key'],
        );
        fake.mainSessionConfigurable = false;
        fake.currentRuntimeProbes = const [
          RuntimeProbeView(
            agent: 'claude_code',
            bin: 'claude',
            available: true,
            version: '1.2.3',
          ),
          RuntimeProbeView(agent: 'codex', bin: 'codex', available: false),
        ];

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        expect(bloc.state.isMainSessionDegraded, isTrue);

        // Checklist replaces generic RouterWelcomeHeader.
        expect(
          find.byKey(const Key('shell.readinessChecklist')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.routerWelcome')), findsNothing);
        expect(find.text('完成工作区初始化'), findsOneWidget);
        expect(find.text('已完成 0 / 3'), findsOneWidget);

        // Step 1 inline activation form is expanded by default for admins.
        expect(
          find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
          findsOneWidget,
        );

        // Project scope selector lives in the top shell header (sidebar no longer duplicates it).
        expect(
          find.byKey(const Key('shell.header.projectScopeSelector')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.sidebar.projectSwitcher')),
          findsNothing,
        );

        // Step 1: Submit API key inline to hot-activate main session.
        await tester.enterText(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
          'sk-ant-test-secret-key-999',
        );
        await tester.tap(
          find.byKey(const Key('shell.readiness.modelForm.activateButton')),
        );
        await tester.pumpAndSettle();

        expect(
          fake.calls.any(
            (c) => c.startsWith('main-session/activate:anthropic/'),
          ),
          isTrue,
        );
        expect(fake.lastActivateMainSessionPayload?['hasApiKey'], isTrue);
        expect(bloc.state.isMainSessionDegraded, isFalse);
        expect(
          find.byKey(const Key('shell.mainSessionDegradedBanner')),
          findsNothing,
        );
        expect(find.text('已完成 1 / 3'), findsOneWidget);

        // Step 2: Clicking 新建项目 in checklist navigates to NavSection.projects.
        await tester.tap(
          find.byKey(const Key('shell.readiness.step.projects.action')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.projects);

        // On the projects target page itself, WorkspaceReadinessBanner stays hidden.
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // Simulate adding a project via governance refresh.
        fake.currentProjects = const [
          ProjectView(
            id: 'proj-1',
            name: 'acme/app',
            kind: 'local',
            path: '/tmp/acme-app',
          ),
        ];
        layout.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();

        // Step 3: Clicking 检测执行器 opens NavSection.executors with one-click creation.
        await tester.tap(
          find.byKey(const Key('shell.readiness.step.executors.action')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.executors);
        expect(
          find.byKey(const Key('shell.executors.quickCreate.claude_code')),
          findsOneWidget,
        );

        // One-click create claude_code executor profile.
        await tester.tap(
          find.byKey(const Key('shell.executors.quickCreate.claude_code')),
        );
        await tester.pumpAndSettle();
        expect(
          fake.currentProfiles.any((p) => p.agent == 'claude_code'),
          isTrue,
        );

        // Trigger refresh so projects + profiles are both loaded in GovernanceBloc.
        bloc.add(const ConnectionRefreshed());
        await tester.pumpAndSettle();

        // Banner clears automatically once projects & executors are configured.
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // Returning to workbench restores editorial greeting + project-scoped starter pills.
        layout.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.readinessChecklist')), findsNothing);
        expect(find.byKey(const Key('shell.routerWelcome')), findsOneWidget);
        expect(find.text('今天想让团队推进什么？'), findsOneWidget);
        expect(find.text('在 acme/app 中推进任务'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.header.projectScopeSelector')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.sidebar.projectSwitcher')),
          findsNothing,
        );
      },
    );

    testWidgets('activation errors redact raw API key from UI error state', (
      tester,
    ) async {
      const secretKey = 'sk-ant-do-not-leak-12345';
      final fake = FakeTransport(
        user: const HubUser(login: 'alice', admin: true),
        initialTickets: const [],
        initialProjects: const [],
        initialProfiles: const [],
      );
      fake.currentHealth = const HubBuildInfo(
        commit: 'abcdef1',
        mainSessionStatus: 'degraded',
        degradedReasons: ['no_api_key'],
      );
      fake.activateMainSessionError = Exception(
        'Invalid key: $secretKey rejected',
      );

      await pumpConnectedApp(tester, fake);

      await tester.enterText(
        find.descendant(
          of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
          matching: find.byType(EditableText),
        ),
        secretKey,
      );
      await tester.tap(
        find.byKey(const Key('shell.readiness.modelForm.activateButton')),
      );
      await tester.pumpAndSettle();

      final errorFinder = find.byKey(
        const Key('shell.readiness.modelForm.activateError'),
      );
      expect(errorFinder, findsOneWidget);
      final errorText = tester.widget<Text>(errorFinder).data ?? '';
      expect(errorText, isNot(contains(secretKey)));
      expect(errorText, contains('[REDACTED]'));
    });

    testWidgets(
      'WorkspaceReadinessBanner can be dismissed on non-workbench views',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [],
          initialProfiles: const [],
        );

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        expect(bloc.state.isConnected, isTrue);

        // Hidden on workbench (checklist is shown instead).
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // Shown on work view.
        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );

        // Dismissible.
        await tester.tap(
          find.byKey(const Key('shell.workspaceReadinessBanner.dismiss')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'non-admin users see read-only readiness status without admin mutation controls',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialTickets: const [],
          initialProjects: const [],
          initialProfiles: const [],
        );
        fake.currentHealth = const HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'degraded',
          degradedReasons: ['no_api_key'],
        );

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        expect(bloc.state.user?.admin, isFalse);

        // Checklist is visible with read-only badges, no inline activation form.
        expect(
          find.byKey(const Key('shell.readinessChecklist')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.readiness.step.projects.action')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.readiness.step.executors.action')),
          findsNothing,
        );
        expect(find.text('待管理员配置'), findsNWidgets(3));

        // Sidebar does not surface an admin create button for projects.
        expect(
          find.byKey(const Key('shell.sidebar.directAddProjectButton')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.projectScopeSelector')),
          findsOneWidget,
        );

        // While main session is degraded, non-workbench view shows only
        // MainSessionDegradedBanner and suppresses WorkspaceReadinessBanner.
        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mainSessionDegradedBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // Once main session becomes active, non-workbench banner appears
        // without the admin action button for read-only users.
        fake.currentHealth = const HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'active',
          degradedReasons: [],
        );
        fake.hubChangesController.add(
          const HubChangeEvent(kind: 'main_session'),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner.action')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'remote hub.changed main_session event refreshes health and clears degraded state on other clients',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialTickets: const [],
          initialProjects: const [
            ProjectView(
              id: 'proj-1',
              name: 'acme/app',
              kind: 'local',
              path: '/tmp/acme-app',
            ),
          ],
          initialProfiles: const [
            FleetProfileView(
              nodeId: 'local',
              id: 'claude-local',
              agent: 'claude_code',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              satisfies: ['coder.high'],
              approved: true,
              probeOk: true,
            ),
          ],
        );
        fake.currentHealth = const HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'degraded',
          degradedReasons: ['no_api_key'],
        );

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        expect(bloc.state.isMainSessionDegraded, isTrue);
        expect(
          find.byKey(const Key('shell.readinessChecklist')),
          findsOneWidget,
        );

        // Simulate another admin client activating the main session on the Hub
        // and the Hub broadcasting hub.changed { kind: 'main_session' }.
        fake.currentHealth = const HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'active',
          degradedReasons: [],
        );
        fake.hubChangesController.add(
          const HubChangeEvent(kind: 'main_session'),
        );
        await tester.pumpAndSettle();

        expect(bloc.state.isMainSessionDegraded, isFalse);
        expect(
          find.byKey(const Key('shell.mainSessionDegradedBanner')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.routerWelcome')), findsOneWidget);
      },
    );

    test('main session activation emits main_session.activate scoping fields and increments saveErrorNonce on failure', () async {
      final fake = _FailingSyncFakeTransport(
        user: const HubUser(login: 'alice', admin: true),
      );
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      addTearDown(() async {
        await govBloc.close();
        await connBloc.close();
      });

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'test-token',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1) Leave stale integration.* scoping state from an earlier failure.
      govBloc.add(const GovernanceIntegrationsSynced(id: 'mcp-1'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.lastSaveAction, 'integration.sync');
      expect(govBloc.state.lastSaveTargetId, 'mcp-1');
      expect(govBloc.state.saveErrorNonce, 1);
      expect(govBloc.state.saveError, isNotNull);

      // 2) Activation failure must overwrite scoping and increment saveErrorNonce.
      fake.activateMainSessionError = Exception('invalid credentials');
      govBloc.add(
        const GovernanceMainSessionActivated(
          provider: 'anthropic',
          modelId: 'claude-sonnet-4-5',
          apiKey: 'sk-ant-test-secret-key',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.saveError, isNotNull);
      expect(govBloc.state.saveErrorNonce, 2);
      expect(govBloc.state.lastSaveAction, 'main_session.activate');
      expect(govBloc.state.lastSaveTargetId, isNull);

      // 3) Re-dirty scoping with another integration failure, then succeed on activation.
      govBloc.add(const GovernanceIntegrationsSynced(id: 'mcp-2'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(govBloc.state.lastSaveAction, 'integration.sync');
      expect(govBloc.state.lastSaveTargetId, 'mcp-2');
      expect(govBloc.state.saveErrorNonce, 3);

      fake.activateMainSessionError = null;
      govBloc.add(
        const GovernanceMainSessionActivated(
          provider: 'anthropic',
          modelId: 'claude-sonnet-4-5',
          apiKey: 'sk-ant-test-secret-key',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.saveError, isNull);
      expect(govBloc.state.saveSuccessNonce, 1);
      expect(govBloc.state.lastSaveAction, 'main_session.activate');
      expect(govBloc.state.lastSaveTargetId, isNull);
    });

    test('offline _client == null emits scoped saveError and increments saveErrorNonce for main session activation and model save', () async {
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) =>
            FakeTransport(user: const HubUser(login: 'alice', admin: true)),
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      addTearDown(() async {
        await govBloc.close();
        await connBloc.close();
      });

      expect(connBloc.state.isConnected, isFalse);

      // 1) Offline activation must not silently return.
      const rawKey = 'sk-ant-offline-secret-1234';
      govBloc.add(
        const GovernanceMainSessionActivated(
          provider: 'anthropic',
          modelId: 'claude-sonnet-4-5',
          apiKey: rawKey,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.isSaving, isFalse);
      expect(govBloc.state.saveError, isNotNull);
      expect(govBloc.state.saveError, isNotEmpty);
      expect(govBloc.state.saveError, isNot(contains(rawKey)));
      expect(govBloc.state.saveErrorNonce, 1);
      expect(govBloc.state.lastSaveAction, 'main_session.activate');
      expect(govBloc.state.lastSaveTargetId, isNull);

      // 2) Offline model save must also emit scoped error and increment nonce.
      govBloc.add(
        const GovernanceMainSessionModelSaved(
          MainSessionModelView(provider: 'openai', modelId: 'gpt-5'),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.isSaving, isFalse);
      expect(govBloc.state.saveError, isNotNull);
      expect(govBloc.state.saveError, isNotEmpty);
      expect(govBloc.state.saveErrorNonce, 2);
      expect(govBloc.state.lastSaveAction, 'main_session.save');
      expect(govBloc.state.lastSaveTargetId, isNull);
    });

    testWidgets(
      'MainSessionActivationForm ignores unrelated saveSuccessNonce/saveError, survives stale saveError rebuild on retry, and keeps API key on offline submit',
      (tester) async {
        final fake = _ControllableMainSessionTransport(
          user: const HubUser(login: 'alice', admin: true),
          mainSessionConfigurable: false,
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final rebuildTick = ValueNotifier<int>(0);
        addTearDown(() async {
          rebuildTick.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await connBloc.stream.firstWhere((s) => s.isConnected);
        await govBloc.stream.firstWhere((s) => s.hasLoaded);

        var activatedCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: Scaffold(
                  body: BlocProvider<GovernanceBloc>.value(
                    value: govBloc,
                    child: ValueListenableBuilder<int>(
                      valueListenable: rebuildTick,
                      builder: (_, _, _) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (context, gov) => SingleChildScrollView(
                              child: MainSessionActivationForm(
                                gov: gov,
                                keyPrefix: 'shell.readiness.modelForm',
                                onActivated: () => activatedCount += 1,
                              ),
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Unrelated governance error (cron.run) must not render in form.
        fake.runCronJobError = Exception('cron boom');
        govBloc.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pumpAndSettle();
        expect(govBloc.state.lastSaveAction, 'cron.run');
        expect(
          find.byKey(const Key('shell.readiness.modelForm.activateError')),
          findsNothing,
        );

        // 2) Start activation and hold it in flight.
        const apiKey = 'sk-ant-keep-me-intact-42';
        await tester.enterText(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
          apiKey,
        );
        final firstAttempt =
            Completer<
              ({
                MainSessionModelView? model,
                bool configurable,
                ModelCatalogView? models,
              })
            >();
        fake.pendingActivate = firstAttempt;
        await tester.tap(
          find.byKey(const Key('shell.readiness.modelForm.activateButton')),
        );
        await tester.pump();

        // While awaiting activation, unrelated saveSuccessNonce and
        // saveErrorNonce updates must not clear API key, fire onActivated, or
        // leak errors.
        fake.runCronJobError = null;
        govBloc.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(activatedCount, 0);
        expect(find.text('主会话模型已启用'), findsNothing);

        fake.runCronJobError = Exception('cron boom 2');
        govBloc.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(
          find.byKey(const Key('shell.readiness.modelForm.activateError')),
          findsNothing,
        );
        final editableDuringInFlight = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(editableDuringInFlight.controller.text, apiKey);

        // 3) First attempt fails -> scoped error renders, API key preserved.
        firstAttempt.completeError(Exception('invalid credentials'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.readiness.modelForm.activateError')),
          findsOneWidget,
        );
        expect(activatedCount, 0);

        // 4) Retry activation while stale saveError is still on state, and
        // force an unrelated widget rebuild immediately after tap (before
        // GovernanceBloc emits isSaving: true, clearSaveError: true).
        final retryAttempt =
            Completer<
              ({
                MainSessionModelView? model,
                bool configurable,
                ModelCatalogView? models,
              })
            >();
        fake.pendingActivate = retryAttempt;
        await tester.tap(
          find.byKey(const Key('shell.readiness.modelForm.activateButton')),
        );
        rebuildTick.value += 1;
        await tester.pump();

        retryAttempt.complete((
          model: const MainSessionModelView(
            provider: 'anthropic',
            modelId: 'claude-sonnet-4-5',
          ),
          configurable: true,
          models: null,
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Retry success must still clear API key, show toast, and invoke onActivated.
        expect(activatedCount, 1);
        expect(find.text('主会话模型已启用'), findsOneWidget);
        final editableAfterRetry = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(editableAfterRetry.controller.text, isEmpty);

        // 5) Offline submit (_client == null) renders offline error, unlocks
        // form, and preserves entered API key.
        final offlineConn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(user: const HubUser(login: 'alice', admin: true)),
        );
        final offlineGov = GovernanceBloc(connection: offlineConn);
        addTearDown(() async {
          await offlineGov.close();
          await offlineConn.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: BlocProvider<GovernanceBloc>.value(
                  value: offlineGov,
                  child: BlocBuilder<GovernanceBloc, GovernanceState>(
                    builder: (context, gov) => SingleChildScrollView(
                      child: MainSessionActivationForm(
                        gov: gov,
                        keyPrefix: 'shell.readiness.modelForm',
                        onActivated: () => activatedCount += 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.enterText(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
          apiKey,
        );
        await tester.tap(
          find.byKey(const Key('shell.readiness.modelForm.activateButton')),
        );
        await tester.pumpAndSettle();

        final errorFinder = find.byKey(
          const Key('shell.readiness.modelForm.activateError'),
        );
        expect(errorFinder, findsOneWidget);
        expect(tester.widget<Text>(errorFinder).data, contains('未连接到 Hub'));
        expect(find.text('保存并启用主会话'), findsOneWidget);
        expect(find.text('正在启用…'), findsNothing);
        expect(activatedCount, 1);
        final editableAfterOffline = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(editableAfterOffline.controller.text, apiKey);
      },
    );

    testWidgets(
      'MainSessionSection ignores unrelated saveSuccessNonce/saveErrorNonce while awaiting save and survives stale saveError rebuild on retry',
      (tester) async {
        final fake = _ControllableMainSessionTransport(
          user: const HubUser(login: 'alice', admin: true),
          mainSessionConfigurable: true,
          initialMainSessionModel: const MainSessionModelView(
            provider: 'anthropic',
            modelId: 'claude-sonnet-4-5',
          ),
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final rebuildTick = ValueNotifier<int>(0);
        addTearDown(() async {
          rebuildTick.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await connBloc.stream.firstWhere((s) => s.isConnected);
        await govBloc.stream.firstWhere((s) => s.hasLoaded);

        const adminConn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          user: HubUser(login: 'alice', admin: true),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: Scaffold(
                  body: BlocProvider<GovernanceBloc>.value(
                    value: govBloc,
                    child: ValueListenableBuilder<int>(
                      valueListenable: rebuildTick,
                      builder: (_, _, _) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (context, gov) => SingleChildScrollView(
                              child: MainSessionSection(
                                conn: adminConn,
                                gov: gov,
                              ),
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Unrelated error must not render in MainSessionSection.
        fake.runCronJobError = Exception('cron failed');
        govBloc.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mainSession.formError')),
          findsNothing,
        );

        // Change thinking level so _hasChanges is true and Save button is enabled.
        await tester.tap(
          find.byKey(const Key('shell.mainSession.thinkingSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('高 (high)').last);
        await tester.pumpAndSettle();

        // 2) Start main_session.save and hold it in flight.
        final firstSave =
            Completer<({MainSessionModelView? model, bool configurable})>();
        fake.pendingSaveModel = firstSave;
        await tester.tap(find.byKey(const Key('shell.mainSession.saveButton')));
        await tester.pump();

        // While _awaitingSave is true, unrelated saveSuccessNonce and
        // saveErrorNonce updates must be ignored.
        fake.runCronJobError = null;
        govBloc.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(find.text('主会话模型已更新并生效'), findsNothing);

        fake.runCronJobError = Exception('unrelated cron error');
        govBloc.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(
          find.byKey(const Key('shell.mainSession.formError')),
          findsNothing,
        );

        // 3) First save fails -> scoped error renders.
        firstSave.completeError(Exception('hub rejected model'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mainSession.formError')),
          findsOneWidget,
        );
        expect(find.textContaining('hub rejected model'), findsOneWidget);

        // 4) Retry while stale saveError is still present, force an unrelated
        // rebuild immediately after tap, then complete retry with success.
        final retrySave =
            Completer<({MainSessionModelView? model, bool configurable})>();
        fake.pendingSaveModel = retrySave;
        await tester.tap(find.byKey(const Key('shell.mainSession.saveButton')));
        rebuildTick.value += 1;
        await tester.pump();

        retrySave.complete((
          model: const MainSessionModelView(
            provider: 'anthropic',
            modelId: 'claude-sonnet-4-5',
            thinkingLevel: 'high',
          ),
          configurable: true,
        ));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.text('主会话模型已更新并生效'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mainSession.formError')),
          findsNothing,
        );
        final currentModelText = tester
            .widget<Text>(
              find.byKey(const Key('shell.mainSession.currentModel')),
            )
            .data;
        expect(currentModelText, contains('claude-sonnet-4-5'));
        expect(currentModelText, contains('高'));

        // Drain ActionToastHost and FTappable timers before teardown.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'MainSessionSection renders degradedWarning with reasons even when mainSessionConfigurable and mainSessionModel are truthy',
      (tester) async {
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(user: const HubUser(login: 'alice', admin: true)),
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        addTearDown(() async {
          await govBloc.close();
          await connBloc.close();
        });

        const degradedConn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          user: HubUser(login: 'alice', admin: true),
          hubBuild: HubBuildInfo(
            commit: 'abcdef1',
            mainSessionStatus: 'degraded',
            degradedReasons: ['restore_failed'],
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: MultiBlocProvider(
                  providers: [
                    BlocProvider<ConnectionBloc>.value(value: connBloc),
                    BlocProvider<GovernanceBloc>.value(value: govBloc),
                  ],
                  child: const SingleChildScrollView(
                    child: MainSessionSection(
                      conn: degradedConn,
                      gov: GovernanceState(
                        mainSessionConfigurable: true,
                        mainSessionModel: MainSessionModelView(
                          provider: 'anthropic',
                          modelId: 'claude-sonnet-4-5',
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mainSession.degradedWarning')),
          findsOneWidget,
        );
        expect(find.textContaining('restore_failed'), findsNothing);
        expect(
          find.textContaining(degradedReasonCopy('restore_failed')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.mainSession.card')), findsOneWidget);
      },
    );

    testWidgets(
      'MainSessionDegradedBanner and MainSessionSection map known and unknown degradedReasons to plain Chinese without raw snake_case tokens',
      (tester) async {
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(user: const HubUser(login: 'alice', admin: true)),
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() async {
          await layoutCubit.close();
          await govBloc.close();
          await connBloc.close();
        });

        for (final code in const [
          'main_session_not_configured',
          'main_session_activation_failed',
          'restore_failed',
        ]) {
          final degradedConn = HubConnectionState(
            phase: HubConnectionPhase.connected,
            user: const HubUser(login: 'alice', admin: true),
            hubBuild: HubBuildInfo(
              commit: 'abcdef1',
              mainSessionStatus: 'degraded',
              degradedReasons: [code],
            ),
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: MultiBlocProvider(
                    providers: [
                      BlocProvider<ConnectionBloc>.value(value: connBloc),
                      BlocProvider<GovernanceBloc>.value(value: govBloc),
                      BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
                    ],
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          MainSessionDegradedBanner(conn: degradedConn),
                          MainSessionSection(
                            conn: degradedConn,
                            gov: const GovernanceState(
                              mainSessionConfigurable: false,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final expectedCopy = degradedReasonCopy(code);
          expect(find.textContaining(code), findsNothing);
          expect(find.textContaining('main_session'), findsNothing);
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.mainSessionDegradedBanner')),
              matching: find.textContaining(expectedCopy),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.mainSession.degradedWarning')),
              matching: find.textContaining(expectedCopy),
            ),
            findsOneWidget,
          );
        }
      },
    );

    testWidgets(
      'WorkspaceReadinessBanner hides on NavSection.projects, NavSection.executors, NavSection.mainSession, and while MainSessionDegradedBanner is active',
      (tester) async {
        // 1) Missing projects + degraded main session:
        //    - NavSection.work shows only MainSessionDegradedBanner (no stacking)
        //    - NavSection.mainSession hides both banners
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [],
          initialProfiles: const [],
        );
        fake.currentHealth = const HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'degraded',
          degradedReasons: ['no_api_key'],
        );

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);

        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mainSessionDegradedBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // Navigating to NavSection.mainSession suppresses MainSessionDegradedBanner
        // (and WorkspaceReadinessBanner stays hidden).
        layout.selectSection(NavSection.mainSession);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mainSessionDegradedBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // 2) Once main session is active, missing projects shows banner on
        //    NavSection.work; clicking CTA navigates to NavSection.projects and hides it.
        fake.currentHealth = const HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'active',
          degradedReasons: [],
        );
        fake.hubChangesController.add(
          const HubChangeEvent(kind: 'main_session'),
        );
        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(bloc.state.isMainSessionDegraded, isFalse);
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.workspaceReadinessBanner.action')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.projects);
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // 3) Once a project exists but executors are still missing, banner shows
        //    on NavSection.work and hides after navigating to NavSection.executors.
        fake.currentProjects = const [
          ProjectView(
            id: 'proj-1',
            name: 'acme/app',
            kind: 'local',
            path: '/tmp/acme-app',
          ),
        ];
        bloc.add(const ConnectionRefreshed());
        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.workspaceReadinessBanner.action')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.executors);
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'WorkspaceReadinessBanner stays hidden whenever any global shell banner is visible',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [],
          initialProfiles: const [],
        );

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();

        // Baseline: no global banner active -> WorkspaceReadinessBanner visible.
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );

        // 1) Pause banner suppresses WorkspaceReadinessBanner.
        bloc.add(const ConnectionPauseToggled());
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.pauseBanner')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        // Resuming restores WorkspaceReadinessBanner.
        bloc.add(const ConnectionPauseToggled());
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.pauseBanner')), findsNothing);
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );

        // 2) RealtimeDegradedBanner suppresses WorkspaceReadinessBanner.
        fake.shouldFailWebSocketConnect = true;
        fake.setWebSocketState(WebSocketConnectionState.degraded);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.realtimeDegradedBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        fake.shouldFailWebSocketConnect = false;
        fake.setWebSocketState(WebSocketConnectionState.connected);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );

        // 3) ErrorNotificationBanner suppresses WorkspaceReadinessBanner.
        bloc.add(const ConnectionErrorReported('临时请求失败'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.errorBanner')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsNothing,
        );

        bloc.add(const ConnectionErrorCleared());
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RouterWelcomeHeader probes runtimes for admins and gates executorsReady when configured CLIs are unauthenticated',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [
            ProjectView(
              id: 'proj-1',
              name: 'acme/app',
              kind: 'local',
              path: '/tmp/acme-app',
            ),
          ],
          initialProfiles: const [
            FleetProfileView(
              nodeId: 'local',
              id: 'codex-local',
              agent: 'codex',
              providerKind: 'approved_saas',
              providerName: 'openai',
              satisfies: ['coder.high'],
              approved: true,
              probeOk: true,
            ),
          ],
        );
        fake.currentRuntimeProbes = const [
          RuntimeProbeView(
            agent: 'codex',
            bin: 'codex',
            available: true,
            version: '0.42.0',
            authStatus: 'unauthenticated',
            authDetail: 'Not logged in',
          ),
        ];

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        expect(fake.calls, contains('runtimes/probe'));

        // Even though a profile exists, unauthenticated CLI keeps checklist open.
        expect(
          find.byKey(const Key('shell.readinessChecklist')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.routerWelcome')), findsNothing);
        expect(find.text('已完成 2 / 3'), findsOneWidget);
        expect(find.textContaining('尚无已登录的本机 CLI'), findsOneWidget);
        expect(find.text('去登录 CLI'), findsOneWidget);

        // Once CLI is authenticated and re-probed, welcome header restores.
        fake.currentRuntimeProbes = const [
          RuntimeProbeView(
            agent: 'codex',
            bin: 'codex',
            available: true,
            version: '0.42.0',
            authStatus: 'authenticated',
          ),
        ];
        await tester.tap(
          find.byKey(const Key('shell.readiness.step.executors.action')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.executors);
        await tester.tap(find.byKey(const Key('shell.executors.probeButton')));
        await tester.pumpAndSettle();

        layout.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.readinessChecklist')), findsNothing);
        expect(find.byKey(const Key('shell.routerWelcome')), findsOneWidget);
      },
    );

    testWidgets(
      'RouterWelcomeHeader falls back to profiles.isNotEmpty for non-admin sessions without probing runtimes',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialTickets: const [],
          initialProjects: const [
            ProjectView(
              id: 'proj-1',
              name: 'acme/app',
              kind: 'local',
              path: '/tmp/acme-app',
            ),
          ],
          initialProfiles: const [
            FleetProfileView(
              nodeId: 'local',
              id: 'claude-local',
              agent: 'claude_code',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              satisfies: ['coder.high'],
              approved: true,
              probeOk: true,
            ),
          ],
        );

        await pumpConnectedApp(tester, fake);
        expect(fake.calls, isNot(contains('runtimes/probe')));
        expect(find.byKey(const Key('shell.readinessChecklist')), findsNothing);
        expect(find.byKey(const Key('shell.routerWelcome')), findsOneWidget);
      },
    );

    testWidgets(
      'RouterWelcomeHeader and WorkspaceReadinessBanner scope auth checks to configured profiles (prevents false ready)',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [
            ProjectView(
              id: 'proj-1',
              name: 'acme/app',
              kind: 'local',
              path: '/tmp/acme-app',
            ),
          ],
          initialProfiles: const [
            FleetProfileView(
              nodeId: 'local',
              id: 'codex-local',
              agent: 'codex',
              providerKind: 'approved_saas',
              providerName: 'openai',
              satisfies: ['coder.high'],
              approved: true,
              probeOk: true,
            ),
          ],
        );
        // Unconfigured `pi` is authenticated, while configured `codex` is unauthenticated.
        fake.currentRuntimeProbes = const [
          RuntimeProbeView(
            agent: 'pi',
            bin: 'pi',
            available: true,
            version: '0.9.5',
            authStatus: 'authenticated',
          ),
          RuntimeProbeView(
            agent: 'codex',
            bin: 'codex',
            available: true,
            version: '0.42.0',
            authStatus: 'unauthenticated',
            authDetail: 'Not logged in',
          ),
        ];

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        expect(bloc.state.isConnected, isTrue);

        // Must NOT evaluate as ready just because unconfigured `pi` is authenticated.
        expect(
          find.byKey(const Key('shell.readinessChecklist')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.routerWelcome')), findsNothing);
        expect(find.text('去登录 CLI'), findsOneWidget);

        // Non-workbench views also surface WorkspaceReadinessBanner with login CTA.
        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.workspaceReadinessBanner')),
          findsOneWidget,
        );
        expect(find.text('去登录 CLI'), findsOneWidget);
      },
    );

    testWidgets(
      'RouterWelcomeHeader scopes auth checks to configured profiles (prevents false blocked on unknown API-key profile)',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [
            ProjectView(
              id: 'proj-1',
              name: 'acme/app',
              kind: 'local',
              path: '/tmp/acme-app',
            ),
          ],
          initialProfiles: const [
            FleetProfileView(
              nodeId: 'local',
              id: 'pi-local',
              agent: 'pi',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              satisfies: ['coder.high'],
              approved: true,
              probeOk: true,
            ),
          ],
        );
        // Configured `pi` has `unknown` authStatus; unconfigured `codex` is unauthenticated.
        fake.currentRuntimeProbes = const [
          RuntimeProbeView(
            agent: 'pi',
            bin: 'pi',
            available: true,
            version: '0.9.5',
            authStatus: 'unknown',
          ),
          RuntimeProbeView(
            agent: 'codex',
            bin: 'codex',
            available: true,
            version: '0.42.0',
            authStatus: 'unauthenticated',
          ),
        ];

        await pumpConnectedApp(tester, fake);

        // Must NOT block demanding login to unused `codex`.
        expect(find.byKey(const Key('shell.readinessChecklist')), findsNothing);
        expect(find.byKey(const Key('shell.routerWelcome')), findsOneWidget);
      },
    );

    testWidgets(
      'RouterWelcomeHeader handles 501/404 runtimes/probe without error banner spam or re-probing on remount',
      (tester) async {
        final fake = _UnsupportedRuntimeProbeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialTickets: const [],
          initialProjects: const [
            ProjectView(
              id: 'proj-1',
              name: 'acme/app',
              kind: 'local',
              path: '/tmp/acme-app',
            ),
          ],
          initialProfiles: const [
            FleetProfileView(
              nodeId: 'local',
              id: 'claude-local',
              agent: 'claude_code',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              satisfies: ['coder.high'],
              approved: true,
              probeOk: true,
            ),
          ],
        );

        final (:bloc, :layout) = await pumpConnectedApp(tester, fake);
        expect(bloc.state.errorMessage, isNull);
        expect(find.byKey(const Key('shell.errorBanner')), findsNothing);
        expect(find.byKey(const Key('shell.routerWelcome')), findsOneWidget);
        expect(fake.probeCalls, 1);

        // Navigating away and back to Workbench must NOT re-trigger probe or show errors.
        layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        layout.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();

        expect(fake.probeCalls, 1);
        expect(bloc.state.errorMessage, isNull);
        expect(find.byKey(const Key('shell.errorBanner')), findsNothing);
      },
    );
  });
}

class _UnsupportedRuntimeProbeTransport extends FakeTransport {
  int probeCalls = 0;

  _UnsupportedRuntimeProbeTransport({
    required super.user,
    super.initialTickets,
    super.initialProjects,
    super.initialProfiles,
  });

  @override
  Future<List<RuntimeProbeView>> probeRuntimes() async {
    probeCalls += 1;
    calls.add('runtimes/probe');
    throw const SuperAgentApiException(
      501,
      'runtime probing is not enabled on this hub',
    );
  }
}

class _FailingSyncFakeTransport extends FakeTransport {
  _FailingSyncFakeTransport({required super.user});

  @override
  Future<Map<String, dynamic>> syncIntegrations({String? id}) async {
    throw Exception('sync failed for ${id ?? 'all'}');
  }
}

class _ControllableMainSessionTransport extends FakeTransport {
  _ControllableMainSessionTransport({
    required super.user,
    super.initialMainSessionModel,
    super.mainSessionConfigurable,
  });

  Completer<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >?
  pendingActivate;

  Completer<({MainSessionModelView? model, bool configurable})>?
  pendingSaveModel;

  Object? runCronJobError;

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  activateMainSession({
    required String provider,
    required String modelId,
    String? apiKey,
    String? baseUrl,
    String? api,
    String? thinkingLevel,
  }) {
    if (pendingActivate != null) {
      final c = pendingActivate!;
      pendingActivate = null;
      return c.future;
    }
    return super.activateMainSession(
      provider: provider,
      modelId: modelId,
      apiKey: apiKey,
      baseUrl: baseUrl,
      api: api,
      thinkingLevel: thinkingLevel,
    );
  }

  @override
  Future<({MainSessionModelView? model, bool configurable})>
  saveMainSessionModel(MainSessionModelView model) {
    if (pendingSaveModel != null) {
      final c = pendingSaveModel!;
      pendingSaveModel = null;
      return c.future;
    }
    return super.saveMainSessionModel(model);
  }

  @override
  Future<({String triggerId, String job})> runCronJobNow(String job) async {
    if (runCronJobError != null) {
      throw runCronJobError!;
    }
    return super.runCronJobNow(job);
  }
}
