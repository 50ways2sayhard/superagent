import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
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
    'LobeShellView renders one prioritized banner row with FPopover overflow when multiple alerts are active',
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

      // Only the highest-priority banner (ErrorNotification) renders in the top slot.
      expect(find.byType(ShellStatusBanner), findsOneWidget);
      expect(find.byKey(const Key('shell.errorBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsNothing,
      );
      expect(find.byKey(const Key('shell.pauseBanner')), findsNothing);

      // Overflow trigger exposes the remaining 3 alerts.
      expect(
        find.byKey(const Key('shell.bannerOverflowTrigger')),
        findsOneWidget,
      );
      expect(find.text('+3 条通知'), findsOneWidget);

      await tester.tap(find.byKey(const Key('shell.bannerOverflowTrigger')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.bannerOverflowPopover')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.realtimeDegradedBanner')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.pauseBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner.configure')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.realtimeRefreshButton')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.resumeBannerButton')), findsOneWidget);

      // Close popover by dismissing the top error banner first (since resume
      // also clears transient errors in ConnectionBloc).
      await tester.tap(find.byKey(const Key('shell.errorBanner.dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.errorBanner')), findsNothing);
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsOneWidget,
      );
      expect(find.text('+2 条通知'), findsOneWidget);

      // Recovery action inside overflow popover works in one click.
      await tester.tap(find.byKey(const Key('shell.bannerOverflowTrigger')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.resumeBannerButton')));
      await tester.pumpAndSettle();
      expect(transport.calls, contains('resume'));
      expect(
        find.byKey(const Key('shell.mainSessionDegradedBanner')),
        findsOneWidget,
      );
      expect(find.text('+1 条通知'), findsOneWidget);

      // HubUnreachable takes highest priority above MainSessionDegraded.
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
      expect(find.text('+1 条通知'), findsOneWidget);
    },
  );

  testWidgets(
    'ShellStatusBanner maps danger, warning, and info banners to AppVisualTokens surfaces',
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
            home: FTheme(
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

      expect(
        surfaceColorOf(const Key('shell.errorBanner')),
        AppVisualTokens.light.dangerSurface,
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
        AppVisualTokens.light.statusInfoSurface,
      );
      expect(
        surfaceColorOf(const Key('shell.workspaceReadinessBanner')),
        AppVisualTokens.light.statusInfoSurface,
      );
    },
  );
}
