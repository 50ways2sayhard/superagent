import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor_io.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';

import 'support/fake_transport.dart';

class _FakeLocalHubSupervisor implements LocalHubSupervisor {
  @override
  bool get isSupported => true;

  LocalHubInspection inspection;
  final LocalHubActionResult initResult = const LocalHubActionResult(
    ok: true,
    hubUrl: 'http://127.0.0.1:8787',
    port: 8787,
    dataDir: '/tmp/.superagent',
    logFile: '/tmp/.superagent/hub.log',
  );
  LocalHubActionResult ensureResult;
  LocalHubActionResult restartResult;
  final LocalHubActionResult stopResult = const LocalHubActionResult(
    ok: true,
    hubUrl: 'http://127.0.0.1:8787',
    port: 8787,
    dataDir: '/tmp/.superagent',
    logFile: '/tmp/.superagent/hub.log',
  );
  ConnectionConfig? credentials;
  ConnectionConfig? refreshedCredentials;
  bool _credentialsReadOnce = false;

  final List<String> calls = [];
  bool? lastQuitPolicy;
  String? lastRevealedPath;

  _FakeLocalHubSupervisor({
    this.inspection = const LocalHubInspection(
      supported: true,
      initialized: true,
      running: false,
      port: 8787,
      hubUrl: 'http://127.0.0.1:8787',
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
      cliSource: '仓库源码 (/repo)',
      nodeVersion: 'v24.1.0',
    ),
    this.ensureResult = const LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:8787',
      port: 8787,
      pid: 4242,
      ownership: LocalHubOwnership.managedByClient,
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
    ),
    this.restartResult = const LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:8787',
      port: 8787,
      pid: 5252,
      ownership: LocalHubOwnership.managedByClient,
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
    ),
    this.credentials = const ConnectionConfig(
      hubUrl: 'http://127.0.0.1:8787',
      token: 'local-token',
    ),
    this.refreshedCredentials,
  });

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('inspect:${portOverride ?? ''}');
    return inspection;
  }

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('initialize:${portOverride ?? ''}');
    if (initResult.ok) {
      inspection = LocalHubInspection(
        supported: true,
        initialized: true,
        running: inspection.running,
        port: inspection.port,
        hubUrl: inspection.hubUrl,
        dataDir: inspection.dataDir,
        logFile: inspection.logFile,
        cliSource: inspection.cliSource,
        nodeVersion: inspection.nodeVersion,
      );
    }
    return initResult;
  }

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('ensureRunning:${portOverride ?? ''}');
    if (ensureResult.ok) {
      inspection = LocalHubInspection(
        supported: true,
        initialized: true,
        running: true,
        ownership: ensureResult.ownership,
        pid: ensureResult.pid,
        port: ensureResult.port,
        hubUrl: ensureResult.hubUrl,
        dataDir: ensureResult.dataDir,
        logFile: ensureResult.logFile,
        cliSource: inspection.cliSource,
        nodeVersion: inspection.nodeVersion,
      );
    }
    return ensureResult;
  }

  @override
  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    calls.add('restart:${portOverride ?? ''}');
    if (restartResult.ok) {
      inspection = LocalHubInspection(
        supported: true,
        initialized: true,
        running: true,
        ownership: restartResult.ownership,
        pid: restartResult.pid,
        port: restartResult.port,
        hubUrl: restartResult.hubUrl,
        dataDir: restartResult.dataDir,
        logFile: restartResult.logFile,
      );
    }
    return restartResult;
  }

  @override
  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async {
    calls.add('stop');
    if (stopResult.ok) {
      inspection = LocalHubInspection(
        supported: true,
        initialized: true,
        running: false,
        ownership: LocalHubOwnership.none,
        port: inspection.port,
        hubUrl: inspection.hubUrl,
        dataDir: inspection.dataDir,
        logFile: inspection.logFile,
      );
    }
    return stopResult;
  }

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async {
    calls.add('readLocalCredentials');
    if (!_credentialsReadOnce) {
      _credentialsReadOnce = true;
      return credentials;
    }
    return refreshedCredentials ?? credentials;
  }

  @override
  Future<String?> readLogTail({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int maxLines = 30,
  }) async {
    calls.add('readLogTail');
    return null;
  }

  @override
  Future<void> syncQuitPolicy({required bool stopOnQuit}) async {
    calls.add('syncQuitPolicy:$stopOnQuit');
    lastQuitPolicy = stopOnQuit;
  }

  @override
  Future<bool> revealPath(String path) async {
    lastRevealedPath = path;
    return true;
  }
}

