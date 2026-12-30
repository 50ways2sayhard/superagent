import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/preview/ui/preview_tab.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/ui_action_coordinator.dart';

import 'support/fake_transport.dart';

Future<ConnectionBloc> _connectFake(FakeTransport transport) async {
  final bloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
  );
  bloc.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:4311',
      token: 'test-token',
    ),
  );
  await bloc.stream.firstWhere((s) => s.isConnected);
  return bloc;
}

Widget _wrapWithTheme({
  required ConnectionBloc connectionBloc,
  required Widget child,
}) {
  final fTheme = systemCjkLightDesktopTheme;
  return MaterialApp(
    theme: buildAppMaterialTheme(fTheme),
    builder: (context, inner) =>
        FTheme(data: fTheme, child: inner ?? const SizedBox.shrink()),
    home: BlocProvider<ConnectionBloc>.value(
      value: connectionBloc,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  test('isLoopbackPreviewUrl allows only localhost, 127.0.0.1, and ::1', () {
    expect(isLoopbackPreviewUrl('http://localhost:3000'), isTrue);
    expect(isLoopbackPreviewUrl('http://127.0.0.1:8080/dashboard'), isTrue);
    expect(isLoopbackPreviewUrl('https://[::1]:5173'), isTrue);

    expect(isLoopbackPreviewUrl('https://example.com'), isFalse);
    expect(isLoopbackPreviewUrl('http://192.168.1.5:3000'), isFalse);
    expect(isLoopbackPreviewUrl('file:///etc/passwd'), isFalse);
    expect(isLoopbackPreviewUrl('javascript:alert(1)'), isFalse);
    expect(isLoopbackPreviewUrl(''), isFalse);
  });

  test(
    'RightDockCubit.openPreviewTab opens, reuses, and labels tabs',
    () async {
      final transport = FakeTransport();
      final conn = await _connectFake(transport);
      addTearDown(conn.close);
      final dock = RightDockCubit(connection: conn);
      addTearDown(dock.close);

      final tab1 = dock.openPreviewTab(
        rootPath: '/workspace/demo',
        projectName: 'demo',
        url: 'http://localhost:3000',
        serverName: 'web',
      );
      expect(tab1, isNotNull);
      expect(tab1!.kind, RightPanelTabKind.preview);
      expect(dock.state.activeTabId, tab1.id);

      final labels = resolveRightPanelTabLabels(dock.state.tabs);
      expect(labels[tab1.id]?.title, '预览 · web');

      // Reuses existing preview tab for the same rootPath.
      final tab2 = dock.openPreviewTab(
        rootPath: '/workspace/demo',
        url: 'https://evil.example.com',
        serverName: 'api',
      );
      expect(tab2!.id, tab1.id);
      // Non-loopback URL is ignored, keeping the previous loopback URL.
      expect(tab2.previewUrl, 'http://localhost:3000');
      expect(tab2.previewServerName, 'api');
    },
  );

  testWidgets(
    'PreviewTab detects servers, requires confirmation to save, manages servers, and toggles auto-verify & logs',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final transport = FakeTransport()
        ..previewSnapshot = const PreviewWorkspaceSnapshot(
          rootPath: '/workspace/demo',
          configPath: '/workspace/demo/.superagent/launch.json',
          hasLaunchJson: false,
          servers: [],
          autoVerify: true,
        )
        ..previewDetectResult = const PreviewDetectResult(
          rootPath: '/workspace/demo',
          configPath: '/workspace/demo/.superagent/launch.json',
          hasLaunchJson: false,
          candidates: [
            DetectedDevServer(
              name: 'web',
              command: 'npm run dev -- --port 3000',
              port: 3000,
              url: 'http://localhost:3000',
              framework: 'Vite',
              source: 'package.json',
              reason: 'Detected Vite script',
            ),
          ],
          proposedConfig: {
            'version': 1,
            'servers': [
              {
                'name': 'web',
                'command': 'npm run dev -- --port 3000',
                'port': 3000,
                'url': 'http://localhost:3000',
                'framework': 'Vite',
              },
            ],
          },
        );
      transport.previewLogsByServer['web'] = const [
        DevServerLogEntry(
          seq: 1,
          at: 1700000000000,
          stream: 'stdout',
          text: '[vite] Vite ready in 180ms · Local: http://localhost:3000/',
        ),
      ];

      final conn = await _connectFake(transport);
      addTearDown(conn.close);

      const tab = RightPanelTab(
        id: 'preview-1',
        kind: RightPanelTabKind.preview,
        rootPath: '/workspace/demo',
        projectName: 'demo',
      );

      String? openedConfigPath;
      await tester.pumpWidget(
        _wrapWithTheme(
          connectionBloc: conn,
          child: PreviewTab(
            tab: tab,
            onOpenConfigFile: (path, {projectName, rootPath}) {
              openedConfigPath = path;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Empty state with Detect Dev Servers button.
      expect(find.byKey(const Key('preview.emptyState')), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('preview.emptyState.detectButton')),
      );
      await tester.pumpAndSettle();

      // Detection confirmation banner requires explicit approval.
      expect(find.byKey(const Key('preview.detectionBanner')), findsOneWidget);
      expect(transport.previewConfigSavedConfirmed, isFalse);

      await tester.tap(
        find.byKey(const Key('preview.detection.confirmAndStart')),
      );
      await tester.pumpAndSettle();

      expect(transport.previewConfigSavedConfirmed, isTrue);
      expect(transport.calls, contains('previewSaveConfig:true'));
      expect(transport.calls, contains('previewStart:web'));
      expect(find.textContaining('Vite ready in 180ms'), findsOneWidget);

      // Verify badge runs preview/verify and transitions to Verified.
      await tester.tap(find.byKey(const Key('preview.toolbar.verifiedBadge')));
      await tester.pumpAndSettle();
      expect(transport.calls, contains('previewVerify:web'));
      expect(find.text('Verified'), findsOneWidget);

      // Toggle Auto-verify switch.
      await tester.tap(
        find.byKey(const Key('preview.toolbar.autoVerifySwitch')),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('previewSetAutoVerify:false'));

      // Open Dev Servers popover and stop the server, then open launch.json.
      await tester.tap(
        find.byKey(const Key('preview.toolbar.devServersButton')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.servers.popover')), findsOneWidget);
      await tester.tap(find.byKey(const Key('preview.server.stop.web')));
      await tester.pumpAndSettle();
      expect(transport.calls, contains('previewStop:web'));

      await tester.tap(find.byKey(const Key('preview.servers.editLaunchJson')));
      await tester.pumpAndSettle();
      expect(openedConfigPath, '/workspace/demo/.superagent/launch.json');

      // Collapse and expand Server Logs drawer.
      expect(find.byKey(const Key('preview.logs.body')), findsOneWidget);
      await tester.tap(find.byKey(const Key('preview.logs.toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.logs.body')), findsNothing);
    },
  );

  testWidgets('UiActionCoordinator open_preview opens Right Dock Preview tab', (
    tester,
  ) async {
    final transport = FakeTransport();
    final conn = await _connectFake(transport);
    addTearDown(conn.close);
    final layoutCubit = ShellLayoutCubit();
    addTearDown(layoutCubit.close);
    final dockCubit = RightDockCubit(connection: conn);
    addTearDown(dockCubit.close);

    late BuildContext capturedContext;
    await tester.pumpWidget(
      MaterialApp(
        home: MultiBlocProvider(
          providers: [
            BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
            BlocProvider<RightDockCubit>.value(value: dockCubit),
          ],
          child: Builder(
            builder: (context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    UiActionCoordinator.dispatch(
      capturedContext,
      const UiActionEvent(
        actionId: 'act-preview',
        kind: 'open_preview',
        payload: {
          'rootPath': '/workspace/demo',
          'url': 'http://localhost:3000',
          'server': 'web',
        },
        at: 1,
      ),
      sizeClass: WindowSizeClass.expanded,
    );

    expect(dockCubit.state.activeTab.kind, RightPanelTabKind.preview);
    expect(dockCubit.state.activeTab.previewUrl, 'http://localhost:3000');
    expect(dockCubit.state.activeTab.previewServerName, 'web');
  });
}
