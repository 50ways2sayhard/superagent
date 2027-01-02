import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';

import 'support/fake_transport.dart';

void main() {
  testWidgets(
    'LobeShellView shows non-blocking RealtimeDegradedBanner when HTTP is reachable and WebSocket is degraded or disconnected',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;

      final transport = FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final layoutCubit = ShellLayoutCubit();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await tester.pumpAndSettle();

      // Healthy WebSocket: degraded banner is hidden.
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsNothing,
      );

      // WebSocket degrades while HTTP remains reachable: banner appears.
      transport.shouldFailWebSocketConnect = true;
      transport.setWebSocketState(WebSocketConnectionState.degraded);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.hubOfflineBanner')), findsNothing);

      // Manual refresh button works immediately even while WS is degraded.
      final syncBeforeTap = bloc.state.syncGeneration;
      await tester.tap(find.byKey(const Key('shell.realtimeRefreshButton')));
      await tester.pumpAndSettle();
      expect(bloc.state.syncGeneration, syncBeforeTap + 1);
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsOneWidget,
      );

      // If HTTP also becomes unreachable, HubUnreachableBanner takes over.
      transport.statusError = const SuperAgentApiException(
        408,
        'HTTP request timed out',
      );
      bloc.add(const ConnectionHealthCheckTicked());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.hubOfflineBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsNothing,
      );

      // HTTP recovers while WS is still degraded: degraded banner returns.
      transport.statusError = null;
      bloc.add(const ConnectionHealthCheckTicked());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.hubOfflineBanner')), findsNothing);
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsOneWidget,
      );

      // WebSocket recovers to connected: banner disappears and triggers one resync.
      final syncBeforeWsRecovery = bloc.state.syncGeneration;
      transport.shouldFailWebSocketConnect = false;
      transport.setWebSocketState(WebSocketConnectionState.connected);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsNothing,
      );
      expect(bloc.state.syncGeneration, syncBeforeWsRecovery + 1);
    },
  );

  testWidgets(
    'LobeShellView prioritizes persistent connection/service alerts above transient errors and surfaces collapsed persistent status on the overflow trigger',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;

      final transport = FakeTransport(
        user: const HubUser(login: 'alice', admin: true),
      );
      transport.currentHealth = const HubBuildInfo(
        commit: 'abcdef1',
        mainSessionStatus: 'degraded',
        degradedReasons: ['main_session_not_configured'],
      );
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final layoutCubit = ShellLayoutCubit();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();

      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await tester.pumpAndSettle();

      // Activate pause, realtime degradation, and a transient error alongside
      // main session degradation (4 simultaneous global alerts).
      bloc.add(const ConnectionPauseToggled());
      await tester.pumpAndSettle();
      transport.shouldFailWebSocketConnect = true;
      transport.setWebSocketState(WebSocketConnectionState.degraded);
      await tester.pumpAndSettle();
      bloc.add(const ConnectionErrorReported('保存配置失败'));
      await tester.pumpAndSettle();

      // Persistent RealtimeDegraded takes the single top slot ahead of Pause,
      // MainSessionDegraded, and transient ErrorNotification.
      expect(find.byType(ShellStatusBanner), findsOneWidget);
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.pauseBanner')), findsNothing);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsNothing,
      );
      expect(find.byKey(const Key('shell.errorBanner')), findsNothing);

      // Overflow trigger directly surfaces the highest-priority collapsed
      // persistent state (Hub paused) instead of an opaque counter.
      expect(
        find.byKey(const Key('shell.bannerOverflowTrigger')),
        findsOneWidget,
      );
      expect(find.text('+3 · 含Hub 已暂停'), findsOneWidget);

      await tester.tap(find.byKey(const Key('shell.bannerOverflowTrigger')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.bannerOverflowPopover')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.pauseBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.errorBanner')), findsOneWidget);
      expect(find.byKey(const Key('shell.resumeBannerButton')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner.configure')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.errorBanner.dismiss')),
        findsOneWidget,
      );

      // Dismissing transient error inside popover leaves RealtimeDegraded as
      // primary and Pause + MainSessionDegraded in overflow.
      await tester.tap(find.byKey(const Key('shell.errorBanner.dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.errorBanner')), findsNothing);
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsOneWidget,
      );
      expect(find.text('+2 · 含Hub 已暂停'), findsOneWidget);

      // Recover WebSocket, then report a transient error: PauseBanner takes
      // priority over both MainSessionDegraded and ErrorNotification.
      transport.shouldFailWebSocketConnect = false;
      transport.setWebSocketState(WebSocketConnectionState.connected);
      await tester.pumpAndSettle();
      bloc.add(const ConnectionErrorReported('再次保存失败'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.pauseBanner')), findsOneWidget);
      expect(find.text('+2 · 含主会话未启用'), findsOneWidget);

      // Resuming Hub promotes MainSessionDegraded above transient error.
      await tester.tap(find.byKey(const Key('shell.resumeBannerButton')));
      await tester.pumpAndSettle();
      expect(transport.calls, contains('resume'));
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsOneWidget,
      );

      // Re-report transient error: MainSessionDegraded stays primary and
      // overflow trigger shows +1 条通知 for the transient error.
      bloc.add(const ConnectionErrorReported('瞬时提示'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsOneWidget,
      );
      expect(find.text('+1 条通知'), findsOneWidget);

      // HubUnreachable takes highest priority above all other alerts.
      transport.statusError = const SuperAgentApiException(
        408,
        'HTTP request timed out',
      );
      bloc.add(const ConnectionHealthCheckTicked());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.hubOfflineBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsNothing,
      );
      expect(find.text('+2 · 含主会话未启用'), findsOneWidget);
    },
  );

  testWidgets(
    'ShellStatusBanner and overflow FPopover wrap and clamp cleanly on narrow 390x600 screens without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(390, 600);
      tester.view.devicePixelRatio = 1.0;

      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      final layoutCubit = ShellLayoutCubit();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      const conn = HubConnectionState(
        phase: HubConnectionPhase.connected,
        hubUrl: 'http://127.0.0.1:7788',
        hubReachable: false,
        mode: HubConnectionMode.local,
        localHubSupported: true,
        errorMessage: '保存配置失败：请检查网络连接后重试',
        user: HubUser(login: 'alice', admin: true),
        hubStatus: HubStatus(
          code: 0,
          items: [HubStatusItem(kind: 'hub_paused', by: 'alice', reason: '维护')],
        ),
        hubBuild: HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'degraded',
          degradedReasons: ['main_session_not_configured'],
        ),
      );

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<ConnectionBloc>.value(value: bloc),
            BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: const Scaffold(
                body: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ShellBannerHost(conn: conn, isMainSessionSection: false),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Primary banner with 2 action buttons + overflow pill renders with zero overflow.
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('shell.hubOfflineBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.hubRestartLocalButton')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.hubRetryButton')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.bannerOverflowTrigger')),
        findsOneWidget,
      );
      expect(find.text('+3 · 含Hub 已暂停'), findsOneWidget);

      final bannerRect = tester.getRect(
        find.byKey(const Key('shell.hubOfflineBanner')),
      );
      expect(bannerRect.width, lessThanOrEqualTo(390.0));

      // Open overflow popover and verify its width is clamped within viewport
      // and all secondary banners lay out without overflow.
      await tester.tap(find.byKey(const Key('shell.bannerOverflowTrigger')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('shell.bannerOverflowPopover')),
        findsOneWidget,
      );
      final popoverRect = tester.getRect(
        find.byKey(const Key('shell.bannerOverflowPopover')),
      );
      expect(popoverRect.width, lessThanOrEqualTo(366.0));
      expect(find.byKey(const Key('shell.pauseBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.errorBanner')), findsOneWidget);
    },
  );

  testWidgets(
    'ShellStatusBanner maps danger, warning, and info banners to AppVisualTokens surfaces and borders',
    (tester) async {
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      final layoutCubit = ShellLayoutCubit();
      addTearDown(() {
        bloc.close();
        layoutCubit.close();
      });

      const conn = HubConnectionState(
        phase: HubConnectionPhase.connected,
        hubUrl: 'http://127.0.0.1:7788',
        hubReachable: false,
        user: HubUser(login: 'alice', admin: true),
        hubStatus: HubStatus(
          code: 0,
          items: [HubStatusItem(kind: 'hub_paused', by: 'alice')],
        ),
        hubBuild: HubBuildInfo(
          commit: 'abcdef1',
          mainSessionStatus: 'degraded',
          degradedReasons: ['main_session_not_configured'],
        ),
      );

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<ConnectionBloc>.value(value: bloc),
            BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Column(
                  children: [
                    const ErrorNotificationBanner(message: '错误'),
                    const HubUnreachableBanner(conn: conn),
                    const MainSessionDegradedBanner(conn: conn),
                    const RealtimeDegradedBanner(conn: conn),
                    const PauseBanner(conn: conn),
                    WorkspaceReadinessBanner(
                      missingProjects: true,
                      missingExecutors: false,
                      isAdmin: true,
                      onOpenSetup: () {},
                      onDismiss: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      Color? surfaceColorOf(Key key) {
        final container = tester.widget<Container>(find.byKey(key));
        return (container.decoration as BoxDecoration?)?.color;
      }

      Color? bottomBorderColorOf(Key key) {
        final container = tester.widget<Container>(find.byKey(key));
        final border = (container.decoration as BoxDecoration?)?.border;
        return border is Border ? border.bottom.color : null;
      }

      expect(
        surfaceColorOf(const Key('shell.errorBanner')),
        AppVisualTokens.light.dangerSurface,
      );
      expect(
        bottomBorderColorOf(const Key('shell.errorBanner')),
        AppVisualTokens.light.alertBorder,
      );
      expect(
        surfaceColorOf(const Key('shell.hubOfflineBanner')),
        AppVisualTokens.light.dangerSurface,
      );
      expect(
        surfaceColorOf(const Key('shell.mainSessionDegradedBanner')),
        AppVisualTokens.light.statusWarningSurface,
      );
      expect(
        surfaceColorOf(const Key('shell.realtimeDegradedBanner')),
        AppVisualTokens.light.statusWarningSurface,
      );
      expect(
        surfaceColorOf(const Key('shell.pauseBanner')),
        AppVisualTokens.light.statusWarningSurface,
      );
      expect(
        bottomBorderColorOf(const Key('shell.pauseBanner')),
        AppVisualTokens.light.statusWarningBorder,
      );
      expect(
        surfaceColorOf(const Key('shell.workspaceReadinessBanner')),
        AppVisualTokens.light.statusInfoSurface,
      );
      expect(
        bottomBorderColorOf(const Key('shell.workspaceReadinessBanner')),
        AppVisualTokens.light.statusInfoBorder,
      );
    },
  );
}
