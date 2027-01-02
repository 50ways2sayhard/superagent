import 'dart:async';
import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:superagent_gui/core/config/app_defaults.dart';
import 'package:superagent_gui/core/models/hub_error.dart';
import 'package:superagent_gui/core/models/terminal_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/data/repositories/hub_repositories.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/terminal/ui/terminal_tab.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support/fake_repositories.dart';
import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

class _ScheduledTimer implements Timer {
  final Duration duration;
  final void Function() callback;
  bool _active = true;

  _ScheduledTimer(this.duration, this.callback);

  @override
  bool get isActive => _active;

  @override
  int get tick => _active ? 0 : 1;

  @override
  void cancel() {
    _active = false;
  }

  void fire() {
    if (!_active) return;
    _active = false;
    callback();
  }
}

class _ControllableWsChannel extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final StreamChannelController<dynamic> controller =
      StreamChannelController<dynamic>();
  final Completer<void> readyCompleter = Completer<void>();
  bool closed = false;

  _ControllableWsChannel({bool autoReady = true}) {
    if (autoReady) {
      readyCompleter.complete();
    }
  }

  @override
  Stream<dynamic> get stream => controller.foreign.stream;

  @override
  WebSocketSink get sink =>
      _TrackingWsSink(controller.foreign.sink, onClose: () => closed = true);

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Future<void> get ready => readyCompleter.future;

  void emitServerFrame(dynamic data) {
    controller.local.sink.add(data);
  }

  void drop({bool withError = false}) {
    if (withError) {
      controller.local.sink.addError(Exception('ws dropped'));
    }
    unawaited(controller.local.sink.close());
  }
}

class _TrackingWsSink implements WebSocketSink {
  final StreamSink<dynamic> _inner;
  final VoidCallback onClose;

  _TrackingWsSink(this._inner, {required this.onClose});

  @override
  void add(dynamic data) => _inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<dynamic> addStream(Stream<dynamic> stream) => _inner.addStream(stream);

  @override
  Future<dynamic> close([int? closeCode, String? closeReason]) {
    onClose();
    return _inner.close();
  }

  @override
  Future<dynamic> get done => _inner.done;
}

class _ControllableTerminalRepository implements TerminalRepository {
  int createCalls = 0;
  int listCalls = 0;
  int wsConnectCalls = 0;
  final List<String> deletedSessionIds = [];
  final List<TerminalSessionView> activeSessions = [];
  final List<_ControllableWsChannel> openedChannels = [];

  Completer<TerminalSessionView>? nextCreateCompleter;
  Object? nextListError;
  bool nextWsAutoReady = true;

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  }) async {
    createCalls++;
    if (nextCreateCompleter != null) {
      final completer = nextCreateCompleter!;
      nextCreateCompleter = null;
      final view = await completer.future;
      activeSessions.add(view);
      return view;
    }
    final view = TerminalSessionView(
      sessionId: 'term-$createCalls',
      cwd: cwd ?? '/tmp',
      cols: cols,
      rows: rows,
      shell: shell ?? '/bin/zsh',
    );
    activeSessions.add(view);
    return view;
  }

  @override
  Future<List<TerminalSessionView>> listTerminalSessions() async {
    listCalls++;
    if (nextListError != null) {
      throw nextListError!;
    }
    return List<TerminalSessionView>.of(activeSessions);
  }

  @override
  Future<void> deleteTerminalSession(String sessionId) async {
    deletedSessionIds.add(sessionId);
    activeSessions.removeWhere((s) => s.sessionId == sessionId);
  }

  @override
  WebSocketChannel connectTerminalWs(String sessionId) {
    wsConnectCalls++;
    final channel = _ControllableWsChannel(autoReady: nextWsAutoReady);
    openedChannels.add(channel);
    return channel;
  }
}

