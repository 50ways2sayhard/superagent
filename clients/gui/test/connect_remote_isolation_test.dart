import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/config/app_defaults.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'support/fake_transport.dart';

class _TestLocalHubSupervisor extends UnsupportedLocalHubSupervisor {
  final ConnectionConfig? credentials;
  final Future<ConnectionConfig?> Function()? onReadLocalCredentials;
  static const LocalHubInspection _defaultInspection = LocalHubInspection(
    supported: true,
    initialized: true,
    running: true,
    ownership: LocalHubOwnership.managedByClient,
    port: 8787,
    hubUrl: 'http://127.0.0.1:8787',
    dataDir: '/tmp/.superagent',
    logFile: '/tmp/.superagent/hub.log',
  );

  _TestLocalHubSupervisor({
    this.credentials = const ConnectionConfig(
      hubUrl: 'http://127.0.0.1:8787',
      token: 'local-secret-token',
    ),
    this.onReadLocalCredentials,
  });

  @override
  bool get isSupported => true;

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => _defaultInspection;

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => LocalHubActionResult(
    ok: true,
    hubUrl: _defaultInspection.hubUrl,
    port: _defaultInspection.port,
    pid: 4242,
    ownership: LocalHubOwnership.managedByClient,
    dataDir: _defaultInspection.dataDir,
    logFile: _defaultInspection.logFile,
  );

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async =>
      onReadLocalCredentials != null ? onReadLocalCredentials!() : credentials;
}

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(data: systemCjkLightDesktopTheme, child: child),
  );
}