class _RotatingTokenTransport extends FakeTransport {
  final String expectedToken;
  final String actualToken;

  _RotatingTokenTransport({
    required this.expectedToken,
    required this.actualToken,
  });

  @override
  Future<HubUser> whoami() async {
    if (actualToken != expectedToken) {
      throw const SuperAgentApiException(401, 'unknown or missing token');
    }
    return super.whoami();
  }
}

Future<HubConnectionState> _waitFor(
  ConnectionBloc bloc,
  bool Function(HubConnectionState) test,
) {
  if (test(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(test).timeout(const Duration(seconds: 5));
}

void main() {
  group('Local Hub pure helpers & ConnectionStorage upgrades', () {
    test(
      'parseHubYamlPort reads top-level port and ignores comments/nested keys',
      () {
        expect(parseHubYamlPort('# port: 9999\nport: 8899\n'), 8899);
        expect(parseHubYamlPort('github:\n  port: 1234\n'), 8787);
        expect(parseHubYamlPort(''), 8787);
        expect(parseHubYamlPort('port: 99999\n'), 8787);
      },
    );

    test(
      'parseNodeMajorVersion, parseClientJsonCredentials, and trimLogTail',
      () {
        expect(parseNodeMajorVersion('v24.3.1\n'), 24);
        expect(parseNodeMajorVersion('22.11.0'), 22);
        expect(parseNodeMajorVersion('invalid'), isNull);

        final creds = parseClientJsonCredentials(
          '{"hub":"http://localhost:8787","token":"-tok-123"}',
        );
        expect(creds?.hubUrl, 'http://localhost:8787');
        expect(creds?.token, '-tok-123');
        expect(parseClientJsonCredentials('not-json'), isNull);

        expect(trimLogTail('a\n\nb\nc\nd\n', maxLines: 2), 'c\nd');
      },
    );

    test('ConnectionStorage defaults to 8787 and persists multi-profiles and local prefs', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);

      expect(ConnectionStorage.defaultHubUrl, 'http://127.0.0.1:8787');
      expect(storage.load().hubUrl, 'http://127.0.0.1:8787');
      expect(storage.loadActiveMode(), isNull);
      expect(storage.loadLocalHubPreferences().autoStartOnLaunch, isTrue);
      expect(storage.loadLocalHubPreferences().stopManagedHubOnQuit, isFalse);

      await storage.saveActiveMode(HubConnectionMode.remote);
      expect(storage.loadActiveMode(), HubConnectionMode.remote);

      await storage.upsertProfile(
        const HubProfile(
          id: 'remote:a',
          name: 'Staging',
          mode: HubConnectionMode.remote,
          hubUrl: 'https://staging.example.com',
          token: 'tok-staging',
          lastConnectedAtMs: 100,
        ),
      );
      await storage.upsertProfile(
        const HubProfile(
          id: 'remote:b',
          name: 'Prod',
          mode: HubConnectionMode.remote,
          hubUrl: 'https://prod.example.com',
          token: 'tok-prod',
          lastConnectedAtMs: 200,
        ),
      );
      final loaded = storage.loadProfiles();
      expect(loaded.map((p) => p.id), ['remote:b', 'remote:a']);

      await storage.deleteProfile('remote:b');
      expect(storage.loadProfiles().map((p) => p.id), ['remote:a']);

      await storage.saveLocalHubPreferences(
        const LocalHubPreferences(
          autoStartOnLaunch: false,
          stopManagedHubOnQuit: true,
          customExecutablePath: '/opt/superagent',
        ),
      );
      final savedLocal = storage.loadLocalHubPreferences();
      expect(savedLocal.autoStartOnLaunch, isFalse);
      expect(savedLocal.stopManagedHubOnQuit, isTrue);
      expect(savedLocal.customExecutablePath, '/opt/superagent');
    });
  });

  group('ConnectionBloc with LocalHubSupervisor', () {
    test('auto-starts initialized stopped local Hub and connects as managedByClient', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _FakeLocalHubSupervisor();
      final transport = FakeTransport();
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      addTearDown(bloc.close);

      bloc.add(const ConnectionBootstrapped());
      final connected = await _waitFor(bloc, (s) => s.isConnected);
      expect(connected.mode, HubConnectionMode.local);
      expect(connected.localOwnership, LocalHubOwnership.managedByClient);
      expect(connected.hubUrl, 'http://127.0.0.1:8787');
      expect(supervisor.calls, contains('ensureRunning:'));
      expect(storage.loadActiveMode(), HubConnectionMode.local);
    });

    test('first launch uninitialized enters needsInit then initializes and connects', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _FakeLocalHubSupervisor(
        inspection: const LocalHubInspection(
          supported: true,
          initialized: false,
          running: false,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        ),
      );
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      bloc.add(const ConnectionBootstrapped());
      final needsInit = await _waitFor(
        bloc,
        (s) => s.localBootstrapStage == LocalHubBootstrapStage.needsInit,
      );
      expect(needsInit.isConnected, isFalse);

      bloc.add(const LocalHubInitializeAndStartRequested());
      final connected = await _waitFor(bloc, (s) => s.isConnected);
      expect(connected.localOwnership, LocalHubOwnership.managedByClient);
      expect(supervisor.calls, contains('initialize:'));
      expect(supervisor.calls, contains('ensureRunning:'));
    });

    test('reuses external already-running local Hub without marking managedByClient', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _FakeLocalHubSupervisor(
        inspection: const LocalHubInspection(
          supported: true,
          initialized: true,
          running: true,
          ownership: LocalHubOwnership.external,
          pid: 9999,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
        ),
        ensureResult: const LocalHubActionResult(
          ok: true,
          hubUrl: 'http://127.0.0.1:8787',
          port: 8787,
          pid: 9999,
          ownership: LocalHubOwnership.external,
        ),
      );
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      bloc.add(const ConnectionBootstrapped());
      final connected = await _waitFor(bloc, (s) => s.isConnected);
      expect(connected.localOwnership, LocalHubOwnership.external);
    });

    test(
      'remote active mode connects directly and NEVER starts local Hub',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveActiveMode(HubConnectionMode.remote);
        await storage.save(
          const ConnectionConfig(
            hubUrl: 'https://team.example.com',
            token: 'remote-tok',
          ),
        );
        final supervisor = _FakeLocalHubSupervisor();
        final requestedUrls = <String>[];
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) {
            requestedUrls.add(baseUrl);
            return FakeTransport();
          },
        );
        addTearDown(bloc.close);

        bloc.add(const ConnectionBootstrapped());
        final connected = await _waitFor(bloc, (s) => s.isConnected);
        expect(connected.mode, HubConnectionMode.remote);
        expect(requestedUrls, ['https://team.example.com']);
        expect(
          supervisor.calls.where((c) => c.startsWith('ensureRunning')),
          isEmpty,
        );
        expect(
          supervisor.calls.where((c) => c.startsWith('initialize')),
          isEmpty,
        );
      },
    );

    test(
      'retries once with refreshed client.json token on local 401',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _FakeLocalHubSupervisor(
          credentials: const ConnectionConfig(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'stale-token',
          ),
          refreshedCredentials: const ConnectionConfig(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'fresh-token',
          ),
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) =>
              _RotatingTokenTransport(
                expectedToken: 'fresh-token',
                actualToken: token,
              ),
        );
        addTearDown(bloc.close);

        bloc.add(const ConnectionBootstrapped());
        final connected = await _waitFor(bloc, (s) => s.isConnected);
        expect(connected.token, 'fresh-token');
      },
    );

    test('surfaces startup failure + logTail, and cancel switches cleanly to remote', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _FakeLocalHubSupervisor(
        ensureResult: const LocalHubActionResult(
          ok: false,
          failureKind: LocalHubFailureKind.portConflict,
          errorMessage: '本机端口 8787 已被占用',
          logTail: 'Error: EADDRINUSE',
          logFile: '/tmp/.superagent/hub.log',
        ),
      );
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      bloc.add(const ConnectionBootstrapped());
      final failed = await _waitFor(
        bloc,
        (s) => s.localBootstrapStage == LocalHubBootstrapStage.failed,
      );
      expect(failed.localFailureKind, LocalHubFailureKind.portConflict);
      expect(failed.localLogTail, 'Error: EADDRINUSE');

      bloc.add(const LocalHubAutoStartCancelled());
      final cancelled = await _waitFor(
        bloc,
        (s) =>
            s.mode == HubConnectionMode.remote &&
            s.localBootstrapStage == LocalHubBootstrapStage.idle,
      );
      expect(cancelled.phase, HubConnectionPhase.disconnected);
    });

    test('LocalHubPreferencesUpdated syncs quit policy and ConnectionSwitchRequested/Cancelled keeps active session intact', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _FakeLocalHubSupervisor();
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) {
          if (baseUrl.contains('bad.example.com')) {
            return _RotatingTokenTransport(
              expectedToken: 'never-matches',
              actualToken: token,
            );
          }
          return FakeTransport();
        },
      );
      addTearDown(bloc.close);

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'https://remote.example.com',
          token: 'tok-r',
          mode: HubConnectionMode.remote,
          profileName: 'Remote Lab',
        ),
      );
      await _waitFor(bloc, (s) => s.isConnected);
      expect(bloc.state.remoteProfiles.length, 1);

      bloc.add(
        const LocalHubPreferencesUpdated(
          LocalHubPreferences(stopManagedHubOnQuit: true),
        ),
      );
      await _waitFor(bloc, (s) => s.localPreferences.stopManagedHubOnQuit);
      expect(supervisor.lastQuitPolicy, isTrue);

      // Opening switcher preserves active connection & saved profiles.
      bloc.add(const ConnectionSwitchRequested());
      final switching = await _waitFor(bloc, (s) => s.switchingHub);
      expect(switching.isConnected, isTrue);
      expect(switching.canCancelSwitch, isTrue);
      expect(switching.remoteProfiles.length, 1);

      // A failed switch target surfaces an error without tearing down the original Hub.
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'https://bad.example.com',
          token: 'wrong-tok',
          mode: HubConnectionMode.remote,
        ),
      );
      final failedSwitch = await _waitFor(
        bloc,
        (s) => s.errorMessage != null && !s.switchConnecting,
      );
      expect(failedSwitch.canCancelSwitch, isTrue);
      expect(failedSwitch.hubUrl, 'https://remote.example.com');

      // Cancelling returns seamlessly to the original active Hub.
      bloc.add(const ConnectionSwitchCancelled());
      final cancelled = await _waitFor(bloc, (s) => !s.switchingHub);
      expect(cancelled.isConnected, isTrue);
      expect(cancelled.hubUrl, 'https://remote.example.com');
      expect(cancelled.errorMessage, isNull);
    });
  });

  group('Local Hub GUI Widgets', () {
    testWidgets(
      'needsInit card lets user switch to remote ConnectView with dual mode toggle',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _FakeLocalHubSupervisor(
          inspection: const LocalHubInspection(
            supported: true,
            initialized: false,
            running: false,
          ),
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final layout = ShellLayoutCubit();
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layout.close();
        });

        bloc.add(const ConnectionBootstrapped());
        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layout),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('connect.localInitButton')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('connect.switchToRemoteButton')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('connect.mode.local')), findsOneWidget);
        expect(find.byKey(const Key('connect.mode.remote')), findsOneWidget);
        expect(find.byKey(const Key('connect.hubUrlField')), findsOneWidget);

        await tester.tap(find.byKey(const Key('connect.mode.local')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('connect.localConnectButton')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'SettingsStage shows local hub card and offline banner shows restart button in local mode',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _FakeLocalHubSupervisor();
        final transport = FakeTransport();
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layout = ShellLayoutCubit();
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layout.close();
        });

        bloc.add(const ConnectionBootstrapped());
        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layout),
        );
        await tester.pumpAndSettle();
        expect(bloc.state.isConnected, isTrue);

        // Navigate to Settings -> General (连接与账号) and verify switchHubButton
        // is shown while local Hub daemon controls live on hubService.
        layout.selectSection(NavSection.general);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.switchHubButton')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.settings.localHubCard')),
          findsNothing,
        );

        // Navigate to Settings -> Hub Service (本机服务与策略) and verify Local Hub management card.
        layout.selectSection(NavSection.hubService);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.settings.localHubCard')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.switchHubButton')), findsNothing);
        expect(
          find.byKey(const Key('shell.localHub.restartButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.localHub.stopButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.localHub.autoStartSwitch')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.localHub.stopOnQuitSwitch')),
          findsOneWidget,
        );

        // Simulate Hub going offline -> banner shows local restart button.
        transport.statusError = const SuperAgentApiException(
          503,
          'network error: down',
        );
        bloc.add(const ConnectionHealthCheckTicked());
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.hubOfflineBanner')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.hubRestartLocalButton')),
          findsOneWidget,
        );

        // Switch back to General (连接与账号) and tap "切换服务" -> opens ConnectView.
        layout.selectSection(NavSection.general);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.switchHubButton')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('connect.cancelSwitchButton')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('connect.cancelSwitchButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.switchHubButton')), findsOneWidget);
        expect(bloc.state.isConnected, isTrue);
        expect(bloc.state.switchingHub, isFalse);
      },
    );

    testWidgets(
      'surfaces degraded status banner in shell and MainSessionStage when local Hub starts without main_session',
      (tester) async {
        final parsed = HubBuildInfo.fromJson(const {
          'commit': 'abc123',
          'dirty': false,
          'startedAt': 1700000000000,
          'mainSessionStatus': 'degraded',
          'degradedReasons': ['main_session_not_configured'],
        });
        expect(parsed.isMainSessionDegraded, isTrue);
        expect(parsed.degradedReasons, ['main_session_not_configured']);

        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _FakeLocalHubSupervisor(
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
        final transport = FakeTransport(
          mainSessionConfigurable: false,
          initialMainSessionModel: null,
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layout = ShellLayoutCubit();
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layout.close();
        });

        bloc.add(const ConnectionBootstrapped());
        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layout),
        );
        await tester.pumpAndSettle();

        expect(bloc.state.isConnected, isTrue);
        expect(bloc.state.isMainSessionDegraded, isTrue);
        expect(
          find.byKey(const Key('shell.mainSessionDegradedBanner')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.mainSessionDegradedBanner.configure')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mainSessionStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mainSession.degradedWarning')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mainSession.restartLocalButton')),
          findsOneWidget,
        );
      },
    );
  });

  group('DesktopLocalHubSupervisor CLI argv', () {
    test(
      'initialize() passes --no-start and --no-project without port override',
      () async {
        List<String>? capturedArgs;
        final supervisor = DesktopLocalHubSupervisor(
          cliRunnerOverride:
              (
                args, {
                required prefs,
                required port,
                required dataDir,
                required logFile,
                timeout = const Duration(seconds: 25),
                updateManagedOwnership = false,
              }) async {
                capturedArgs = args;
                return LocalHubActionResult(
                  ok: true,
                  hubUrl: 'http://127.0.0.1:$port',
                  port: port,
                  dataDir: dataDir,
                  logFile: logFile,
                );
              },
        );

        final res = await supervisor.initialize(
          prefs: const LocalHubPreferences(dataDir: '/tmp/sa-gui-test'),
        );

        expect(res.ok, isTrue);
        expect(capturedArgs, [
          'init',
          '--dir',
          '/tmp/sa-gui-test',
          '--no-start',
          '--no-project',
          '--json',
        ]);
      },
    );

    test('initialize() passes --port, --no-start, and --no-project with port override', () async {
      List<String>? capturedArgs;
      final supervisor = DesktopLocalHubSupervisor(
        cliRunnerOverride:
            (
              args, {
              required prefs,
              required port,
              required dataDir,
              required logFile,
              timeout = const Duration(seconds: 25),
              updateManagedOwnership = false,
            }) async {
              capturedArgs = args;
              return LocalHubActionResult(
                ok: true,
                hubUrl: 'http://127.0.0.1:$port',
                port: port,
                dataDir: dataDir,
                logFile: logFile,
              );
            },
      );

      final res = await supervisor.initialize(
        prefs: const LocalHubPreferences(dataDir: '/tmp/sa-gui-test'),
        portOverride: 9123,
      );

      expect(res.ok, isTrue);
      expect(capturedArgs, [
        'init',
        '--dir',
        '/tmp/sa-gui-test',
        '--port',
        '9123',
        '--no-start',
        '--no-project',
        '--json',
      ]);
    });

    test('interpretCliOutput returns ok: false when daemon restart reports restarted: false and external: true', () {
      final supervisor = DesktopLocalHubSupervisor();

      final nonZeroRes = supervisor.interpretCliOutput(
        const ['daemon', 'restart', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 1,
        stdoutStr: '{"running":true,"pid":9999,"alreadyRunning":true,"managed":false,"external":true,"restarted":false,"port":8787,"hubUrl":"http://127.0.0.1:8787","dir":"/tmp/sa-gui-test","logFile":"/tmp/sa-gui-test/hub.log"}',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
        updateManagedOwnership: true,
      );
      expect(nonZeroRes.ok, isFalse);
      expect(nonZeroRes.ownership, LocalHubOwnership.external);
      expect(nonZeroRes.errorMessage, contains('外部启动'));
      expect(nonZeroRes.errorMessage, isNot(equals('{')));

      final zeroExitRes = supervisor.interpretCliOutput(
        const ['daemon', 'restart', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 0,
        stdoutStr: '{"running":true,"pid":9999,"alreadyRunning":true,"managed":false,"external":true,"restarted":false,"port":8787,"hubUrl":"http://127.0.0.1:8787"}',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
        updateManagedOwnership: true,
      );
      expect(zeroExitRes.ok, isFalse);
      expect(zeroExitRes.ownership, LocalHubOwnership.external);
      expect(zeroExitRes.errorMessage, contains('外部启动'));
    });

    test('interpretCliOutput returns ok: false when daemon stop reports external: true', () {
      final supervisor = DesktopLocalHubSupervisor();

      final stopRes = supervisor.interpretCliOutput(
        const ['daemon', 'stop', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 0,
        stdoutStr: '{"stopped":false,"wasRunning":false,"external":true,"running":true,"pid":9999,"port":8787,"hubUrl":"http://127.0.0.1:8787"}',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
      );
      expect(stopRes.ok, isFalse);
      expect(stopRes.ownership, LocalHubOwnership.external);
      expect(stopRes.errorMessage, contains('外部启动'));
    });

    test('restart() and stop() refuse to report success when runner returns external ownership', () async {
      final supervisor = DesktopLocalHubSupervisor(
        cliRunnerOverride:
            (
              args, {
              required prefs,
              required port,
              required dataDir,
              required logFile,
              timeout = const Duration(seconds: 25),
              updateManagedOwnership = false,
            }) async {
              return LocalHubActionResult(
                ok: true,
                hubUrl: 'http://127.0.0.1:$port',
                port: port,
                pid: 9999,
                ownership: LocalHubOwnership.external,
                dataDir: dataDir,
                logFile: logFile,
              );
            },
      );

      final restartRes = await supervisor.restart(
        prefs: const LocalHubPreferences(dataDir: '/tmp/sa-gui-test'),
      );
      expect(restartRes.ok, isFalse);
      expect(restartRes.ownership, LocalHubOwnership.external);
      expect(restartRes.errorMessage, isNotEmpty);

      final stopRes = await supervisor.stop(
        prefs: const LocalHubPreferences(dataDir: '/tmp/sa-gui-test'),
      );
      expect(stopRes.ok, isFalse);
      expect(stopRes.ownership, LocalHubOwnership.external);
      expect(stopRes.errorMessage, isNotEmpty);
    });

    test('interpretCliOutput rejects empty/malformed JSON on exitCode == 0 without clearing managed PID', () {
      final supervisor = DesktopLocalHubSupervisor();

      // Establish a managed PID via a valid daemon start result.
      final started = supervisor.interpretCliOutput(
        const ['daemon', 'start', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 0,
        stdoutStr: '{"running":true,"pid":4242,"alreadyRunning":false,"managed":true,"external":false,"port":8787,"hubUrl":"http://127.0.0.1:8787"}',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
        updateManagedOwnership: true,
      );
      expect(started.ok, isTrue);
      expect(started.ownership, LocalHubOwnership.managedByClient);

      // Empty stdout on exitCode == 0 with --json must fail and preserve _managedPid.
      final emptyRes = supervisor.interpretCliOutput(
        const ['daemon', 'start', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 0,
        stdoutStr: '',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
        updateManagedOwnership: true,
      );
      expect(emptyRes.ok, isFalse);
      expect(emptyRes.errorMessage, isNotEmpty);

      // Malformed JSON stdout on exitCode == 0 with --json must also fail.
      final badJsonRes = supervisor.interpretCliOutput(
        const ['daemon', 'start', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 0,
        stdoutStr: 'not-valid-json',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
        updateManagedOwnership: true,
      );
      expect(badJsonRes.ok, isFalse);
      expect(badJsonRes.errorMessage, isNotEmpty);

      // Unexpected `{}` JSON without `running: true` on exitCode == 0 must fail and preserve _managedPid.
      final emptyObjRes = supervisor.interpretCliOutput(
        const ['daemon', 'start', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 0,
        stdoutStr: '{}',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
        updateManagedOwnership: true,
      );
      expect(emptyObjRes.ok, isFalse);
      expect(emptyObjRes.errorMessage, isNotEmpty);

      // Verify _managedPid was not cleared by checking alreadyRunning with pid 4242.
      final stillManaged = supervisor.interpretCliOutput(
        const ['daemon', 'start', '--dir', '/tmp/sa-gui-test', '--json'],
        exitCode: 0,
        stdoutStr: '{"running":true,"pid":4242,"alreadyRunning":true,"managed":true,"external":false,"port":8787,"hubUrl":"http://127.0.0.1:8787"}',
        stderrStr: '',
        port: 8787,
        dataDir: '/tmp/sa-gui-test',
        logFile: '/tmp/sa-gui-test/hub.log',
        updateManagedOwnership: true,
      );
      expect(stillManaged.ok, isTrue);
      expect(stillManaged.ownership, LocalHubOwnership.managedByClient);
    });

    test('ConnectionBloc propagates LocalHubOwnership.external when restart fails with external Hub', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _FakeLocalHubSupervisor(
        restartResult: const LocalHubActionResult(
          ok: false,
          hubUrl: 'http://127.0.0.1:8787',
          port: 8787,
          pid: 9999,
          ownership: LocalHubOwnership.external,
          errorMessage: '端口 8787 上正在运行外部启动的 SuperAgent 服务',
        ),
      );
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      bloc.add(const ConnectionBootstrapped());
      await _waitFor(bloc, (s) => s.isConnected);
      expect(bloc.state.localOwnership, LocalHubOwnership.managedByClient);

      bloc.add(const LocalHubRestartRequested());
      final afterRestart = await _waitFor(
        bloc,
        (s) => !s.checkingHealth && s.errorMessage != null,
      );
      expect(afterRestart.localOwnership, LocalHubOwnership.external);
      expect(afterRestart.errorMessage, contains('外部启动'));
    });

    test('post-connect inspection targets the active override port instead of the previous conflicting port', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _FakeLocalHubSupervisor(
        inspection: const LocalHubInspection(
          supported: true,
          initialized: true,
          running: false,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        ),
        ensureResult: const LocalHubActionResult(
          ok: true,
          hubUrl: 'http://127.0.0.1:8788',
          port: 8788,
          pid: 7788,
          ownership: LocalHubOwnership.managedByClient,
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        ),
      );
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      bloc.add(const LocalHubConnectRequested(portOverride: 8788));
      final connected = await _waitFor(bloc, (s) => s.isConnected);

      expect(connected.hubUrl, 'http://127.0.0.1:8788');
      expect(connected.localInspection?.running, isTrue);
      expect(connected.localInspection?.port, 8788);
      expect(supervisor.calls.where((c) => c.startsWith('inspect:')).toList(), [
        'inspect:8788',
        'inspect:8788',
      ]);
    });

    testWidgets(
      'port conflict recovery validates override port inline and disables retry while invalid',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _FakeLocalHubSupervisor(
          inspection: const LocalHubInspection(
            supported: true,
            initialized: true,
            running: false,
            portOccupiedByOther: true,
            port: 8787,
            hubUrl: 'http://127.0.0.1:8787',
            dataDir: '/tmp/.superagent',
            logFile: '/tmp/.superagent/hub.log',
            errorMessage: '本机端口 8787 已被其他非 SuperAgent 程序占用。',
          ),
          ensureResult: const LocalHubActionResult(
            ok: true,
            hubUrl: 'http://127.0.0.1:8788',
            port: 8788,
            pid: 8899,
            ownership: LocalHubOwnership.managedByClient,
            dataDir: '/tmp/.superagent',
            logFile: '/tmp/.superagent/hub.log',
          ),
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final layout = ShellLayoutCubit();
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layout.close();
        });

        bloc.add(const ConnectionBootstrapped());
        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layout),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('connect.localPortOverrideField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('connect.localPortOverrideHelper')),
          findsOneWidget,
        );
        expect(find.text('启动成功后将自动保存新端口到 hub.yaml'), findsOneWidget);
        expect(find.text('请输入 1 到 65535 之间的有效端口号'), findsNothing);

        final retryFinder = find.byKey(const Key('connect.localRetryButton'));
        expect(tester.widget<SaButton>(retryFinder).onPressed, isNotNull);

        final callsBeforeInvalid = supervisor.calls.length;
        for (final invalid in ['0', '70000', 'abc']) {
          await tester.enterText(
            find.byKey(const Key('connect.localPortOverrideField')),
            invalid,
          );
          await tester.pump();
          expect(find.text('请输入 1 到 65535 之间的有效端口号'), findsOneWidget);
          expect(find.text('启动成功后将自动保存新端口到 hub.yaml'), findsOneWidget);
          expect(tester.widget<SaButton>(retryFinder).onPressed, isNull);

          await tester.tap(retryFinder);
          await tester.pump();
          expect(supervisor.calls.length, callsBeforeInvalid);
        }

        // Clearing invalid text removes the error and re-enables retrying configured port.
        await tester.enterText(
          find.byKey(const Key('connect.localPortOverrideField')),
          '',
        );
        await tester.pump();
        expect(find.text('请输入 1 到 65535 之间的有效端口号'), findsNothing);
        expect(tester.widget<SaButton>(retryFinder).onPressed, isNotNull);

        await tester.tap(retryFinder);
        await tester.pumpAndSettle();
        expect(supervisor.calls.last, 'inspect:');

        // Entering a valid override port 8788 enables retry and connects on 8788.
        supervisor.inspection = const LocalHubInspection(
          supported: true,
          initialized: true,
          running: false,
          port: 8788,
          hubUrl: 'http://127.0.0.1:8788',
          dataDir: '/tmp/.superagent',
          logFile: '/tmp/.superagent/hub.log',
        );
        await tester.enterText(
          find.byKey(const Key('connect.localPortOverrideField')),
          '8788',
        );
        await tester.pump();
        expect(find.text('请输入 1 到 65535 之间的有效端口号'), findsNothing);
        expect(tester.widget<SaButton>(retryFinder).onPressed, isNotNull);

        await tester.tap(retryFinder);
        await tester.pumpAndSettle();

        expect(bloc.state.isConnected, isTrue);
        expect(bloc.state.hubUrl, 'http://127.0.0.1:8788');
        expect(supervisor.calls, contains('ensureRunning:8788'));
        expect(supervisor.calls.last, 'inspect:8788');
      },
    );
  });
}