void main() {
  group('TerminalTabSession state machine', () {
    test('missing session in listTerminalSessions stops retrying and enters error with message', () async {
      final repo = _ControllableTerminalRepository();
      final timers = <_ScheduledTimer>[];
      final session = TerminalTabSession(
        tabId: 'tab-1',
        cwd: '/tmp',
        repository: () => repo,
        adapter: FakeTerminalEmulatorAdapter(),
        reconnectDelay: const Duration(seconds: 2),
        reconnectMaxDelay: const Duration(seconds: 30),
        reconnectMaxAttempts: 5,
        reconnectRandom: () => 1.0,
        reconnectTimerFactory: (d, cb) {
          final t = _ScheduledTimer(d, cb);
          timers.add(t);
          return t;
        },
      );
      addTearDown(session.disposeSession);

      await session.ensureStarted();
      await pumpEventQueue(times: 10);
      expect(session.status, TerminalSessionStatus.running);
      expect(session.sessionId, 'term-1');
      expect(repo.wsConnectCalls, 1);

      // Simulate Hub restart: remote session list is now empty, then WS drops.
      repo.activeSessions.clear();
      repo.openedChannels.last.drop(withError: true);
      await pumpEventQueue(times: 10);

      expect(session.status, TerminalSessionStatus.reconnecting);
      expect(timers, hasLength(1));

      // Fire the reconnect timer; session verification sees term-1 is gone.
      timers.single.fire();
      await pumpEventQueue(times: 10);

      expect(repo.listCalls, 1);
      expect(repo.wsConnectCalls, 1); // Never re-opened WS for stale id.
      expect(repo.createCalls, 1); // Never silently created a new PTY.
      expect(session.status, TerminalSessionStatus.error);
      expect(session.sessionId, isNull);
      expect(session.errorMessage, isNotNull);
      expect(session.errorMessage!.trim(), isNotEmpty);
      expect(timers, hasLength(1)); // No further reconnect timers scheduled.
    });

    test(
      'Hub 404 from listTerminalSessions stops retrying and enters error',
      () async {
        final repo = _ControllableTerminalRepository();
        final timers = <_ScheduledTimer>[];
        final session = TerminalTabSession(
          tabId: 'tab-404',
          cwd: '/tmp',
          repository: () => repo,
          adapter: FakeTerminalEmulatorAdapter(),
          reconnectDelay: const Duration(seconds: 2),
          reconnectMaxDelay: const Duration(seconds: 30),
          reconnectMaxAttempts: 5,
          reconnectRandom: () => 1.0,
          reconnectTimerFactory: (d, cb) {
            final t = _ScheduledTimer(d, cb);
            timers.add(t);
            return t;
          },
        );
        addTearDown(session.disposeSession);

        await session.ensureStarted();
        await pumpEventQueue(times: 10);
        expect(session.status, TerminalSessionStatus.running);

        repo.nextListError = const SuperAgentApiException(404, 'Not Found');
        repo.openedChannels.last.drop();
        await pumpEventQueue(times: 10);

        expect(timers, hasLength(1));
        timers.single.fire();
        await pumpEventQueue(times: 10);

        expect(session.status, TerminalSessionStatus.error);
        expect(session.sessionId, isNull);
        expect(session.errorMessage, isNotNull);
        expect(session.errorMessage!.trim(), isNotEmpty);
        expect(timers, hasLength(1));
      },
    );

    test('repeated transient WebSocket drops back off exponentially, stop at max attempts, and transition to error', () async {
      final repo = _ControllableTerminalRepository();
      final timers = <_ScheduledTimer>[];
      final session = TerminalTabSession(
        tabId: 'tab-backoff',
        cwd: '/tmp',
        repository: () => repo,
        adapter: FakeTerminalEmulatorAdapter(),
        reconnectDelay: const Duration(seconds: 2),
        reconnectMaxDelay: const Duration(seconds: 10),
        reconnectMaxAttempts: 4,
        reconnectRandom: () => 1.0,
        reconnectTimerFactory: (d, cb) {
          final t = _ScheduledTimer(d, cb);
          timers.add(t);
          return t;
        },
      );
      addTearDown(session.disposeSession);

      await session.ensureStarted();
      await pumpEventQueue(times: 10);
      expect(session.status, TerminalSessionStatus.running);

      // Subsequent reconnect WS attempts never become ready and immediately drop.
      repo.nextWsAutoReady = false;

      // Initial drop schedules attempt 1 (2s).
      repo.openedChannels.last.drop(withError: true);
      await pumpEventQueue(times: 10);
      expect(session.status, TerminalSessionStatus.reconnecting);
      expect(timers.map((t) => t.duration), [const Duration(seconds: 2)]);

      // Attempt 1 fires -> opens WS -> drops -> schedules attempt 2 (4s).
      timers.last.fire();
      await pumpEventQueue(times: 10);
      repo.openedChannels.last.drop(withError: true);
      await pumpEventQueue(times: 10);
      expect(timers.map((t) => t.duration), [
        const Duration(seconds: 2),
        const Duration(seconds: 4),
      ]);

      // Attempt 2 fires -> opens WS -> drops -> schedules attempt 3 (8s).
      timers.last.fire();
      await pumpEventQueue(times: 10);
      repo.openedChannels.last.drop(withError: true);
      await pumpEventQueue(times: 10);
      expect(timers.map((t) => t.duration), [
        const Duration(seconds: 2),
        const Duration(seconds: 4),
        const Duration(seconds: 8),
      ]);

      // Attempt 3 fires -> opens WS -> drops -> schedules attempt 4 (capped at 10s).
      timers.last.fire();
      await pumpEventQueue(times: 10);
      repo.openedChannels.last.drop(withError: true);
      await pumpEventQueue(times: 10);
      expect(timers.map((t) => t.duration), [
        const Duration(seconds: 2),
        const Duration(seconds: 4),
        const Duration(seconds: 8),
        const Duration(seconds: 10),
      ]);

      // Attempt 4 fires -> opens WS -> drops -> budget exhausted -> error.
      timers.last.fire();
      await pumpEventQueue(times: 10);
      repo.openedChannels.last.drop(withError: true);
      await pumpEventQueue(times: 10);

      expect(timers, hasLength(4));
      expect(session.status, TerminalSessionStatus.error);
      expect(session.sessionId, isNull);
      expect(session.errorMessage, isNotNull);
      expect(session.errorMessage!.trim(), isNotEmpty);
    });

    test(
      'reconnect attempt counter resets to zero after reaching running',
      () async {
        final repo = _ControllableTerminalRepository();
        final timers = <_ScheduledTimer>[];
        final session = TerminalTabSession(
          tabId: 'tab-reset',
          cwd: '/tmp',
          repository: () => repo,
          adapter: FakeTerminalEmulatorAdapter(),
          reconnectDelay: const Duration(seconds: 2),
          reconnectMaxDelay: const Duration(seconds: 30),
          reconnectMaxAttempts: 3,
          reconnectRandom: () => 1.0,
          reconnectTimerFactory: (d, cb) {
            final t = _ScheduledTimer(d, cb);
            timers.add(t);
            return t;
          },
        );
        addTearDown(session.disposeSession);

        await session.ensureStarted();
        await pumpEventQueue(times: 10);

        // First drop -> attempt 1 (2s).
        repo.nextWsAutoReady = false;
        repo.openedChannels.last.drop();
        await pumpEventQueue(times: 10);
        expect(session.reconnectAttempts, 1);

        // Fire attempt 1 -> reconnect succeeds and becomes ready!
        repo.nextWsAutoReady = true;
        timers.last.fire();
        await pumpEventQueue(times: 10);
        expect(session.status, TerminalSessionStatus.running);
        expect(session.reconnectAttempts, 0);

        // Next drop starts back at 2s (attempt 1), not 4s.
        repo.openedChannels.last.drop();
        await pumpEventQueue(times: 10);
        expect(timers.last.duration, const Duration(seconds: 2));
        expect(session.reconnectAttempts, 1);
      },
    );

    test('server error frame transitions to error, closes channel, and stays in error after socket closure', () async {
      final repo = _ControllableTerminalRepository();
      final timers = <_ScheduledTimer>[];
      final statusHistory = <TerminalSessionStatus>[];
      repo.nextWsAutoReady = false;

      final session = TerminalTabSession(
        tabId: 'tab-err',
        cwd: '/tmp',
        repository: () => repo,
        adapter: FakeTerminalEmulatorAdapter(),
        reconnectDelay: const Duration(seconds: 2),
        reconnectTimerFactory: (d, cb) {
          final t = _ScheduledTimer(d, cb);
          timers.add(t);
          return t;
        },
      );
      session.addListener(() => statusHistory.add(session.status));
      addTearDown(session.disposeSession);

      await session.ensureStarted();
      await pumpEventQueue(times: 10);
      expect(session.status, TerminalSessionStatus.connecting);

      final channel = repo.openedChannels.single;
      statusHistory.clear();

      // Deliver server error frame followed immediately by socket closure.
      channel.emitServerFrame(
        jsonEncode({'type': 'error', 'message': 'PTY spawn failed'}),
      );
      channel.drop();
      // Even if ready resolves late, epoch check prevents flipping to running.
      channel.readyCompleter.complete();
      await pumpEventQueue(times: 10);

      expect(session.status, TerminalSessionStatus.error);
      expect(session.errorMessage, 'PTY spawn failed');
      expect(channel.closed, isTrue);
      expect(timers, isEmpty);
      expect(statusHistory, isNot(contains(TerminalSessionStatus.running)));
      expect(
        statusHistory,
        isNot(contains(TerminalSessionStatus.reconnecting)),
      );
    });

    test(
      'concurrent restart() calls execute createTerminalSession only once',
      () async {
        final repo = _ControllableTerminalRepository();
        final session = TerminalTabSession(
          tabId: 'tab-restart',
          cwd: '/tmp',
          repository: () => repo,
          adapter: FakeTerminalEmulatorAdapter(),
        );
        addTearDown(session.disposeSession);

        await session.ensureStarted();
        await pumpEventQueue(times: 10);
        expect(repo.createCalls, 1);
        expect(session.isRestarting, isFalse);

        // Hold the next createTerminalSession in flight.
        final pendingCreate = Completer<TerminalSessionView>();
        repo.nextCreateCompleter = pendingCreate;

        final r1 = session.restart();
        final r2 = session.restart();
        final r3 = session.restart();

        expect(session.isRestarting, isTrue);
        await pumpEventQueue(times: 10);
        expect(repo.createCalls, 2); // Only 1 restart create in flight.

        pendingCreate.complete(
          const TerminalSessionView(
            sessionId: 'term-restarted',
            cwd: '/tmp',
            cols: 80,
            rows: 24,
            shell: '/bin/zsh',
          ),
        );
        await Future.wait([r1, r2, r3]);
        await pumpEventQueue(times: 10);

        expect(session.isRestarting, isFalse);
        expect(repo.createCalls, 2);
        expect(session.sessionId, 'term-restarted');
        expect(session.status, TerminalSessionStatus.running);
      },
    );

    test('AppDefaults exposes bounded terminal reconnect constants', () {
      expect(
        AppDefaults.defaultTerminalReconnectDelay,
        const Duration(seconds: 2),
      );
      expect(
        AppDefaults.defaultTerminalReconnectMaxDelay,
        greaterThan(AppDefaults.defaultTerminalReconnectDelay),
      );
      expect(AppDefaults.defaultTerminalReconnectMaxAttempts, greaterThan(0));
    });
  });

  group('TerminalTab widget', () {
    Widget wrapTab(TerminalSessionRegistry registry, {String tabId = 't1'}) {
      final fTheme = systemCjkLightDesktopTheme;
      return MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          extensions: const [AppVisualTokens.light],
        ),
        home: AppTheme(
          data: fTheme,
          child: RepositoryProvider<TerminalSessionRegistry>.value(
            value: registry,
            child: Scaffold(
              body: SizedBox(
                width: 600,
                height: 400,
                child: TerminalTab(tabId: tabId, cwd: '/tmp', monoFontSize: 12),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets(
      'renders error pane on server error frame, disables controls while restarting/connecting, and recovers via retry',
      (tester) async {
        final repo = _ControllableTerminalRepository();
        final port = FakeConnectionSessionPort(
          connected: true,
          repositories: HubRepositories.fromTransport(FakeTransport()),
        );
        // Replace terminal repository with our controllable one.
        final customRepos = HubRepositories(
          tickets: port.currentSession.repositories!.tickets,
          plans: port.currentSession.repositories!.plans,
          conversation: port.currentSession.repositories!.conversation,
          governance: port.currentSession.repositories!.governance,
          insights: port.currentSession.repositories!.insights,
          workspaceFs: port.currentSession.repositories!.workspaceFs,
          terminal: repo,
        );
        port.connect(repositories: customRepos);
        addTearDown(port.dispose);

        final registry = TerminalSessionRegistry(
          connection: port,
          adapterFactory: FakeTerminalEmulatorAdapter.new,
          reconnectDelay: const Duration(seconds: 2),
        );
        addTearDown(registry.dispose);

        await tester.pumpWidget(wrapTab(registry));
        await tester.pump(); // post-frame ensureStarted
        await tester.pumpAndSettle();

        expect(repo.createCalls, 1);
        expect(find.byKey(const Key('shell.terminal.errorPane')), findsNothing);

        // Deliver server error frame and close socket.
        final channel = repo.openedChannels.single;
        channel.emitServerFrame(
          jsonEncode({'type': 'error', 'message': 'Shell crashed on Hub'}),
        );
        channel.drop();
        await tester.pumpAndSettle();

        // Error pane renders with the server error message and enabled retry button.
        expect(
          find.byKey(const Key('shell.terminal.errorPane')),
          findsOneWidget,
        );
        expect(find.text('Shell crashed on Hub'), findsOneWidget);

        // Hold next createTerminalSession so we can observe disabled controls during restart.
        final pendingCreate = Completer<TerminalSessionView>();
        repo.nextCreateCompleter = pendingCreate;

        // Tap the error-pane retry button.
        await tester.tap(find.byKey(const Key('shell.terminal.retryButton')));
        await tester.pump();

        // While restart/connecting is in flight, toolbar restart button is disabled.
        final restartButton = tester.widget<AppIconButton>(
          find.byKey(const Key('shell.terminal.restartButton')),
        );
        expect(restartButton.onPress, isNull);

        // Rapid extra taps on restart button are ignored.
        await tester.tap(find.byKey(const Key('shell.terminal.restartButton')));
        await tester.tap(find.byKey(const Key('shell.terminal.restartButton')));
        await tester.pump();
        expect(repo.createCalls, 2);

        // Complete the session creation -> recovers to running and re-enables restart.
        pendingCreate.complete(
          const TerminalSessionView(
            sessionId: 'term-recovered',
            cwd: '/tmp',
            cols: 80,
            rows: 24,
            shell: '/bin/zsh',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.terminal.errorPane')), findsNothing);
        expect(find.byKey(const Key('shell.terminal.view.t1')), findsOneWidget);
        final enabledRestartButton = tester.widget<AppIconButton>(
          find.byKey(const Key('shell.terminal.restartButton')),
        );
        expect(enabledRestartButton.onPress, isNotNull);
      },
    );
  });
}