Future<HubConnectionState> _waitFor(
  ConnectionBloc bloc,
  bool Function(HubConnectionState) test,
) {
  if (test(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(test).timeout(const Duration(seconds: 5));
}

void main() {
  group('ConnectView remote form isolation', () {
    testWidgets(
      'opening ConnectView while connected to Local Hub and switching to remote shows empty inputs, remote hint, and shield note',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _TestLocalHubSupervisor();
        final requestedClients = <({String baseUrl, String token})>[];
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) {
            requestedClients.add((baseUrl: baseUrl, token: token));
            return FakeTransport();
          },
        );
        addTearDown(bloc.close);

        bloc.add(const ConnectionBootstrapped());
        await _waitFor(bloc, (s) => s.isConnected);
        expect(bloc.state.mode, HubConnectionMode.local);
        expect(bloc.state.token, 'local-secret-token');

        bloc.add(const ConnectionSwitchRequested());
        await _waitFor(bloc, (s) => s.switchingHub);
        requestedClients.clear();

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: '598bce3'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('connect.mode.remote')));
        await tester.pumpAndSettle();

        final profileField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.profileNameField')),
        );
        final urlField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.hubUrlField')),
        );
        final tokenField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.tokenField')),
        );

        expect(profileField.controller?.text, isEmpty);
        expect(urlField.controller?.text, isEmpty);
        expect(tokenField.controller?.text, isEmpty);
        expect(urlField.hint, 'https://hub.example.com');
        expect(
          find.byKey(const Key('connect.remoteCredentialIsolationNote')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('connect.remoteLoopbackWarning')),
          findsNothing,
        );

        // Typing a remote URL and submitting without a token triggers empty-field
        // validation and sends zero network requests.
        await tester.enterText(
          find.byKey(const Key('connect.hubUrlField')),
          'https://remote.example.com',
        );
        await tester.pump();
        requestedClients.clear();

        await tester.tap(find.byKey(const Key('connect.submitButton')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('connect.errorBanner')), findsOneWidget);
        expect(requestedClients, isEmpty);
      },
    );

    testWidgets(
      'toggling between Local Hub and remote tabs preserves typed remote draft without copying local credentials',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _TestLocalHubSupervisor();
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        addTearDown(bloc.close);

        bloc.add(const ConnectionBootstrapped());
        await _waitFor(bloc, (s) => s.isConnected);
        bloc.add(const ConnectionSwitchRequested());
        await _waitFor(bloc, (s) => s.switchingHub);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: '598bce3'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('connect.mode.remote')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('connect.profileNameField')),
          '团队测试机',
        );
        await tester.enterText(
          find.byKey(const Key('connect.hubUrlField')),
          'https://staging.team.dev',
        );
        await tester.enterText(
          find.byKey(const Key('connect.tokenField')),
          'draft-remote-token',
        );
        await tester.pump();

        // Toggle back to local, then back to remote.
        await tester.tap(find.byKey(const Key('connect.mode.local')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('connect.localPanel')), findsOneWidget);

        await tester.tap(find.byKey(const Key('connect.mode.remote')));
        await tester.pumpAndSettle();

        final profileField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.profileNameField')),
        );
        final urlField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.hubUrlField')),
        );
        final tokenField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.tokenField')),
        );

        expect(profileField.controller?.text, '团队测试机');
        expect(urlField.controller?.text, 'https://staging.team.dev');
        expect(tokenField.controller?.text, 'draft-remote-token');
      },
    );

    testWidgets(
      'entering loopback URL on remote tab shows inline Local Hub prompt and switch button switches back to local tab',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final supervisor = _TestLocalHubSupervisor();
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        addTearDown(bloc.close);

        bloc.add(const ConnectionBootstrapped());
        await _waitFor(bloc, (s) => s.isConnected);
        bloc.add(const ConnectionSwitchRequested());
        await _waitFor(bloc, (s) => s.switchingHub);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: '598bce3'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('connect.mode.remote')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('connect.hubUrlField')),
          'http://127.0.0.1:8787',
        );
        await tester.pump();

        expect(
          find.byKey(const Key('connect.remoteLoopbackWarning')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('connect.switchToLocalTabButton')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('connect.switchToLocalTabButton')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('connect.localPanel')), findsOneWidget);
        expect(bloc.state.remoteProfiles, isEmpty);
      },
    );

    testWidgets(
      'connecting to a saved remote profile still populates remote form and succeeds',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        const savedProfile = HubProfile(
          id: 'remote:https%3A%2F%2Fstaging.team.dev',
          name: '团队测试机',
          mode: HubConnectionMode.remote,
          hubUrl: 'https://staging.team.dev',
          token: 'saved-remote-token',
          lastConnectedAtMs: 1000,
        );
        await storage.upsertProfile(savedProfile);

        final supervisor = _TestLocalHubSupervisor();
        final requested = <({String baseUrl, String token})>[];
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) {
            requested.add((baseUrl: baseUrl, token: token));
            return FakeTransport();
          },
        );
        addTearDown(bloc.close);

        bloc.add(const ConnectionBootstrapped());
        await _waitFor(bloc, (s) => s.isConnected);
        bloc.add(const ConnectionSwitchRequested());
        await _waitFor(bloc, (s) => s.switchingHub);
        requested.clear();

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: '598bce3'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('connect.mode.remote')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(Key('connect.profile.use.${savedProfile.id}')),
        );
        await _waitFor(
          bloc,
          (s) =>
              s.isConnected &&
              !s.switchingHub &&
              s.mode == HubConnectionMode.remote,
        );

        expect(bloc.state.hubUrl, 'https://staging.team.dev');
        expect(bloc.state.token, 'saved-remote-token');
        expect(
          requested.any(
            (r) =>
                r.baseUrl == 'https://staging.team.dev' &&
                r.token == 'saved-remote-token',
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'opening ConnectView while already connected to a remote Hub still shows that remote URL in remote tab',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveActiveMode(HubConnectionMode.remote);
        await storage.save(
          const ConnectionConfig(
            hubUrl: 'https://cloud.example.com',
            token: 'cloud-token',
          ),
        );

        final supervisor = _TestLocalHubSupervisor();
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        addTearDown(bloc.close);

        bloc.add(const ConnectionBootstrapped());
        await _waitFor(bloc, (s) => s.isConnected);
        bloc.add(const ConnectionSwitchRequested());
        await _waitFor(bloc, (s) => s.switchingHub);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: '598bce3'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final urlField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.hubUrlField')),
        );
        final tokenField = tester.widget<SaTextField>(
          find.byKey(const Key('connect.tokenField')),
        );
        expect(urlField.controller?.text, 'https://cloud.example.com');
        expect(tokenField.controller?.text, 'cloud-token');
      },
    );

    testWidgets('preserves existing behavior when localHubSupported is false', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: const UnsupportedLocalHubSupervisor(),
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      await tester.pumpWidget(
        _wrapApp(
          BlocProvider<ConnectionBloc>.value(
            value: bloc,
            child: const ConnectView(guiCommit: '598bce3'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final urlField = tester.widget<SaTextField>(
        find.byKey(const Key('connect.hubUrlField')),
      );
      expect(urlField.controller?.text, AppDefaults.defaultHubUrl);
      expect(urlField.hint, AppDefaults.defaultHubUrl);
      expect(
        find.byKey(const Key('connect.remoteLoopbackWarning')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('connect.remoteCredentialIsolationNote')),
        findsNothing,
      );
    });
  });

  group('ConnectionBloc local credential & profile guardrails', () {
    test('blocks remote whoami call when submitted token matches active local Hub token on a non-local URL', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _TestLocalHubSupervisor();
      final whoamiCalls = <({String baseUrl, String token})>[];
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) {
          whoamiCalls.add((baseUrl: baseUrl, token: token));
          return FakeTransport();
        },
      );
      addTearDown(bloc.close);

      bloc.add(const ConnectionBootstrapped());
      await _waitFor(bloc, (s) => s.isConnected);
      bloc.add(const ConnectionSwitchRequested());
      await _waitFor(bloc, (s) => s.switchingHub);
      whoamiCalls.clear();

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'https://untrusted.example.com',
          token: 'local-secret-token',
          mode: HubConnectionMode.remote,
        ),
      );
      final rejected = await _waitFor(
        bloc,
        (s) => s.errorMessage != null && !s.switchConnecting,
      );

      expect(whoamiCalls, isEmpty);
      expect(rejected.errorMessage, contains('本机服务访问令牌'));
      expect(rejected.isConnected, isTrue);
      expect(rejected.hubUrl, 'http://127.0.0.1:8787');
    });

    test('blocks remote connection using disk local Hub token even when disconnected', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      await storage.saveLocalHubPreferences(
        const LocalHubPreferences(autoStartOnLaunch: false),
      );
      final supervisor = _TestLocalHubSupervisor(
        credentials: const ConnectionConfig(
          hubUrl: 'http://127.0.0.1:8787',
          token: 'disk-local-token',
        ),
      );
      final clientCalls = <String>[];
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) {
          clientCalls.add('$baseUrl|$token');
          return FakeTransport();
        },
      );
      addTearDown(bloc.close);

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'https://evil.example.com',
          token: 'disk-local-token',
          mode: HubConnectionMode.remote,
        ),
      );
      final rejected = await _waitFor(
        bloc,
        (s) => s.phase == HubConnectionPhase.error && s.errorMessage != null,
      );

      expect(clientCalls, isEmpty);
      expect(rejected.token, isEmpty);
      expect(rejected.errorMessage, contains('本机服务访问令牌'));
    });

    test('does not upsert a duplicate remote: profile when connecting in remote mode to managed local Hub loopback URL', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _TestLocalHubSupervisor();
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      // Connect to managed local Hub first so local-default profile exists.
      bloc.add(const ConnectionBootstrapped());
      await _waitFor(bloc, (s) => s.isConnected);
      expect(bloc.state.savedProfiles.length, 1);
      expect(bloc.state.remoteProfiles, isEmpty);

      // Submitting http://127.0.0.1:8787 in remote mode must not create remote: profile.
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:8787',
          token: 'local-secret-token',
          mode: HubConnectionMode.remote,
          profileName: 'Duplicate Local',
        ),
      );
      await _waitFor(
        bloc,
        (s) => s.isConnected && s.mode == HubConnectionMode.remote,
      );

      expect(bloc.state.remoteProfiles, isEmpty);
      expect(
        storage.loadProfiles().where((p) => p.mode == HubConnectionMode.remote),
        isEmpty,
      );
      expect(storage.loadActiveMode(), HubConnectionMode.local);

      // Also verify localhost alias on the same port.
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:8787',
          token: 'local-secret-token',
          mode: HubConnectionMode.remote,
        ),
      );
      await _waitFor(
        bloc,
        (s) => s.isConnected && s.hubUrl == 'http://localhost:8787',
      );
      expect(bloc.state.remoteProfiles, isEmpty);
      expect(storage.loadActiveMode(), HubConnectionMode.local);
    });

    test('blocks remote whoami call when local Hub token is sent to an unmanaged loopback port (e.g. SSH tunnel)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _TestLocalHubSupervisor();
      final whoamiCalls = <({String baseUrl, String token})>[];
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) {
          whoamiCalls.add((baseUrl: baseUrl, token: token));
          return FakeTransport();
        },
      );
      addTearDown(bloc.close);

      bloc.add(const ConnectionBootstrapped());
      await _waitFor(bloc, (s) => s.isConnected);
      bloc.add(const ConnectionSwitchRequested());
      await _waitFor(bloc, (s) => s.switchingHub);
      whoamiCalls.clear();

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:9999',
          token: 'local-secret-token',
          mode: HubConnectionMode.remote,
        ),
      );
      final rejected = await _waitFor(
        bloc,
        (s) => s.errorMessage != null && !s.switchConnecting,
      );

      expect(whoamiCalls, isEmpty);
      expect(rejected.errorMessage, contains('本机服务访问令牌'));
      expect(rejected.isConnected, isTrue);
      expect(rejected.hubUrl, 'http://127.0.0.1:8787');
    });

    test(
      'exits cleanly if closed while awaiting _matchesLocalHubToken',
      () async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveLocalHubPreferences(
          const LocalHubPreferences(autoStartOnLaunch: false),
        );
        final credsCompleter = Completer<ConnectionConfig?>();
        final supervisor = _TestLocalHubSupervisor(
          onReadLocalCredentials: () => credsCompleter.future,
        );
        final clientCalls = <String>[];
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) {
            clientCalls.add('$baseUrl|$token');
            return FakeTransport();
          },
        );

        bloc.add(
          const ConnectionRequested(
            hubUrl: 'https://remote.example.com',
            token: 'disk-local-token',
            mode: HubConnectionMode.remote,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await bloc.close();
        credsCompleter.complete(
          const ConnectionConfig(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'disk-local-token',
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(clientCalls, isEmpty);
      },
    );

    test('still saves a remote: profile for a loopback URL on a different port (e.g. SSH tunnel)', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final supervisor = _TestLocalHubSupervisor();
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: supervisor,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      addTearDown(bloc.close);

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:9999',
          token: 'tunnel-token',
          mode: HubConnectionMode.remote,
          profileName: 'SSH Tunnel Hub',
        ),
      );
      await _waitFor(
        bloc,
        (s) => s.isConnected && s.hubUrl == 'http://127.0.0.1:9999',
      );

      expect(bloc.state.remoteProfiles.length, 1);
      expect(bloc.state.remoteProfiles.first.name, 'SSH Tunnel Hub');
      expect(bloc.state.remoteProfiles.first.hubUrl, 'http://127.0.0.1:9999');
    });
  });
}
