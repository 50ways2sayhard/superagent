import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_gui/features/conversation/ui/main_session_progress.dart';
import 'package:superagent_gui/features/main_session/ui/live_working_reply_card.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';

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
}
