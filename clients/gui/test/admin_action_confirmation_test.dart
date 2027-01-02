import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/governance/ui/stages/main_session_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';
import 'package:superagent_gui/features/shell/ui/settings/settings_stage.dart';

import 'support/fake_transport.dart';

class _ControlledCronTransport extends FakeTransport {
  Future<({String triggerId, String job})> Function(String name)?
  onRunCronJobNow;
  Future<void> Function(String kind, int id)? onDismissHealthItem;
  final List<IntegrationView> savedIntegrationPayloads = [];

  @override
  Future<({String triggerId, String job})> runCronJobNow(String name) async {
    calls.add('cron/run-now:$name');
    if (onRunCronJobNow != null) return onRunCronJobNow!(name);
    return (triggerId: 'trig-$name', job: name);
  }

  @override
  Future<void> dismissHealthItem({
    required String kind,
    required int id,
  }) async {
    calls.add('health/dismiss:$kind:$id');
    if (onDismissHealthItem != null) {
      await onDismissHealthItem!(kind, id);
      return;
    }
    await super.dismissHealthItem(kind: kind, id: id);
  }

  @override
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  }) async {
    savedIntegrationPayloads.add(integration);
    return super.saveIntegration(
      integration,
      renameFrom: renameFrom,
      clearSecrets: clearSecrets,
    );
  }
}

class _SpyLocalHubSupervisor implements LocalHubSupervisor {
  @override
  bool get isSupported => true;

  LocalHubInspection inspection;
  final LocalHubActionResult ensureResult;
  final List<String> calls = [];

  _SpyLocalHubSupervisor({
    required this.inspection,
    this.ensureResult = const LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:8787',
      port: 8787,
      pid: 4242,
      ownership: LocalHubOwnership.managedByClient,
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
    ),
  });

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('inspect');
    return inspection;
  }

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('initialize');
    return const LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:8787',
      port: 8787,
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
    );
  }

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('ensureRunning');
    return ensureResult;
  }

  @override
  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('restart');
    inspection = LocalHubInspection(
      supported: true,
      initialized: true,
      running: true,
      port: inspection.port,
      pid: 5252,
      ownership: LocalHubOwnership.managedByClient,
      hubUrl: inspection.hubUrl,
      dataDir: inspection.dataDir,
      logFile: inspection.logFile,
    );
    return const LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:8787',
      port: 8787,
      pid: 5252,
      ownership: LocalHubOwnership.managedByClient,
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
    );
  }

  @override
  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('stop');
    inspection = LocalHubInspection(
      supported: true,
      initialized: true,
      running: false,
      port: inspection.port,
      hubUrl: inspection.hubUrl,
      dataDir: inspection.dataDir,
      logFile: inspection.logFile,
    );
    return const LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:8787',
      port: 8787,
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
    );
  }

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async {
    return const ConnectionConfig(
      hubUrl: 'http://127.0.0.1:8787',
      token: 'local-token',
    );
  }

  @override
  Future<String?> readLogTail({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int maxLines = 30,
  }) async => null;

  @override
  Future<void> syncQuitPolicy({required bool stopOnQuit}) async {}

  @override
  Future<bool> revealPath(String path) async => true;
}

Widget _wrapTestApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(extensions: const [AppVisualTokens.light]),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: ActionToastHost(child: Scaffold(body: child)),
    ),
  );
}

