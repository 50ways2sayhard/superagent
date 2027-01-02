import 'dart:async';
import 'dart:convert';
import 'dart:ui' show CheckedState, SemanticsRole, Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/core/widgets/dock_guardrails.dart';
import 'package:superagent_gui/core/widgets/error_callout.dart';
import 'package:superagent_gui/core/widgets/form_error_banner.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/core/widgets/search_result_status.dart';
import 'package:superagent_gui/core/widgets/semantic_heading.dart';
import 'package:superagent_gui/core/widgets/stage_scaffold.dart';
import 'package:superagent_gui/data/repositories/hub_repositories.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_gui/features/conversation/ui/main_session_progress.dart';
import 'package:superagent_gui/features/file_browser/ui/file_browser_tab.dart';
import 'package:superagent_gui/features/git_diff/ui/git_diff_tab.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_editor_card.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/live_working_reply_card.dart';
import 'package:superagent_gui/features/main_session/ui/router_history_card.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_conversation_tab.dart';
import 'package:superagent_gui/features/plans/ui/plan_hooks_panel.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/terminal/ui/terminal_tab.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_stage.dart';
import 'package:superagent_gui/features/tickets/ui/detail/checkpoint_rewind_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/detail/workspace_todo_checklist.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support/fake_repositories.dart';
import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapWithTheme(Widget child) {
  final fTheme = systemCjkLightDesktopTheme;
  return MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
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
          await tester.pump();
          await tester.pump();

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
                    child: SaBadge.custom(
                      key: const Key('shell.board.searchChip'),
                      variant: SaBadgeVariant.neutral,
                      child: const Text('匹配 3 / 12'),
                    ),
                  ),
                  StageEmptyCard(
                    icon: LucideIcons.brain,
                    title: '没有匹配的记忆记录',
                    description: '可清除筛选条件后重试。',
                    liveStatus: true,
                    action: SaButton.custom(
                      key: const Key('shell.memories.clearFilters'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      onPressed: () {},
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

  group('ErrorCallout default live region & non-duplication', () {
    testWidgets(
      'ErrorCallout announces alert by default, respects announce: false, and FormErrorBanner emits one LiveStatusRegion',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final focusNode = FocusNode();
        final calloutAnnounced = <String>[];
        final bannerAnnounced = <String>[];
        addTearDown(focusNode.dispose);

        try {
          Widget buildWidget(String msg) => _wrapWithTheme(
            Column(
              children: [
                TextField(focusNode: focusNode),
                ErrorCallout(
                  key: const Key('test.errorCallout.live'),
                  message: msg,
                  onAnnounced: calloutAnnounced.add,
                ),
                const ErrorCallout(
                  key: Key('test.errorCallout.static'),
                  message: '静态说明',
                  announce: false,
                ),
                FormErrorBanner(
                  key: const Key('test.formErrorBanner.callout'),
                  message: msg,
                  onAnnounced: bannerAnnounced.add,
                ),
              ],
            ),
          );

          await tester.pumpWidget(buildWidget('提交失败'));
          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);

          final liveCalloutFinder = find.byKey(
            const Key('test.errorCallout.live'),
          );
          final liveRegion = tester.widget<LiveStatusRegion>(
            find.descendant(
              of: liveCalloutFinder,
              matching: find.byType(LiveStatusRegion),
            ),
          );
          expect(liveRegion.kind, LiveStatusKind.alert);
          final liveNode = tester.getSemantics(liveCalloutFinder);
          expect(liveNode.flagsCollection.isLiveRegion, isTrue);
          expect(liveNode.label, '提交失败');
          expect(calloutAnnounced, ['提交失败']);

          // announce: false omits LiveStatusRegion completely.
          final staticCalloutFinder = find.byKey(
            const Key('test.errorCallout.static'),
          );
          expect(
            find.descendant(
              of: staticCalloutFinder,
              matching: find.byType(LiveStatusRegion),
            ),
            findsNothing,
          );

          // FormErrorBanner delegates to ErrorCallout with a single LiveStatusRegion.
          final bannerFinder = find.byKey(
            const Key('test.formErrorBanner.callout'),
          );
          expect(
            find.descendant(
              of: bannerFinder,
              matching: find.byType(LiveStatusRegion),
            ),
            findsOneWidget,
          );
          expect(bannerAnnounced, ['提交失败']);

          // Updating message announces once per widget without moving focus.
          await tester.pumpWidget(buildWidget('网络超时'));
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);
          expect(calloutAnnounced, ['提交失败', '网络超时']);
          expect(bannerAnnounced, ['提交失败', '网络超时']);
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('Git Diff live region banners', () {
    testWidgets(
      'GitPrActionBar exposes alert for prError/mutationError and status for mutationNotice while keeping dismiss button outside',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);

        try {
          Widget buildBar({
            String? prError,
            String? mutationError,
            String? mutationNotice,
          }) {
            return _wrapWithTheme(
              Column(
                children: [
                  TextField(focusNode: focusNode),
                  GitPrActionBar(
                    status: const GitStatusView(
                      isGitRepo: true,
                      repoRoot: '/tmp/repo',
                      branch: 'feat/a11y',
                      files: [],
                    ),
                    prStatus: const PrStatusView(
                      isGitRepo: true,
                      repoRoot: '/tmp/repo',
                      ghAvailable: true,
                      ghAuthenticated: true,
                      branch: 'feat/a11y',
                    ),
                    prLoading: false,
                    prError: prError,
                    mutationBusy: false,
                    mutationError: mutationError,
                    mutationNotice: mutationNotice,
                    onCommitOrPush: () {},
                    onCreatePr: () {},
                    onOpenPr: () {},
                    onFixChecks: () {},
                    onMergePr: () {},
                    onDismissFeedback: () {},
                  ),
                ],
              ),
            );
          }

          await tester.pumpWidget(
            buildBar(prError: '无法读取 PR 状态', mutationError: '推送分支失败'),
          );
          focusNode.requestFocus();
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);

          final prBanner = find.byKey(const Key('shell.gitDiff.prErrorBanner'));
          final prLiveFinder = find.descendant(
            of: prBanner,
            matching: find.byType(LiveStatusRegion),
          );
          expect(prLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(prLiveFinder).kind,
            LiveStatusKind.alert,
          );
          final prNode = tester.getSemantics(prLiveFinder);
          expect(prNode.flagsCollection.isLiveRegion, isTrue);
          expect(prNode.label, '无法读取 PR 状态');

          final mutationBanner = find.byKey(
            const Key('shell.gitDiff.mutationBanner'),
          );
          final mutationLiveFinder = find.descendant(
            of: mutationBanner,
            matching: find.byType(LiveStatusRegion),
          );
          expect(mutationLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(mutationLiveFinder).kind,
            LiveStatusKind.alert,
          );
          final mutationErrNode = tester.getSemantics(mutationLiveFinder);
          expect(mutationErrNode.flagsCollection.isLiveRegion, isTrue);
          expect(mutationErrNode.label, '推送分支失败');

          // Dismiss button must stay outside LiveStatusRegion and remain focusable.
          final dismissFinder = find.descendant(
            of: mutationBanner,
            matching: find.byType(AppIconButton),
          );
          expect(dismissFinder, findsOneWidget);
          expect(
            find.descendant(
              of: mutationLiveFinder,
              matching: find.byType(AppIconButton),
            ),
            findsNothing,
          );
          final dismissSem = tester.getSemantics(dismissFinder);
          expect(dismissSem.label, contains('关闭提示'));

          // Transition mutationBanner to success notice -> LiveStatusKind.status.
          await tester.pumpWidget(buildBar(mutationNotice: '已成功推送分支'));
          await tester.pump();
          expect(focusNode.hasFocus, isTrue);
          expect(
            tester.widget<LiveStatusRegion>(mutationLiveFinder).kind,
            LiveStatusKind.status,
          );
          final noticeNode = tester.getSemantics(mutationLiveFinder);
          expect(noticeNode.flagsCollection.isLiveRegion, isTrue);
          expect(noticeNode.label, '已成功推送分支');
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'GitDiffTab multi-repo statusErr exposes alert LiveStatusRegion and keeps retry AppIconButton outside',
      (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const repoA = '/tmp/repo-a';
        const repoB = '/tmp/repo-b';
        final fake = _TestLiveRegionTransport(
          user: const HubUser(login: 'alice', admin: true),
          failingGitStatusPaths: const {repoB: 'repo-b status failed'},
        );
        fake.gitStatuses['$repoA:working'] = const GitStatusView(
          isGitRepo: true,
          repoRoot: repoA,
          branch: 'main',
          files: [],
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'test-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        addTearDown(conn.close);

        try {
          const tab = RightPanelTab(
            id: 'diff-multi',
            kind: RightPanelTabKind.diff,
            ordinal: 1,
            diffTargets: [
              GitDiffTarget(
                key: 'a',
                label: 'repo-a',
                repoPath: repoA,
                scope: 'working',
              ),
              GitDiffTarget(
                key: 'b',
                label: 'repo-b',
                repoPath: repoB,
                scope: 'working',
              ),
            ],
          );

          await tester.pumpWidget(
            BlocProvider<ConnectionBloc>.value(
              value: conn,
              child: _wrapWithTheme(
                const SizedBox(
                  width: 900,
                  height: 600,
                  child: GitDiffTab(tab: tab),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final errLiveRegions = find
              .byType(LiveStatusRegion)
              .evaluate()
              .map((e) => e.widget as LiveStatusRegion)
              .where((r) => r.label.contains('repo-b status failed'))
              .toList();
          expect(errLiveRegions, hasLength(1));
          expect(errLiveRegions.single.kind, LiveStatusKind.alert);

          final errRegionFinder = find.byWidget(errLiveRegions.single);
          final errNode = tester.getSemantics(errRegionFinder);
          expect(errNode.flagsCollection.isLiveRegion, isTrue);

          final retryFinder = find.byWidgetPredicate(
            (w) =>
                w is AppIconButton && w.semanticLabel.contains('重试加载 repo-b'),
          );
          expect(retryFinder, findsOneWidget);
          expect(
            find.descendant(of: errRegionFinder, matching: retryFinder),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('CheckpointRewindDialog live regions', () {
    testWidgets(
      'exposes alert for workingWarning and error, and status for loading without stealing focus',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final checkpointsCompleter = Completer<TicketCheckpointsSnapshot>();
        final fake = _TestLiveRegionTransport(
          onTicketCheckpoints: (_) => checkpointsCompleter.future,
        );

        const ticket = TicketSummary(
          id: 'T-cp-live',
          shortName: 'cp-live',
          phase: TicketPhase.working,
        );
        fake.currentTickets = [ticket];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'test-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        final board = TicketBoardCubit(connection: conn);
        await board.refresh();
        final detail = TicketDetailBloc(connection: conn, board: board);
        detail.add(const TicketPanelOpened('T-cp-live'));
        await tester.pump();
        addTearDown(() async {
          if (!checkpointsCompleter.isCompleted) {
            checkpointsCompleter.completeError(Exception('cancelled'));
          }
          await detail.close();
          await board.close();
          await conn.close();
        });

        try {
          await tester.pumpWidget(
            BlocProvider<TicketDetailBloc>.value(
              value: detail,
              child: _wrapWithTheme(
                Builder(
                  builder: (ctx) => Center(
                    child: SaButton.custom(
                      key: const Key('test.openRewindLive'),
                      onPressed: () =>
                          showCheckpointRewindDialog(ctx, ticket: ticket),
                      child: const Text('打开回退'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.tap(find.byKey(const Key('test.openRewindLive')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          // Working warning exposes alert LiveStatusRegion.
          final warningFinder = find.byKey(
            const Key('shell.rewindDialog.workingWarning'),
          );
          final warningLiveFinder = find.descendant(
            of: warningFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(warningLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(warningLiveFinder).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester.getSemantics(warningLiveFinder).flagsCollection.isLiveRegion,
            isTrue,
          );

          // Loading message exposes polite status LiveStatusRegion.
          final loadingLiveFinder = find.ancestor(
            of: find.text('正在加载检查点…'),
            matching: find.byType(LiveStatusRegion),
          );
          expect(loadingLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(loadingLiveFinder).kind,
            LiveStatusKind.status,
          );
          expect(
            tester.getSemantics(loadingLiveFinder).flagsCollection.isLiveRegion,
            isTrue,
          );

          // Complete with error -> shell.rewindDialog.error exposes alert LiveStatusRegion.
          checkpointsCompleter.completeError(Exception('检查点读取失败'));
          await tester.pumpAndSettle();

          final errorTextFinder = find.byKey(
            const Key('shell.rewindDialog.error'),
          );
          final errorLiveFinder = find.ancestor(
            of: errorTextFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(errorLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(errorLiveFinder).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester.getSemantics(errorLiveFinder).flagsCollection.isLiveRegion,
            isTrue,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('PlanHooksPanel live region validation errors', () {
    testWidgets(
      'plans.hooks.addError and plans.targets.addError announce via ErrorCallout alert live region',
      (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(1000, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport();
        const plan = PlanDetailView(
          id: 21,
          slug: 'hooks-live-test',
          title: 'Hooks Live Test',
          status: PlanStatus.executing,
          initiator: 'alice',
        );
        fake.currentPlans = [plan];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'test-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        final plansBloc = PlansBloc(connection: conn);
        addTearDown(() async {
          await plansBloc.close();
          await conn.close();
        });

        try {
          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<PlansBloc>.value(value: plansBloc),
              ],
              child: _wrapWithTheme(
                ActionToastHost(child: PlanHooksPanel(plan: plan)),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Open add custom hook dialog and submit empty form.
          await tester.tap(find.byKey(const Key('plans.hooks.addButton')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('plans.hooks.addConfirm')));
          await tester.pumpAndSettle();

          final hookErrorFinder = find.byKey(const Key('plans.hooks.addError'));
          expect(hookErrorFinder, findsOneWidget);
          final hookLiveFinder = find.descendant(
            of: hookErrorFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(hookLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(hookLiveFinder).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester.getSemantics(hookErrorFinder).flagsCollection.isLiveRegion,
            isTrue,
          );

          // Close hook dialog.
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();

          // Open add target dialog and submit empty form.
          await tester.tap(find.byKey(const Key('plans.targets.addButton')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('plans.targets.addConfirm')));
          await tester.pumpAndSettle();

          final targetErrorFinder = find.byKey(
            const Key('plans.targets.addError'),
          );
          expect(targetErrorFinder, findsOneWidget);
          final targetLiveFinder = find.descendant(
            of: targetErrorFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(targetLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(targetLiveFinder).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester.getSemantics(targetErrorFinder).flagsCollection.isLiveRegion,
            isTrue,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('ErrorCallout.custom live regions (PlanConversationTab, RouterHistoryCard, ExecutorEditorCard)', () {
    testWidgets(
      'PlanConversationTab reapproval banner exposes alert LiveStatusRegion and keeps approve button outside',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final layout = ShellLayoutCubit();
        addTearDown(() async {
          await layout.close();
          await mainSession.close();
          await detail.close();
          await board.close();
          await plans.close();
          await gov.close();
          await conn.close();
        });

        const plan = PlanDetailView(
          id: 99,
          slug: 'reapproval-live',
          title: 'Reapproval Plan',
          status: PlanStatus.pendingReview,
          initiator: 'alice',
          pendingReapprovalReason: '新增高危步骤需管理员重审',
        );

        try {
          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<GovernanceBloc>.value(value: gov),
                BlocProvider<MainSessionBloc>.value(value: mainSession),
                BlocProvider<PlansBloc>.value(value: plans),
                BlocProvider<TicketBoardCubit>.value(value: board),
                BlocProvider<ShellLayoutCubit>.value(value: layout),
                BlocProvider<TicketDetailBloc>.value(value: detail),
              ],
              child: _wrapWithTheme(
                SizedBox(
                  width: 720,
                  height: 600,
                  child: PlanConversationTab(
                    plan: plan,
                    gov: const GovernanceState(),
                    items: const [],
                    loading: false,
                    sending: false,
                    onApproveReapproval: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final bannerFinder = find.byKey(
            const Key('plans.detail.reapprovalBanner'),
          );
          final liveFinder = find.descendant(
            of: bannerFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(liveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(liveFinder).kind,
            LiveStatusKind.alert,
          );
          final sem = tester.getSemantics(liveFinder);
          expect(sem.flagsCollection.isLiveRegion, isTrue);
          expect(sem.label, contains('新增高危步骤需管理员重审'));

          final approveFinder = find.byKey(
            const Key('plans.detail.reapprovalBanner.approve'),
          );
          expect(approveFinder, findsOneWidget);
          expect(
            find.descendant(of: liveFinder, matching: approveFinder),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'RouterHistoryCard error callout exposes alert LiveStatusRegion and keeps retry button outside',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          const item = RouterChatEntry(
            requestId: 'req-err-1',
            text: 'Fix build',
            disposition: 'created',
            ticketId: 'T-err-1',
          );
          const board = TicketBoardState(
            tickets: [
              TicketSummary(
                id: 'T-err-1',
                shortName: 't-err-1',
                title: 'Fix build',
                phase: TicketPhase.personFailed,
                canRetry: true,
                statusDetail: 'Worker 执行超时',
              ),
            ],
          );

          await tester.pumpWidget(
            _wrapWithTheme(
              const RouterHistoryCard(
                item: item,
                conn: HubConnectionState(),
                gov: GovernanceState(),
                board: board,
                session: MainSessionState(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final errCardFinder = find.byKey(
            const Key('shell.routerCard.error.req-err-1'),
          );
          final liveFinder = find.descendant(
            of: errCardFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(liveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(liveFinder).kind,
            LiveStatusKind.alert,
          );
          final sem = tester.getSemantics(liveFinder);
          expect(sem.flagsCollection.isLiveRegion, isTrue);
          expect(sem.label, 'Worker 执行超时');

          final retryFinder = find.byKey(
            const Key('shell.routerCard.retry.T-err-1'),
          );
          expect(retryFinder, findsOneWidget);
          expect(
            find.descendant(of: liveFinder, matching: retryFinder),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'ExecutorEditorCard bypass warning exposes alert LiveStatusRegion and keeps checkbox outside',
      (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              SingleChildScrollView(
                child: ExecutorEditorCard(
                  gov: const GovernanceState(),
                  initialProfile: const FleetProfileView(
                    id: 'claude-bypass',
                    providerKind: 'local',
                    providerName: 'local',
                    agent: 'claude_code',
                    args: ['--permission-mode', 'bypassPermissions'],
                  ),
                  onCancel: () {},
                  onSave: (_, _) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final warningFinder = find.byKey(
            const Key('shell.executors.bypassWarningBanner'),
          );
          final liveFinder = find.descendant(
            of: warningFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(liveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(liveFinder).kind,
            LiveStatusKind.alert,
          );
          final sem = tester.getSemantics(liveFinder);
          expect(sem.flagsCollection.isLiveRegion, isTrue);
          expect(sem.label, contains('Bypass 模式'));

          final checkboxFinder = find.byKey(
            const Key('shell.executors.isolatedSandboxCheckbox'),
          );
          expect(checkboxFinder, findsOneWidget);
          expect(
            find.descendant(of: liveFinder, matching: checkboxFinder),
            findsNothing,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('BoardStage bulk selection live region', () {
    testWidgets(
      'bulkActionBar exposes throttled status LiveStatusRegion and keeps bulk action buttons outside',
      (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport();
        fake.currentTickets = const [
          TicketSummary(
            id: 'T-10',
            shortName: 'alpha',
            title: 'Alpha task',
            phase: TicketPhase.personReview,
          ),
          TicketSummary(
            id: 'T-11',
            shortName: 'beta',
            title: 'Beta task',
            phase: TicketPhase.ended,
            endedReason: 'ready',
          ),
          TicketSummary(
            id: 'T-12',
            shortName: 'gamma',
            title: 'Gamma task',
            phase: TicketPhase.ended,
            endedReason: 'ready',
          ),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'test-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        final board = TicketBoardCubit(connection: conn);
        await board.refresh();
        final layout = ShellLayoutCubit();
        final gov = GovernanceBloc(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final plans = PlansBloc(connection: conn);
        final session = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await session.close();
          await plans.close();
          await detail.close();
          await gov.close();
          await layout.close();
          await board.close();
          await conn.close();
        });

        try {
          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<ShellLayoutCubit>.value(value: layout),
                BlocProvider<TicketBoardCubit>.value(value: board),
                BlocProvider<GovernanceBloc>.value(value: gov),
                BlocProvider<TicketDetailBloc>.value(value: detail),
                BlocProvider<PlansBloc>.value(value: plans),
                BlocProvider<MainSessionBloc>.value(value: session),
              ],
              child: _wrapWithTheme(
                ActionToastHost(
                  child: BlocBuilder<TicketBoardCubit, TicketBoardState>(
                    builder: (context, boardState) => BoardStage(
                      board: boardState,
                      gov: const GovernanceState(),
                      scrollController: scrollController,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Select first ticket -> bulkActionBar appears with 500ms throttled status live region.
          board.toggleTicketSelection('T-10');
          await tester.pump();
          await tester.pump();

          final bulkBarFinder = find.byKey(
            const Key('shell.board.bulkActionBar'),
          );
          final liveFinder = find.descendant(
            of: bulkBarFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(liveFinder, findsOneWidget);
          final liveWidget = tester.widget<LiveStatusRegion>(liveFinder);
          expect(liveWidget.kind, LiveStatusKind.status);
          expect(liveWidget.minInterval, const Duration(milliseconds: 500));
          expect(
            tester.getSemantics(liveFinder).flagsCollection.isLiveRegion,
            isTrue,
          );
          expect(tester.getSemantics(liveFinder).label, '已选 1 项');

          // Rapid clicks inside 500ms coalesce: visual text updates immediately, semantic label waits for cooldown.
          board.toggleTicketSelection('T-11');
          await tester.pump(const Duration(milliseconds: 100));
          board.toggleTicketSelection('T-12');
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.text('已选 3 项'), findsOneWidget);
          expect(tester.getSemantics(liveFinder).label, '已选 1 项');

          // After cooldown completes, trailing-edge label commits '已选 3 项'.
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.getSemantics(liveFinder).label, '已选 3 项');

          // Bulk action buttons stay outside LiveStatusRegion.
          for (final key in const [
            Key('shell.board.bulk.snooze'),
            Key('shell.board.bulk.close'),
            Key('shell.board.bulk.archive'),
            Key('shell.board.bulk.clear'),
          ]) {
            expect(find.byKey(key), findsOneWidget);
            expect(
              find.descendant(of: liveFinder, matching: find.byKey(key)),
              findsNothing,
            );
          }
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('FileBrowserTab live regions and unsaved-changes dialog semantics', () {
    const projectPath = '/repo/app';
    const projects = [
      ProjectView(name: 'app', kind: 'local', path: projectPath),
    ];

    FakeTransport buildFileBrowserTransport() {
      final transport = FakeTransport(initialProjects: projects);
      transport.onListFsEntries = (path, showHidden) => const FsListingView(
        path: projectPath,
        home: '/repo',
        parent: '/repo',
        entries: [
          FsEntryView(
            name: 'README.md',
            path: '/repo/app/README.md',
            kind: 'file',
            sizeBytes: 24,
          ),
          FsEntryView(
            name: 'notes.txt',
            path: '/repo/app/notes.txt',
            kind: 'file',
            sizeBytes: 12,
          ),
        ],
      );
      transport.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        kind: 'text',
        encoding: 'utf8',
        sizeBytes: 24,
        mtimeMs: 1000,
        truncated: false,
        content: 'line 1\nline 2\n',
      );
      transport.filePreviews['/repo/app/notes.txt'] = const FsFilePreviewView(
        path: '/repo/app/notes.txt',
        name: 'notes.txt',
        kind: 'text',
        encoding: 'utf8',
        sizeBytes: 12,
        mtimeMs: 1000,
        truncated: false,
        content: 'hello notes\n',
      );
      return transport;
    }

    Future<void> pumpFileBrowser(
      WidgetTester tester, {
      required FakeTransport transport,
    }) async {
      tester.view.physicalSize = const Size(760, 720);
      tester.view.devicePixelRatio = 1.0;
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:8787',
          token: 'test-token',
        ),
      );
      await tester.runAsync(() => conn.stream.firstWhere((s) => s.isConnected));
      await tester.pumpWidget(
        BlocProvider<ConnectionBloc>.value(
          value: conn,
          child: _wrapWithTheme(
            FileBrowserTab(
              tab: const RightPanelTab(
                id: 'files-live',
                kind: RightPanelTabKind.files,
                rootPath: projectPath,
                previewFilePath: '/repo/app/README.md',
              ),
              isAdmin: true,
              isLoopbackHub: true,
              projects: projects,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'conflict and save-error banners render via DockStatusBanner.error with alert liveRegion and accessible buttons',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final transport = buildFileBrowserTransport();
          await pumpFileBrowser(tester, transport: transport);

          await tester.tap(
            find.byKey(const Key('shell.fileBrowser.editButton')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('shell.fileBrowser.codeEditor')),
            'conflicting edit',
          );
          await tester.pump();

          // 1. Trigger external modification conflict.
          transport.filePreviews['/repo/app/README.md'] =
              const FsFilePreviewView(
                path: '/repo/app/README.md',
                name: 'README.md',
                kind: 'text',
                encoding: 'utf8',
                sizeBytes: 12,
                mtimeMs: 9999,
                truncated: false,
                content: 'disk edit\n',
              );
          await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
          await tester.pumpAndSettle();

          final conflictBannerFinder = find.byKey(
            const Key('shell.fileBrowser.conflictBanner'),
          );
          expect(conflictBannerFinder, findsOneWidget);
          expect(
            tester.widget<DockStatusBanner>(conflictBannerFinder).tone,
            DockStatusBannerTone.error,
          );
          final conflictLiveFinder = find.descendant(
            of: conflictBannerFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(conflictLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(conflictLiveFinder).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester
                .getSemantics(conflictLiveFinder)
                .flagsCollection
                .isLiveRegion,
            isTrue,
          );

          final reloadBtn = find.byKey(
            const Key('shell.fileBrowser.conflictReload'),
          );
          final overwriteBtn = find.byKey(
            const Key('shell.fileBrowser.conflictOverwrite'),
          );
          expect(
            find.ancestor(
              of: reloadBtn,
              matching: find.byType(LiveStatusRegion),
            ),
            findsNothing,
          );
          expect(
            find.ancestor(
              of: overwriteBtn,
              matching: find.byType(LiveStatusRegion),
            ),
            findsNothing,
          );
          expect(tester.getSemantics(reloadBtn).label, contains('重新加载'));
          expect(tester.getSemantics(overwriteBtn).label, contains('强制覆盖'));

          // 2. Reload from disk to clear conflict, re-enter edit mode, and trigger save error banner.
          await tester.tap(reloadBtn);
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.fileBrowser.editButton')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('shell.fileBrowser.codeEditor')),
            'edit that fails to save',
          );
          await tester.pump();
          transport.onWriteFile =
              (path, content, expectedMtimeMs, force) async {
                throw Exception('磁盘写入权限不足');
              };
          await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
          await tester.pumpAndSettle();

          final saveErrorBannerFinder = find.byKey(
            const Key('shell.fileBrowser.saveErrorBanner'),
          );
          expect(saveErrorBannerFinder, findsOneWidget);
          expect(
            tester.widget<DockStatusBanner>(saveErrorBannerFinder).tone,
            DockStatusBannerTone.error,
          );
          final saveErrorLiveFinder = find.descendant(
            of: saveErrorBannerFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(saveErrorLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(saveErrorLiveFinder).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester
                .getSemantics(saveErrorLiveFinder)
                .flagsCollection
                .isLiveRegion,
            isTrue,
          );

          final dismissBtn = find.byKey(
            const Key('shell.fileBrowser.dismissSaveError'),
          );
          expect(
            find.ancestor(
              of: dismissBtn,
              matching: find.byType(LiveStatusRegion),
            ),
            findsNothing,
          );
          expect(tester.getSemantics(dismissBtn).label, contains('关闭错误提示'));
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      '_confirmUnsavedAction dialog exposes SemanticsRole.dialog with scopesRoute and namesRoute',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final transport = buildFileBrowserTransport();
          await pumpFileBrowser(tester, transport: transport);

          await tester.tap(
            find.byKey(const Key('shell.fileBrowser.editButton')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('shell.fileBrowser.codeEditor')),
            'dirty unsaved content',
          );
          await tester.pump();

          // Attempt to switch files to open _confirmUnsavedAction modal.
          await tester.tap(find.text('notes.txt'));
          await tester.pumpAndSettle();

          final dialogFinder = find.byType(SaDialog);
          expect(dialogFinder, findsOneWidget);
          final dialogSemantics = tester.getSemantics(dialogFinder);
          expect(dialogSemantics.role, SemanticsRole.dialog);
          expect(dialogSemantics.flagsCollection.scopesRoute, isTrue);
          expect(dialogSemantics.flagsCollection.namesRoute, isTrue);
          expect(dialogSemantics.label, '存在未保存的更改');
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('WorkspaceTodoChecklist live regions and checkbox semantics', () {
    testWidgets(
      'error exposes alert liveRegion, limitNotice exposes status liveRegion, and toggles expose checked state',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final todos = List<TicketTodoItem>.generate(
            TicketTodoItem.maxItems,
            (i) => TicketTodoItem(
              id: 'todo-$i',
              ticketId: 'T-todo-live',
              content: '待办项 $i',
              status: i.isEven ? 'completed' : 'pending',
              source: 'user',
              sortOrder: i,
              createdAt: 1000 + i,
              updatedAt: 1000 + i,
            ),
          );

          await tester.pumpWidget(
            _wrapWithTheme(
              SizedBox(
                width: 360,
                child: WorkspaceTodoChecklist(
                  ticketId: 'T-todo-live',
                  todos: todos,
                  error: '同步待办失败：网络超时',
                  onToggle: (_) {},
                  onDelete: (_) {},
                ),
              ),
            ),
          );
          await tester.pump();

          // widget.error renders through FormErrorBanner.inline with alert liveRegion.
          final errorBannerFinder = find.byType(FormErrorBanner);
          expect(errorBannerFinder, findsOneWidget);
          final errorLiveFinder = find.descendant(
            of: errorBannerFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(errorLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(errorLiveFinder).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester.getSemantics(errorLiveFinder).flagsCollection.isLiveRegion,
            isTrue,
          );

          // workspace.todo.limitNotice exposes polite status liveRegion.
          final limitFinder = find.byKey(
            const Key('workspace.todo.limitNotice'),
          );
          expect(limitFinder, findsOneWidget);
          final limitLiveFinder = find.ancestor(
            of: limitFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(limitLiveFinder, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(limitLiveFinder).kind,
            LiveStatusKind.status,
          );
          expect(
            tester.getSemantics(limitLiveFinder).flagsCollection.isLiveRegion,
            isTrue,
          );

          // Completed and pending toggles expose programmatic checked state.
          final completedToggle = find.byKey(
            const Key('workspace.todo.toggle.todo-0'),
          );
          final pendingToggle = find.byKey(
            const Key('workspace.todo.toggle.todo-1'),
          );
          expect(
            tester.getSemantics(completedToggle).flagsCollection.isChecked,
            CheckedState.isTrue,
          );
          expect(
            tester.getSemantics(pendingToggle).flagsCollection.isChecked,
            CheckedState.isFalse,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });

  group('CheckpointRewindDialog right-pane diff live regions', () {
    testWidgets(
      'diff preparing, loading, error, and empty states expose live regions while keeping retry focusable',
      (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(1100, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final completers = <Completer<TicketCheckpointDiff>>[];
        final fake = _TestLiveRegionTransport(
          onTicketCheckpoints: (ticketId) async => TicketCheckpointsSnapshot(
            ticketId: ticketId,
            isGitWorkspace: true,
            hasUncommittedChanges: false,
            checkpoints: const [
              TicketCheckpointView(
                id: 'cp-1',
                ticketId: 'T-cp-diff-live',
                ref: 'refs/superagent/checkpoints/cp-1',
                kind: 'pre_turn',
                createdAt: 1700000000000,
                promptSnippet: '检查点 1',
                changedFileCount: 0,
              ),
            ],
          ),
        );
        fake.onCheckpointDiff = (ticketId, checkpointId) {
          final c = Completer<TicketCheckpointDiff>();
          completers.add(c);
          return c.future;
        };

        const ticket = TicketSummary(
          id: 'T-cp-diff-live',
          shortName: 'cp-diff-live',
          phase: TicketPhase.idle,
        );
        fake.currentTickets = [ticket];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:8787',
            token: 'test-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        final board = TicketBoardCubit(connection: conn);
        await board.refresh();
        final detail = TicketDetailBloc(connection: conn, board: board);
        detail.add(const TicketPanelOpened('T-cp-diff-live'));
        await tester.pump();
        addTearDown(() async {
          for (final c in completers) {
            if (!c.isCompleted) {
              c.completeError(Exception('cancelled'));
            }
          }
          await detail.close();
          await board.close();
          await conn.close();
        });

        try {
          await tester.pumpWidget(
            BlocProvider<TicketDetailBloc>.value(
              value: detail,
              child: _wrapWithTheme(
                Builder(
                  builder: (ctx) => Center(
                    child: SaButton.custom(
                      key: const Key('test.openRewindDiffLive'),
                      onPressed: () =>
                          showCheckpointRewindDialog(ctx, ticket: ticket),
                      child: const Text('打开差异回退'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.tap(find.byKey(const Key('test.openRewindDiffLive')));
          await tester.pump();
          await tester.pump();

          // Preparing state (before diff request settles into loading) or loading state.
          final preparingText = find.text('正在准备差异预览…');
          if (preparingText.evaluate().isNotEmpty) {
            final preparingLive = find.ancestor(
              of: preparingText,
              matching: find.byType(LiveStatusRegion),
            );
            expect(preparingLive, findsOneWidget);
            expect(
              tester.widget<LiveStatusRegion>(preparingLive).kind,
              LiveStatusKind.status,
            );
            expect(
              tester.getSemantics(preparingLive).flagsCollection.isLiveRegion,
              isTrue,
            );
          }

          // Advance post-frame callback so diff enters loading state.
          await tester.pump(const Duration(milliseconds: 50));

          final loadingFinder = find.byKey(
            const Key('shell.rewindDialog.diffLoading'),
          );
          expect(loadingFinder, findsOneWidget);
          final loadingLive = find.descendant(
            of: loadingFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(loadingLive, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(loadingLive).kind,
            LiveStatusKind.status,
          );
          expect(
            tester.getSemantics(loadingLive).flagsCollection.isLiveRegion,
            isTrue,
          );

          // Fail the first diff request -> diffError renders via FormErrorBanner.inline (alert)
          // and keeps retry button outside LiveStatusRegion and focusable.
          expect(completers, hasLength(1));
          completers.first.completeError(Exception('差异计算失败'));
          await tester.pumpAndSettle();

          final diffErrorFinder = find.byKey(
            const Key('shell.rewindDialog.diffError'),
          );
          expect(diffErrorFinder, findsOneWidget);
          final diffErrorBanner = find.ancestor(
            of: diffErrorFinder,
            matching: find.byType(FormErrorBanner),
          );
          expect(diffErrorBanner, findsOneWidget);
          final diffErrorLive = find.ancestor(
            of: diffErrorFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(diffErrorLive, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(diffErrorLive).kind,
            LiveStatusKind.alert,
          );
          expect(
            tester.getSemantics(diffErrorLive).flagsCollection.isLiveRegion,
            isTrue,
          );

          final retryBtn = find.widgetWithText(SaButton, '重试');
          expect(retryBtn, findsOneWidget);
          expect(
            find.ancestor(
              of: retryBtn,
              matching: find.byType(LiveStatusRegion),
            ),
            findsNothing,
          );
          final retrySemantics = tester.getSemantics(retryBtn);
          expect(retrySemantics.flagsCollection.isButton, isTrue);
          expect(
            retrySemantics.flagsCollection.isFocused,
            isNot(Tristate.none),
          );

          // Tap retry and complete with empty diff -> diffEmpty exposes polite status liveRegion.
          await tester.tap(retryBtn);
          await tester.pump();
          expect(completers, hasLength(2));
          completers[1].complete(
            const TicketCheckpointDiff(
              ticketId: 'T-cp-diff-live',
              checkpointId: 'cp-1',
              files: [],
              totalAdditions: 0,
              totalDeletions: 0,
            ),
          );
          await tester.pumpAndSettle();

          final diffEmptyFinder = find.byKey(
            const Key('shell.rewindDialog.diffEmpty'),
          );
          expect(diffEmptyFinder, findsOneWidget);
          final diffEmptyLive = find.descendant(
            of: diffEmptyFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(diffEmptyLive, findsOneWidget);
          expect(
            tester.widget<LiveStatusRegion>(diffEmptyLive).kind,
            LiveStatusKind.status,
          );
          expect(
            tester.getSemantics(diffEmptyLive).flagsCollection.isLiveRegion,
            isTrue,
          );
        } finally {
          semantics.dispose();
        }
      },
    );
  });
}

class _TestLiveRegionTransport extends FakeTransport {
  final Map<String, String> failingGitStatusPaths;
  final Future<TicketCheckpointsSnapshot> Function(String ticketId)?
  onTicketCheckpoints;

  _TestLiveRegionTransport({
    super.user,
    this.failingGitStatusPaths = const {},
    this.onTicketCheckpoints,
  });

  @override
  Future<GitStatusView> gitStatus({
    String? path,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? compareMode,
    String? commitSha,
    int? planId,
    String? ticketId,
  }) async {
    final err = failingGitStatusPaths[path];
    if (err != null) {
      throw Exception(err);
    }
    return super.gitStatus(
      path: path,
      scope: scope,
      baseRef: baseRef,
      sourceRef: sourceRef,
      targetRef: targetRef,
      compareMode: compareMode,
      commitSha: commitSha,
      planId: planId,
      ticketId: ticketId,
    );
  }

  @override
  Future<TicketCheckpointsSnapshot> ticketCheckpoints(String ticketId) {
    if (onTicketCheckpoints != null) {
      return onTicketCheckpoints!(ticketId);
    }
    return super.ticketCheckpoints(ticketId);
  }
}
