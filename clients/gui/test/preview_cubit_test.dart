import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/preview/state/preview_cubit.dart';

import 'support/fake_transport.dart';

Future<({ConnectionBloc conn, FakeTransport transport})> _makeConnectedBloc({
  bool admin = true,
  WorkspacePreviewStateView? initialPreviewState,
  List<PreviewLogEntryView> logs = const [],
}) async {
  final transport =
      FakeTransport(
          user: HubUser(login: admin ? 'admin' : 'member', admin: admin),
        )
        ..currentPreviewState = initialPreviewState
        ..currentPreviewLogs = logs;

  final conn = ConnectionBloc(
    clientFactory: ({required String baseUrl, required String token}) =>
        transport,
  );
  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:4100',
      token: 'test-token',
    ),
  );
  await conn.stream.firstWhere((s) => s.isConnected);
  return (conn: conn, transport: transport);
}

void main() {
  group('PreviewCubit state machine & busy tracking', () {
    test(
      'starts unconfigured when no project or rootPath is provided',
      () async {
        final (:conn, :transport) = await _makeConnectedBloc();
        addTearDown(conn.close);

        final cubit = PreviewCubit(connection: conn);
        addTearDown(cubit.close);

        expect(cubit.state.status, PreviewLoadStatus.unconfigured);
        expect(cubit.state.hasWorkspaceContext, isFalse);
        expect(cubit.state.mountMode, PreviewMountMode.fallback);
      },
    );

    test(
      'transitions loading -> ready and loading -> error with retryLastFailure',
      () async {
        final completer = Completer<WorkspacePreviewStateView>();
        final (:conn, :transport) = await _makeConnectedBloc();
        addTearDown(conn.close);

        transport.pendingPreviewStateCompleter = completer;

        final cubit = PreviewCubit(
          connection: conn,
          projectName: 'web-app',
          rootPath: '/repo/web',
        );
        addTearDown(cubit.close);

        expect(cubit.state.status, PreviewLoadStatus.loading);

        completer.completeError(
          const SuperAgentApiException(503, 'Preview supervisor unavailable'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(cubit.state.status, PreviewLoadStatus.error);
        expect(cubit.state.failure, isNotNull);
        expect(cubit.state.failure!.source, PreviewFailureSource.load);
        expect(cubit.state.failure!.message, isNotEmpty);

        // Retry after clearing error succeeds and moves to ready.
        transport.pendingPreviewStateCompleter = null;
        transport.currentPreviewState = const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
          servers: [
            PreviewServerStateView(
              name: 'web',
              framework: 'vite',
              command: 'npm run dev',
              cwd: '.',
              port: 3000,
              url: 'http://localhost:3000',
              status: 'running',
              approved: true,
            ),
          ],
        );

        await cubit.retryLastFailure();
        expect(cubit.state.status, PreviewLoadStatus.ready);
        expect(cubit.state.failure, isNull);
        expect(cubit.state.mountMode, PreviewMountMode.managedServer);
        expect(cubit.state.currentUrl, 'http://localhost:3000');
      },
    );

    test(
      'tracks independent per-action busy states without clobbering',
      () async {
        final (:conn, :transport) = await _makeConnectedBloc(
          initialPreviewState: const WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
            servers: [
              PreviewServerStateView(
                name: 'web',
                command: 'npm run dev',
                cwd: '.',
                port: 3000,
                url: 'http://localhost:3000',
                status: 'stopped',
                approved: true,
              ),
              PreviewServerStateView(
                name: 'api',
                command: 'npm run api',
                cwd: '.',
                port: 4000,
                url: 'http://localhost:4000',
                status: 'stopped',
                approved: true,
              ),
            ],
          ),
        );
        addTearDown(conn.close);

        final cubit = PreviewCubit(
          connection: conn,
          projectName: 'web-app',
          rootPath: '/repo/web',
        );
        addTearDown(cubit.close);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Capture intermediate busy states emitted during concurrent actions.
        final observedBusySnapshots = <Map<String, String>>[];
        final sub = cubit.stream.listen((s) {
          observedBusySnapshots.add(Map<String, String>.from(s.busyActions));
        });
        addTearDown(sub.cancel);

        await Future.wait([
          cubit.startServer('web', confirmed: true),
          cubit.verifyNow(),
        ]);

        expect(
          observedBusySnapshots.any(
            (m) => m.containsKey(PreviewCubit.serverActionKey('web')),
          ),
          isTrue,
        );
        expect(
          observedBusySnapshots.any(
            (m) => m.containsKey(PreviewCubit.actionVerify),
          ),
          isTrue,
        );
        expect(cubit.state.busyActions, isEmpty);
      },
    );

    test(
      'dismissFailure clears error while keeping ready workspace intact',
      () async {
        final (:conn, :transport) = await _makeConnectedBloc(
          initialPreviewState: const WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
            servers: [
              PreviewServerStateView(
                name: 'web',
                command: 'npm run dev',
                cwd: '.',
                port: 3000,
                url: 'http://localhost:3000',
                status: 'stopped',
                approved: true,
              ),
            ],
          ),
        );
        addTearDown(conn.close);

        final cubit = PreviewCubit(
          connection: conn,
          projectName: 'web-app',
          rootPath: '/repo/web',
        );
        addTearDown(cubit.close);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        transport.previewStartError = const SuperAgentApiException(
          500,
          'Port 3000 already in use',
        );
        await cubit.startServer('web', confirmed: true);

        expect(cubit.state.failure, isNotNull);
        expect(cubit.state.failure!.source, PreviewFailureSource.startServer);
        expect(cubit.state.failure!.targetServer, 'web');

        cubit.dismissFailure();
        expect(cubit.state.failure, isNull);
        expect(cubit.state.status, PreviewLoadStatus.ready);
      },
    );
  });

  group('PreviewMountMode & manual loopback', () {
    test('mounts manual loopback URL without a running managed server and rejects non-loopback', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: false,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(cubit.state.mountMode, PreviewMountMode.fallback);

      // Navigating to a manually started loopback URL enters manualLoopback mode.
      expect(cubit.navigateToUrl('http://127.0.0.1:5173/dashboard'), isTrue);
      expect(cubit.state.mountMode, PreviewMountMode.manualLoopback);
      expect(cubit.state.currentUrl, 'http://127.0.0.1:5173/dashboard');
      expect(cubit.state.failure, isNull);

      // Non-loopback URL is rejected with a structured failure without altering mountMode.
      expect(cubit.navigateToUrl('https://example.com/phishing'), isFalse);
      expect(cubit.state.mountMode, PreviewMountMode.manualLoopback);
      expect(cubit.state.currentUrl, 'http://127.0.0.1:5173/dashboard');
      expect(cubit.state.failure, isNotNull);
      expect(cubit.state.failure!.source, PreviewFailureSource.navigation);
    });
  });

  group('PreviewCubit live WebSocket log streaming & fallback', () {
    test('subscribes over WS, coalesces/dedupes logs, caps at 500, and filters by server/stream', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'initial boot',
            at: 1700000000000,
          ),
        ],
      );
      addTearDown(conn.close);

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(
        transport.calls.any((c) => c.startsWith('preview/logs/subscribe:')),
        isTrue,
      );
      expect(cubit.state.logs.map((e) => e.seq), [1]);

      // Emit duplicate seq 1 plus new seq 2 (stderr) and seq 3 (api stdout) in a burst.
      transport.emitPreviewLog(
        '/repo/web',
        const PreviewLogEntryView(
          seq: 1,
          server: 'web',
          stream: 'stdout',
          line: 'duplicate seq 1',
          at: 1700000000001,
        ),
      );
      transport.emitPreviewLog(
        '/repo/web',
        const PreviewLogEntryView(
          seq: 2,
          server: 'web',
          stream: 'stderr',
          line: 'Warning: deprecated API',
          at: 1700000000002,
        ),
      );
      transport.emitPreviewLog(
        '/repo/web',
        const PreviewLogEntryView(
          seq: 3,
          server: 'api',
          stream: 'stdout',
          line: 'API listening on :4000',
          at: 1700000000003,
        ),
      );
      // Unrelated workspace event should be ignored.
      transport.emitPreviewLog(
        '/repo/other',
        const PreviewLogEntryView(
          seq: 99,
          server: 'other',
          stream: 'stdout',
          line: 'ignore me',
          at: 1700000000004,
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 90));

      expect(cubit.state.logs.map((e) => e.seq), [1, 2, 3]);
      expect(cubit.state.lastLogSeq, 3);

      // Filter by stderr only.
      cubit.toggleLogStreamFilter('stdout');
      expect(cubit.state.filteredLogs.map((e) => e.seq), [2]);

      // Re-enable stdout and filter by server 'api'.
      cubit.toggleLogStreamFilter('stdout');
      cubit.setLogServerFilter('api');
      expect(cubit.state.filteredLogs.map((e) => e.seq), [3]);

      // Verify 500-entry cap on large burst.
      cubit.setLogServerFilter(null);
      for (int i = 4; i <= 560; i++) {
        transport.emitPreviewLog(
          '/repo/web',
          PreviewLogEntryView(
            seq: i,
            server: 'web',
            stream: 'stdout',
            line: 'line $i',
            at: 1700000000000 + i,
          ),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(cubit.state.logs.length, 500);
      expect(cubit.state.logs.first.seq, 61);
      expect(cubit.state.logs.last.seq, 560);

      // Closing logs unsubscribes on the Hub.
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(transport.calls, contains('preview/logs/unsubscribe'));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
    });

    test(
      'falls back to polling when preview log streaming is unavailable',
      () async {
        final (:conn, :transport) = await _makeConnectedBloc(
          initialPreviewState: const WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
          ),
          logs: const [
            PreviewLogEntryView(
              seq: 1,
              server: 'web',
              stream: 'stdout',
              line: 'polled line',
              at: 1700000000000,
            ),
          ],
        );
        addTearDown(conn.close);
        transport.previewLogStreamingSupported = false;

        final cubit = PreviewCubit(
          connection: conn,
          projectName: 'web-app',
          rootPath: '/repo/web',
        );
        addTearDown(cubit.close);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        cubit.toggleLogsDrawer();
        await Future<void>.delayed(const Duration(milliseconds: 40));

        expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);
        expect(cubit.state.logs.map((e) => e.line), ['polled line']);
      },
    );

    test('falls back to polling on WS drop and backfills via afterSeq on WS reconnect', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'line 1',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
        logPollFallbackInterval: const Duration(milliseconds: 30),
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(cubit.state.lastLogSeq, 1);

      // WS drops -> falls back to polling and picks up seq 2.
      transport.currentPreviewLogs = const [
        PreviewLogEntryView(
          seq: 1,
          server: 'web',
          stream: 'stdout',
          line: 'line 1',
          at: 1700000000001,
        ),
        PreviewLogEntryView(
          seq: 2,
          server: 'web',
          stream: 'stdout',
          line: 'line 2 polled',
          at: 1700000000002,
        ),
      ];
      transport.setWebSocketState(WebSocketConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);
      expect(cubit.state.logs.map((e) => e.seq), [1, 2]);
      expect(cubit.state.lastLogSeq, 2);

      // WS reconnects -> re-subscribes and backfills with afterSeq == 2.
      transport.currentPreviewLogs = [
        ...transport.currentPreviewLogs,
        const PreviewLogEntryView(
          seq: 3,
          server: 'web',
          stream: 'stdout',
          line: 'line 3 backfilled',
          at: 1700000000003,
        ),
      ];
      transport.previewLogsAfterSeqs.clear();
      transport.setWebSocketState(WebSocketConnectionState.connected);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(transport.previewLogsAfterSeqs, contains(2));
      expect(cubit.state.logs.map((e) => e.seq), [1, 2, 3]);
    });

    test('unsubscribes on server when drawer closes while subscribeLogs is in flight', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      final subscribeCompleter = Completer<bool>();
      transport.onPreviewSubscribeLogs = ({String? project, String? path}) =>
          subscribeCompleter.future;

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Open drawer -> subscribeLogs is in flight.
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(
        transport.calls.any((c) => c.startsWith('preview/logs/subscribe:')),
        isTrue,
      );

      // Close drawer before subscribeLogs resolves.
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(transport.calls, isNot(contains('preview/logs/unsubscribe')));

      // Late subscribe resolution triggers cleanup unsubscribe.
      subscribeCompleter.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.calls, contains('preview/logs/unsubscribe'));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
    });

    test('rapid drawer close and reopen sends unsubscribe before the new subscribe', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Open drawer and wait for initial subscription.
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);

      transport.calls.clear();
      // Rapidly close then reopen synchronously.
      cubit.toggleLogsDrawer();
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final logCalls = transport.calls
          .where((c) => c.startsWith('preview/logs/'))
          .toList();
      expect(logCalls.length, greaterThanOrEqualTo(2));
      expect(logCalls.first, 'preview/logs/unsubscribe');
      expect(logCalls[1], startsWith('preview/logs/subscribe:'));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
    });

    test('polls preview/logs while logsOpen is true for starting and running servers, and stops when drawer closes or all servers stop', () async {
      WorkspacePreviewStateView makeWorkspace(String status) =>
          WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
            servers: [
              PreviewServerStateView(
                name: 'web',
                command: 'npm run dev',
                cwd: '.',
                port: 3000,
                url: 'http://localhost:3000',
                status: status,
                approved: true,
              ),
            ],
          );

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: makeWorkspace('starting'),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'starting boot',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);
      transport.previewLogStreamingSupported = false;

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
        logPollFallbackInterval: const Duration(milliseconds: 25),
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1. Open drawer while server is starting -> polls preview/logs immediately and on cadence.
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);
      expect(cubit.state.logs.map((e) => e.seq), [1]);

      transport.currentPreviewLogs = const [
        PreviewLogEntryView(
          seq: 1,
          server: 'web',
          stream: 'stdout',
          line: 'starting boot',
          at: 1700000000001,
        ),
        PreviewLogEntryView(
          seq: 2,
          server: 'web',
          stream: 'stdout',
          line: 'still starting',
          at: 1700000000002,
        ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(cubit.state.logs.map((e) => e.seq), [1, 2]);

      // 2. Server transitions to running -> continues polling.
      transport.currentPreviewState = makeWorkspace('running');
      await cubit.refresh(silent: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);

      transport.currentPreviewLogs = [
        ...transport.currentPreviewLogs,
        const PreviewLogEntryView(
          seq: 3,
          server: 'web',
          stream: 'stdout',
          line: 'server running',
          at: 1700000000003,
        ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(cubit.state.logs.map((e) => e.seq), [1, 2, 3]);

      // 3. Stopping the server via stopServer backfills shutdown tail logs
      //    while logsOpen is true, then stops periodic polling.
      transport.currentPreviewLogs = [
        ...transport.currentPreviewLogs,
        const PreviewLogEntryView(
          seq: 4,
          server: 'web',
          stream: 'stdout',
          line: 'shutdown tail log',
          at: 1700000000004,
        ),
      ];
      await cubit.stopServer('web');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(cubit.state.logs.map((e) => e.seq), [1, 2, 3, 4]);
      transport.previewLogsAfterSeqs.clear();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(transport.previewLogsAfterSeqs, isEmpty);

      // 4. Server restarts to running -> resumes polling; closing drawer stops polling.
      transport.currentPreviewState = makeWorkspace('running');
      await cubit.refresh(silent: true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);

      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.logsOpen, isFalse);
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      transport.previewLogsAfterSeqs.clear();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(transport.previewLogsAfterSeqs, isEmpty);
    });
  });

  group('PreviewCubit tab visibility gating', () {
    test('pauses WS streaming on setTabActive(false) with zero hidden emissions/RPCs and backfills via afterSeq on setTabActive(true)', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'line 1',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(cubit.state.logs.map((e) => e.seq), [1]);
      expect(cubit.state.lastLogSeq, 1);

      // Hide tab: tears down transport, unsubscribes, and preserves logs/seq.
      transport.calls.clear();
      cubit.setTabActive(false);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(cubit.state.logsOpen, isTrue);
      expect(cubit.state.logs.map((e) => e.seq), [1]);
      expect(cubit.state.lastLogSeq, 1);
      expect(transport.calls, contains('preview/logs/unsubscribe'));

      // Measure background activity while hidden: zero RPCs and zero state emissions.
      transport.calls.clear();
      var hiddenEmissions = 0;
      final sub = cubit.stream.listen((_) => hiddenEmissions++);
      addTearDown(sub.cancel);

      transport.emitPreviewLog(
        '/repo/web',
        const PreviewLogEntryView(
          seq: 2,
          server: 'web',
          stream: 'stdout',
          line: 'line 2 while hidden',
          at: 1700000000002,
        ),
      );
      transport.emitPreviewLog(
        '/repo/web',
        const PreviewLogEntryView(
          seq: 3,
          server: 'web',
          stream: 'stderr',
          line: 'line 3 while hidden',
          at: 1700000000003,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final hiddenLogRpcs = transport.calls
          .where((c) => c.startsWith('preview/logs'))
          .length;
      expect(hiddenEmissions, 0);
      expect(hiddenLogRpcs, 0);

      // Reactivate tab: resubscribes and backfills missed lines via afterSeq == 1.
      transport.currentPreviewLogs = const [
        PreviewLogEntryView(
          seq: 1,
          server: 'web',
          stream: 'stdout',
          line: 'line 1',
          at: 1700000000001,
        ),
        PreviewLogEntryView(
          seq: 2,
          server: 'web',
          stream: 'stdout',
          line: 'line 2 while hidden',
          at: 1700000000002,
        ),
        PreviewLogEntryView(
          seq: 3,
          server: 'web',
          stream: 'stderr',
          line: 'line 3 while hidden',
          at: 1700000000003,
        ),
      ];
      transport.previewLogsAfterSeqs.clear();
      cubit.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(transport.previewLogsAfterSeqs, contains(1));
      expect(cubit.state.logs.map((e) => e.seq), [1, 2, 3]);
      expect(cubit.state.lastLogSeq, 3);
    });

    test('pauses polling fallback on setTabActive(false) with zero hidden logs RPCs and emissions, then resumes with afterSeq backfill', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'polled line 1',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);
      transport.previewLogStreamingSupported = false;

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
        logPollFallbackInterval: const Duration(milliseconds: 25),
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);
      expect(cubit.state.logs.map((e) => e.seq), [1]);

      // Hide tab: stops polling timer and emits idle.
      cubit.setTabActive(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);

      // Wait across multiple poll intervals while hidden: zero RPCs and zero state emissions.
      transport.calls.clear();
      transport.currentPreviewLogs = const [
        PreviewLogEntryView(
          seq: 1,
          server: 'web',
          stream: 'stdout',
          line: 'polled line 1',
          at: 1700000000001,
        ),
        PreviewLogEntryView(
          seq: 2,
          server: 'web',
          stream: 'stdout',
          line: 'polled line 2 while hidden',
          at: 1700000000002,
        ),
      ];
      var hiddenEmissions = 0;
      final sub = cubit.stream.listen((_) => hiddenEmissions++);
      addTearDown(sub.cancel);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      final hiddenLogsRpcs = transport.calls
          .where((c) => c.startsWith('preview/logs'))
          .length;
      expect(hiddenLogsRpcs, 0);
      expect(hiddenEmissions, 0);

      // Reactivate tab: resumes polling and backfills via afterSeq == 1.
      transport.previewLogsAfterSeqs.clear();
      cubit.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);
      expect(transport.previewLogsAfterSeqs, contains(1));
      expect(cubit.state.logs.map((e) => e.seq), [1, 2]);
      expect(cubit.state.lastLogSeq, 2);
    });

    test('ignores WS drop and reconnect while hidden and cleanly starts polling or streaming on reactivation', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'line 1',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
        logPollFallbackInterval: const Duration(milliseconds: 30),
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);

      // Hide tab.
      cubit.setTabActive(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);

      transport.calls.clear();
      var hiddenLogEmissions = 0;
      var prevLogs = cubit.state.logs;
      var prevTransportMode = cubit.state.logTransportMode;
      final sub = cubit.stream.listen((s) {
        if (s.logs != prevLogs || s.logTransportMode != prevTransportMode) {
          hiddenLogEmissions++;
          prevLogs = s.logs;
          prevTransportMode = s.logTransportMode;
        }
      });
      addTearDown(sub.cancel);

      // WS drops then reconnects while hidden -> no transport restart or log emissions.
      transport.setWebSocketState(WebSocketConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      transport.setWebSocketState(WebSocketConnectionState.connected);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(
        transport.calls.where((c) => c.startsWith('preview/logs')),
        isEmpty,
      );
      expect(hiddenLogEmissions, 0);

      // WS drops again while hidden -> reactivating should start polling cleanly.
      transport.setWebSocketState(WebSocketConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);

      cubit.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);

      // Hide again, reconnect WS while hidden, then reactivate -> resubscribes over WS.
      cubit.setTabActive(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);

      transport.calls.clear();
      transport.setWebSocketState(WebSocketConnectionState.connected);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(
        transport.calls.where((c) => c.startsWith('preview/logs')),
        isEmpty,
      );

      cubit.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(
        transport.calls.any((c) => c.startsWith('preview/logs/subscribe:')),
        isTrue,
      );
    });

    test('unsubscribes on server when tab hides while subscribeLogs is in flight', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      final subscribeCompleter = Completer<bool>();
      transport.onPreviewSubscribeLogs = ({String? project, String? path}) =>
          subscribeCompleter.future;

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Open drawer -> subscribeLogs is in flight.
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(
        transport.calls.any((c) => c.startsWith('preview/logs/subscribe:')),
        isTrue,
      );

      // Hide tab before subscribeLogs resolves.
      cubit.setTabActive(false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(transport.calls, isNot(contains('preview/logs/unsubscribe')));

      // Late subscribe resolution triggers cleanup unsubscribe and keeps idle.
      subscribeCompleter.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.calls, contains('preview/logs/unsubscribe'));
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
    });

    test('starts idle when constructed with isActive: false and activates when shown', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'line 1',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);

      final cubit = PreviewCubit(
        connection: conn,
        projectName: 'web-app',
        rootPath: '/repo/web',
        isActive: false,
      );
      addTearDown(cubit.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      transport.calls.clear();
      cubit.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(cubit.state.logsOpen, isTrue);
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(
        transport.calls.where((c) => c.startsWith('preview/logs')),
        isEmpty,
      );

      cubit.setTabActive(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(cubit.state.logs.map((e) => e.seq), [1]);
    });

    test('stale unsubscribe from Tab A uses its own token and does not cancel Tab B active stream', () async {
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/a',
          configPath: '/repo/a/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      final tabASubCompleter = Completer<bool>();
      transport.onPreviewSubscribeLogs = ({String? project, String? path}) {
        if (project == 'app-a') {
          return tabASubCompleter.future;
        }
        return Future<bool>.value(true);
      };

      final cubitA = PreviewCubit(
        connection: conn,
        projectName: 'app-a',
        rootPath: '/repo/a',
        isActive: true,
      );
      addTearDown(cubitA.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      transport.currentPreviewState = const WorkspacePreviewStateView(
        workspaceRoot: '/repo/b',
        configPath: '/repo/b/.superagent/launch.json',
        hasConfig: true,
        autoVerify: true,
      );
      final cubitB = PreviewCubit(
        connection: conn,
        projectName: 'app-b',
        rootPath: '/repo/b',
        isActive: false,
      );
      addTearDown(cubitB.close);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Tab A opens logs -> subscribeLogs('/repo/a') is in flight with tokenA.
      cubitA.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(transport.previewSubscribeTokens, hasLength(1));
      final tokenA = transport.previewSubscribeTokens.single;
      expect(tokenA, isNotNull);

      // Before Tab A's subscribe resolves, switch to Tab B and open Tab B's logs.
      cubitA.setTabActive(false);
      cubitB.setTabActive(true);
      cubitB.toggleLogsDrawer();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(transport.previewSubscribeTokens, hasLength(2));
      final tokenB = transport.previewSubscribeTokens[1];
      expect(tokenB, isNotNull);
      expect(tokenB, isNot(tokenA));
      expect(cubitB.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(transport.activePreviewLogSubToken, tokenB);

      // Now Tab A's stale subscribeLogs resolves true -> Tab A sends unsubscribe(token: tokenA).
      tabASubCompleter.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(cubitA.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(transport.previewUnsubscribeTokens, contains(tokenA));
      // Tab B's active subscription token must remain intact.
      expect(transport.activePreviewLogSubToken, tokenB);
      expect(cubitB.state.logTransportMode, PreviewLogTransportMode.streaming);

      // Live log pushed for /repo/b is still received by Tab B.
      transport.emitPreviewLog(
        '/repo/b',
        const PreviewLogEntryView(
          seq: 10,
          server: 'web-b',
          stream: 'stdout',
          line: 'tab B still streaming',
          at: 1700000000010,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        cubitB.state.logs.map((e) => e.line),
        contains('tab B still streaming'),
      );
    });

    test(
      'saveConfig syncs log transport and backfills when logs drawer is open',
      () async {
        final (:conn, :transport) = await _makeConnectedBloc(
          initialPreviewState: const WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
            servers: [
              PreviewServerStateView(
                name: 'web',
                framework: 'node',
                command: 'npm run dev',
                cwd: '.',
                port: 3000,
                url: 'http://127.0.0.1:3000',
                status: 'running',
              ),
            ],
          ),
        );
        transport.previewLogStreamingSupported = false;
        addTearDown(conn.close);

        final cubit = PreviewCubit(
          connection: conn,
          projectName: 'web-app',
          rootPath: '/repo/web',
        );
        addTearDown(cubit.close);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        cubit.toggleLogsDrawer();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(cubit.state.logTransportMode, PreviewLogTransportMode.polling);

        transport.calls.clear();
        final saved = await cubit.saveConfig(
          const LaunchConfigView(
            version: 1,
            autoVerify: true,
            servers: [
              LaunchServerConfigView(
                name: 'web',
                framework: 'node',
                command: 'npm run dev -- --port 3001',
                cwd: '.',
                port: 3001,
                url: 'http://127.0.0.1:3001',
              ),
            ],
          ),
          confirmed: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(saved, isTrue);
        expect(
          transport.calls.where((c) => c.startsWith('preview/logs:')),
          isNotEmpty,
        );
        expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      },
    );
  });
}