void main() {
  group('Confirm disruptive admin actions and guard cron runs', () {
    testWidgets(
      'McpStage disableAll opens confirmation dialog with active count, cancel dispatches nothing, confirm disables active items',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport()
          ..currentIntegrations = const [
            IntegrationView(
              id: 'mcp_a',
              kind: 'mcp',
              name: 'MCP Alpha',
              enabled: true,
              settings: {'transport': 'stdio', 'command': 'npx'},
            ),
            IntegrationView(
              id: 'mcp_b',
              kind: 'mcp',
              name: 'MCP Beta',
              enabled: true,
              settings: {'transport': 'stdio', 'command': 'npx'},
            ),
            IntegrationView(
              id: 'mcp_c',
              kind: 'mcp',
              name: 'MCP Gamma',
              enabled: false,
              settings: {'transport': 'stdio', 'command': 'npx'},
            ),
          ];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => McpStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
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
        fake.calls.clear();

        // Open overflow menu and tap disableAll -> dialog shows active count (2).
        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.menu.disableAll')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.textContaining('2 个 MCP 服务'), findsOneWidget);

        // Cancel -> zero save calls.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(
          fake.calls.where((c) => c.startsWith('integrations/save:')),
          isEmpty,
        );

        // Re-open and confirm -> disables the 2 active MCP servers only.
        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.menu.disableAll')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        final saveCalls = fake.calls
            .where((c) => c.startsWith('integrations/save:'))
            .toList();
        expect(saveCalls, [
          'integrations/save:mcp_a',
          'integrations/save:mcp_b',
        ]);
      },
    );

    testWidgets(
      'PluginsStage disableAll opens confirmation dialog with active count, cancel dispatches nothing, confirm disables active plugins',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport()
          ..currentIntegrations = const [
            IntegrationView(
              id: 'github',
              kind: 'plugin',
              name: 'GitHub',
              enabled: true,
              settings: {},
            ),
            IntegrationView(
              id: 'lark',
              kind: 'plugin',
              name: 'Lark',
              enabled: true,
              settings: {},
            ),
            IntegrationView(
              id: 'webhook',
              kind: 'plugin',
              name: 'Webhook',
              enabled: false,
              settings: {},
            ),
          ];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => PluginsStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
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
        fake.calls.clear();

        // Open overflow menu and tap disableAll -> dialog shows active count (2).
        await tester.tap(find.byKey(const Key('shell.plugins.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.plugins.menu.disableAll')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.textContaining('2 个插件'), findsOneWidget);

        // Cancel -> zero save calls.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(
          fake.calls.where((c) => c.startsWith('integrations/save:')),
          isEmpty,
        );

        // Re-open and confirm -> disables only the 2 active plugins.
        await tester.tap(find.byKey(const Key('shell.plugins.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.plugins.menu.disableAll')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        final saveCalls = fake.calls
            .where((c) => c.startsWith('integrations/save:'))
            .toList();
        expect(saveCalls, [
          'integrations/save:github',
          'integrations/save:lark',
        ]);
      },
    );

    testWidgets(
      'SettingsStage localHub.restartButton confirms when running and starts immediately when stopped',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        final supervisor = _SpyLocalHubSupervisor(
          inspection: const LocalHubInspection(
            supported: true,
            initialized: true,
            running: true,
            port: 8787,
            pid: 4242,
            ownership: LocalHubOwnership.managedByClient,
            hubUrl: 'http://127.0.0.1:8787',
            dataDir: '/tmp/.superagent',
            logFile: '/tmp/.superagent/hub.log',
          ),
        );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
          localHubSupervisor: supervisor,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final insightsBloc = InsightsBloc(connection: connBloc);
        final layoutCubit = ShellLayoutCubit(storage: storage)
          ..selectSection(NavSection.hubService);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await layoutCubit.close();
          await insightsBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: insightsBloc),
              BlocProvider.value(value: layoutCubit),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) =>
                          BlocBuilder<ShellLayoutCubit, ShellLayoutState>(
                            builder: (_, layout) => SettingsStage(
                              layout: layout,
                              conn: conn,
                              gov: gov,
                              sizeClass: WindowSizeClass.expanded,
                              scrollControllerFor: (_) => scrollCtrl,
                              onStartChatWithProject: (_) {},
                            ),
                          ),
                    ),
              ),
            ),
          ),
        );

        connBloc.add(const ConnectionBootstrapped());
        await tester.pumpAndSettle();
        supervisor.calls.clear();

        // 1) Running Hub: tapping restartButton opens confirmation dialog.
        expect(find.text('重启本机服务'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.localHub.restartButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        // Cancel -> no restart call.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(supervisor.calls, isNot(contains('restart')));

        // Confirm -> triggers restart.
        await tester.tap(find.byKey(const Key('shell.localHub.restartButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(supervisor.calls, contains('restart'));

        // 2) Stopped Hub: mark local hub stopped + unreachable, then tapping
        //    restartButton starts immediately with no confirmation dialog.
        supervisor.inspection = const LocalHubInspection(
          supported: true,
          initialized: true,
          running: false,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        );
        fake.statusError = const SuperAgentApiException(503, 'hub stopped');
        connBloc.add(const ConnectionHealthCheckTicked());
        connBloc.add(const LocalHubStatusInspected());
        await tester.pumpAndSettle();
        fake.statusError = null;
        supervisor.calls.clear();

        expect(find.text('启动本机服务'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.localHub.restartButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(supervisor.calls, contains('restart'));
      },
    );

    testWidgets(
      'MainSessionStage restartLocalButton gates LocalHubRestartRequested behind confirmation dialog',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          mainSessionConfigurable: false,
          initialMainSessionModel: null,
        );
        final supervisor = _SpyLocalHubSupervisor(
          inspection: const LocalHubInspection(
            supported: true,
            initialized: true,
            running: true,
            port: 8787,
            pid: 4242,
            ownership: LocalHubOwnership.managedByClient,
            hubUrl: 'http://127.0.0.1:8787',
            dataDir: '/tmp/.superagent',
            logFile: '/tmp/.superagent/hub.log',
          ),
          ensureResult: const LocalHubActionResult(
            ok: true,
            hubUrl: 'http://127.0.0.1:8787',
            port: 8787,
            pid: 4242,
            ownership: LocalHubOwnership.managedByClient,
            dataDir: '/tmp/.superagent',
            logFile: '/tmp/.superagent/hub.log',
            mainSessionStatus: 'degraded',
            degradedReasons: ['main_session_not_configured'],
          ),
        );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
          localHubSupervisor: supervisor,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => MainSessionStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
                      ),
                    ),
              ),
            ),
          ),
        );

        connBloc.add(const ConnectionBootstrapped());
        await tester.pumpAndSettle();
        supervisor.calls.clear();

        final restartBtn = find.byKey(
          const Key('shell.mainSession.restartLocalButton'),
        );
        expect(restartBtn, findsOneWidget);

        // Tap -> opens confirm dialog; cancel -> no restart.
        await tester.tap(restartBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(supervisor.calls, isNot(contains('restart')));

        // Tap -> confirm -> restarts local Hub.
        await tester.tap(restartBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(supervisor.calls, contains('restart'));

        // Stopped local Hub -> restarts immediately with no confirmation dialog.
        supervisor.inspection = const LocalHubInspection(
          supported: true,
          initialized: true,
          running: false,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        );
        connBloc.add(const LocalHubStatusInspected());
        await tester.pumpAndSettle();
        supervisor.calls.clear();

        await tester.tap(restartBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(supervisor.calls, contains('restart'));
      },
    );

    testWidgets(
      'CronStage confirms run-now, disables buttons while in flight, re-enables on completion/error, and separates play from switch by >= 8px',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        Completer<({String triggerId, String job})>? runCompleter;
        final fake = _ControlledCronTransport()
          ..currentCronJobs = const [
            CronJobView(
              job: 'daily-digest',
              enabled: true,
              at: ['09:00'],
              prompt: 'Summarize PRs',
            ),
          ]
          ..onRunCronJobNow = (_) => runCompleter!.future;

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          final pending = runCompleter;
          if (pending != null && !pending.isCompleted) {
            pending.complete((triggerId: 'teardown', job: 'daily-digest'));
          }
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => CronStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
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
        fake.calls.clear();

        // Spacing between play button and enable switch is >= 8px.
        final playRect = tester.getRect(
          find.byKey(const Key('shell.cron.runNow.daily-digest')),
        );
        final switchRect = tester.getRect(
          find.byKey(const Key('shell.cron.toggle.daily-digest')),
        );
        expect(switchRect.left - playRect.right, greaterThanOrEqualTo(8.0));

        // 1) List play button: cancel dispatches nothing.
        await tester.tap(
          find.byKey(const Key('shell.cron.runNow.daily-digest')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.textContaining('daily-digest'), findsWidgets);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(fake.calls, isEmpty);

        // 2) Confirm -> in-flight lock disables list play button.
        runCompleter = Completer<({String triggerId, String job})>();
        await tester.tap(
          find.byKey(const Key('shell.cron.runNow.daily-digest')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(govBloc.state.runningCronJobs, contains('daily-digest'));

        // Tapping disabled play button while in flight does not open dialog or dispatch again.
        await tester.tap(
          find.byKey(const Key('shell.cron.runNow.daily-digest')),
          warnIfMissed: false,
        );
        await tester.pump();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          fake.calls.where((c) => c == 'cron/run-now:daily-digest').length,
          1,
        );

        // Complete with success -> re-enabled.
        runCompleter.complete((triggerId: 'trig-1', job: 'daily-digest'));
        await tester.pumpAndSettle();
        expect(govBloc.state.runningCronJobs, isEmpty);

        // 3) Drill into detail view -> editor run-now: confirm -> in-flight -> error -> re-enabled.
        await tester.tap(find.byKey(const Key('shell.cron.item.daily-digest')));
        await tester.pumpAndSettle();
        runCompleter = Completer<({String triggerId, String job})>();
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.editorRunNow')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.editorRunNow')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(govBloc.state.runningCronJobs, contains('daily-digest'));
        expect(find.text('执行中…'), findsOneWidget);

        runCompleter.completeError(
          const SuperAgentApiException(500, 'cron failed'),
        );
        await tester.pumpAndSettle();
        expect(govBloc.state.runningCronJobs, isEmpty);
        expect(find.text('立即执行'), findsOneWidget);
      },
    );

    testWidgets(
      'ObservabilityStage health dismiss hides optimistically with 5s undo toast, restores on undo, commits on timer expiry, and flushes on dispose',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport()
          ..currentStatus = const HubStatus(
            code: 1,
            items: [
              HubStatusItem(
                id: 42,
                kind: 'effect_gave_up',
                ticketId: 'T-42',
                error: 'HTTP 502',
              ),
              HubStatusItem(
                id: 43,
                kind: 'outbox_gave_up',
                ticketId: 'T-43',
                error: 'timeout',
              ),
            ],
          );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final insightsBloc = InsightsBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await insightsBloc.close();
          await connBloc.close();
        });

        var mountStage = true;
        late StateSetter setHostState;

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: insightsBloc),
            ],
            child: _wrapTestApp(
              StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  if (!mountStage) return const SizedBox.shrink();
                  return BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (_, conn) =>
                        BlocBuilder<InsightsBloc, InsightsState>(
                          builder: (_, insights) => ObservabilityStage(
                            conn: conn,
                            insights: insights,
                            scrollController: scrollCtrl,
                            initialTab: ObservabilitySubTab.health,
                          ),
                        ),
                  );
                },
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
        fake.calls.clear();

        expect(find.byKey(const Key('shell.health.item.42')), findsOneWidget);
        expect(find.byKey(const Key('shell.health.item.43')), findsOneWidget);

        // 1) Dismiss item 42 -> hidden optimistically + undo toast shown + zero Hub calls.
        await tester.tap(find.byKey(const Key('shell.health.dismiss.42')));
        await tester.pump();
        expect(find.byKey(const Key('shell.health.item.42')), findsNothing);
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        expect(find.byKey(const Key('shell.actionToast.undo')), findsOneWidget);
        expect(
          fake.calls.where((c) => c.startsWith('health/dismiss:')),
          isEmpty,
        );

        // Tap Undo -> item 42 restored and still zero Hub calls.
        await tester.tap(find.byKey(const Key('shell.actionToast.undo')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.health.item.42')), findsOneWidget);
        expect(
          fake.calls.where((c) => c.startsWith('health/dismiss:')),
          isEmpty,
        );

        // 2) Dismiss item 42 again and let 5-second timer expire -> dispatches InsightsHealthItemDismissed.
        await tester.tap(find.byKey(const Key('shell.health.dismiss.42')));
        await tester.pump();
        expect(find.byKey(const Key('shell.health.item.42')), findsNothing);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('health/dismiss:effect:42'));

        // 3) Dismiss item 43 and dispose stage before 5s -> flushes pending dismissal.
        await tester.tap(find.byKey(const Key('shell.health.dismiss.43')));
        await tester.pump();
        expect(find.byKey(const Key('shell.health.item.43')), findsNothing);
        expect(fake.calls, isNot(contains('health/dismiss:outbox:43')));

        setHostState(() => mountStage = false);
        await tester.pumpAndSettle();
        expect(fake.calls, contains('health/dismiss:outbox:43'));
        // Navigating away must not leave an orphaned live Undo toast.
        expect(find.byKey(const Key('shell.actionToast.undo')), findsNothing);
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);
      },
    );

    testWidgets(
      'ObservabilityStage rapidly dismissing 2 alerts commits the first immediately and keeps Undo scoped to the second',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport()
          ..currentStatus = const HubStatus(
            code: 1,
            items: [
              HubStatusItem(
                id: 42,
                kind: 'effect_gave_up',
                ticketId: 'T-42',
                error: 'HTTP 502',
              ),
              HubStatusItem(
                id: 43,
                kind: 'outbox_gave_up',
                ticketId: 'T-43',
                error: 'timeout',
              ),
            ],
          );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final insightsBloc = InsightsBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await insightsBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: insightsBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) => BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (_, insights) => ObservabilityStage(
                    conn: conn,
                    insights: insights,
                    scrollController: scrollCtrl,
                    initialTab: ObservabilitySubTab.health,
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
        fake.calls.clear();

        // Dismiss alert 42 at t=0s -> pending, 0 RPCs.
        await tester.tap(find.byKey(const Key('shell.health.dismiss.42')));
        await tester.pump();
        expect(find.byKey(const Key('shell.health.item.42')), findsNothing);
        expect(
          fake.calls.where((c) => c.startsWith('health/dismiss:')),
          isEmpty,
        );

        // Dismiss alert 43 at t=1s -> alert 42 is flushed immediately; alert 43 is pending.
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.byKey(const Key('shell.health.dismiss.43')));
        await tester.pump();
        expect(fake.calls, contains('health/dismiss:effect:42'));
        expect(fake.calls, isNot(contains('health/dismiss:outbox:43')));
        expect(find.byKey(const Key('shell.actionToast.undo')), findsOneWidget);

        // Tap Undo -> restores alert 43 without calling health/dismiss for 43.
        await tester.tap(find.byKey(const Key('shell.actionToast.undo')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.health.item.43')), findsOneWidget);
        expect(fake.calls, isNot(contains('health/dismiss:outbox:43')));
      },
    );

    testWidgets(
      'ObservabilityStage rolls back failed/repeated-error dismissals, prunes remotely removed alerts, and commits immediately without ActionToastScope',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledCronTransport()
          ..currentStatus = const HubStatus(
            code: 1,
            items: [
              HubStatusItem(
                id: 42,
                kind: 'effect_gave_up',
                ticketId: 'T-42',
                error: 'HTTP 502',
              ),
              HubStatusItem(
                id: 43,
                kind: 'outbox_gave_up',
                ticketId: 'T-43',
                error: 'timeout',
              ),
            ],
          )
          ..onDismissHealthItem = (kind, id) async {
            throw const SuperAgentApiException(500, 'same backend error');
          };

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final insightsBloc = InsightsBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await insightsBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: insightsBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) => BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (_, insights) => ObservabilityStage(
                    conn: conn,
                    insights: insights,
                    scrollController: scrollCtrl,
                    initialTab: ObservabilitySubTab.health,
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
        fake.calls.clear();

        // 1) First failure -> alert 42 must reappear (not ghost-hidden).
        await tester.tap(find.byKey(const Key('shell.health.dismiss.42')));
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.health.item.42')), findsOneWidget);
        expect(insightsBloc.state.saveErrorNonce, 1);
        expect(insightsBloc.state.lastSaveAction, 'health.dismiss');

        // 2) Second failure with the EXACT SAME error string -> alert 42 STILL reappears.
        await tester.tap(find.byKey(const Key('shell.health.dismiss.42')));
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.health.item.42')), findsOneWidget);
        expect(insightsBloc.state.saveErrorNonce, 2);

        // 3) Remotely resolved alert within 5s window -> cancels timer, clears toast, 0 RPCs.
        fake.calls.clear();
        await tester.tap(find.byKey(const Key('shell.health.dismiss.43')));
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast.undo')), findsOneWidget);

        // Remote refresh removes alert 43 before the 5s window expires.
        fake.currentStatus = const HubStatus(
          code: 1,
          items: [
            HubStatusItem(
              id: 42,
              kind: 'effect_gave_up',
              ticketId: 'T-42',
              error: 'HTTP 502',
            ),
          ],
        );
        connBloc.add(const ConnectionHealthCheckTicked());
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.actionToast.undo')), findsNothing);

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(fake.calls, isNot(contains('health/dismiss:outbox:43')));

        // 4) Offline (_client == null) emits health.dismiss saveErrorNonce.
        connBloc.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();
        final nonceBeforeOffline = insightsBloc.state.saveErrorNonce;
        insightsBloc.add(
          const InsightsHealthItemDismissed(kind: 'effect', id: 42),
        );
        await tester.pumpAndSettle();
        expect(insightsBloc.state.saveErrorNonce, nonceBeforeOffline + 1);
        expect(insightsBloc.state.lastSaveAction, 'health.dismiss');
        expect(insightsBloc.state.lastSaveTargetId, 'effect:42');
      },
    );

    testWidgets(
      'ObservabilityStage commits health dismissal immediately when ActionToastScope is absent',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport()
          ..currentStatus = const HubStatus(
            code: 1,
            items: [
              HubStatusItem(
                id: 99,
                kind: 'effect_gave_up',
                ticketId: 'T-99',
                error: 'HTTP 502',
              ),
            ],
          );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final insightsBloc = InsightsBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          scrollCtrl.dispose();
          await insightsBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: insightsBloc),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (_, conn) =>
                        BlocBuilder<InsightsBloc, InsightsState>(
                          builder: (_, insights) => ObservabilityStage(
                            conn: conn,
                            insights: insights,
                            scrollController: scrollCtrl,
                            initialTab: ObservabilitySubTab.health,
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
        fake.calls.clear();

        await tester.tap(find.byKey(const Key('shell.health.dismiss.99')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('health/dismiss:effect:99'));
      },
    );

    testWidgets(
      'McpStage and PluginsStage disableAll re-read fresh integrations after confirmation and do not resurrect deleted items or clobber remote edits',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledCronTransport()
          ..currentIntegrations = [
            const IntegrationView(
              id: 'mcp_a',
              kind: 'mcp',
              name: 'MCP Alpha',
              enabled: true,
              settings: {'transport': 'stdio', 'command': 'old-a'},
            ),
            const IntegrationView(
              id: 'mcp_b',
              kind: 'mcp',
              name: 'MCP Beta',
              enabled: true,
              settings: {'transport': 'stdio', 'command': 'old-b'},
            ),
            const IntegrationView(
              id: 'github',
              kind: 'plugin',
              name: 'GitHub',
              enabled: true,
              settings: {'org': 'old-org'},
            ),
            const IntegrationView(
              id: 'lark',
              kind: 'plugin',
              name: 'Lark',
              enabled: true,
              settings: {'app': 'old-app'},
            ),
          ];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final mcpScroll = ScrollController();
        final pluginScroll = ScrollController();

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          mcpScroll.dispose();
          pluginScroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        var showPlugins = false;
        late StateSetter setStage;

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
            ],
            child: _wrapTestApp(
              StatefulBuilder(
                builder: (_, setState) {
                  setStage = setState;
                  return BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (_, conn) =>
                        BlocBuilder<GovernanceBloc, GovernanceState>(
                          builder: (_, gov) => showPlugins
                              ? PluginsStage(
                                  conn: conn,
                                  gov: gov,
                                  scrollController: pluginScroll,
                                )
                              : McpStage(
                                  conn: conn,
                                  gov: gov,
                                  scrollController: mcpScroll,
                                ),
                        ),
                  );
                },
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
        fake.calls.clear();
        fake.savedIntegrationPayloads.clear();

        // 1) MCP: open disableAll dialog, then delete mcp_a and edit mcp_b remotely before confirming.
        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.menu.disableAll')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        fake.currentIntegrations = [
          const IntegrationView(
            id: 'mcp_b',
            kind: 'mcp',
            name: 'MCP Beta Renamed',
            enabled: true,
            settings: {'transport': 'stdio', 'command': 'fresh-b'},
          ),
          const IntegrationView(
            id: 'github',
            kind: 'plugin',
            name: 'GitHub',
            enabled: true,
            settings: {'org': 'old-org'},
          ),
          const IntegrationView(
            id: 'lark',
            kind: 'plugin',
            name: 'Lark',
            enabled: true,
            settings: {'app': 'old-app'},
          ),
        ];
        connBloc.add(const ConnectionRefreshed());
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        expect(fake.savedIntegrationPayloads.map((i) => i.id).toList(), [
          'mcp_b',
        ]);
        expect(fake.savedIntegrationPayloads.single.name, 'MCP Beta Renamed');
        expect(
          fake.savedIntegrationPayloads.single.settings['command'],
          'fresh-b',
        );
        expect(fake.savedIntegrationPayloads.single.enabled, isFalse);

        // 2) Plugins: open disableAll dialog, then delete github and edit lark remotely before confirming.
        setStage(() => showPlugins = true);
        await tester.pumpAndSettle();
        fake.savedIntegrationPayloads.clear();

        await tester.tap(find.byKey(const Key('shell.plugins.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.plugins.menu.disableAll')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        fake.currentIntegrations = [
          const IntegrationView(
            id: 'lark',
            kind: 'plugin',
            name: 'Lark Fresh',
            enabled: true,
            settings: {'app': 'fresh-app'},
          ),
        ];
        connBloc.add(const ConnectionRefreshed());
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        expect(fake.savedIntegrationPayloads.map((i) => i.id).toList(), [
          'lark',
        ]);
        expect(fake.savedIntegrationPayloads.single.name, 'Lark Fresh');
        expect(
          fake.savedIntegrationPayloads.single.settings['app'],
          'fresh-app',
        );
        expect(fake.savedIntegrationPayloads.single.enabled, isFalse);
      },
    );

    test('GovernanceBloc._onCronJobRunNow ignores stale completion and error after switching Hubs', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final hubACompleter = Completer<({String triggerId, String job})>();
      final hubA = _ControlledCronTransport()
        ..currentCronJobs = const [
          CronJobView(
            job: 'daily-digest',
            enabled: true,
            at: ['09:00'],
            prompt: 'Hub A job',
          ),
        ]
        ..onRunCronJobNow = (_) => hubACompleter.future;

      final hubBCompleter = Completer<({String triggerId, String job})>();
      final hubB = _ControlledCronTransport()
        ..currentCronJobs = const [
          CronJobView(
            job: 'daily-digest',
            enabled: true,
            at: ['10:00'],
            prompt: 'Hub B job',
          ),
        ]
        ..onRunCronJobNow = (_) => hubBCompleter.future;

      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) =>
            baseUrl.contains('7788') ? hubA : hubB,
        storage: storage,
      );
      final govBloc = GovernanceBloc(connection: connBloc)
        ..add(const GovernanceSlicesActivated({GovernanceSlice.cron}));
      addTearDown(() async {
        if (!hubACompleter.isCompleted) {
          hubACompleter.complete((triggerId: 'a', job: 'daily-digest'));
        }
        if (!hubBCompleter.isCompleted) {
          hubBCompleter.complete((triggerId: 'b', job: 'daily-digest'));
        }
        await govBloc.close();
        await connBloc.close();
      });

      // Connect to Hub A and start cron job run.
      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'token-a',
        ),
      );
      await govBloc.stream.firstWhere(
        (s) => s.cronJobs.any((j) => j.prompt == 'Hub A job'),
      );
      govBloc.add(const GovernanceCronJobRunNow('daily-digest'));
      await govBloc.stream.firstWhere(
        (s) => s.runningCronJobs.contains('daily-digest'),
      );

      // Switch to Hub B while Hub A's run is still in flight.
      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:8899',
          token: 'token-b',
        ),
      );
      await govBloc.stream.firstWhere(
        (s) => s.cronJobs.any((j) => j.prompt == 'Hub B job'),
      );
      // Start same-named job on Hub B.
      govBloc.add(const GovernanceCronJobRunNow('daily-digest'));
      await govBloc.stream.firstWhere(
        (s) => s.runningCronJobs.contains('daily-digest'),
      );

      // Complete stale Hub A run -> must not clobber Hub B's cronJobs, runningCronJobs, or nonces.
      hubACompleter.complete((triggerId: 'stale-a', job: 'daily-digest'));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(govBloc.state.cronJobs.single.prompt, 'Hub B job');
      expect(govBloc.state.runningCronJobs, contains('daily-digest'));
      expect(govBloc.state.saveSuccessNonce, 0);
      expect(govBloc.state.saveErrorNonce, 0);

      // Now disconnect while Hub B's run is in flight and fail Hub B -> must not emit stale error.
      connBloc.add(const ConnectionDisconnected());
      await govBloc.stream.firstWhere((s) => s.cronJobs.isEmpty);
      hubBCompleter.completeError(
        const SuperAgentApiException(500, 'stale hub B error'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(govBloc.state.saveErrorNonce, 0);
      expect(govBloc.state.saveError, isNull);
    });

    testWidgets(
      'HubUnreachableBanner confirms local restart when Hub may be running and starts immediately when stopped',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        final supervisor = _SpyLocalHubSupervisor(
          inspection: const LocalHubInspection(
            supported: true,
            initialized: true,
            running: true,
            port: 8787,
            pid: 4242,
            ownership: LocalHubOwnership.managedByClient,
            hubUrl: 'http://127.0.0.1:8787',
            dataDir: '/tmp/.superagent',
            logFile: '/tmp/.superagent/hub.log',
          ),
        );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
          localHubSupervisor: supervisor,
        );

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() async {
          await tester.binding.setSurfaceSize(null);
          await connBloc.close();
        });

        await tester.pumpWidget(
          BlocProvider.value(
            value: connBloc,
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) => HubUnreachableBanner(conn: conn),
              ),
            ),
          ),
        );

        connBloc.add(const ConnectionBootstrapped());
        await tester.pumpAndSettle();
        supervisor.calls.clear();

        // 1) Local Hub running == true -> tapping restart opens confirmation dialog.
        await tester.tap(find.byKey(const Key('shell.hubRestartLocalButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(supervisor.calls, isNot(contains('restart')));

        await tester.tap(find.byKey(const Key('shell.hubRestartLocalButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(supervisor.calls, contains('restart'));

        // 2) Local Hub running == false -> starts immediately without dialog.
        supervisor.inspection = const LocalHubInspection(
          supported: true,
          initialized: true,
          running: false,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        );
        connBloc.add(const LocalHubStatusInspected());
        await tester.pumpAndSettle();
        supervisor.calls.clear();

        await tester.tap(find.byKey(const Key('shell.hubRestartLocalButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(supervisor.calls, contains('restart'));
      },
    );
  });
}
