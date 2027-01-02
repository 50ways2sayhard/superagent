import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/copy_button.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/preview/adapter/preview_webview_adapter.dart';
import 'package:superagent_gui/features/preview/adapter/preview_webview_adapter_stub.dart';
import 'package:superagent_gui/features/preview/state/preview_cubit.dart';
import 'package:superagent_gui/features/preview/ui/detect_servers_dialog.dart';
import 'package:superagent_gui/features/preview/ui/preview_tab.dart';
import 'package:superagent_gui/features/preview/ui/server_logs_drawer.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/dock/right_dock_pane.dart';
import 'package:superagent_gui/features/shell/ui/ui_action_coordinator.dart';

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

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

Widget _wrapWithTheme({
  required ConnectionBloc conn,
  RightDockCubit? dockCubit,
  ShellLayoutCubit? layoutCubit,
  bool dark = false,
  required Widget child,
}) {
  final fTheme = dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme;
  final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
  return MultiBlocProvider(
    providers: [
      BlocProvider<ConnectionBloc>.value(value: conn),
      if (dockCubit != null)
        BlocProvider<RightDockCubit>.value(value: dockCubit),
      if (layoutCubit != null)
        BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
    ],
    child: MaterialApp(
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        useMaterial3: true,
        extensions: [tokens],
      ),
      builder: (context, widget) => AppTheme(data: fTheme, child: widget!),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  test('isLoopbackPreviewUrl enforces strict loopback allowlist', () {
    expect(isLoopbackPreviewUrl('http://localhost:3000'), isTrue);
    expect(isLoopbackPreviewUrl('http://127.0.0.1:5173/checkout'), isTrue);
    expect(isLoopbackPreviewUrl('http://[::1]:8080'), isTrue);
    expect(isLoopbackPreviewUrl('https://localhost:3443'), isTrue);

    expect(isLoopbackPreviewUrl('https://example.com'), isFalse);
    expect(isLoopbackPreviewUrl('file:///etc/passwd'), isFalse);
    expect(isLoopbackPreviewUrl('javascript:alert(1)'), isFalse);
    expect(isLoopbackPreviewUrl(''), isFalse);
    expect(isLoopbackPreviewUrl(null), isFalse);
  });

  test('RightDockCubit opens, reuses, and labels preview tabs', () async {
    final (:conn, :transport) = await _makeConnectedBloc();
    addTearDown(conn.close);

    final dock = RightDockCubit(connection: conn);
    addTearDown(dock.close);

    final tab1 = dock.openPreviewTab(
      rootPath: '/repo/web',
      projectName: 'web-app',
      url: 'http://localhost:3000',
      serverName: 'web',
    );
    expect(tab1, isNotNull);
    expect(tab1!.kind, RightPanelTabKind.preview);
    expect(tab1.previewUrl, 'http://localhost:3000');
    expect(dock.state.activeTabId, tab1.id);

    final labels = resolveRightPanelTabLabels(dock.state.tabs);
    expect(labels[tab1.id]?.title, '预览 · web');

    // Opening preview again for the same project reuses the tab and updates URL.
    final tab2 = dock.openPreviewTab(
      rootPath: '/repo/web',
      projectName: 'web-app',
      url: 'http://localhost:3000/checkout',
    );
    expect(tab2!.id, tab1.id);
    expect(tab2.previewUrl, 'http://localhost:3000/checkout');
    expect(
      dock.state.tabs.where((t) => t.kind == RightPanelTabKind.preview),
      hasLength(1),
    );

    // Non-loopback URL is ignored.
    final tab3 = dock.openPreviewTab(
      rootPath: '/repo/api',
      projectName: 'api-app',
      url: 'https://evil.example.com',
    );
    expect(tab3!.previewUrl, isNull);
    expect(transport.calls, isNotEmpty);
  });

  testWidgets(
    'PreviewTab detects servers with explicit confirmation, toggles Auto-verify, and expands Server Logs',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: false,
          autoVerify: true,
        ),
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'VITE v6 ready at http://localhost:3000',
            at: 1700000000000,
          ),
        ],
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-1',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Empty config banner and localized toolbar/drawer labels are shown.
      expect(
        find.byKey(const Key('preview.emptyConfigBanner')),
        findsOneWidget,
      );
      expect(find.text('自动验证'), findsOneWidget);
      expect(find.text('Auto-verify'), findsNothing);
      expect(find.text('开发服务 (0)'), findsOneWidget);
      expect(find.textContaining('Dev Servers'), findsNothing);
      expect(find.text('服务日志'), findsOneWidget);
      expect(find.text('Server Logs'), findsNothing);
      expect(find.text('0 行'), findsOneWidget);
      expect(find.textContaining('lines'), findsNothing);
      await tester.tap(
        find.byKey(const Key('preview.emptyConfig.detectButton')),
      );
      await tester.pumpAndSettle();

      // Explicit confirmation dialog appears before writing .superagent/launch.json.
      expect(
        find.byKey(const Key('preview.detectDialog.confirm')),
        findsOneWidget,
      );
      final detectDialogPadding = tester.widget<Padding>(
        find
            .ancestor(
              of: find.textContaining('检测到'),
              matching: find.byType(Padding),
            )
            .first,
      );
      expect(detectDialogPadding.padding, const EdgeInsets.all(20));
      await tester.tap(find.byKey(const Key('preview.detectDialog.confirm')));
      await tester.pumpAndSettle();

      expect(transport.calls, contains('preview/save-config:true'));
      expect(find.byKey(const Key('preview.emptyConfigBanner')), findsNothing);

      // Open Dev Servers popover and start server (requires first-run confirmation dialog).
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('preview.devServers.popover')),
        findsOneWidget,
      );
      expect(find.text('托管服务'), findsOneWidget);
      expect(find.text('MANAGED SERVICES'), findsNothing);
      expect(find.text('Edit launch.json'), findsNothing);

      await tester.tap(find.byKey(const Key('preview.devServers.start.web')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('preview.startConfirmDialog.confirm')),
        findsOneWidget,
      );
      final startDialogPadding = tester.widget<Padding>(
        find
            .ancestor(
              of: find.textContaining('首次启动开发服务'),
              matching: find.byType(Padding),
            )
            .first,
      );
      expect(startDialogPadding.padding, const EdgeInsets.all(20));
      await tester.tap(
        find.byKey(const Key('preview.startConfirmDialog.confirm')),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('preview/start:web:true'));
      expect(find.text('开发服务 (1)'), findsOneWidget);

      // Verify Now updates toolbar to show localized Verified badge.
      await tester.tap(find.byKey(const Key('preview.toolbar.verifyNow')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('preview.toolbar.verifiedBadge')),
        findsOneWidget,
      );
      expect(find.text('已验证'), findsOneWidget);
      expect(find.text('Verified'), findsNothing);

      // Expand Server Logs drawer and confirm log line is rendered.
      await tester.tap(find.byKey(const Key('preview.logs.toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.logs.content')), findsOneWidget);
      expect(find.text('1 行'), findsOneWidget);
      expect(find.text('1 lines'), findsNothing);
      expect(find.textContaining('VITE v6 ready'), findsOneWidget);
    },
  );

  testWidgets('UiActionCoordinator dispatches open_preview to RightDockCubit', (
    tester,
  ) async {
    final (:conn, :transport) = await _makeConnectedBloc();
    addTearDown(conn.close);
    final dock = RightDockCubit(connection: conn);
    addTearDown(dock.close);
    final layout = ShellLayoutCubit();
    addTearDown(layout.close);

    late BuildContext capturedCtx;
    await tester.pumpWidget(
      _wrapWithTheme(
        conn: conn,
        dockCubit: dock,
        layoutCubit: layout,
        child: Builder(
          builder: (ctx) {
            capturedCtx = ctx;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    UiActionCoordinator.dispatch(
      capturedCtx,
      const UiActionEvent(
        actionId: 'a1',
        kind: 'open_preview',
        label: 'Preview localhost:3000',
        at: 1700000000000,
        payload: {
          'project': 'web-app',
          'path': '/repo/web',
          'url': 'http://localhost:3000/checkout',
          'server': 'web',
        },
      ),
      sizeClass: WindowSizeClass.expanded,
    );
    await tester.pump();

    expect(dock.state.activeTab?.kind, RightPanelTabKind.preview);
    expect(dock.state.activeTab?.previewUrl, 'http://localhost:3000/checkout');
    expect(transport.calls, isNotNull);
  });

  testWidgets(
    'PreviewTab renders Auto-verify label horizontally without overlap in narrow dock',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: false,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-narrow',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final labelRect = tester.getRect(find.text('自动验证'));
      final switchRect = tester.getRect(
        find.byKey(const Key('preview.toolbar.autoVerifySwitch')),
      );
      final verifyNowRect = tester.getRect(
        find.byKey(const Key('preview.toolbar.verifyNow')),
      );
      final bannerTextRect = tester.getRect(find.textContaining('尚未配置'));
      final detectBtnRect = tester.getRect(
        find.byKey(const Key('preview.emptyConfig.detectButton')),
      );

      expect(labelRect.width, greaterThan(labelRect.height));
      expect(switchRect.height, lessThanOrEqualTo(24));
      expect(switchRect.width, lessThanOrEqualTo(36));
      expect(switchRect.overlaps(labelRect), isFalse);
      expect(labelRect.overlaps(verifyNowRect), isFalse);
      expect(bannerTextRect.right, lessThanOrEqualTo(detectBtnRect.left - 8));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PreviewTab renders single-row toolbar under 44px at 280px and 360px with collapsible drawer and status dot',
    (tester) async {
      for (final dockWidth in [280.0, 360.0]) {
        await tester.binding.setSurfaceSize(Size(dockWidth, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final (:conn, :transport) = await _makeConnectedBloc(
          initialPreviewState: const WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
            verification: PreviewVerificationStateView(status: 'verified'),
            servers: [
              PreviewServerStateView(
                name: 'web',
                command: 'npm run dev',
                cwd: '.',
                port: 3000,
                url: 'http://localhost:3000',
                status: 'running',
                approved: true,
              ),
            ],
          ),
        );
        addTearDown(conn.close);

        await tester.pumpWidget(
          _wrapWithTheme(
            conn: conn,
            child: PreviewTab(
              key: ValueKey('preview-narrow-$dockWidth'),
              tabId: 'preview-narrow-$dockWidth',
              rootPath: '/repo/web',
              projectName: 'web-app',
              initialUrl: 'http://localhost:3000',
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Single-row primary toolbar is strictly under 44px tall and drawer is closed.
        final toolbarSize = tester.getSize(
          find.byKey(const Key('preview.toolbar')),
        );
        expect(toolbarSize.height, lessThan(44.0));
        expect(find.byKey(const Key('preview.controlsDrawer')), findsNothing);
        expect(
          find.byKey(const Key('preview.toolbar.controlsToggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('preview.toolbar.controlsStatusDot')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Toggling Controls expands the inline drawer with all secondary controls.
        await tester.tap(
          find.byKey(const Key('preview.toolbar.controlsToggle')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('preview.controlsDrawer')), findsOneWidget);
        expect(
          find.byKey(const Key('preview.viewport.desktop')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('preview.viewport.tablet')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('preview.viewport.mobile')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('preview.devServers.trigger')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('preview.toolbar.autoVerifySwitch')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('preview.toolbar.verifyNow')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('preview.toolbar.verifiedBadge')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Toggling Controls again collapses the inline drawer.
        await tester.tap(
          find.byKey(const Key('preview.toolbar.controlsToggle')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('preview.controlsDrawer')), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'PreviewTab renders distinct verified and failed status icons with sufficient contrast in light and dark themes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final dark in [false, true]) {
        final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
        for (final status in ['verified', 'failed']) {
          final (:conn, :transport) = await _makeConnectedBloc(
            initialPreviewState: WorkspacePreviewStateView(
              workspaceRoot: '/repo/web',
              configPath: '/repo/web/.superagent/launch.json',
              hasConfig: true,
              autoVerify: true,
              verification: PreviewVerificationStateView(status: status),
            ),
          );
          addTearDown(conn.close);

          await tester.pumpWidget(
            _wrapWithTheme(
              conn: conn,
              dark: dark,
              child: PreviewTab(
                key: ValueKey('preview-dot-$dark-$status'),
                tabId: 'preview-dot-$dark-$status',
                rootPath: '/repo/web',
                projectName: 'web-app',
              ),
            ),
          );
          await tester.pumpAndSettle();

          final indicatorFinder = find.byKey(
            const Key('preview.toolbar.controlsStatusDot'),
          );
          expect(indicatorFinder, findsOneWidget);
          final indicator = tester.widget<AccessibleStatusIndicator>(
            indicatorFinder,
          );
          expect(
            indicator.tone,
            status == 'verified' ? StatusTone.success : StatusTone.attention,
          );
          final icon = tester.widget<Icon>(
            find.descendant(of: indicatorFinder, matching: find.byType(Icon)),
          );
          expect(
            icon.icon,
            status == 'verified'
                ? LucideIcons.circleCheck
                : LucideIcons.circleAlert,
          );
          final expectedColor = status == 'verified'
              ? tokens.statusSuccess
              : tokens.dangerText;
          expect(icon.color, expectedColor);
          expect(
            _contrastRatio(icon.color!, tokens.canvas),
            greaterThanOrEqualTo(3.0),
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'PreviewTab keeps URL FTextField mounted and preserves focus across the 420px breakpoint',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-focus-breakpoint',
            rootPath: '/repo/web',
            projectName: 'web-app',
            initialUrl: 'http://localhost:3000',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final urlFieldFinder = find.byKey(const Key('preview.toolbar.urlField'));
      await tester.tap(urlFieldFinder);
      await tester.pump();

      final editableBefore = tester.state<EditableTextState>(
        find.descendant(
          of: urlFieldFinder,
          matching: find.byType(EditableText),
        ),
      );
      expect(editableBefore.widget.focusNode.hasFocus, isTrue);

      // Cross breakpoint from narrow (360px) to wide (500px).
      await tester.binding.setSurfaceSize(const Size(500, 800));
      await tester.pumpAndSettle();

      final editableWide = tester.state<EditableTextState>(
        find.descendant(
          of: urlFieldFinder,
          matching: find.byType(EditableText),
        ),
      );
      expect(editableWide, same(editableBefore));
      expect(editableWide.widget.focusNode.hasFocus, isTrue);

      // Cross breakpoint back to narrow (360px).
      await tester.binding.setSurfaceSize(const Size(360, 800));
      await tester.pumpAndSettle();

      final editableNarrow = tester.state<EditableTextState>(
        find.descendant(
          of: urlFieldFinder,
          matching: find.byType(EditableText),
        ),
      );
      expect(editableNarrow, same(editableBefore));
      expect(editableNarrow.widget.focusNode.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'PreviewTab renders Tablet (768px) and Mobile (390px) at true 1:1 width inside horizontally scrollable canvas',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-scroll-canvas',
            rootPath: '/repo/web',
            projectName: 'web-app',
            initialUrl: 'http://localhost:3000',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open controls drawer to switch viewport presets.
      await tester.tap(find.byKey(const Key('preview.toolbar.controlsToggle')));
      await tester.pumpAndSettle();

      // Select Tablet (768px).
      await tester.tap(find.byKey(const Key('preview.viewport.tablet')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('preview.viewport.header')), findsOneWidget);
      expect(find.text('平板 · 768px (1:1)'), findsOneWidget);
      expect(find.text('横向滚动'), findsOneWidget);
      expect(find.text('Tablet · 768px (1:1)'), findsNothing);
      expect(find.text('Pan'), findsNothing);
      expect(
        tester.getSize(find.byKey(const Key('preview.viewport.card'))).width,
        768.0,
      );
      final scrollFinder = find.byKey(
        const Key('preview.viewport.horizontalScroll'),
      );
      expect(scrollFinder, findsOneWidget);
      expect(
        find.ancestor(of: scrollFinder, matching: find.byType(Scrollbar)),
        findsOneWidget,
      );
      final scrollView = tester.widget<SingleChildScrollView>(scrollFinder);
      expect(scrollView.scrollDirection, Axis.horizontal);
      expect(scrollView.controller!.position.maxScrollExtent, greaterThan(400));

      // Pan horizontally and confirm scroll offset advances.
      scrollView.controller!.jumpTo(200);
      await tester.pump();
      expect(scrollView.controller!.offset, 200);

      // Select Mobile (390px).
      await tester.tap(find.byKey(const Key('preview.viewport.mobile')));
      await tester.pumpAndSettle();

      expect(find.text('手机 · 390px (1:1)'), findsOneWidget);
      expect(find.text('Mobile · 390px (1:1)'), findsNothing);
      expect(
        tester.getSize(find.byKey(const Key('preview.viewport.card'))).width,
        390.0,
      );
      expect(scrollView.controller!.position.maxScrollExtent, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DevServersPopover clamps width to fit 280px dock with zero horizontal clipping',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: true,
          servers: [
            PreviewServerStateView(
              name: 'frontend-dev-server',
              command: 'npm run dev -- --host 127.0.0.1 --port 3000',
              cwd: '.',
              port: 3000,
              url: 'http://localhost:3000',
              status: 'running',
              approved: true,
            ),
          ],
        ),
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: PreviewTab(
            tabId: 'preview-popover-280',
            rootPath: '/repo/web',
            projectName: 'web-app',
            onOpenFile: (path, {projectName}) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('preview.toolbar.controlsToggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();

      final popoverRect = tester.getRect(
        find.byKey(const Key('preview.devServers.popover')),
      );
      expect(popoverRect.width, lessThanOrEqualTo(256.0));
      expect(popoverRect.left, greaterThanOrEqualTo(0.0));
      expect(popoverRect.right, lessThanOrEqualTo(280.0));
      expect(
        find.byKey(const Key('preview.devServers.editLaunchJson')),
        findsOneWidget,
      );
      final titleParagraph = tester.renderObject<RenderParagraph>(
        find.text('托管服务'),
      );
      expect(titleParagraph.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'showDetectServersConfirmDialog and showConfirmStartServerDialog apply 20px padding and scroll on narrow short viewports',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(280, 320));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc();
      addTearDown(conn.close);

      late BuildContext hostCtx;
      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: Builder(
            builder: (ctx) {
              hostCtx = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      // 1. Detect servers confirmation dialog (including a long framework badge)
      const detectedServers = [
        LaunchServerConfigView(
          name: 'frontend-application-server',
          command: 'npm run dev',
          cwd: '.',
          port: 3000,
          url: 'http://localhost:3000',
          framework: 'very-long-custom-fullstack-framework-name',
        ),
        LaunchServerConfigView(
          name: 'api',
          command: 'npm run api',
          cwd: './server',
          port: 4000,
          url: 'http://localhost:4000',
          framework: 'node',
        ),
      ];
      final detectFuture = showDetectServersConfirmDialog(
        hostCtx,
        detection: const PreviewDetectResultView(
          workspaceRoot: '/repo/web',
          hasConfig: false,
          detected: detectedServers,
          suggestedConfig: LaunchConfigView(servers: detectedServers),
        ),
      );
      await tester.pumpAndSettle();

      final detectScroll = find.descendant(
        of: find.byType(SaDialog),
        matching: find.byType(SingleChildScrollView),
      );
      expect(detectScroll, findsWidgets);
      final outerDetectScroll = tester.widget<SingleChildScrollView>(
        detectScroll.first,
      );
      expect(outerDetectScroll.padding, const EdgeInsets.all(20));
      final detectDialogRect = tester.getRect(find.byType(SaDialog));
      expect(detectDialogRect.width, lessThanOrEqualTo(280.0));
      expect(tester.takeException(), isNull);

      final detectCancel = find.byKey(const Key('preview.detectDialog.cancel'));
      await tester.ensureVisible(detectCancel);
      await tester.pumpAndSettle();
      await tester.tap(detectCancel);
      await tester.pumpAndSettle();
      expect((await detectFuture).outcome, DetectServersDialogOutcome.cancel);

      // 2. Confirm start server dialog
      final startFuture = showConfirmStartServerDialog(
        hostCtx,
        server: const PreviewServerStateView(
          name: 'web',
          command: 'npm run dev -- --host 127.0.0.1 --port 3000',
          cwd: '/repo/web',
          port: 3000,
          url: 'http://localhost:3000',
          status: 'stopped',
          approved: false,
        ),
      );
      await tester.pumpAndSettle();

      final startScroll = find.descendant(
        of: find.byType(SaDialog),
        matching: find.byType(SingleChildScrollView),
      );
      expect(startScroll, findsOneWidget);
      final startScrollWidget = tester.widget<SingleChildScrollView>(
        startScroll,
      );
      expect(startScrollWidget.padding, const EdgeInsets.all(20));
      final startDialogRect = tester.getRect(find.byType(SaDialog));
      expect(startDialogRect.width, lessThanOrEqualTo(280.0));
      expect(tester.takeException(), isNull);

      final startConfirm = find.byKey(
        const Key('preview.startConfirmDialog.confirm'),
      );
      await tester.ensureVisible(startConfirm);
      await tester.pumpAndSettle();
      await tester.tap(startConfirm);
      await tester.pumpAndSettle();
      expect(await startFuture, isTrue);
    },
  );

  testWidgets(
    'PreviewTab renders unconfigured setup prompt when no workspace is bound',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc();
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(tabId: 'preview-unconfigured'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('preview.unconfiguredView')), findsOneWidget);
      expect(find.byKey(const Key('preview.emptyConfigBanner')), findsNothing);
    },
  );

  testWidgets(
    'PreviewTab renders AsyncLoadingIndicator while loading and ErrorCallout with Retry and Dismiss on error',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final completer = Completer<WorkspacePreviewStateView>();
      final (:conn, :transport) = await _makeConnectedBloc();
      addTearDown(conn.close);
      transport.pendingPreviewStateCompleter = completer;

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-loading',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('preview.loadingIndicator')), findsOneWidget);

      // Fail initial load and verify ErrorCallout.custom with Retry and Dismiss.
      completer.completeError(
        const SuperAgentApiException(500, 'Hub preview service crashed'),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('preview.errorBanner')), findsOneWidget);
      expect(
        find.byKey(const Key('preview.errorBanner.retry')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('preview.errorBanner.dismiss')),
        findsOneWidget,
      );

      // Retry initial load so workspace populates and error banner clears.
      transport.pendingPreviewStateCompleter = null;
      transport.currentPreviewState = const WorkspacePreviewStateView(
        workspaceRoot: '/repo/web',
        configPath: '/repo/web/.superagent/launch.json',
        hasConfig: true,
        autoVerify: true,
      );
      await tester.tap(find.byKey(const Key('preview.errorBanner.retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.errorBanner')), findsNothing);

      // Trigger another failure via Detect Servers, dismiss, then trigger again and recover with Retry.
      transport.previewDetectError = const SuperAgentApiException(
        503,
        'Temporary outage',
      );
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preview.devServers.detect')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.errorBanner')), findsOneWidget);

      await tester.tap(find.byKey(const Key('preview.errorBanner.dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.errorBanner')), findsNothing);

      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preview.devServers.detect')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.errorBanner')), findsOneWidget);

      transport.previewDetectError = null;
      await tester.tap(find.byKey(const Key('preview.errorBanner.retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('preview.errorBanner')), findsNothing);
    },
  );

  testWidgets(
    'Zero-server detection dialog creates and opens .superagent/launch.json, and DevServersPopover exposes create action before config exists',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/empty',
          configPath: '/repo/empty/.superagent/launch.json',
          hasConfig: false,
          autoVerify: true,
        ),
      );
      addTearDown(conn.close);
      transport.nextPreviewDetectResult = const PreviewDetectResultView(
        workspaceRoot: '/repo/empty',
        hasConfig: false,
        detected: [],
        suggestedConfig: LaunchConfigView(
          version: 1,
          autoVerify: true,
          servers: [],
        ),
      );

      final openedFiles = <String>[];
      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: PreviewTab(
            tabId: 'preview-zero',
            rootPath: '/repo/empty',
            projectName: 'empty-app',
            onOpenFile: (path, {projectName}) => openedFiles.add(path),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) DevServersPopover offers 创建 launch.json even before config exists.
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('preview.devServers.createLaunchJson')),
        findsOneWidget,
      );
      // Close popover before testing detection dialog.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 2) Zero-server detection shows 创建 .superagent/launch.json primary CTA.
      await tester.tap(
        find.byKey(const Key('preview.emptyConfig.detectButton')),
      );
      await tester.pumpAndSettle();
      expect(find.text('创建 .superagent/launch.json'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('preview.detectDialog.createLaunchJson')),
      );
      await tester.pumpAndSettle();

      expect(transport.calls, contains('preview/save-config:true'));
      expect(openedFiles, ['/repo/empty/.superagent/launch.json']);
    },
  );

  testWidgets(
    'Manual loopback URL mounts with 手动回环 badge and ServerLogsDrawer supports resize, filtering, and live streaming',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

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
        logs: const [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'web stdout boot',
            at: 1700000000000,
          ),
          PreviewLogEntryView(
            seq: 2,
            server: 'api',
            stream: 'stderr',
            line: 'api stderr warning',
            at: 1700000001000,
          ),
        ],
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-split',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enter manual loopback URL without starting any managed server.
      await tester.enterText(
        find.byKey(const Key('preview.toolbar.urlField')),
        'http://127.0.0.1:5173',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('preview.toolbar.manualLoopbackBadge')),
        findsOneWidget,
      );

      // Expand Server Logs split pane.
      await tester.tap(find.byKey(const Key('preview.logs.toggle')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('preview.logs.content')), findsOneWidget);
      expect(
        find.byKey(const Key('preview.logs.selectableText')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('preview.logs.copy')), findsOneWidget);
      expect(
        find.byKey(const Key('preview.logs.transportBadge')),
        findsOneWidget,
      );
      expect(find.text('实时流'), findsOneWidget);

      // Drag resize handle upward to increase height, then clamp check.
      final initialHeight = tester
          .getSize(find.byKey(const Key('preview.logs.content')))
          .height;
      await tester.drag(
        find.byKey(const Key('preview.logs.resizeHandle')),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();
      final tallerHeight = tester
          .getSize(find.byKey(const Key('preview.logs.content')))
          .height;
      expect(tallerHeight, greaterThan(initialHeight));

      // Drag way down to test 120px minimum clamp.
      await tester.drag(
        find.byKey(const Key('preview.logs.resizeHandle')),
        const Offset(0, 500),
      );
      await tester.pumpAndSettle();
      final minHeight = tester
          .getSize(find.byKey(const Key('preview.logs.content')))
          .height;
      expect(minHeight, closeTo(120, 1.0));

      // Toggle auto-scroll sticky switch.
      await tester.tap(find.byKey(const Key('preview.logs.autoScroll')));
      await tester.pumpAndSettle();

      // Push live WebSocket log entry and verify it appears.
      transport.emitPreviewLog(
        '/repo/web',
        const PreviewLogEntryView(
          seq: 3,
          server: 'web',
          stream: 'stdout',
          line: 'live ws pushed log',
          at: 1700000002000,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.textContaining('live ws pushed log'), findsOneWidget);

      // Filter by stderr stream only.
      await tester.tap(
        find.byKey(const Key('preview.logs.filter.stream.stdout')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('api stderr warning'), findsOneWidget);
      expect(find.textContaining('live ws pushed log'), findsNothing);

      // Re-enable stdout and filter by server 'web'.
      await tester.tap(
        find.byKey(const Key('preview.logs.filter.stream.stdout')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preview.logs.filter.server.web')));
      await tester.pumpAndSettle();
      expect(find.textContaining('live ws pushed log'), findsOneWidget);
      expect(find.textContaining('api stderr warning'), findsNothing);
    },
  );

  testWidgets(
    'ServerLogsDrawer clamps height on very short viewports without Column overflow',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(480, 160));
      addTearDown(() => tester.binding.setSurfaceSize(null));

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
            line: 'short viewport log',
            at: 1700000000000,
          ),
        ],
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-short',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('preview.logs.toggle')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('preview.logs.content')), findsOneWidget);
    },
  );

  testWidgets(
    'dismissFailure with workspace == null keeps workspace-dependent config actions disabled',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc();
      addTearDown(conn.close);
      transport.previewStateError = Exception('hub unavailable');

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-err-dismiss',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('preview.errorBanner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('preview.errorBanner.dismiss')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('preview.errorBanner')), findsNothing);
      final autoVerifySwitch = tester.widget<SaSwitch>(
        find.byKey(const Key('preview.toolbar.autoVerifySwitch')),
      );
      expect(autoVerifySwitch.enabled, isFalse);
    },
  );

  testWidgets(
    'PreviewTab restart prompts for confirmation when unapproved or when Hub returns CONFIRMATION_REQUIRED after env change',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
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
              env: {'API_URL': 'http://localhost:4000'},
              status: 'running',
              pid: 1234,
              approved: false,
            ),
          ],
        ),
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-restart-confirm',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Known unapproved server: clicking Restart opens confirmation dialog showing env.
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preview.devServers.restart.web')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('preview.restartConfirmDialog.confirm')),
        findsOneWidget,
      );
      expect(
        find.textContaining('API_URL=http://localhost:4000'),
        findsOneWidget,
      );

      // Cancelling does not call preview/restart.
      await tester.tap(
        find.byKey(const Key('preview.restartConfirmDialog.cancel')),
      );
      await tester.pumpAndSettle();
      expect(
        transport.calls.where((c) => c.startsWith('preview/restart:')),
        isEmpty,
      );

      // Confirming calls preview/restart with confirmed: true.
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preview.devServers.restart.web')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('preview.restartConfirmDialog.confirm')),
      );
      await tester.pumpAndSettle();
      expect(transport.calls, contains('preview/restart:web:true'));
      expect(find.byKey(const Key('preview.errorBanner')), findsNothing);

      // 2. Stale local state: GUI thinks server is approved, but launch.json env changed on disk.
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
            env: {'API_URL': 'http://localhost:9999'},
            status: 'running',
            pid: 4243,
            approved: false,
          ),
        ],
      );

      transport.calls.clear();
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('preview.devServers.restart.web')));
      await tester.pumpAndSettle();

      // First call sent confirmed: false, received CONFIRMATION_REQUIRED, refreshed, and opened dialog with updated env.
      expect(transport.calls, contains('preview/restart:web:false'));
      expect(find.byKey(const Key('preview.errorBanner')), findsNothing);
      expect(
        find.byKey(const Key('preview.restartConfirmDialog.confirm')),
        findsOneWidget,
      );
      expect(
        find.textContaining('API_URL=http://localhost:9999'),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('preview.restartConfirmDialog.confirm')),
      );
      await tester.pumpAndSettle();

      expect(transport.calls, contains('preview/restart:web:true'));
      expect(find.byKey(const Key('preview.errorBanner')), findsNothing);
    },
  );

  testWidgets('CopyButton evaluates textBuilder lazily only when tapped', (
    tester,
  ) async {
    var buildCalls = 0;
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          useMaterial3: true,
          extensions: const [AppVisualTokens.light],
        ),
        builder: (context, widget) =>
            AppTheme(data: systemCjkLightDesktopTheme, child: widget!),
        home: Scaffold(
          body: CopyButton(
            textBuilder: () {
              buildCalls += 1;
              return 'lazy payload #$buildCalls';
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(buildCalls, 0);
    expect(copiedText, isNull);

    await tester.tap(find.byType(CopyButton));
    await tester.pump();
    expect(buildCalls, 1);
    expect(copiedText, 'lazy payload #1');

    // Drain the 2s icon-revert timer cleanly.
    await tester.pump(const Duration(seconds: 3));
  });

  test('PreviewState.filteredLogs caches result across unrelated copyWith emissions', () {
    final logs = List<PreviewLogEntryView>.generate(
      500,
      (i) => PreviewLogEntryView(
        seq: i + 1,
        server: i.isEven ? 'web' : 'api',
        stream: i % 5 == 0 ? 'stderr' : 'stdout',
        line: 'entry ${i + 1}',
        at: 1700000000000 + i * 100,
      ),
    );

    final base = const PreviewState().copyWith(
      logs: logs,
      logServerFilter: 'web',
      logStreamFilters: const {'stderr'},
    );
    final filteredBefore = base.filteredLogs;
    expect(filteredBefore.length, 50);

    // Unrelated state updates must reuse the exact cached list instance.
    final unrelated = base.copyWith(
      reloadSeq: 1,
      viewport: PreviewViewportPreset.mobile,
      logsOpen: true,
    );
    expect(identical(unrelated.filteredLogs, filteredBefore), isTrue);

    // Changing filters recomputes accurately.
    final changedStream = unrelated.copyWith(
      logStreamFilters: const {'stdout', 'stderr'},
    );
    expect(changedStream.filteredLogs.length, 250);
    expect(identical(changedStream.filteredLogs, filteredBefore), isFalse);

    // Clearing server filter with both streams enabled returns all logs.
    final unfiltered = changedStream.copyWith(clearLogServerFilter: true);
    expect(unfiltered.filteredLogs.length, 500);
  });

  testWidgets(
    'ServerLogsDrawer virtualizes 500 logs, copies lazily with identical formatting, and avoids rebuilds on resize drag',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final logs = List<PreviewLogEntryView>.generate(
        500,
        (i) => PreviewLogEntryView(
          seq: i + 1,
          server: i.isEven ? 'web' : 'api',
          stream: i % 10 == 0 ? 'stderr' : 'stdout',
          line: 'log line #${i + 1}',
          at: 1700000000000 + (i + 1) * 1000,
        ),
      );

      var drawerBuilds = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            useMaterial3: true,
            extensions: const [AppVisualTokens.light],
          ),
          builder: (context, widget) =>
              AppTheme(data: systemCjkLightDesktopTheme, child: widget!),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ServerLogsDrawer(
                open: true,
                logs: logs,
                filteredLogs: logs,
                serverNames: const ['web', 'api'],
                runningCount: 2,
                maxViewportHeight: 700,
                onToggle: () {},
                onClear: () {},
                onServerFilterChanged: (_) {},
                onToggleStreamFilter: (_) {},
                debugOnBuild: () => drawerBuilds += 1,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Virtualization check: only visible + cache-extent rows are mounted,
      // not all 500 entries.
      final selectableFinder = find.byKey(
        const Key('preview.logs.selectableText'),
      );
      expect(selectableFinder, findsOneWidget);
      final mountedRows = find
          .descendant(of: selectableFinder, matching: find.byType(Text))
          .evaluate()
          .length;
      expect(mountedRows, greaterThan(0));
      expect(mountedRows, lessThan(80));
      expect(
        find.descendant(
          of: selectableFinder,
          matching: find.byType(SelectionRegistrarScope),
        ),
        findsWidgets,
      );

      // Lazy copy produces identical formatted text across all 500 lines.
      await tester.tap(find.byKey(const Key('preview.logs.copy')));
      await tester.pump();
      expect(copiedText, isNotNull);
      final copiedLines = copiedText!.split('\n');
      expect(copiedLines.length, 500);
      expect(copiedLines.first, endsWith('[web] log line #1'));
      expect(copiedLines.last, endsWith('[api] log line #500'));

      // Resize drag updates content height without triggering ServerLogsDrawer.build().
      final buildsBeforeDrag = drawerBuilds;
      final heightBefore = tester
          .getSize(find.byKey(const Key('preview.logs.content')))
          .height;
      await tester.drag(
        find.byKey(const Key('preview.logs.resizeHandle')),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();
      final heightAfter = tester
          .getSize(find.byKey(const Key('preview.logs.content')))
          .height;
      expect(heightAfter, greaterThan(heightBefore));
      expect(drawerBuilds, buildsBeforeDrag);

      // Drain the 2s CopyButton feedback timer cleanly.
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets(
    'ServerLogsDrawer preserves visual order and newlines on Ctrl+C after scrolling up, handles duplicate seqs, and keeps auto-scroll across wrapped lines',
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(640, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      // Include duplicate seq values and long wrapped lines to verify both
      // composite row keys and auto-scroll convergence guard.
      List<PreviewLogEntryView> makeLogs(int count) =>
          List<PreviewLogEntryView>.generate(
            count,
            (i) => PreviewLogEntryView(
              seq: i < 2 ? 1 : i + 1,
              server: 'web',
              stream: 'stdout',
              line: i >= count - 4
                  ? 'wrapped-entry-${i.toString().padLeft(3, '0')} '
                        '${'abcdef0123456789 ' * 8}'
                  : 'entry-${i.toString().padLeft(3, '0')}',
              at: 0,
            ),
          );

      Widget buildDrawer(List<PreviewLogEntryView> entries) => MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          useMaterial3: true,
          extensions: const [AppVisualTokens.light],
        ),
        builder: (context, widget) =>
            AppTheme(data: systemCjkLightDesktopTheme, child: widget!),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ServerLogsDrawer(
              open: true,
              logs: entries,
              filteredLogs: entries,
              serverNames: const ['web'],
              runningCount: 1,
              maxViewportHeight: 700,
              onToggle: () {},
              onClear: () {},
              onServerFilterChanged: (_) {},
              onToggleStreamFilter: (_) {},
            ),
          ),
        ),
      );

      final initialLogs = makeLogs(60);
      await tester.pumpWidget(buildDrawer(initialLogs));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Append more wrapped logs; _scrollToBottomDeferred should converge to
      // the bottom without falsely turning _autoScroll off.
      final updatedLogs = makeLogs(75);
      await tester.pumpWidget(buildDrawer(updatedLogs));
      await tester.pumpAndSettle();
      final autoScrollBtn = tester.widget<FocusableInteractiveControl>(
        find.byKey(const Key('preview.logs.autoScroll')),
      );
      expect(autoScrollBtn.selected, isTrue);

      // Scroll up so earlier rows mount after already-mounted later rows.
      final listView = tester.widget<ListView>(
        find.descendant(
          of: find.byKey(const Key('preview.logs.selectableText')),
          matching: find.byType(ListView),
        ),
      );
      final controller = listView.controller!;
      controller.jumpTo(
        (controller.position.maxScrollExtent - 320).clamp(0, double.infinity),
      );
      await tester.pumpAndSettle();

      // Find two visible rows in top-to-bottom order and drag-select across them.
      final visibleTexts = find
          .descendant(
            of: find.byKey(const Key('preview.logs.selectableText')),
            matching: find.byType(Text),
          )
          .evaluate()
          .where((e) => e.widget.key is ValueKey<String>)
          .toList();
      expect(visibleTexts.length, greaterThanOrEqualTo(3));
      visibleTexts.sort((a, b) {
        final ra = tester.getRect(find.byWidget(a.widget));
        final rb = tester.getRect(find.byWidget(b.widget));
        return ra.top.compareTo(rb.top);
      });
      final topRowFinder = find.byWidget(visibleTexts[1].widget);
      final nextRowFinder = find.byWidget(visibleTexts[2].widget);
      final topRect = tester.getRect(topRowFinder);
      final nextRect = tester.getRect(nextRowFinder);

      final gesture = await tester.startGesture(
        Offset(topRect.left + 2, topRect.center.dy),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(Offset(nextRect.right - 2, nextRect.center.dy));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(copiedText, isNotNull);
      final lines = copiedText!.split('\n');
      expect(lines.length, greaterThanOrEqualTo(2));
      final topExpected = (visibleTexts[1].widget as Text).textSpan!
          .toPlainText();
      final nextExpected = (visibleTexts[2].widget as Text).textSpan!
          .toPlainText();
      expect(lines.first, contains(topExpected.trim()));
      expect(lines.last, contains(nextExpected.trim()));
    },
  );

  test('WorkspacePreviewStateView.fromJson supports hasLaunchConfig fallback and configError', () {
    final view = WorkspacePreviewStateView.fromJson({
      'workspaceRoot': '/repo/demo',
      'configPath': '/repo/demo/.superagent/launch.json',
      'hasLaunchConfig': true,
      'configError': 'Invalid launch.json: SyntaxError',
      'autoVerify': false,
      'servers': const [],
    });
    expect(view.hasConfig, isTrue);
    expect(view.configError, 'Invalid launch.json: SyntaxError');

    final emptyErrView = WorkspacePreviewStateView.fromJson({
      'workspaceRoot': '/repo/demo',
      'configPath': '/repo/demo/.superagent/launch.json',
      'hasConfig': true,
      'configError': '   ',
      'autoVerify': true,
      'servers': const [],
    });
    expect(emptyErrView.hasConfig, isTrue);
    expect(emptyErrView.configError, isNull);

    final detectFallback = PreviewDetectResultView.fromJson({
      'workspaceRoot': '/repo/demo',
      'hasLaunchConfig': false,
      'detected': [
        {
          'name': 'web',
          'command': 'npm run dev',
          'cwd': '.',
          'port': 5173,
          'url': 'http://localhost:5173',
        },
      ],
    });
    expect(detectFallback.hasConfig, isFalse);
    expect(detectFallback.suggestedConfig.servers.length, 1);
    expect(detectFallback.suggestedConfig.servers.first.name, 'web');
  });

  testWidgets(
    'PreviewTab shows red configError banner, opens launch.json, disables Auto-verify, and shows error in DevServersPopover',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const errorText = 'Invalid launch.json: Expected property name';
      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/broken',
          configPath: '/repo/broken/.superagent/launch.json',
          hasConfig: false,
          configError: errorText,
          autoVerify: false,
          servers: [],
        ),
      );
      addTearDown(conn.close);

      String? openedFile;
      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: PreviewTab(
            tabId: 'preview-err',
            rootPath: '/repo/broken',
            projectName: 'demo',
            onOpenFile: (path, {projectName}) => openedFile = path,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Config error banner renders exact error string and opens launch.json
      expect(
        find.byKey(const Key('preview.configErrorBanner')),
        findsOneWidget,
      );
      expect(find.textContaining(errorText), findsOneWidget);

      await tester.tap(find.byKey(const Key('preview.configError.editButton')));
      await tester.pumpAndSettle();
      expect(openedFile, '/repo/broken/.superagent/launch.json');

      // Auto-verify toggle is disabled with tooltip when configError is present
      final autoVerifySwitch = tester.widget<SaSwitch>(
        find.byKey(const Key('preview.toolbar.autoVerifySwitch')),
      );
      expect(autoVerifySwitch.enabled, isFalse);
      expect(
        find.byKey(const Key('preview.toolbar.autoVerifyTooltip')),
        findsOneWidget,
      );

      // Open DevServersPopover and verify error state replaces generic unconfigured copy
      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('preview.devServers.configError')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('preview.devServers.configError')),
          matching: find.textContaining(errorText),
        ),
        findsOneWidget,
      );
      expect(find.text('尚未配置 dev server'), findsNothing);

      // Tapping editLaunchJson in popover also calls onOpenFile
      openedFile = null;
      await tester.tap(
        find.byKey(const Key('preview.devServers.editLaunchJson')),
      );
      await tester.pumpAndSettle();
      expect(openedFile, '/repo/broken/.superagent/launch.json');
    },
  );

  testWidgets(
    'PreviewTab disables Auto-verify when unconfigured and enables it once launch.json is valid',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/unconfigured',
          configPath: '/repo/unconfigured/.superagent/launch.json',
          hasConfig: false,
          autoVerify: false,
          servers: [],
        ),
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-unconfigured',
            rootPath: '/repo/unconfigured',
            projectName: 'demo',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // No configError banner when simply unconfigured
      expect(find.byKey(const Key('preview.configErrorBanner')), findsNothing);

      // Auto-verify switch is disabled with tooltip
      final disabledSwitch = tester.widget<SaSwitch>(
        find.byKey(const Key('preview.toolbar.autoVerifySwitch')),
      );
      expect(disabledSwitch.enabled, isFalse);
      expect(
        find.byKey(const Key('preview.toolbar.autoVerifyTooltip')),
        findsOneWidget,
      );

      // Transition to valid config and refresh
      transport.currentPreviewState = const WorkspacePreviewStateView(
        workspaceRoot: '/repo/unconfigured',
        configPath: '/repo/unconfigured/.superagent/launch.json',
        hasConfig: true,
        autoVerify: false,
        servers: [
          PreviewServerStateView(
            name: 'web',
            command: 'npm run dev',
            cwd: '.',
            port: 3000,
            url: 'http://localhost:3000',
            status: 'stopped',
            approved: false,
          ),
        ],
      );
      final cubit = BlocProvider.of<PreviewCubit>(
        tester.element(find.byKey(const Key('preview.tab.root'))),
      );
      await cubit.refresh();
      await tester.pumpAndSettle();

      final enabledSwitch = tester.widget<SaSwitch>(
        find.byKey(const Key('preview.toolbar.autoVerifySwitch')),
      );
      expect(enabledSwitch.enabled, isTrue);
    },
  );

  testWidgets(
    'DetectServersDialog allows unchecking, editing fields inline, adding custom server, validating, and saving customized config',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/monorepo',
          configPath: '/repo/monorepo/.superagent/launch.json',
          hasConfig: false,
          autoVerify: false,
          servers: [],
        ),
      );
      addTearDown(conn.close);

      transport.nextPreviewDetectResult = const PreviewDetectResultView(
        workspaceRoot: '/repo/monorepo',
        hasConfig: false,
        detected: [
          LaunchServerConfigView(
            name: 'web',
            command: 'npm run dev',
            cwd: 'apps/web',
            port: 5173,
            url: 'http://localhost:5173',
            framework: 'vite',
          ),
          LaunchServerConfigView(
            name: 'api',
            command: 'npm run start',
            cwd: 'services/api',
            port: 4000,
            url: 'http://localhost:4000',
            framework: 'node',
          ),
        ],
        suggestedConfig: LaunchConfigView(
          version: 1,
          autoVerify: true,
          servers: [
            LaunchServerConfigView(
              name: 'web',
              command: 'npm run dev',
              cwd: 'apps/web',
              port: 5173,
              url: 'http://localhost:5173',
              framework: 'vite',
            ),
            LaunchServerConfigView(
              name: 'api',
              command: 'npm run start',
              cwd: 'services/api',
              port: 4000,
              url: 'http://localhost:4000',
              framework: 'node',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-monorepo',
            rootPath: '/repo/monorepo',
            projectName: 'demo',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('preview.emptyConfig.detectButton')),
      );
      await tester.pumpAndSettle();

      // Uncheck the second detected server ('api', row 1)
      await tester.tap(
        find.byKey(const Key('preview.detectDialog.checkbox.1')),
      );
      await tester.pumpAndSettle();

      // Edit first server's name, port, cwd, command, and readyPath
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.name.0')),
        'frontend',
      );
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.port.0')),
        '3001',
      );
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.cwd.0')),
        'apps/frontend',
      );
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.command.0')),
        'pnpm dev --port 3001',
      );
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.readyPath.0')),
        '/health',
      );
      await tester.pumpAndSettle();

      // Add a custom server row (row 2)
      final addBtn = find.byKey(const Key('preview.detectDialog.addCustom'));
      await tester.ensureVisible(addBtn);
      await tester.tap(addBtn);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.name.2')),
        'worker',
      );
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.port.2')),
        'invalid-port',
      );
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.command.2')),
        'npm run worker',
      );
      await tester.pumpAndSettle();

      // Attempting save with invalid port displays inline validation error
      final confirmBtn = find.byKey(const Key('preview.detectDialog.confirm'));
      await tester.ensureVisible(confirmBtn);
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('preview.detectDialog.validationError')),
        findsOneWidget,
      );
      expect(transport.lastSavedPreviewConfig, isNull);

      // Fix port and confirm save
      await tester.enterText(
        find.byKey(const Key('preview.detectDialog.port.2')),
        '8080',
      );
      await tester.pumpAndSettle();
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();

      expect(transport.calls, contains('preview/save-config:true'));
      final saved = transport.lastSavedPreviewConfig;
      expect(saved, isNotNull);
      expect(saved!.servers.length, 2);
      expect(saved.servers[0].name, 'frontend');
      expect(saved.servers[0].port, 3001);
      expect(saved.servers[0].cwd, 'apps/frontend');
      expect(saved.servers[0].command, 'pnpm dev --port 3001');
      expect(saved.servers[0].readyPath, '/health');
      expect(saved.servers[0].url, 'http://localhost:3001');
      expect(saved.servers[1].name, 'worker');
      expect(saved.servers[1].port, 8080);
      expect(saved.servers[1].command, 'npm run worker');
      expect(saved.servers[1].url, 'http://localhost:8080');
    },
  );

  testWidgets(
    'PreviewTab pauses log transport when isActive becomes false and resumes with backfill when true',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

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
            line: 'initial active log',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);

      final activeNotifier = ValueNotifier<bool>(true);
      addTearDown(activeNotifier.dispose);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: ValueListenableBuilder<bool>(
            valueListenable: activeNotifier,
            builder: (context, isActive, _) => PreviewTab(
              key: const ValueKey('preview-visibility'),
              tabId: 'preview-visibility',
              isActive: isActive,
              rootPath: '/repo/web',
              projectName: 'web-app',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Server Logs drawer while active -> streaming mode starts.
      await tester.tap(find.byKey(const Key('preview.logs.toggle')));
      await tester.pumpAndSettle();

      final cubit = tester
          .element(find.byKey(const Key('preview.toolbar')))
          .read<PreviewCubit>();
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(find.textContaining('initial active log'), findsOneWidget);

      // Hide tab -> unsubscribes and transitions to idle without losing logs.
      transport.calls.clear();
      activeNotifier.value = false;
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(cubit.state.logsOpen, isTrue);
      expect(transport.calls, contains('preview/logs/unsubscribe'));

      // Pushed WS logs while hidden produce zero RPCs and zero state emissions.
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
          line: 'missed while hidden',
          at: 1700000000002,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(hiddenEmissions, 0);
      expect(
        transport.calls.where((c) => c.startsWith('preview/logs')),
        isEmpty,
      );
      expect(cubit.state.logs.map((e) => e.seq), [1]);

      // Reactivate tab -> resubscribes and backfills missed log via afterSeq.
      transport.currentPreviewLogs = const [
        PreviewLogEntryView(
          seq: 1,
          server: 'web',
          stream: 'stdout',
          line: 'initial active log',
          at: 1700000000001,
        ),
        PreviewLogEntryView(
          seq: 2,
          server: 'web',
          stream: 'stdout',
          line: 'missed while hidden',
          at: 1700000000002,
        ),
      ];
      transport.previewLogsAfterSeqs.clear();
      activeNotifier.value = true;
      await tester.pump();
      await tester.pumpAndSettle();

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
      expect(transport.previewLogsAfterSeqs, contains(1));
      expect(cubit.state.logs.map((e) => e.seq), [1, 2]);
      expect(find.textContaining('missed while hidden'), findsOneWidget);
    },
  );

  testWidgets(
    'RightDockPane propagates isDockVisible to pause and resume active PreviewTab log transport',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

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
            line: 'dock open log',
            at: 1700000000001,
          ),
        ],
      );
      addTearDown(conn.close);

      final dockCubit = RightDockCubit(connection: conn);
      addTearDown(dockCubit.close);
      dockCubit.openPreviewTab(rootPath: '/repo/web', projectName: 'web-app');

      final layoutCubit = ShellLayoutCubit();
      addTearDown(layoutCubit.close);

      final dockVisibleNotifier = ValueNotifier<bool>(true);
      addTearDown(dockVisibleNotifier.dispose);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          dockCubit: dockCubit,
          layoutCubit: layoutCubit,
          child: ValueListenableBuilder<bool>(
            valueListenable: dockVisibleNotifier,
            builder: (context, isDockVisible, _) => RightDockPane(
              sizeClass: WindowSizeClass.expanded,
              isDockVisible: isDockVisible,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('preview.logs.toggle')));
      await tester.pumpAndSettle();

      final cubit = tester
          .element(find.byKey(const Key('preview.toolbar')))
          .read<PreviewCubit>();
      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);

      // Collapse/hide dock -> active PreviewTab pauses streaming and unsubscribes.
      transport.calls.clear();
      dockVisibleNotifier.value = false;
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);
      expect(transport.calls, contains('preview/logs/unsubscribe'));

      // Reopen dock -> active PreviewTab resumes streaming.
      dockVisibleNotifier.value = true;
      await tester.pump();
      await tester.pumpAndSettle();

      expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);
    },
  );

  testWidgets(
    'DetectServersDialog removes a server row without TextEditingController use-after-dispose error',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/delete-row',
          configPath: '/repo/delete-row/.superagent/launch.json',
          hasConfig: false,
          autoVerify: false,
          servers: [],
        ),
      );
      addTearDown(conn.close);

      transport.nextPreviewDetectResult = const PreviewDetectResultView(
        workspaceRoot: '/repo/delete-row',
        hasConfig: false,
        detected: [
          LaunchServerConfigView(
            name: 'web',
            command: 'npm run dev',
            cwd: 'apps/web',
            port: 5173,
            url: 'http://localhost:5173',
            framework: 'vite',
          ),
          LaunchServerConfigView(
            name: 'api',
            command: 'npm run start',
            cwd: 'services/api',
            port: 8080,
            url: 'http://localhost:8080',
            framework: 'node',
          ),
        ],
        suggestedConfig: LaunchConfigView(
          version: 1,
          autoVerify: true,
          servers: [
            LaunchServerConfigView(
              name: 'web',
              command: 'npm run dev',
              cwd: 'apps/web',
              port: 5173,
              url: 'http://localhost:5173',
              framework: 'vite',
            ),
            LaunchServerConfigView(
              name: 'api',
              command: 'npm run start',
              cwd: 'services/api',
              port: 8080,
              url: 'http://localhost:8080',
              framework: 'node',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-delete-row',
            rootPath: '/repo/delete-row',
            projectName: 'demo',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('preview.emptyConfig.detectButton')),
      );
      await tester.pumpAndSettle();

      // Delete first row and ensure no FlutterError is thrown during unmount.
      await tester.tap(find.byKey(const Key('preview.detectDialog.delete.0')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('preview.detectDialog.card.0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('preview.detectDialog.card.1')),
        findsNothing,
      );

      // Confirm saving remaining row succeeds.
      await tester.tap(find.byKey(const Key('preview.detectDialog.confirm')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(transport.lastSavedPreviewConfig?.servers.length, 1);
      expect(transport.lastSavedPreviewConfig?.servers.first.name, 'api');
    },
  );

  testWidgets('PreviewTab hides configError edit button for non-admin users', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final (:conn, :transport) = await _makeConnectedBloc(
      admin: false,
      initialPreviewState: const WorkspacePreviewStateView(
        workspaceRoot: '/repo/broken',
        configPath: '/repo/broken/.superagent/launch.json',
        hasConfig: true,
        configError: 'Invalid JSON syntax in .superagent/launch.json',
        autoVerify: false,
        servers: [],
      ),
    );
    addTearDown(conn.close);

    await tester.pumpWidget(
      _wrapWithTheme(
        conn: conn,
        child: PreviewTab(
          tabId: 'preview-non-admin-error',
          rootPath: '/repo/broken',
          projectName: 'demo',
          onOpenFile: (path, {projectName}) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('preview.configErrorBanner')), findsOneWidget);
    expect(
      find.byKey(const Key('preview.configError.editButton')),
      findsNothing,
    );
  });

  test('PreviewCubit.fetchLogs derives lastLogSeq monotonically from returned entries and ignores ahead-by-one nextSeq', () async {
    final transport =
        _CustomPreviewLogsTransport(
            user: const HubUser(login: 'admin', admin: true),
          )
          ..currentPreviewState = const WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
          )
          ..previewLogStreamingSupported = false;

    final conn = ConnectionBloc(
      clientFactory: ({required String baseUrl, required String token}) =>
          transport,
    );
    addTearDown(conn.close);
    conn.add(
      const ConnectionRequested(
        hubUrl: 'http://127.0.0.1:4100',
        token: 'test-token',
      ),
    );
    await conn.stream.firstWhere((s) => s.isConnected);

    final cubit = PreviewCubit(
      connection: conn,
      projectName: 'web-app',
      rootPath: '/repo/web',
    );
    addTearDown(cubit.close);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // 1. Simulate an older Hub returning nextSeq = lastSeq + 1 (ahead by 1).
    transport.nextLogsHandler = ({int? afterSeq}) async {
      expect(afterSeq, isNull);
      return const PreviewLogsResultView(
        workspaceRoot: '/repo/web',
        entries: [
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
            line: 'line 2',
            at: 1700000000002,
          ),
        ],
        nextSeq: 3, // Older Hub off-by-one nextSeq
      );
    };
    await cubit.fetchLogs();
    expect(cubit.state.lastLogSeq, 2);
    expect(cubit.state.logs.map((e) => e.seq), [1, 2]);

    // 2. Subsequent poll must pass afterSeq == 2 and receive seq 3 without dropping it.
    transport.nextLogsHandler = ({int? afterSeq}) async {
      expect(afterSeq, 2);
      return const PreviewLogsResultView(
        workspaceRoot: '/repo/web',
        entries: [
          PreviewLogEntryView(
            seq: 3,
            server: 'web',
            stream: 'stdout',
            line: 'line 3',
            at: 1700000000003,
          ),
        ],
        nextSeq: 4,
      );
    };
    await cubit.fetchLogs();
    expect(cubit.state.lastLogSeq, 3);
    expect(cubit.state.logs.map((e) => e.seq), [1, 2, 3]);

    // 3. Overlapping/stale poll returning older seq must not regress lastLogSeq.
    final slowCompleter = Completer<PreviewLogsResultView>();
    var callIndex = 0;
    transport.nextLogsHandler = ({int? afterSeq}) {
      callIndex++;
      if (callIndex == 1) {
        return slowCompleter.future;
      }
      return Future.value(
        const PreviewLogsResultView(
          workspaceRoot: '/repo/web',
          entries: [
            PreviewLogEntryView(
              seq: 4,
              server: 'web',
              stream: 'stdout',
              line: 'line 4',
              at: 1700000000004,
            ),
            PreviewLogEntryView(
              seq: 5,
              server: 'web',
              stream: 'stdout',
              line: 'line 5',
              at: 1700000000005,
            ),
          ],
          nextSeq: 5,
        ),
      );
    };

    final stalePoll = cubit.fetchLogs();
    await cubit.fetchLogs();
    expect(cubit.state.lastLogSeq, 5);

    slowCompleter.complete(
      const PreviewLogsResultView(
        workspaceRoot: '/repo/web',
        entries: [
          PreviewLogEntryView(
            seq: 4,
            server: 'web',
            stream: 'stdout',
            line: 'line 4',
            at: 1700000000004,
          ),
        ],
        nextSeq: 4,
      ),
    );
    await stalePoll;
    expect(cubit.state.lastLogSeq, 5);
    expect(cubit.state.logs.map((e) => e.seq), [1, 2, 3, 4, 5]);
  });

  test('buildPreviewFrameAccessibleName and screenshot label include valid loopback URL', () {
    expect(
      buildPreviewFrameAccessibleName('http://localhost:3000/app'),
      '应用预览：http://localhost:3000/app',
    );
    expect(buildPreviewFrameAccessibleName('https://example.com'), '应用预览');
    expect(buildPreviewFrameAccessibleName(null), '应用预览');
    expect(
      buildPreviewScreenshotSemanticLabel('http://127.0.0.1:5173'),
      '应用预览截图：http://127.0.0.1:5173',
    );
    expect(buildPreviewScreenshotSemanticLabel(null), '应用预览截图');
  });

  testWidgets(
    'PreviewFallbackCanvas exposes descriptive semanticLabel on fallback screenshot Image.memory (WCAG 2.2 SC 1.1.1)',
    (tester) async {
      // Minimal valid 1x1 transparent PNG.
      const pngDataUrl =
          'data:image/png;base64,'
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

      final (:conn, :transport) = await _makeConnectedBloc();
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewFallbackCanvas(
            url: 'http://localhost:3000/dashboard',
            reloadSeq: 1,
            screenshotDataUrl: pngDataUrl,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final imageWithUrl = tester.widget<Image>(
        find.descendant(
          of: find.byKey(const Key('preview.canvas.screenshot')),
          matching: find.byType(Image),
        ),
      );
      expect(imageWithUrl.semanticLabel, isNotNull);
      expect(
        imageWithUrl.semanticLabel,
        contains('http://localhost:3000/dashboard'),
      );

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewFallbackCanvas(
            url: null,
            reloadSeq: 2,
            screenshotDataUrl: pngDataUrl,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final imageNoUrl = tester.widget<Image>(
        find.descendant(
          of: find.byKey(const Key('preview.canvas.screenshot')),
          matching: find.byType(Image),
        ),
      );
      expect(imageNoUrl.semanticLabel, isNotNull);
      expect(imageNoUrl.semanticLabel, isNotEmpty);
    },
  );

  testWidgets(
    'Auto-verify uses a single Tab stop while clicking the visible label still toggles the switch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final (:conn, :transport) = await _makeConnectedBloc(
        initialPreviewState: const WorkspacePreviewStateView(
          workspaceRoot: '/repo/web',
          configPath: '/repo/web/.superagent/launch.json',
          hasConfig: true,
          autoVerify: false,
        ),
      );
      addTearDown(conn.close);

      await tester.pumpWidget(
        _wrapWithTheme(
          conn: conn,
          child: const PreviewTab(
            tabId: 'preview-autoverify-tabstop',
            rootPath: '/repo/web',
            projectName: 'web-app',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Focus the switch directly, then press Tab once: focus must leave the
      // Auto-verify group (not land on a duplicate label Tab stop).
      final switchFinder = find.byKey(
        const Key('preview.toolbar.autoVerifySwitch'),
      );
      final switchFocus = tester.widget<Focus>(
        find.descendant(of: switchFinder, matching: find.byType(Focus)).first,
      );
      switchFocus.focusNode!.requestFocus();
      await tester.pump();
      expect(switchFocus.focusNode!.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(switchFocus.focusNode!.hasFocus, isFalse);

      // The next focused widget must be verifyNow (not a second Auto-verify control).
      final nextFocus = FocusManager.instance.primaryFocus;
      expect(nextFocus, isNotNull);
      expect(nextFocus!.context, isNotNull);
      final verifyNowElement = tester.element(
        find.byKey(const Key('preview.toolbar.verifyNow')),
      );
      var isInsideVerifyNow = false;
      nextFocus.context!.visitAncestorElements((ancestor) {
        if (ancestor == verifyNowElement) {
          isInsideVerifyNow = true;
          return false;
        }
        return true;
      });
      expect(isInsideVerifyNow, isTrue);

      // Clicking the visible label still toggles Auto-verify.
      expect(tester.widget<SaSwitch>(switchFinder).value, isFalse);
      await tester.tap(find.text('自动验证'));
      await tester.pumpAndSettle();
      expect(tester.widget<SaSwitch>(switchFinder).value, isTrue);
    },
  );

  testWidgets(
    'Verification verifiedBadge and failedBadge emit semantic live-region announcements via LiveStatusRegion (WCAG 2.2 SC 4.1.3)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final semantics = tester.ensureSemantics();
      try {
        for (final entry in [
          (
            status: 'verified',
            badgeKey: const Key('preview.toolbar.verifiedBadge'),
            expectedKind: LiveStatusKind.status,
            expectedLabel: '已验证',
          ),
          (
            status: 'failed',
            badgeKey: const Key('preview.toolbar.failedBadge'),
            expectedKind: LiveStatusKind.alert,
            expectedLabel: '验证失败',
          ),
        ]) {
          final (:conn, :transport) = await _makeConnectedBloc(
            initialPreviewState: WorkspacePreviewStateView(
              workspaceRoot: '/repo/web',
              configPath: '/repo/web/.superagent/launch.json',
              hasConfig: true,
              autoVerify: true,
              verification: PreviewVerificationStateView(status: entry.status),
            ),
          );
          addTearDown(conn.close);

          await tester.pumpWidget(
            _wrapWithTheme(
              conn: conn,
              child: PreviewTab(
                key: ValueKey('preview-live-${entry.status}'),
                tabId: 'preview-live-${entry.status}',
                rootPath: '/repo/web',
                projectName: 'web-app',
              ),
            ),
          );
          await tester.pumpAndSettle();

          final badgeFinder = find.byKey(entry.badgeKey);
          expect(badgeFinder, findsOneWidget);

          final liveRegionFinder = find.descendant(
            of: badgeFinder,
            matching: find.byType(LiveStatusRegion),
          );
          expect(liveRegionFinder, findsOneWidget);
          final liveRegion = tester.widget<LiveStatusRegion>(liveRegionFinder);
          expect(liveRegion.kind, entry.expectedKind);
          expect(liveRegion.label, entry.expectedLabel);

          final sem = tester.getSemantics(liveRegionFinder);
          expect(sem.flagsCollection.isLiveRegion, isTrue);
          expect(sem.label, entry.expectedLabel);
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'DevServersPopover renders distinct StatusIcon glyphs, visible Chinese status text, semantic state, and reactive trigger expanded state',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final semantics = tester.ensureSemantics();
      try {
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
                cwd: '/repo/web',
                port: 3000,
                url: 'http://localhost:3000',
                status: 'running',
                approved: true,
              ),
              PreviewServerStateView(
                name: 'worker',
                command: 'npm run worker',
                cwd: '/repo/web',
                port: 3001,
                url: 'http://localhost:3001',
                status: 'starting',
                approved: true,
              ),
              PreviewServerStateView(
                name: 'api',
                command: 'npm run api',
                cwd: '/repo/web',
                port: 4000,
                url: 'http://localhost:4000',
                status: 'error',
                lastError: 'EADDRINUSE',
                approved: true,
              ),
              PreviewServerStateView(
                name: 'docs',
                command: 'npm run docs',
                cwd: '/repo/web',
                port: 4001,
                url: 'http://localhost:4001',
                status: 'stopped',
                approved: true,
              ),
            ],
          ),
        );
        addTearDown(conn.close);

        await tester.pumpWidget(
          _wrapWithTheme(
            conn: conn,
            child: const PreviewTab(
              tabId: 'preview-devservers-a11y',
              rootPath: '/repo/web',
              projectName: 'web-app',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final triggerFinder = find.byKey(
          const Key('preview.devServers.trigger'),
        );
        expect(triggerFinder, findsOneWidget);
        expect(
          tester.getSemantics(triggerFinder).flagsCollection.isExpanded,
          Tristate.isFalse,
        );

        // Opening popover updates trigger expanded state to true.
        await tester.tap(triggerFinder);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(triggerFinder).flagsCollection.isExpanded,
          Tristate.isTrue,
        );

        // Verify each server row has distinct StatusIcon glyph, visible text, and semantic label.
        final expected = [
          (name: 'web', label: '运行中', icon: LucideIcons.circleDot),
          (name: 'worker', label: '启动中', icon: LucideIcons.clock),
          (name: 'api', label: '异常', icon: LucideIcons.circleAlert),
          (name: 'docs', label: '已停止', icon: LucideIcons.circleDashed),
        ];
        for (final row in expected) {
          final statusFinder = find.byKey(
            Key('preview.devServers.status.${row.name}'),
          );
          expect(statusFinder, findsOneWidget);
          expect(
            find.descendant(of: statusFinder, matching: find.text(row.label)),
            findsOneWidget,
          );
          final iconWidget = tester.widget<Icon>(
            find.descendant(of: statusFinder, matching: find.byType(Icon)),
          );
          expect(iconWidget.icon, row.icon);

          final rowItemFinder = find.byKey(
            Key('preview.devServers.item.${row.name}'),
          );
          final rowSem = tester.getSemantics(rowItemFinder);
          expect(rowSem.label, contains(row.label));
        }

        // Closing popover resets trigger expanded state to false.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(triggerFinder).flagsCollection.isExpanded,
          Tristate.isFalse,
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'ServerLogsDrawer exposes expanded state on logs toggle and single-pointer slider menu + keyboard resize on resizeHandle (WCAG 2.2 SC 2.5.7 & SC 4.1.2)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final semantics = tester.ensureSemantics();
      try {
        final (:conn, :transport) = await _makeConnectedBloc(
          initialPreviewState: const WorkspacePreviewStateView(
            workspaceRoot: '/repo/web',
            configPath: '/repo/web/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
          ),
        );
        addTearDown(conn.close);

        await tester.pumpWidget(
          _wrapWithTheme(
            conn: conn,
            child: const PreviewTab(
              tabId: 'preview-logs-a11y',
              rootPath: '/repo/web',
              projectName: 'web-app',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final toggleFinder = find.byKey(const Key('preview.logs.toggle'));
        expect(toggleFinder, findsOneWidget);
        expect(
          tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
          Tristate.isFalse,
        );

        // Expand Server Logs drawer.
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
          Tristate.isTrue,
        );

        final handleFinder = find.byKey(const Key('preview.logs.resizeHandle'));
        expect(handleFinder, findsOneWidget);
        final handleSem = tester.getSemantics(handleFinder);
        expect(handleSem.flagsCollection.isSlider, isTrue);
        expect(handleSem.label, '调整服务日志高度');
        expect(handleSem.value, '220px');

        // Tap handle to open single-pointer resize menu: taller, shorter, reset.
        final contentFinder = find.byKey(const Key('preview.logs.content'));
        final initialHeight = tester.getSize(contentFinder).height;

        await tester.tap(handleFinder);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('preview.logs.resizeHandle.taller')),
        );
        await tester.pumpAndSettle();
        final tallerHeight = tester.getSize(contentFinder).height;
        expect(tallerHeight, closeTo(initialHeight + 24, 1.0));
        expect(tester.getSemantics(handleFinder).value, '244px');

        await tester.tap(handleFinder);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('preview.logs.resizeHandle.shorter')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSize(contentFinder).height,
          closeTo(initialHeight, 1.0),
        );

        // Shift+ArrowUp keyboard shortcut increases height by 48px.
        final handleFocus = tester.widget<Focus>(
          find
              .descendant(
                of: handleFinder,
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Focus &&
                      w.focusNode?.debugLabel == 'preview.logs.resizeHandle',
                ),
              )
              .first,
        );
        handleFocus.focusNode!.requestFocus();
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(
          tester.getSize(contentFinder).height,
          closeTo(initialHeight + 48, 1.0),
        );

        // Reset via single-pointer menu restores default height.
        await tester.tap(handleFinder);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('preview.logs.resizeHandle.reset')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSize(contentFinder).height,
          closeTo(ServerLogsDrawer.defaultPaneHeight, 1.0),
        );

        // Collapse drawer and verify toggle expanded state returns to false.
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
          Tristate.isFalse,
        );
      } finally {
        semantics.dispose();
      }
    },
  );
}

class _CustomPreviewLogsTransport extends FakeTransport {
  _CustomPreviewLogsTransport({required super.user});

  Future<PreviewLogsResultView> Function({int? afterSeq})? nextLogsHandler;

  @override
  Future<PreviewLogsResultView> previewLogs({
    String? project,
    String? path,
    String? server,
    int? afterSeq,
    int? limit,
  }) {
    final handler = nextLogsHandler;
    if (handler != null) {
      return handler(afterSeq: afterSeq);
    }
    return super.previewLogs(
      project: project,
      path: path,
      server: server,
      afterSeq: afterSeq,
      limit: limit,
    );
  }
}
