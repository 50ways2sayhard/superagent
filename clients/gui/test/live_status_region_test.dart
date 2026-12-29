import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/core/widgets/form_error_banner.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/core/widgets/search_result_status.dart';
import 'package:superagent_gui/core/widgets/semantic_heading.dart';
import 'package:superagent_gui/core/widgets/stage_scaffold.dart';
import 'package:superagent_gui/data/repositories/hub_repositories.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_gui/features/conversation/ui/main_session_progress.dart';
import 'package:superagent_gui/features/main_session/ui/live_working_reply_card.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/terminal/ui/terminal_tab.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support/fake_repositories.dart';
import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

Widget _wrapWithTheme(Widget child) {
  final fTheme = systemCjkLightDesktopTheme;
  return MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
      data: fTheme,
      child: Scaffold(body: child),
    ),
  );
}

TicketActivity _toolActivity(int id, {String name = 'bash'}) => TicketActivity(
  id: id,
  assignmentId: 'A-1',
  kind: 'tool',
  text: name,
  meta: ActivityMeta(tool: name, status: 'running'),
  at: 1000 + id,
);

class _ControlledLocalHubSupervisor implements LocalHubSupervisor {
  @override
  bool get isSupported => true;

  final Future<LocalHubActionResult> Function()? onEnsureRunning;

  _ControlledLocalHubSupervisor({this.onEnsureRunning});

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    return const LocalHubInspection(
      supported: true,
      initialized: true,
      running: false,
      port: 8787,
      hubUrl: 'http://127.0.0.1:8787',
      dataDir: '/tmp/.superagent',
      logFile: '/tmp/.superagent/hub.log',
    );
  }

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => const LocalHubActionResult(
    ok: true,
    hubUrl: 'http://127.0.0.1:8787',
    port: 8787,
  );

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    if (onEnsureRunning != null) return onEnsureRunning!();
    return const LocalHubActionResult(
      ok: false,
      failureKind: LocalHubFailureKind.portConflict,
      errorMessage: '本机端口 8787 已被占用',
      logTail: 'Error: EADDRINUSE',
      logFile: '/tmp/.superagent/hub.log',
    );
  }

  @override
  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => const LocalHubActionResult(ok: true);

  @override
  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async => const LocalHubActionResult(ok: true);

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async => null;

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

class _FailingWhoamiTransport extends FakeTransport {
  final String message;

  _FailingWhoamiTransport(this.message);

  @override
  Future<HubUser> whoami() async => throw Exception(message);
}

class _TestWsSink implements WebSocketSink {
  final StreamSink<dynamic> _inner;

  _TestWsSink(this._inner);

  @override
  void add(dynamic data) => _inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<dynamic> addStream(Stream<dynamic> stream) => _inner.addStream(stream);

  @override
  Future<dynamic> close([int? closeCode, String? closeReason]) =>
      _inner.close();

  @override
  Future<dynamic> get done => _inner.done;
}

class _TestTerminalChannel extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final StreamChannelController<dynamic> _controller =
      StreamChannelController<dynamic>();
  final Completer<void> _readyCompleter = Completer<void>()..complete();

  @override
  Stream<dynamic> get stream => _controller.foreign.stream;

  @override
  WebSocketSink get sink => _TestWsSink(_controller.foreign.sink);

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Future<void> get ready => _readyCompleter.future;

  void emitFrame(Map<String, Object?> frame) {
    _controller.local.sink.add(jsonEncode(frame));
  }

  void drop() {
    unawaited(_controller.local.sink.close());
  }
}

class _TestTerminalRepository implements TerminalRepository {
  final List<_TestTerminalChannel> channels = [];
  final List<TerminalSessionView> _sessions = [];

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  }) async {
    final view = TerminalSessionView(
      sessionId: 'term-live-${_sessions.length + 1}',
      cwd: cwd ?? '/tmp',
      cols: cols,
      rows: rows,
      shell: shell ?? '/bin/sh',
    );
    _sessions.add(view);
    return view;
  }

  @override
  Future<List<TerminalSessionView>> listTerminalSessions() async =>
      List<TerminalSessionView>.of(_sessions);

  @override
  Future<void> deleteTerminalSession(String sessionId) async {
    _sessions.removeWhere((s) => s.sessionId == sessionId);
  }

  @override
  WebSocketChannel connectTerminalWs(String sessionId) {
    final ch = _TestTerminalChannel();
    channels.add(ch);
    return ch;
  }
}

