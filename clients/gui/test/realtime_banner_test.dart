import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';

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
}