void main() {
  group('LiveStatusRegion unit tests', () {
    testWidgets('exposes isLiveRegion and maps status/alert SemanticsRole', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapWithTheme(
            const Column(
              children: [
                LiveStatusRegion(
                  key: Key('live.status'),
                  label: '正在同步',
                  kind: LiveStatusKind.status,
                  child: Text('正在同步'),
                ),
                LiveStatusRegion(
                  key: Key('live.alert'),
                  label: '连接失败',
                  kind: LiveStatusKind.alert,
                  child: Text('连接失败'),
                ),
              ],
            ),
          ),
        );

        final statusNode = tester.getSemantics(
          find.byKey(const Key('live.status')),
        );
        expect(statusNode.flagsCollection.isLiveRegion, isTrue);
        expect(statusNode.label, '正在同步');

        final alertNode = tester.getSemantics(
          find.byKey(const Key('live.alert')),
        );
        expect(alertNode.flagsCollection.isLiveRegion, isTrue);
        expect(alertNode.label, '连接失败');
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('deduplicates repeated identical status text', (tester) async {
      final announced = <String>[];
      final semantics = tester.ensureSemantics();
      try {
        Widget buildRegion(String text) => _wrapWithTheme(
          LiveStatusRegion(
            key: const Key('live.dedup'),
            label: text,
            onAnnounced: announced.add,
            child: Text(text),
          ),
        );

        await tester.pumpWidget(buildRegion('已保存'));
        await tester.pumpWidget(buildRegion('已保存'));
        await tester.pumpWidget(buildRegion('已保存'));
        expect(announced, ['已保存']);

        await tester.pumpWidget(buildRegion('已删除'));
        expect(announced, ['已保存', '已删除']);
        expect(
          tester.getSemantics(find.byKey(const Key('live.dedup'))).label,
          '已删除',
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets(
      'throttles rapid updates to at most one announcement per minInterval',
      (tester) async {
        final announced = <String>[];
        final semantics = tester.ensureSemantics();
        try {
          Widget buildRegion(String text) => _wrapWithTheme(
            LiveStatusRegion(
              key: const Key('live.throttled'),
              label: text,
              minInterval: const Duration(seconds: 2),
              onAnnounced: announced.add,
              child: Text(text),
            ),
          );

          // Initial mount announces immediately (leading edge).
          await tester.pumpWidget(buildRegion('步骤 1'));
          expect(announced, ['步骤 1']);
          expect(
            tester.getSemantics(find.byKey(const Key('live.throttled'))).label,
            '步骤 1',
          );

          // Rapid updates inside the 2s window update visual Text immediately
          // but coalesce semantic announcements.
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpWidget(buildRegion('步骤 2'));
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpWidget(buildRegion('步骤 3'));
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpWidget(buildRegion('步骤 4'));

          expect(find.text('步骤 4'), findsOneWidget);
          expect(announced, ['步骤 1']);
          expect(
            tester.getSemantics(find.byKey(const Key('live.throttled'))).label,
            '步骤 1',
          );

          // Once the 2s window expires, only the latest coalesced label emits.
          await tester.pump(const Duration(milliseconds: 1500));
          expect(announced, ['步骤 1', '步骤 4']);
          expect(
            tester.getSemantics(find.byKey(const Key('live.throttled'))).label,
            '步骤 4',
          );

          // After the trailing cooldown finishes with no new updates, the next
          // update announces immediately again.
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpWidget(buildRegion('步骤 5'));
          expect(announced, ['步骤 1', '步骤 4', '步骤 5']);
          expect(
            tester.getSemantics(find.byKey(const Key('live.throttled'))).label,
            '步骤 5',
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'cancels pending throttle timer on dispose without post-dispose errors',
      (tester) async {
        final announced = <String>[];
        Widget buildRegion(String text) => _wrapWithTheme(
          LiveStatusRegion(
            label: text,
            minInterval: const Duration(seconds: 2),
            onAnnounced: announced.add,
            child: Text(text),
          ),
        );

        await tester.pumpWidget(buildRegion('初始状态'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpWidget(buildRegion('待发送更新'));

        // Unmount while trailing timer is still pending.
        await tester.pumpWidget(_wrapWithTheme(const SizedBox.shrink()));
        await tester.pump(const Duration(seconds: 5));

        expect(announced, ['初始状态']);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('does not move keyboard focus when mounting or updating', (
      tester,
    ) async {
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      Widget buildView(String? status) => _wrapWithTheme(
        Column(
          children: [
            TextField(focusNode: focusNode),
            if (status != null)
              LiveStatusRegion(label: status, child: Text(status)),
          ],
        ),
      );

      await tester.pumpWidget(buildView(null));
      focusNode.requestFocus();
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      await tester.pumpWidget(buildView('状态已更新'));
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      await tester.pumpWidget(buildView('状态再次更新'));
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);
    });
  });

  group('ActionToastHost live region', () {
    testWidgets(
      'announces toast message without stealing focus or wrapping action buttons',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);
        late ActionToastController toastController;

        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              ActionToastHost(
                child: Builder(
                  builder: (context) {
                    toastController = ActionToastScope.of(context);
                    return TextField(focusNode: focusNode);
                  },
                ),
              ),
            ),
          );

          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);

          toastController.showUndo(
            message: '已归档工单 T-42',
            onUndo: () {},
            duration: const Duration(seconds: 5),
          );
          await tester.pump();

          expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
          expect(focusNode.hasFocus, isTrue);

          final liveNode = tester.getSemantics(
            find.descendant(
              of: find.byKey(const Key('shell.actionToast')),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(liveNode.flagsCollection.isLiveRegion, isTrue);
          expect(liveNode.label, '已归档工单 T-42');

          // Undo and dismiss buttons must NOT be inside the live region.
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.actionToast.undo')),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.actionToast.dismiss')),
            ),
            findsNothing,
          );

          // Advance past auto-dismiss so no timer leaks.
          await tester.pump(const Duration(seconds: 6));
          expect(find.byKey(const Key('shell.actionToast')), findsNothing);
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('Shell banners live regions', () {
    testWidgets(
      'ErrorNotificationBanner, HubUnreachableBanner, and PauseBanner expose liveRegion and exclude buttons',
      (tester) async {
        final semantics = tester.ensureSemantics();
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: const UnsupportedLocalHubSupervisor(),
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        addTearDown(bloc.close);

        const offlineConn = HubConnectionState(
          hubUrl: 'http://127.0.0.1:8787',
          mode: HubConnectionMode.local,
          localHubSupported: true,
          hubReachable: false,
        );
        const pausedConn = HubConnectionState(
          hubUrl: 'http://127.0.0.1:8787',
          user: HubUser(login: 'alice', admin: true),
          hubStatus: HubStatus(
            code: 0,
            items: [
              HubStatusItem(kind: 'hub_paused', by: 'alice', reason: '维护中'),
            ],
          ),
        );

        try {
          await tester.pumpWidget(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: _wrapWithTheme(
                const Column(
                  children: [
                    ErrorNotificationBanner(message: '无法保存项目配置'),
                    HubUnreachableBanner(conn: offlineConn),
                    PauseBanner(conn: pausedConn),
                  ],
                ),
              ),
            ),
          );

          // 1. ErrorNotificationBanner
          final errorRegionFinder = find.descendant(
            of: find.byKey(const Key('shell.errorBanner')),
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(errorRegionFinder).kind,
            LiveStatusKind.alert,
          );
          final errorLive = tester.getSemantics(errorRegionFinder);
          expect(errorLive.flagsCollection.isLiveRegion, isTrue);
          expect(errorLive.label, '无法保存项目配置');
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.errorBanner.dismiss')),
            ),
            findsNothing,
          );

          // 2. HubUnreachableBanner
          final offlineRegionFinder = find.descendant(
            of: find.byKey(const Key('shell.hubOfflineBanner')),
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(offlineRegionFinder).kind,
            LiveStatusKind.alert,
          );
          final offlineLive = tester.getSemantics(offlineRegionFinder);
          expect(offlineLive.flagsCollection.isLiveRegion, isTrue);
          expect(offlineLive.label, contains('与 Hub 的连接已中断'));
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.hubRestartLocalButton')),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.hubRetryButton')),
            ),
            findsNothing,
          );

          // 3. PauseBanner
          final pauseRegionFinder = find.descendant(
            of: find.byKey(const Key('shell.pauseBanner')),
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(pauseRegionFinder).kind,
            LiveStatusKind.status,
          );
          final pauseLive = tester.getSemantics(pauseRegionFinder);
          expect(pauseLive.flagsCollection.isLiveRegion, isTrue);
          expect(pauseLive.label, contains('Hub 已暂停派发与评估'));
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.resumeBannerButton')),
            ),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('ConnectView and app.dart status overlays live regions', () {
    testWidgets('ConnectView error banner exposes liveRegion alert semantics', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final bloc = ConnectionBloc(
        storage: storage,
        localHubSupervisor: const UnsupportedLocalHubSupervisor(),
        clientFactory: ({required baseUrl, required token}) =>
            _FailingWhoamiTransport('无效的访问令牌'),
      );
      addTearDown(bloc.close);

      try {
        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: bloc,
            child: _wrapWithTheme(const ConnectView()),
          ),
        );

        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'bad-token',
            mode: HubConnectionMode.remote,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('connect.errorBanner')), findsOneWidget);
        final errorRegionFinder = find.descendant(
          of: find.byKey(const Key('connect.errorBanner')),
          matching: find.byType(LiveStatusRegion),
        );
        expect(
          tester.widget<LiveStatusRegion>(errorRegionFinder).kind,
          LiveStatusKind.alert,
        );
        final errorLive = tester.getSemantics(errorRegionFinder);
        expect(errorLive.flagsCollection.isLiveRegion, isTrue);
        expect(errorLive.label, contains('无效的访问令牌'));
      } finally {
        semantics.dispose();
      }
    });

    testWidgets(
      'ConnectView local mode error banner exposes liveRegion alert semantics',
      (tester) async {
        final semantics = tester.ensureSemantics();
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: _ControlledLocalHubSupervisor(),
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        addTearDown(bloc.close);

        try {
          await tester.pumpWidget(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: _wrapWithTheme(const ConnectView()),
            ),
          );

          bloc.add(const ConnectionErrorReported('本机服务启动超时'));
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('connect.localPanel')), findsOneWidget);
          expect(find.byKey(const Key('connect.errorBanner')), findsOneWidget);
          final errorRegionFinder = find.descendant(
            of: find.byKey(const Key('connect.errorBanner')),
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(errorRegionFinder).kind,
            LiveStatusKind.alert,
          );
          final errorLive = tester.getSemantics(errorRegionFinder);
          expect(errorLive.flagsCollection.isLiveRegion, isTrue);
          expect(errorLive.label, '本机服务启动超时');
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'SuperAgentGuiApp _AutoConnectingView exposes liveRegion on connecting text',
      (tester) async {
        final semantics = tester.ensureSemantics();
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.save(
          const ConnectionConfig(
            hubUrl: 'https://hub.example.com',
            token: 'saved-token',
          ),
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: const UnsupportedLocalHubSupervisor(),
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        addTearDown(() {
          layoutCubit.close();
          bloc.close();
        });

        try {
          await tester.pumpWidget(
            SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
          );
          await tester.pump();

          expect(
            find.byKey(const Key('connect.autoReconnecting')),
            findsOneWidget,
          );
          final liveNode = tester.getSemantics(
            find.descendant(
              of: find.byKey(const Key('connect.autoReconnecting')),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(liveNode.flagsCollection.isLiveRegion, isTrue);
          expect(liveNode.label, contains('正在连接工作台'));
          expect(liveNode.label, contains('https://hub.example.com'));
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('connect.cancelAutoReconnect')),
            ),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'SuperAgentGuiApp _LocalHubBootstrapView announces stage transitions and failure banner',
      (tester) async {
        final semantics = tester.ensureSemantics();
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final ensureCompleter = Completer<LocalHubActionResult>();
        final supervisor = _ControlledLocalHubSupervisor(
          onEnsureRunning: () => ensureCompleter.future,
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        addTearDown(() {
          layoutCubit.close();
          bloc.close();
        });

        try {
          bloc.add(const ConnectionBootstrapped());
          if (bloc.state.localBootstrapStage !=
              LocalHubBootstrapStage.starting) {
            await bloc.stream.firstWhere(
              (s) => s.localBootstrapStage == LocalHubBootstrapStage.starting,
            );
          }
          await tester.pumpWidget(
            SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
          );
          await tester.pump();

          expect(
            find.byKey(const Key('connect.localBootstrap')),
            findsOneWidget,
          );

          final startingFinder = find.descendant(
            of: find.byKey(const Key('connect.localBootstrap')),
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(startingFinder).kind,
            LiveStatusKind.status,
          );
          final startingLive = tester.getSemantics(startingFinder);
          expect(startingLive.flagsCollection.isLiveRegion, isTrue);
          expect(startingLive.label, '正在启动本机 SuperAgent 服务…');

          // Transition to failed stage with an error message.
          ensureCompleter.complete(
            const LocalHubActionResult(
              ok: false,
              failureKind: LocalHubFailureKind.portConflict,
              errorMessage: '本机端口 8787 已被占用',
              logTail: 'Error: EADDRINUSE',
              logFile: '/tmp/.superagent/hub.log',
            ),
          );
          await tester.pumpAndSettle();

          final errorBannerFinder = find.descendant(
            of: find.byKey(const Key('connect.localErrorBanner')),
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(errorBannerFinder).kind,
            LiveStatusKind.alert,
          );
          final errorBannerLive = tester.getSemantics(errorBannerFinder);
          expect(errorBannerLive.flagsCollection.isLiveRegion, isTrue);
          expect(errorBannerLive.label, '本机端口 8787 已被占用');

          // Stage header also transitions to failed alert semantics.
          final liveRegions = find
              .descendant(
                of: find.byKey(const Key('connect.localBootstrap')),
                matching: find.byType(LiveStatusRegion),
              )
              .evaluate()
              .toList();
          expect(liveRegions.length, 2);
          final stageHeaderFinder = find
              .descendant(
                of: find.byKey(const Key('connect.localBootstrap')),
                matching: find.byType(LiveStatusRegion),
              )
              .first;
          expect(
            tester.widget<LiveStatusRegion>(stageHeaderFinder).kind,
            LiveStatusKind.alert,
          );
          final stageHeaderLive = tester.getSemantics(stageHeaderFinder);
          expect(stageHeaderLive.flagsCollection.isLiveRegion, isTrue);
          expect(stageHeaderLive.label, '无法启动本机 SuperAgent 服务');
        } finally {
          if (!ensureCompleter.isCompleted) {
            ensureCompleter.complete(
              const LocalHubActionResult(ok: false, errorMessage: 'teardown'),
            );
          }
          semantics.dispose();
        }
      },
    );
  });

  group('MainSessionProgressView and LiveWorkingReplyCard live regions', () {
    testWidgets(
      'MainSessionProgressView exposes throttled liveRegion and preserves keys',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          Widget buildProgress(List<TicketActivity> activities) =>
              _wrapWithTheme(
                MainSessionProgressView(
                  scopeKey: 'conv:1',
                  activities: activities,
                  live: true,
                  emptyLiveLabel: '执行中…',
                  liveAnnounceInterval: const Duration(seconds: 2),
                ),
              );

          await tester.pumpWidget(buildProgress(const []));
          expect(
            find.byKey(const Key('shell.routerProgress.status.conv:1')),
            findsOneWidget,
          );

          final initialNode = tester.getSemantics(
            find.descendant(
              of: find.byKey(const Key('shell.routerProgress.status.conv:1')),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(initialNode.flagsCollection.isLiveRegion, isTrue);
          expect(initialNode.label, '执行中…');

          // Rapid tool-count increments within the 2s throttle window.
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpWidget(buildProgress([_toolActivity(1)]));
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpWidget(
            buildProgress([_toolActivity(1), _toolActivity(2)]),
          );
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpWidget(
            buildProgress([
              _toolActivity(1),
              _toolActivity(2),
              _toolActivity(3),
            ]),
          );

          // Visual text updates immediately, while live region stays throttled.
          expect(find.text('正在处理 · 已调用 3 个工具'), findsOneWidget);
          final throttledNode = tester.getSemantics(
            find.descendant(
              of: find.byKey(const Key('shell.routerProgress.status.conv:1')),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(throttledNode.label, '执行中…');

          // Once the throttle window elapses, the coalesced tool count emits.
          await tester.pump(const Duration(milliseconds: 1500));
          final updatedNode = tester.getSemantics(
            find.descendant(
              of: find.byKey(const Key('shell.routerProgress.status.conv:1')),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(updatedNode.flagsCollection.isLiveRegion, isTrue);
          expect(updatedNode.label, '正在处理 · 已调用 3 个工具');
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'LiveWorkingReplyCard exposes immediate alert liveRegion on _RetryNoticeRow',
      (tester) async {
        final semantics = tester.ensureSemantics();
        const personItem = ConversationItemView(
          id: 7,
          speaker: 'person',
          author: 'alice',
          text: '请修复构建',
          at: 1700000000000,
        );
        const retryingTicket = TicketSummary(
          id: 'T-7',
          shortName: 'T-7',
          title: '修复构建',
          phase: TicketPhase.personFailed,
          source: 'gui',
          createdAt: 1700000000000,
          updatedAt: 1700000001000,
          retryAt: 1700000060000,
          retryAttempt: 1,
        );

        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              const LiveWorkingReplyCard(
                personItem: personItem,
                ticket: retryingTicket,
                activities: [],
              ),
            ),
          );

          final retryRowFinder = find.byKey(
            const Key('shell.conversation.workingRetry.7'),
          );
          expect(retryRowFinder, findsOneWidget);

          final retryRegionFinder = find.descendant(
            of: retryRowFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(retryRegionFinder).kind,
            LiveStatusKind.alert,
          );
          final retryLive = tester.getSemantics(retryRegionFinder);
          expect(retryLive.flagsCollection.isLiveRegion, isTrue);
          expect(retryLive.label, contains('执行出错，等待第 2 次重试'));

          // Action buttons in the signature row are outside LiveStatusRegion.
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(
                const Key('shell.conversation.workingOpen.7'),
              ),
            ),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('FormErrorBanner live region wrapper', () {
    testWidgets(
      'exposes alert LiveStatusRegion for callout and inline variants, preserves keys and focus',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);

        try {
          Widget buildForm(String? error) => _wrapWithTheme(
            Column(
              children: [
                TextField(focusNode: focusNode),
                if (error != null) ...[
                  FormErrorBanner(
                    message: error,
                    messageKey: const Key('shell.projects.formError'),
                  ),
                  FormErrorBanner.inline(
                    message: error,
                    messageKey: const Key('shell.questionCard.error.q-1'),
                  ),
                ],
              ],
            ),
          );

          await tester.pumpWidget(buildForm(null));
          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);

          await tester.pumpWidget(buildForm('请填写项目名称'));
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);

          expect(
            find.byKey(const Key('shell.projects.formError')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.questionCard.error.q-1')),
            findsOneWidget,
          );

          final liveRegions = find
              .byType(LiveStatusRegion)
              .evaluate()
              .map((e) => e.widget as LiveStatusRegion)
              .toList();
          expect(liveRegions.length, 2);
          for (final region in liveRegions) {
            expect(region.kind, LiveStatusKind.alert);
          }

          final calloutNode = tester.getSemantics(
            find.byType(FormErrorBanner).first,
          );
          expect(calloutNode.flagsCollection.isLiveRegion, isTrue);
          expect(calloutNode.label, '请填写项目名称');

          final inlineNode = tester.getSemantics(
            find.byType(FormErrorBanner).last,
          );
          expect(inlineNode.flagsCollection.isLiveRegion, isTrue);
          expect(inlineNode.label, '请填写项目名称');
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('SearchResultStatus live region wrapper', () {
    testWidgets(
      'throttles rapid search updates with default 500ms interval without shifting focus',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final focusNode = FocusNode();
        final announced = <String>[];
        addTearDown(focusNode.dispose);

        try {
          Widget buildSearch(String countText) => _wrapWithTheme(
            Column(
              children: [
                TextField(focusNode: focusNode),
                SearchResultStatus(
                  key: const Key('search.status'),
                  message: countText,
                  textKey: const Key('shell.rightPanel.artifactsMatchCount'),
                  onAnnounced: announced.add,
                ),
              ],
            ),
          );

          await tester.pumpWidget(buildSearch('匹配 10 / 20'));
          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);
          expect(announced, ['匹配 10 / 20']);

          final region = tester.widget<LiveStatusRegion>(
            find.descendant(
              of: find.byKey(const Key('search.status')),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(region.kind, LiveStatusKind.status);
          expect(region.minInterval, const Duration(milliseconds: 500));

          // Rapid typing inside 500ms updates visual Text immediately but
          // coalesces semantic announcements.
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pumpWidget(buildSearch('匹配 5 / 20'));
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pumpWidget(buildSearch('匹配 1 / 20'));

          expect(focusNode.hasFocus, isTrue);
          expect(
            find.byKey(const Key('shell.rightPanel.artifactsMatchCount')),
            findsOneWidget,
          );
          expect(find.text('匹配 1 / 20'), findsOneWidget);
          expect(announced, ['匹配 10 / 20']);
          expect(
            tester.getSemantics(find.byKey(const Key('search.status'))).label,
            '匹配 10 / 20',
          );

          // After the 500ms window expires, only the settled count emits.
          await tester.pump(const Duration(milliseconds: 400));
          expect(announced, ['匹配 10 / 20', '匹配 1 / 20']);
          final settledNode = tester.getSemantics(
            find.byKey(const Key('search.status')),
          );
          expect(settledNode.flagsCollection.isLiveRegion, isTrue);
          expect(settledNode.label, '匹配 1 / 20');
          expect(focusNode.hasFocus, isTrue);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'preserves custom child key and StageEmptyCard(liveStatus: true) excludes action button',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              Column(
                children: [
                  SearchResultStatus(
                    message: '匹配 3 / 12',
                    child: FBadge(
                      key: const Key('shell.board.searchChip'),
                      variant: FBadgeVariant.secondary,
                      child: const Text('匹配 3 / 12'),
                    ),
                  ),
                  StageEmptyCard(
                    icon: FLucideIcons.brain,
                    title: '没有匹配的记忆记录',
                    description: '可清除筛选条件后重试。',
                    liveStatus: true,
                    action: FButton(
                      key: const Key('shell.memories.clearFilters'),
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      onPress: () {},
                      child: const Text('清除筛选'),
                    ),
                  ),
                ],
              ),
            ),
          );

          expect(
            find.byKey(const Key('shell.board.searchChip')),
            findsOneWidget,
          );
          final badgeNode = tester.getSemantics(
            find.byType(SearchResultStatus).first,
          );
          expect(badgeNode.flagsCollection.isLiveRegion, isTrue);
          expect(badgeNode.label, '匹配 3 / 12');

          final emptyCardNode = tester.getSemantics(
            find.descendant(
              of: find.byType(StageEmptyCard),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(emptyCardNode.flagsCollection.isLiveRegion, isTrue);
          expect(emptyCardNode.label, '没有匹配的记忆记录：可清除筛选条件后重试。');

          // Heading role (h3) stays outside LiveStatusRegion when description is present.
          final headingFinder = find.descendant(
            of: find.byType(StageEmptyCard),
            matching: find.byType(SemanticHeading),
          );
          expect(headingFinder, findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byType(SemanticHeading),
            ),
            findsNothing,
          );
          final headingNode = tester.getSemantics(headingFinder);
          expect(headingNode.flagsCollection.isHeader, isTrue);

          // Clear-filters button must stay outside LiveStatusRegion.
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.memories.clearFilters')),
            ),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('AsyncLoadingIndicator live region wrapper', () {
    testWidgets(
      'exposes polite status liveRegion with localized label without shifting focus',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);

        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              Column(
                children: [
                  TextField(focusNode: focusNode),
                  const AsyncLoadingIndicator(
                    key: Key('loading.spinnerOnly'),
                    label: '正在加载产物库…',
                  ),
                  const AsyncLoadingIndicator(
                    key: Key('loading.withLabel'),
                    label: '正在加载更早会话…',
                    showLabel: true,
                  ),
                ],
              ),
            ),
          );

          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);

          final spinnerOnlyRegion = tester.widget<LiveStatusRegion>(
            find.descendant(
              of: find.byKey(const Key('loading.spinnerOnly')),
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(spinnerOnlyRegion.kind, LiveStatusKind.status);
          final spinnerOnlyNode = tester.getSemantics(
            find.byKey(const Key('loading.spinnerOnly')),
          );
          expect(spinnerOnlyNode.flagsCollection.isLiveRegion, isTrue);
          expect(spinnerOnlyNode.label, '正在加载产物库…');

          final withLabelNode = tester.getSemantics(
            find.byKey(const Key('loading.withLabel')),
          );
          expect(withLabelNode.flagsCollection.isLiveRegion, isTrue);
          expect(withLabelNode.label, '正在加载更早会话…');
          expect(find.text('正在加载更早会话…'), findsOneWidget);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'showLabel wraps text in Flexible without overflowing narrow containers',
      (tester) async {
        await tester.pumpWidget(
          _wrapWithTheme(
            const SizedBox(
              width: 90,
              child: AsyncLoadingIndicator(
                label: '正在加载非常长的异步状态描述文本…',
                dimension: 14,
                showLabel: true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('正在加载非常长的异步状态描述文本…'), findsOneWidget);
      },
    );
  });

  group('RealtimeDegradedBanner and TerminalTab live regions', () {
    testWidgets(
      'RealtimeDegradedBanner exposes alert liveRegion and excludes refresh button',
      (tester) async {
        final semantics = tester.ensureSemantics();
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: const UnsupportedLocalHubSupervisor(),
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        addTearDown(bloc.close);

        const degradedConn = HubConnectionState(
          hubUrl: 'http://127.0.0.1:8787',
        );

        try {
          await tester.pumpWidget(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: _wrapWithTheme(
                const RealtimeDegradedBanner(conn: degradedConn),
              ),
            ),
          );

          final regionFinder = find.descendant(
            of: find.byKey(const Key('shell.realtimeDegradedBanner')),
            matching: find.byType(LiveStatusRegion),
          );
          expect(
            tester.widget<LiveStatusRegion>(regionFinder).kind,
            LiveStatusKind.alert,
          );
          final liveNode = tester.getSemantics(regionFinder);
          expect(liveNode.flagsCollection.isLiveRegion, isTrue);
          expect(liveNode.label, contains('实时更新已暂停'));

          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.realtimeRefreshButton')),
            ),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'TerminalTab maps running/exited to status and error to alert while excluding toolbar buttons',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final repo = _TestTerminalRepository();
        final port = FakeConnectionSessionPort(
          connected: true,
          repositories: HubRepositories.fromTransport(FakeTransport()),
        );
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

        try {
          await tester.pumpWidget(
            RepositoryProvider<TerminalSessionRegistry>.value(
              value: registry,
              child: _wrapWithTheme(
                const SizedBox(
                  width: 600,
                  height: 400,
                  child: TerminalTab(
                    tabId: 'term-1',
                    cwd: '/tmp',
                    monoFontSize: 12,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pumpAndSettle();

          final toolbarFinder = find.byKey(const Key('shell.terminal.toolbar'));
          final statusRegionFinder = find.descendant(
            of: toolbarFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(statusRegionFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(statusRegionFinder).kind,
            LiveStatusKind.status,
          );
          final runningNode = tester.getSemantics(statusRegionFinder);
          expect(runningNode.flagsCollection.isLiveRegion, isTrue);
          expect(runningNode.label, '终端状态：运行中');

          // Toolbar buttons must stay outside LiveStatusRegion.
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.terminal.clearButton')),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.terminal.restartButton')),
            ),
            findsNothing,
          );

          // Transition to error state -> LiveStatusKind.alert with error details.
          final channel = repo.channels.single;
          channel.emitFrame({'type': 'error', 'message': 'PTY 启动失败'});
          channel.drop();
          await tester.pumpAndSettle();

          expect(
            tester.widget<LiveStatusRegion>(statusRegionFinder).kind,
            LiveStatusKind.alert,
          );
          final errorNode = tester.getSemantics(statusRegionFinder);
          expect(errorNode.flagsCollection.isLiveRegion, isTrue);
          expect(errorNode.label, '终端状态：错误，PTY 启动失败');
          expect(
            find.descendant(
              of: find.byType(LiveStatusRegion),
              matching: find.byKey(const Key('shell.terminal.retryButton')),
            ),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });
}
